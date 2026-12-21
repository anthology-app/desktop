using Anthology;

private async void wait_ms (uint milliseconds) {
    Timeout.add (milliseconds, () => { wait_ms.callback (); return Source.REMOVE; }); yield;
}

private double process_cpu () throws Error {
    Posix.timespec sample;
    if (Posix.clock_gettime (Posix.CLOCK_PROCESS_CPUTIME_ID, out sample) != 0)
        throw new IOError.FAILED ("Cannot read the process CPU clock");
    return sample.tv_sec + sample.tv_nsec / 1000000000.0;
}

private class Measurement : Object {
    public string mode;
    public string decoder = "unknown";
    private string[] observed_decoders = {};
    public double cpu_seconds;
    public double elapsed_seconds;
    public double render_drops;
    public double decoder_drops;
    public int source_width;
    public int source_height;
    public double first_frame_ms;
    public double buffering_ms;
    public int buffering_events;
    public double seek_recovery_ms;
    private int64 buffer_started;
    public bool loaded;
    public bool restarted;
    public bool ended;

    public Measurement (string mode) { this.mode = mode; }
    public void observe_buffering (bool active, int64 now) {
        if (active && buffer_started == 0) {
            buffer_started = now;
            buffering_events++;
        } else if (!active && buffer_started != 0) {
            buffering_ms += (now - buffer_started) / 1000.0;
            buffer_started = 0;
        }
    }

    public void sample (MpvBackend backend) {
        string current = backend.hardware_decoder;
        if (current != "") {
            if (!(current in observed_decoders)) observed_decoders += current;
            // mpv can clear the active decoder immediately before EOF. Retain
            // evidence of a hardware decoder actually used during the clip.
            if (decoder == "unknown" || current != "no") decoder = current;
        }
        render_drops = double.max (render_drops, backend.dropped_frames);
        decoder_drops = double.max (decoder_drops, backend.decoder_dropped_frames);
        source_width = int.max (source_width, (int) backend.video_width);
        source_height = int.max (source_height, backend.video_pixel_height);
    }
    public Json.Object json () {
        var result = new Json.Object ();
        result.set_string_member ("mode", mode);
        result.set_string_member ("decoder", decoder);
        var decoders = new Json.Array ();
        foreach (string name in observed_decoders) decoders.add_string_element (name);
        result.set_array_member ("observed_decoders", decoders);
        result.set_double_member ("cpu_seconds", cpu_seconds);
        result.set_double_member ("elapsed_seconds", elapsed_seconds);
        result.set_double_member ("cpu_percent_one_core", elapsed_seconds > 0 ? cpu_seconds / elapsed_seconds * 100 : 0);
        result.set_int_member ("renderer_dropped_frames", (int64) render_drops);
        result.set_int_member ("decoder_dropped_frames", (int64) decoder_drops);
        result.set_int_member ("source_width", source_width);
        result.set_int_member ("source_height", source_height);
        result.set_double_member ("first_frame_ms", first_frame_ms);
        result.set_double_member ("buffering_ms", buffering_ms);
        result.set_int_member ("buffering_events", buffering_events);
        if (seek_recovery_ms > 0) result.set_double_member ("seek_recovery_ms", seek_recovery_ms);
        else result.set_null_member ("seek_recovery_ms");
        result.set_boolean_member ("loaded", loaded);
        result.set_boolean_member ("playback_started", restarted);
        result.set_boolean_member ("ended", ended);
        return result;
    }
}

private class PlaybackMeasurement : Gtk.Application {
    private string media;
    private uint16 loopback_port;
    private bool compare;
    private Cancellable cancel = new Cancellable ();
    private Gtk.ApplicationWindow? window;
    private MpvBackend? backend;
    private bool running;
    private bool ready;
    private uint interrupt;
    private uint terminate;
    public int result = 1;

    public PlaybackMeasurement (string media, uint16 loopback_port, bool compare) {
        Object (application_id: "com.vysp3r.Anthology.PlaybackMeasurement", flags: ApplicationFlags.NON_UNIQUE);
        this.media = media;
        this.compare = compare;
        this.loopback_port = loopback_port;
    }

    protected override void activate () {
        if (running) return;
        running = true; hold ();
        interrupt = Unix.signal_add (Posix.Signal.INT, () => { cancel.cancel (); return Source.CONTINUE; });
        terminate = Unix.signal_add (Posix.Signal.TERM, () => { cancel.cancel (); return Source.CONTINUE; });
        run_measurements.begin ((source, async_result) => {
            try { run_measurements.end (async_result); result = 0; }
            catch (Error e) { stderr.printf ("Playback measurement failed (domain=%u, code=%d).\n", e.domain, e.code); }
            if (interrupt != 0) Source.remove (interrupt);
            if (terminate != 0) Source.remove (terminate);
            release (); quit ();
        });
    }

