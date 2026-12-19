using Anthology;

private class PreferencesHealth : HelperHealth {
    public int calls;
    public bool hold;
    public bool hold_sample;
    public int cancellations;
    public int sample_calls;
    public int sample_cancellations;

    protected override async Json.Object resolve_sample (Cancellable? cancel) throws Error {
        sample_calls++;
        while (hold_sample) {
            if (cancel.is_cancelled ()) { sample_cancellations++; cancel.set_error_if_cancelled (); }
            yield delay ();
        }
        return new Json.Object ();
    }

    protected override async void play_sample (Json.Object resolution, Cancellable? cancel) throws Error {
        cancel.set_error_if_cancelled ();
    }

    public override async Json.Object probe (string mode, Cancellable? cancel = null) throws Error {
        calls++;
        while (hold) {
            if (cancel != null && cancel.is_cancelled ()) { cancellations++; cancel.set_error_if_cancelled (); }
            yield delay ();
        }
        Timeout.add (60, () => { probe.callback (); return Source.REMOVE; }); yield;
        if (cancel != null) cancel.set_error_if_cancelled ();
        var result = new Json.Object (); result.set_boolean_member ("account_free", true);
        result.set_array_member ("operations", new Json.Array ());
        var versions = new Json.Object (); versions.set_string_member ("deno", "2.9.8");
        if (mode == "video") versions.set_string_member ("youtubei.js", "18.3.0");
        else { versions.set_string_member ("yt-dlp", "2026.10.29.232701"); versions.set_string_member ("ytmusicapi", "1.12.3"); }
        result.set_object_member ("versions", versions); return result;
    }
}

private async void delay (uint milliseconds = 20) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private Adw.PreferencesRow? row (Gtk.Widget widget, string title) {
    if (widget is Adw.PreferencesRow && ((Adw.PreferencesRow) widget).title == title) return widget as Adw.PreferencesRow;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = row (child, title); if (found != null) return found;
    }
    return null;
}

private Gtk.Button? button (Gtk.Widget widget, string label) {
    if (widget is Gtk.Button && ((Gtk.Button) widget).label == label) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = button (child, label); if (found != null) return found;
    }
    return null;
}

