// A deliberately small development harness, separate from the future application UI.
private class PlaybackExperiment : Gtk.Application {
    private string operation;
    private string identity;
    private bool check_mode;
    private Anthology.MpvBackend? player;
    private Cancellable cancel = new Cancellable ();
    private Gtk.ApplicationWindow window;
    private Gtk.Label status;
    private Gtk.Scale timeline;
    private Gtk.DropDown captions;
    private Gtk.WidgetPaintable capture;
    private string[] subtitle_urls = {};
    private bool updating;
    private bool resolving;
    private bool closing;
    private bool loaded;
    private int retries;
    private double resume_position;
    private double last_position;
    private uint tick;
    private uint deadline;
    private uint interrupt;
    private uint terminate;
    private bool checked_seek;
    private bool checked_restart;
    private bool expect_caption;
    private bool caption_unavailable;
    private string? caption_directory;
    private bool local_caption;
    private bool shutdown_check;
    private int64 check_started;
    private int check_ticks;
    private double check_position;
    public int result = 1;

    public PlaybackExperiment (string mode, string id, bool check, bool check_local_caption, bool check_shutdown) {
        Object (application_id: "com.vysp3r.Anthology.PlaybackExperiment", flags: ApplicationFlags.NON_UNIQUE);
        operation = "resolve_" + mode;
        identity = id;
        check_mode = check;
        local_caption = check_local_caption;
        shutdown_check = check_shutdown;
    }

    protected override void activate () {
        if (player != null) { window.present (); return; }
        try { player = new Anthology.MpvBackend (); }
        catch (Error e) { stderr.printf ("libmpv initialization failed.\n"); quit (); return; }
        window = new Gtk.ApplicationWindow (this);
        window.title = "Anthology — Playback experiment";
        window.set_default_size (900, 620);
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
        box.margin_start = box.margin_end = 12;
        box.margin_top = box.margin_bottom = 12;
        status = new Gtk.Label ("Resolving public media…");
        status.wrap = true;
        box.append (player.view);
        box.append (status);
        timeline = new Gtk.Scale.with_range (Gtk.Orientation.HORIZONTAL, 0, 1, 1);
        timeline.draw_value = false;
        timeline.sensitive = false;
        timeline.change_value.connect ((scroll, value) => {
            if (!updating) player.seek (value);
            return false;
        });
        box.append (timeline);
        var controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
        var pause = new Gtk.Button.with_label ("Play / Pause");
        pause.clicked.connect (() => { player.pause (); });
        controls.append (pause);
        var speed = new Gtk.DropDown.from_strings ({"0.5×", "1×", "1.25×", "1.5×", "2×"});
        speed.selected = 1;
        speed.tooltip_text = "Playback speed";
        speed.notify["selected"].connect (() => { player.speed (new double[] {0.5, 1, 1.25, 1.5, 2}[speed.selected]); });
        controls.append (speed);
        captions = new Gtk.DropDown.from_strings ({"Subtitles off"});
        captions.tooltip_text = "Subtitle track";
        captions.notify["selected"].connect (() => {
            uint selected = captions.selected;
            player.subtitle (selected == 0 || selected > subtitle_urls.length ? null : subtitle_urls[selected - 1]);
        });
        controls.append (captions);
        var retry = new Gtk.Button.with_label ("Resolve again");
        retry.clicked.connect (() => {
            if (!resolving) { retries = 0; resume_position = player.position; resolve.begin (); }
        });
        controls.append (retry);
        box.append (controls);
        window.set_child (box);
        capture = new Gtk.WidgetPaintable (window);
        window.close_request.connect (() => { finish.begin (); return true; });
        player.ready.connect (() => { resolve.begin (); });
        player.loaded.connect (() => {
            loaded = true;
            if (check_mode) stdout.printf ("Resolved media loaded.\n");
            if (resume_position > 0 && player.seekable) player.seek (resume_position);
            if (check_mode && local_caption) {
                try {
                    caption_directory = DirUtils.make_tmp ("anthology-caption-XXXXXX");
                    string path = Path.build_filename (caption_directory, "test.srt");
                    FileUtils.set_contents (path, "1\n00:00:00,000 --> 00:01:00,000\nAnthology subtitle experiment\n");
                    player.subtitle (path);
                    expect_caption = true;
                } catch (Error e) { stderr.printf ("Cannot create caption test fixture.\n"); }
            } else if (check_mode && expect_caption) captions.selected = 1;
        });
        player.restarted.connect (() => { if (checked_seek) checked_restart = true; });
        player.failed.connect (() => {
            if (closing || resolving) return;
            if (check_mode) stderr.printf ("Player error; attempting bounded URL refresh.\n");
            if (retries++ == 0) {
                resume_position = last_position;
                resolve.begin (); // Refresh ephemeral URLs once, never loop on provider failure.
            } else { status.label = "Playback failed. Use Resolve again to retry."; }
        });
        player.ended.connect (() => { status.label = "Playback ended."; });
        player.subtitle_failed.connect (() => {
            status.label = "The selected subtitle track is unavailable.";
            if (check_mode) {
                stderr.printf ("Subtitle track could not be loaded.\n");
                if (!local_caption) { expect_caption = false; caption_unavailable = true; }
            }
        });
        tick = Timeout.add (250, update);
        if (check_mode) deadline = Timeout.add_seconds (90, () => {
            deadline = 0;
            stderr.printf ("Playback check timed out.\n");
            finish.begin ();
            return Source.REMOVE;
        });
        interrupt = Unix.signal_add (Posix.Signal.INT, () => { finish.begin (); return Source.CONTINUE; });
        terminate = Unix.signal_add (Posix.Signal.TERM, () => { finish.begin (); return Source.CONTINUE; });
        window.present ();
    }