    private async Measurement measure (string mode) throws Error {
        var measurement = new Measurement (mode);
        bool failed = false;
        bool seek_restarted = false;
        int64 seek_started = 0;
        double seek_target = 0;
        int64 started = get_monotonic_time ();
        double cpu_started = process_cpu ();
        ulong loaded = backend.loaded.connect (() => { measurement.loaded = true; });
        ulong restarted = backend.restarted.connect (() => {
            if (measurement.loaded) measurement.restarted = true;
            if (seek_started != 0) seek_restarted = true;
        });
        ulong frame = backend.first_video_frame.connect (() => {
            measurement.first_frame_ms = (get_monotonic_time () - started) / 1000.0;
        });
        ulong buffering = backend.buffer_changed.connect (() => {
            measurement.observe_buffering (backend.buffering && !backend.paused, get_monotonic_time ());
        });
        ulong ended = backend.ended.connect (() => {
            if (!measurement.loaded) return;
            measurement.sample (backend); measurement.ended = true;
            measurement.observe_buffering (false, get_monotonic_time ());
            measurement.elapsed_seconds = (get_monotonic_time () - started) / 1000000.0;
            try { measurement.cpu_seconds = process_cpu () - cpu_started; }
            catch (Error e) { failed = true; }
        });
        ulong failure = backend.failed.connect (() => { failed = true; });
        try {
            if (mode == "software") backend.hardware_decoding (false);
            else {
                backend.copy_only = mode == "copy";
                backend.hardware_decoding (true);
            }
            if (loopback_port == 0) backend.load_cached (File.new_for_path (media).get_uri ());
            else backend.load_loopback_fixture (loopback_port);
            while (!measurement.ended && !failed && get_monotonic_time () - started < 120000000) {
                cancel.set_error_if_cancelled ();
                if (measurement.restarted) measurement.sample (backend);
                if (loopback_port != 0 && seek_started == 0 && measurement.restarted &&
                    measurement.first_frame_ms > 0 && backend.seekable) {
                    seek_target = backend.duration * 0.7;
                    if (seek_target > 1) {
                        seek_started = get_monotonic_time ();
                        backend.seek (seek_target);
                    }
                } else if (seek_restarted && measurement.seek_recovery_ms == 0 && !backend.buffering &&
                           (backend.position - seek_target).abs () <= 1) {
                    measurement.seek_recovery_ms = (get_monotonic_time () - seek_started) / 1000.0;
                }
                yield wait_ms (loopback_port == 0 ? 100 : 20);
            }
            cancel.set_error_if_cancelled ();
            if (failed || !measurement.loaded || !measurement.restarted || !measurement.ended ||
                measurement.source_width == 0 || measurement.first_frame_ms == 0 ||
                (loopback_port != 0 && measurement.seek_recovery_ms == 0))
                throw new IOError.FAILED ("Local video did not complete playback");
            return measurement;
        } finally {
            backend.disconnect (loaded); backend.disconnect (restarted); backend.disconnect (frame);
            backend.disconnect (buffering); backend.disconnect (ended); backend.disconnect (failure);
            backend.stop ();
        }
    }

    private async void run_measurements () throws Error {
        try {
            backend = new MpvBackend ("null");
            backend.ready.connect (() => { ready = true; });
            window = new Gtk.ApplicationWindow (this);
            window.resizable = false;
            window.title = "Anthology playback measurement";
            window.set_default_size (960, 540); window.child = backend.view;
            window.close_request.connect (() => { cancel.cancel (); return true; });
            window.present ();
            for (int attempt = 0; attempt < 100 && !ready; attempt++) { cancel.set_error_if_cancelled (); yield wait_ms (100); }
            if (!ready) throw new IOError.FAILED ("The GTK video surface could not be initialized");
            // Same visible GL surface and media, played at normal speed. CPU time
            // includes all GTK and libmpv threads in this process.
            var results = new Json.Array ();
            string[] modes = { "software", "copy", "auto" };
            if (compare) {
                // One discarded warm-up per mode, then rotate the first mode
                // so each one occupies every order position exactly once.
                for (int round = -1; round < 3; round++) {
                    for (int i = 0; i < modes.length; i++) {
                        var sample = yield measure (modes[(i + int.max (round, 0)) % modes.length]);
                        if (round >= 0) results.add_object_element (sample.json ());
                        yield wait_ms (250);
                    }
                }
            } else {
                var software = yield measure ("software");
                yield wait_ms (250);
                var automatic = yield measure ("auto");
                results.add_object_element (software.json ());
                results.add_object_element (automatic.json ());
            }
            var report = new Json.Object ();
            report.set_int_member ("version", 2);
            report.set_string_member ("benchmark", "local-video-decoding");
            report.set_string_member ("transport", loopback_port == 0 ? "file" : "controlled-loopback-http");
            report.set_string_member ("order", compare ? "rotating-after-warmup" : "software-then-auto");
            report.set_string_member ("audio_output", "null");
            report.set_int_member ("viewport_width", backend.view.get_width ());
            report.set_int_member ("viewport_height", backend.view.get_height ());
            report.set_array_member ("runs", results);
            var root = new Json.Node (Json.NodeType.OBJECT); root.set_object (report);
            stdout.printf ("%s\n", Json.to_string (root, true));
        } finally {
            if (backend != null) yield backend.close ();
            if (window != null) window.destroy ();
        }
    }
}

int main (string[] args) {
    uint64 port = 0;
    bool local = args.length == 3 && (args[1] == "--media" || args[1] == "--compare") && !args[2].contains ("://") && FileUtils.test (args[2], FileTest.IS_REGULAR);
    bool loopback = args.length == 3 && args[1] == "--loopback-port" &&
        uint64.try_parse (args[2], out port) && port > 0 && port <= uint16.MAX;
    if (!local && !loopback) {
        stderr.printf ("Usage: measure-playback (--media|--compare) LOCAL_VIDEO\nUse a short local video (under 60 seconds). This optional benchmark never contacts providers.\n");
        return 2;
    }
    if (loopback) NetworkProxy.capture_environment ();
    Intl.setlocale (LocaleCategory.ALL, "");
    Intl.setlocale (LocaleCategory.NUMERIC, "C"); Gtk.disable_setlocale ();
    var benchmark = new PlaybackMeasurement (local ? File.new_for_path (args[2]).get_path () : "", (uint16) port, args[1] == "--compare");
    benchmark.run ({args[0]}); return benchmark.result;
}