private async void wait_ready (PreferencesDialog dialog) {
    for (int i = 0; i < 500 && (dialog.working || dialog.checking_helpers || dialog.checking_sample); i++) yield delay ();
    assert (!dialog.working && !dialog.checking_helpers && !dialog.checking_sample);
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-helper-preferences-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var coordinator = new PlaybackCoordinator (library, new FakeProvider (), new FakePlayer ());
    yield coordinator.restore ();
    var app = new Adw.Application ("com.vysp3r.Anthology.HelperPreferencesFixture", ApplicationFlags.NON_UNIQUE); app.register ();
    var window = new Adw.ApplicationWindow (app); window.resizable = false; window.set_default_size (720, 700); window.present ();
    var health = new PreferencesHealth ();
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        var style = Adw.StyleManager.get_default ();
        style.color_scheme = scheme;
        // Hold the settings read so mapping the dialog cannot hide the loading
        // regression, including when a completed helper report is cached.
        var settings_gate = new AsyncQueue<string> ();
        bool gate_done = false;
        library.run.begin ((r) => { settings_gate.pop (); }, null, (source, result) => {
            try { library.run.end (result); } catch (Error e) { error ("Settings gate failed: %s", e.message); }
            gate_done = true;
        });
        health.hold = scheme == Adw.ColorScheme.FORCE_LIGHT;
        var dialog = new PreferencesDialog (app, coordinator, null, null, health);
        dialog.content_width = scheme == Adw.ColorScheme.FORCE_LIGHT ? 720 : 390;
        if (scheme == Adw.ColorScheme.FORCE_LIGHT) assert (health.calls == 0);
        else assert (!dialog.checking_helpers && health.calls == 2);
        dialog.present (window); yield delay (250);
        var video = row (dialog, "Video Helper") as Adw.ActionRow;
        var music = row (dialog, "Music Helper") as Adw.ActionRow;
        assert (video != null && music != null && row (dialog, "Playback helpers") == null);
        assert (video.get_parent () == music.get_parent () && video.get_ancestor (typeof (Adw.ExpanderRow)) == null);
        assert (dialog.working && video.is_sensitive () && music.is_sensitive ());
        if (scheme == Adw.ColorScheme.FORCE_LIGHT) {
            assert (health.calls == 1 && dialog.checking_helpers && video.subtitle == "Checking…");
            health.hold = false;
            for (int i = 0; i < 500 && dialog.checking_helpers; i++) yield delay ();
            assert (dialog.working && !dialog.checking_helpers && health.calls == 2);
        } else assert (!dialog.checking_helpers && health.calls == 2);
        settings_gate.push ("continue");
        yield wait_ready (dialog); yield delay (250);
        assert (style.dark == (scheme == Adw.ColorScheme.FORCE_DARK));
        assert (gate_done);
        assert (video.get_mapped () && music.get_mapped () && video.grab_focus () && music.grab_focus ());
        assert (video.subtitle == "deno 2.9.8 · youtubei.js 18.3.0");
        assert (music.subtitle == "deno 2.9.8 · yt-dlp 2026.10.29.232701 · ytmusicapi 1.12.3");
        dialog.show_helper_diagnostics (); yield delay ();
        assert (dialog.visible_page_name == "general" && video.is_focus ());
        assert (health.calls == 2);
        var sample = row (dialog, "Public Playback Check") as Adw.ActionRow;
        assert (sample != null && sample.subtitle == "Contact YouTube and play a public sample silently.");
        var run = button (sample, "Run Check");
        assert (run != null && run.grab_focus ());
        int before = health.sample_calls;
        assert (!dialog.checking_sample && before == (scheme == Adw.ColorScheme.FORCE_LIGHT ? 0 : 2));
        health.hold_sample = true; run.clicked ();
        assert (dialog.checking_sample && health.sample_calls == before + 1 && run.label == "Cancel");
        run.clicked (); yield wait_ready (dialog);
        assert (sample.subtitle == "Playback check canceled." && run.label == "Run Check");
        assert (health.sample_cancellations == (scheme == Adw.ColorScheme.FORCE_LIGHT ? 1 : 2));
        health.hold_sample = false; run.clicked (); yield wait_ready (dialog);
        assert (health.sample_calls == before + 2 && sample.subtitle == "The public YouTube sample played successfully.");
        assert (run.grab_focus ()); yield delay ();
        string? screenshots = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
        if (screenshots != null) {
            var host = (Gtk.Widget) dialog.get_native ();
            var paintable = new Gtk.WidgetPaintable (host); host.queue_draw (); yield delay (100);
            var snapshot = new Gtk.Snapshot (); paintable.snapshot (snapshot, host.get_width (), host.get_height ());
            var node = snapshot.to_node (); assert (node != null);
            assert (host.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (screenshots,
                scheme == Adw.ColorScheme.FORCE_LIGHT ? "playback-helpers-light.png" : "playback-helpers-dark.png")));
        }
        assert (dialog.close ()); yield delay (250);
    }
    var cancelled_health = new PreferencesHealth (); cancelled_health.hold = true;
    var cancelled_dialog = new PreferencesDialog (app, coordinator, null, null, cancelled_health);
    cancelled_dialog.present (window); yield delay (250);
    assert (cancelled_dialog.checking_helpers && cancelled_health.calls == 1);
    assert (cancelled_dialog.close ()); yield wait_ready (cancelled_dialog);
    assert (cancelled_health.cancellations == 1 && cancelled_health.cached_report == null);
    cancelled_health.hold = false;
    var reopened = new PreferencesDialog (app, coordinator, null, null, cancelled_health);
    reopened.present (window); yield wait_ready (reopened); yield delay (250);
    assert (cancelled_health.calls == 3 && cancelled_health.cached_report.ready);
    cancelled_health.hold_sample = true;
    var run = button (row (reopened, "Public Playback Check"), "Run Check");
    assert (run != null); run.clicked ();
    assert (reopened.checking_sample && reopened.close ());
    yield wait_ready (reopened);
    assert (cancelled_health.sample_calls == 1 && cancelled_health.sample_cancellations == 1);
    window.destroy (); yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    Environment.set_variable ("GTK_A11Y", "none", true);
    Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    Test.init (ref args); Adw.init ();
    ArtworkCache.network_enabled = false;
    var loop = new MainLoop (); int result = 0;
    exercise.begin ((source, response) => {
        try { exercise.end (response); } catch (Error e) { stderr.printf ("Helper preferences fixture failed: %s\n", e.message); result = 1; }
        loop.quit ();
    }); loop.run (); return result;
}
