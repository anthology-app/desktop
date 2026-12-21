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
    public double cpu_before_load = -1;
    public double cpu_to_frame;
    public double elapsed_seconds;
    public double render_drops;
    public double decoder_drops;
    public int source_width;
    public int source_height;
    public double first_frame_ms;
    public double buffering_ms;
    public int buffering_events;
    public MeasurementSeek seek = new MeasurementSeek ();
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
        if (first_frame_ms > 0) {
            if (cpu_before_load >= 0) result.set_double_member ("pre_load_cpu_seconds", cpu_before_load);
            result.set_double_member ("first_frame_cpu_seconds", cpu_to_frame);
            result.set_double_member ("after_frame_cpu_seconds", cpu_seconds - cpu_to_frame);
        }
        result.set_double_member ("elapsed_seconds", elapsed_seconds);
        result.set_double_member ("cpu_percent_one_core", elapsed_seconds > 0 ? cpu_seconds / elapsed_seconds * 100 : 0);
        result.set_int_member ("renderer_dropped_frames", (int64) render_drops);
        result.set_int_member ("decoder_dropped_frames", (int64) decoder_drops);
        result.set_int_member ("source_width", source_width);
        result.set_int_member ("source_height", source_height);
        result.set_double_member ("first_frame_ms", first_frame_ms);
        result.set_double_member ("buffering_ms", buffering_ms);
        result.set_int_member ("buffering_events", buffering_events);
        if (seek.started != 0) {
            result.set_double_member ("seek_target", seek.target);
            result.set_double_member ("seek_restart_ms", seek.restart_ms);
        }
        if (seek.recovery_ms > 0) result.set_double_member ("seek_recovery_ms", seek.recovery_ms);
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
    public string? single_mode;
    public string? expected_direct;
    public bool activity;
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
            catch (Error e) { stderr.printf ("Playback measurement failed (domain=%u, code=%d): %s\n", e.domain, e.code, e.message); }
            if (interrupt != 0) Source.remove (interrupt);
            if (terminate != 0) Source.remove (terminate);
            release (); quit ();
        });
    }

    private void trace (string mode, string step, int64 started) {
        if (Environment.get_variable ("ANTHOLOGY_PLAYBACK_TIMING") != "1") return;
        stderr.printf ("%s %s %.3fs position=%.3f duration=%.3f buffering=%s seekable=%s\n",
            mode, step, (get_monotonic_time () - started) / 1000000.0, backend.position,
            backend.duration, backend.buffering.to_string (), backend.seekable.to_string ());
    }

    private async Measurement measure (string mode) throws Error {
        var measurement = new Measurement (mode);
        bool failed = false;
        var seek = measurement.seek;
        double eof_position = 0;
        int64 started = get_monotonic_time ();
        double cpu_started = process_cpu ();
        if (single_mode != null) measurement.cpu_before_load = cpu_started;
        ulong loaded = backend.loaded.connect (() => {
            measurement.loaded = true;
            trace (mode, "loaded", started);
        });
        ulong restarted = backend.restarted.connect (() => {
            if (measurement.loaded) measurement.restarted = true;
            trace (mode, "restart", started);
            seek.restart (backend.position, get_monotonic_time ());
        });
        ulong frame = backend.first_video_frame.connect (() => {
            if (measurement.ended || measurement.first_frame_ms > 0) return;
            try { measurement.cpu_to_frame = process_cpu () - cpu_started; }
            catch (Error e) { failed = true; }
            measurement.first_frame_ms = (get_monotonic_time () - started) / 1000.0;
            trace (mode, "frame", started);
        });
        ulong buffering = backend.buffer_changed.connect (() => {
            measurement.observe_buffering (backend.buffering && !backend.paused, get_monotonic_time ());
            trace (mode, "buffer", started);
            if (!measurement.ended && seek.sample (backend.position, backend.buffering, get_monotonic_time ()))
                trace (mode, "recovered", started);
        });
        ulong ended = backend.ended.connect (() => {
            if (!measurement.loaded) return;
            measurement.sample (backend); measurement.ended = true;
            eof_position = backend.position;
            trace (mode, "eof", started);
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
                if (loopback_port != 0 && seek.started == 0 && measurement.restarted &&
                    measurement.first_frame_ms > 0 && backend.seekable &&
                    seek.try_begin (backend.duration, get_monotonic_time ())) {
                    backend.seek (seek.target);
                    trace (mode, "seek", started);
                } else if (seek.started != 0 && seek.sample (backend.position, backend.buffering, get_monotonic_time ())) {
                    trace (mode, "recovered", started);
                }
                yield wait_ms (loopback_port == 0 ? 100 : 20);
            }
            cancel.set_error_if_cancelled ();
            if (failed) throw new IOError.FAILED ("Playback error (category=%d)".printf (backend.failure ()));
            if (!measurement.ended) throw new IOError.TIMED_OUT ("No EOF within 120 seconds");
            if (!measurement.restarted) throw new IOError.FAILED ("Missing playback restart");
            if (measurement.source_width == 0) throw new IOError.FAILED ("Missing video dimensions");
            if (measurement.first_frame_ms == 0) throw new IOError.FAILED ("No video frame submitted");
            if (loopback_port != 0) seek.validate (eof_position);
            return measurement;
        } catch (Error e) {
            measurement.observe_buffering (false, get_monotonic_time ());
            measurement.elapsed_seconds = (get_monotonic_time () - started) / 1000000.0;
            try { measurement.cpu_seconds = process_cpu () - cpu_started; }
            catch (Error ignored) {} // Preserve the original measurement failure.
            var partial = measurement.json ();
            partial.set_double_member ("position", measurement.ended ? eof_position : backend.position);
            partial.set_double_member ("duration", backend.duration);
            partial.set_boolean_member ("seekable", backend.seekable);
            partial.set_boolean_member ("buffering", backend.buffering);
            var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (partial);
            stderr.printf ("Incomplete run: %s\n", Json.to_string (node, false));
            throw e;
        } finally {
            backend.disconnect (loaded); backend.disconnect (restarted); backend.disconnect (frame);
            backend.disconnect (buffering); backend.disconnect (ended); backend.disconnect (failure);
            backend.stop ();
        }
    }

    // Require advancing media and an observed decoder, not just successful
    // submission of the hwdec command. No device reset or provider is involved.
    private async void verify_switches (string direct) throws Error {
        int loads = 0;
        bool finished = false;
        ulong load = backend.loaded.connect (() => { loads++; });
        ulong ended = backend.ended.connect (() => { finished = true; });
        ulong failed = backend.failed.connect (() => { finished = true; });
        try {
            backend.load_cached (File.new_for_path (media).get_uri ());
            foreach (var tier in new DecoderFallback[] {DecoderFallback.NONE, DecoderFallback.COPY,
                                                        DecoderFallback.SOFTWARE, DecoderFallback.NONE}) {
                string expected = tier == DecoderFallback.SOFTWARE ? "no" :
                    tier == DecoderFallback.COPY ? direct + "-copy" : direct;
                double start = backend.position;
                backend.decoder_fallback (tier);
                int64 deadline = get_monotonic_time () + 10000000;
                while (true) {
                    cancel.set_error_if_cancelled ();
                    string active = backend.hardware_decoder;
                    if (finished || loads > 1 || get_monotonic_time () >= deadline)
                        throw new IOError.FAILED ("Expected %s, observed %s after %d loads".printf (expected, active, loads));
                    if (loads == 1 && active == expected && backend.position > start + 0.25 &&
                        !backend.buffering && backend.video_pixel_width > 0) {
                        stdout.printf ("Decoder %s at %.3f s\n", active, backend.position);
                        break;
                    }
                    yield wait_ms (20);
                }
            }
        } finally {
            backend.disconnect (load);
            backend.disconnect (ended);
            backend.disconnect (failed);
            backend.stop ();
        }
    }

    [CCode (cname = "measurement_track_polls")]
    private extern static void track_polls (bool enabled);
    [CCode (cname = "measurement_poll_count")]
    private extern static uint poll_count ();

    // Keep polling instrumentation out of decoder benchmarks. Count blocking
    // poll attempts on the default context, including the sampling timer.
    private async void activity_sample (string phase) throws Error {
        cancel.set_error_if_cancelled ();
        double position = backend.position;
        double cpu = process_cpu ();
        int64 started = get_monotonic_time ();
        uint initial = poll_count ();
        yield wait_ms (500);
        uint polls = poll_count () - initial;
        double cpu_ms = (process_cpu () - cpu) * 1000;
        double elapsed = (get_monotonic_time () - started) / 1000.0;
        var surface = (Gdk.Toplevel) window.get_surface ();
        bool minimized = (surface.state & Gdk.ToplevelState.MINIMIZED) != 0;
        stdout.printf ("%s elapsed_ms=%.1f cpu_ms=%.3f blocking_polls=%u advanced=%.3f paused=%s mapped=%s minimized=%s decoder=%s\n",
            phase, elapsed, cpu_ms, polls, backend.position - position, backend.paused.to_string (),
            window.get_mapped ().to_string (), minimized.to_string (), backend.hardware_decoder);
    }

    private async void measure_activity () throws Error {
        track_polls (true);
        try {
            yield activity_sample ("idle");
            backend.load_cached (File.new_for_path (media).get_uri ());
            int64 deadline = get_monotonic_time () + 10000000;
            while (backend.position < 0.25 || backend.buffering) {
                cancel.set_error_if_cancelled ();
                if (get_monotonic_time () >= deadline) throw new IOError.TIMED_OUT ("No playback progress");
                yield wait_ms (20);
            }
            yield activity_sample ("playing");
            backend.set_paused (true);
            while (!backend.paused) {
                cancel.set_error_if_cancelled ();
                if (get_monotonic_time () >= deadline) throw new IOError.TIMED_OUT ("Pause failed");
                yield wait_ms (20);
            }
            yield activity_sample ("pausing");
            yield activity_sample ("paused");
            backend.set_paused (false);
            window.minimize ();
            yield activity_sample ("minimize-request");
            window.unminimize ();
            window.present ();
            yield activity_sample ("restoring");
            window.visible = false;
            yield activity_sample ("hiding");
            yield activity_sample ("hidden");
            window.present ();
            double before = backend.position;
            yield activity_sample ("remapped");
            if (!window.get_mapped () || backend.position <= before)
                throw new IOError.FAILED ("No progress after remap. Use a clip of at least six seconds");
        } finally {
            track_polls (false);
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
            if (activity) {
                yield measure_activity ();
                return;
            }
            if (expected_direct != null) {
                yield verify_switches (expected_direct);
                return;
            }
            // Same visible GL surface and media, played at normal speed. CPU time
            // includes all GTK and libmpv threads in this process.
            var results = new Json.Array ();
            string[] modes = { "software", "copy", "auto" };
            if (single_mode != null) {
                // Retain the timings until GDK receives presentation feedback.
                var timings = new GenericArray<Gdk.FrameTimings> ();
                var clock = window.get_frame_clock ();
                ulong paint = clock.after_paint.connect (() => {
                    unowned var frame = clock.get_current_timings ();
                    if (frame != null) timings.add (frame);
                });
                Measurement? sample = null;
                try { sample = yield measure (single_mode); }
                finally { clock.disconnect (paint); }
                var row = sample.json ();
                double idle = process_cpu ();
                yield wait_ms (500);
                row.set_double_member ("post_stop_cpu_ms", (process_cpu () - idle) * 1000);
                var intervals = new Json.Array ();
                var paints = new Json.Array ();
                int64 last = 0;
                int64 last_paint = 0;
                int missing = 0;
                for (int i = 0; i < timings.length; i++) {
                    int64 time = timings[i].get_presentation_time ();
                    int64 paint_time = timings[i].get_frame_time ();
                    if (last_paint > 0) paints.add_int_element (paint_time - last_paint);
                    last_paint = paint_time;
                    if (time <= 0) missing++;
                    if (time > 0 && last > 0) intervals.add_int_element (time - last);
                    last = time;
                }
                row.set_int_member ("missing_presentation_times", missing);
                row.set_array_member ("frame_clock_intervals_us", paints);
                row.set_int_member ("gtk_paints", timings.length);
                row.set_array_member ("presentation_intervals_us", intervals);
                results.add_object_element (row);
            } else if (compare) {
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
                results.add_object_element (software.json ());
                try {
                    var automatic = yield measure ("auto");
                    results.add_object_element (automatic.json ());
                } catch (Error e) {
                    var completed = new Json.Node (Json.NodeType.ARRAY); completed.set_array (results);
                    stderr.printf ("Completed runs: %s\n", Json.to_string (completed, false));
                    throw e;
                }
            }
            var report = new Json.Object ();
            report.set_int_member ("version", 2);
            report.set_string_member ("benchmark", "local-video-decoding");
            report.set_string_member ("transport", loopback_port == 0 ? "file" : "controlled-loopback-http");
            report.set_string_member ("order", single_mode != null ? "single" : compare ? "rotating-after-warmup" : "software-then-auto");
            report.set_string_member ("audio_output", "null");
            report.set_int_member ("viewport_width", backend.view.get_width ());
            report.set_int_member ("viewport_height", backend.view.get_height ());
            report.set_string_member ("renderer", backend.statistics ().get_string_member_with_default ("renderer", "unknown"));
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
    bool single = args.length == 4 && args[1] == "--mode" && args[2] in new string[] {"software", "copy", "auto"};
    bool verify = args.length == 4 && args[1] == "--verify-switch" && args[2] in new string[] {"vaapi", "nvdec"};
    string path = args[args.length - 1];
    bool activity = args.length == 3 && args[1] == "--activity";
    bool local = (verify || single || activity || (args.length == 3 && (args[1] == "--media" || args[1] == "--compare"))) &&
        !path.contains ("://") && FileUtils.test (path, FileTest.IS_REGULAR);
    bool loopback = args.length == 3 && args[1] == "--loopback-port" &&
        uint64.try_parse (args[2], out port) && port > 0 && port <= uint16.MAX;
    if (!local && !loopback) {
        stderr.printf ("Usage: measure-playback (--media|--compare|--activity|--mode software|copy|auto|--verify-switch vaapi|nvdec) LOCAL_VIDEO\nUse a short local video (under 60 seconds). This optional benchmark never contacts providers.\n");
        return 2;
    }
    if (loopback) NetworkProxy.capture_environment ();
    Intl.setlocale (LocaleCategory.ALL, "");
    Intl.setlocale (LocaleCategory.NUMERIC, "C"); Gtk.disable_setlocale ();
    var benchmark = new PlaybackMeasurement (local ? File.new_for_path (path).get_path () : "", (uint16) port, args[1] == "--compare");
    if (single) benchmark.single_mode = args[2];
    benchmark.activity = activity;
    if (verify) benchmark.expected_direct = args[2];
    benchmark.run ({args[0]}); return benchmark.result;
}