    private async void resolve () {
        if (closing || resolving) return;
        resolving = true;
        loaded = false;
        timeline.sensitive = false;
        status.label = "Resolving public media…";
        try {
            var proxy = yield Anthology.NetworkProxy.helper_options (null, "https://www.youtube.com", cancel);
            var result = yield new Anthology.HelperClient ().call (
                {"python3", "helpers/music/main.py", "--managed-extractor"}, operation, identity, 45000, cancel, proxy);
            if (closing) return;
            subtitle_urls = {};
            string[] labels = {"Subtitles off"};
            // One VTT/SRT track per language; do not pass JSON caption formats to the player.
            var languages = new HashTable<string, bool> (str_hash, str_equal);
            foreach (var node in result.get_array_member ("subtitles").get_elements ()) {
                var subtitle = node.get_object ();
                string language = subtitle.get_string_member ("language");
                string format = subtitle.get_string_member ("format");
                if (!(format in new string[] {"vtt", "srt", "ass", "ttml"}) || languages.contains (language)) continue;
                languages[language] = true;
                string label = language + (subtitle.get_boolean_member ("automatic") ? " (automatic)" : "");
                if (language == "en") {
                    string[] reordered_urls = {subtitle.get_string_member ("url")};
                    foreach (string url in subtitle_urls) reordered_urls += url;
                    subtitle_urls = reordered_urls;
                    string[] reordered = {"Subtitles off", label};
                    for (int i = 1; i < labels.length; i++) reordered += labels[i];
                    labels = reordered;
                } else {
                    subtitle_urls += subtitle.get_string_member ("url");
                    labels += label;
                }
            }
            captions.model = new Gtk.StringList (labels);
            captions.selected = 0;
            expect_caption = subtitle_urls.length > 0;
            yield player.prepare_network (result, cancel);
            cancel.set_error_if_cancelled ();
            player.load (result);
            status.label = operation == "resolve_live" ? "Live · seeking disabled; opening at the live edge" : "Opening resolved streams…";
        } catch (Error e) {
            if (!closing) status.label = "Resolution failed. Use Resolve again to retry.";
            if (check_mode && !closing) stderr.printf ("Resolution failed (code=%d).\n", e.code);
        } finally { resolving = false; }
    }

    private bool update () {
        if (closing) return Source.REMOVE;
        if (!loaded) return Source.CONTINUE;
        last_position = player.position;
        if (check_mode && check_ticks++ % 20 == 0)
            stdout.printf ("Playback state: position=%.1f, duration=%.1f, seekable=%s, speed=%.2f, audio=%.0f, subtitle=%.0f\n",
                last_position, player.duration, player.seekable.to_string (), player.current_speed, player.audio_tracks, player.subtitle_id);
        updating = true;
        timeline.set_range (0, double.max (1, player.duration));
        timeline.set_value (last_position);
        timeline.sensitive = player.seekable;
        updating = false;
        if (shutdown_check && last_position > 1) {
            shutdown_check = false;
            resolve.begin ();
            Timeout.add (100, () => {
                stdout.printf ("Closing player while a fresh extraction is active.\n");
                result = 0;
                finish.begin ();
                return Source.REMOVE;
            });
            return Source.CONTINUE;
        }
        status.label = operation == "resolve_live" ? "Live · seeking disabled" :
            "%.0f / %.0f seconds%s".printf (last_position, player.duration, player.seekable ? "" : " · seeking unavailable");
        if (check_mode && last_position > 1 && !checked_seek) {
            if (operation != "resolve_live" && !player.seekable) return Source.CONTINUE;
            player.speed (1.25);
            if (player.seekable) player.seek (3);
            else checked_restart = true;
            checked_seek = true;
            check_started = get_monotonic_time ();
            check_position = last_position;
        }
        if (check_mode && checked_seek && checked_restart &&
            get_monotonic_time () - check_started > 5000000 && last_position > double.max (4, check_position + 2) &&
            player.current_speed == 1.25 && player.audio_tracks > 0 &&
            (operation == "resolve_music" || player.video_width > 0) &&
            (!expect_caption || (player.subtitle_id > 0 && (!local_caption || player.has_subtitle_text)))) {
            stdout.printf ("Playback check passed: audio, advancing clock, speed%s%s.\n",
                player.seekable ? ", seek/restart" : ", live (no seek)",
                local_caption ? ", local test subtitle text" : expect_caption ? ", public subtitle track" :
                caption_unavailable ? "; public captions unavailable" : "");
            string? screenshot = Environment.get_variable ("ANTHOLOGY_EXPERIMENT_SCREENSHOT");
            if (screenshot != null) {
                var snapshot = new Gtk.Snapshot ();
                capture.snapshot (snapshot, window.get_width (), window.get_height ());
                var node = snapshot.to_node ();
                if (node != null) window.get_renderer ().render_texture (node, null).save_to_png (screenshot);
            }
            result = 0;
            finish.begin ();
        }
        return Source.CONTINUE;
    }

    private async void finish () {
        if (closing) return;
        closing = true;
        hold ();
        cancel.cancel ();
        if (tick != 0) { Source.remove (tick); tick = 0; }
        if (deadline != 0) { Source.remove (deadline); deadline = 0; }
        if (interrupt != 0) Source.remove (interrupt);
        if (terminate != 0) Source.remove (terminate);
        while (resolving) {
            Timeout.add (10, () => { finish.callback (); return Source.REMOVE; });
            yield;
        }
        if (player != null) yield player.close ();
        if (caption_directory != null) {
            FileUtils.unlink (Path.build_filename (caption_directory, "test.srt"));
            DirUtils.remove (caption_directory);
        }
        window.destroy ();
        release ();
        quit ();
    }
}

int main (string[] args) {
    Anthology.NetworkProxy.capture_environment ();
    if (args.length < 3 || args.length > 4 || !(args[1] in new string[] {"video", "music", "live"}) ||
        (args.length == 4 && !(args[3] in new string[] {"--check", "--check-local-subtitle", "--check-shutdown"}))) {
        stderr.printf ("Usage: anthology-playback-probe video|music|live PUBLIC_ID [--check|--check-local-subtitle|--check-shutdown]\n");
        return 2;
    }
    var app = new PlaybackExperiment (args[1], args[2], args.length == 4,
        args.length == 4 && args[3] == "--check-local-subtitle", args.length == 4 && args[3] == "--check-shutdown");
    app.run (new string[] {args[0]});
    return args.length == 4 ? app.result : 0;
}
