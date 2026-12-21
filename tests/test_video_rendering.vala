using Anthology;

[CCode (cname = "anthology_test_decoder_probed")]
private extern bool decoder_probed ();

private async void delay (uint milliseconds = 150) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private async void wait_fullscreen (Gtk.Window window, bool fullscreen) {
    for (int i = 0; i < 200 && window.fullscreened != fullscreen; i++) yield delay (10);
    assert (window.fullscreened == fullscreen);
}

private void write_video (string path) throws Error {
    var output = File.new_for_path (path).replace (null, false, FileCreateFlags.NONE);
    size_t written;
    output.write_all ("YUV4MPEG2 W64 H36 F25:1 Ip A1:1 C420jpeg\n".data, out written);
    uint8[] frame = new uint8[64 * 36 * 3 / 2];
    for (int i = 0; i < frame.length; i++)
        frame[i] = i < 64 * 36 ? (i % 64 < 28 ? 16 : 150) : 128;
    for (int i = 0; i < 750; i++) {
        output.write_all ("FRAME\n".data, out written);
        output.write_all (frame, out written);
    }
    output.close ();
}

private void assert_video_visible (Gtk.Window window, Gtk.WidgetPaintable paintable, string stage) {
    var view = paintable.widget;
    assert (view.get_mapped () && view.get_width () > 0 && view.get_height () > 0);
    var snapshot = new Gtk.Snapshot ();
    paintable.snapshot (snapshot, view.get_width (), view.get_height ());
    var node = snapshot.to_node ();
    assert (node != null);
    var texture = window.get_renderer ().render_texture (node, null);
    int stride = texture.get_width () * 4;
    uint8[] pixels = new uint8[stride * texture.get_height ()];
    texture.download (pixels, stride);
    int center = texture.get_height () / 2 * stride + texture.get_width () / 2 * 4;
    Test.message ("%s: center pixel %u %u %u %u", stage,
        pixels[center], pixels[center + 1], pixels[center + 2], pixels[center + 3]);
    assert (pixels[center] + pixels[center + 1] + pixels[center + 2] > 200);
    assert (pixels[center + 3] == 255);
}

// A frame tick precedes allocation. Return to the main loop after paint
// before reading the resulting widget tree or taking a snapshot.
private async void painted (Gtk.Widget widget) {
    widget.add_tick_callback (() => {
        Idle.add (() => { painted.callback (); return Source.REMOVE; });
        return Source.REMOVE;
    });
    yield;
}

private async void statistics_cycle (Adw.Window window, MpvBackend backend) {
    var dialog = new PlaybackStatistics (backend);
    dialog.present (window);
    for (int i = 0; i < 120 && !dialog.get_mapped (); i++) yield painted (window);
    assert (dialog.get_mapped () && dialog.child_focus (Gtk.DirectionType.TAB_FORWARD));
    var closed = WeakRef (dialog);
    dialog.force_close ();
    dialog = null;
    for (int i = 0; i < 120 && closed.get () != null; i++) yield painted (window);
    assert (closed.get () == null);
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-video-rendering-XXXXXX");
    string path = Path.build_filename (directory, "video.y4m");
    write_video (path);
    var backend = new MpvBackend ("null");
    backend.hardware_decoding (false);
    bool ready = false, loaded = false, failed = false;
    int realizations = 0, unrealizations = 0, first_frames = 0;
    backend.ready.connect (() => { ready = true; });
    backend.loaded.connect (() => { loaded = true; });
    backend.first_video_frame.connect (() => { first_frames++; });
    backend.failed.connect (() => { failed = true; });
    backend.view.resize.connect ((w, h) => {
        Test.message ("GL buffer %dx%d, widget %dx%d, integer scale %d, surface scale %.2f", w, h,
            backend.view.get_width (), backend.view.get_height (), backend.view.get_scale_factor (),
            backend.view.get_native ().get_surface ().get_scale ());
    });
    backend.view.realize.connect (() => { realizations++; });
    backend.view.unrealize.connect (() => { unrealizations++; });
    var split = new Adw.NavigationSplitView ();
    split.sidebar = new Adw.NavigationPage (new Gtk.Label ("Navigation"), "Navigation");
    split.content = new Adw.NavigationPage (backend.view, "Video");
    split.show_content = true;
    var window = new Adw.Window ();
    window.title = "Anthology video rendering fixture";
    var overlay = new Gtk.Overlay (); overlay.child = split;
    var floating = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
    floating.width_request = 320; floating.height_request = 180;
    floating.halign = floating.valign = Gtk.Align.END;
    floating.margin_end = floating.margin_bottom = 16;
    overlay.add_overlay (floating);
    window.content = overlay;
    window.resizable = false;
    window.set_default_size (1000, 600);
    var narrow = new Adw.Breakpoint (Adw.BreakpointCondition.parse ("max-width: 700sp"));
    // Match the application: the breakpoint snapshot still owns the old
    // video texture until the content maps again.
    window.notify["current-breakpoint"].connect (() => {
        if (overlay.get_mapped ())
            split.collapsed = window.get_current_breakpoint () != null || window.fullscreened;
    });
    overlay.map.connect (() => {
        split.collapsed = window.get_current_breakpoint () != null || window.fullscreened;
    });
    window.add_breakpoint ((owned) narrow);
    var paintable = new Gtk.WidgetPaintable (backend.view);
    window.present ();
    for (int i = 0; i < 200 && !ready && !failed; i++) yield delay (10);
    assert (ready && !failed);
    backend.load_local (path);
    for (int i = 0; i < 200 && !loaded && !failed; i++) yield delay (10);
    assert (loaded && !failed);
    for (int i = 0; i < 200 && first_frames == 0 && !failed; i++) yield delay (10);
    yield painted (window);
    assert_video_visible (window, paintable, "initial playback");
    assert (first_frames == 1);
    assert (decoder_probed () && backend.hardware_decoder == "no");
    var stats = backend.statistics ();
    assert (!stats.get_boolean_member ("hardware_enabled"));
    assert (!stats.get_boolean_member ("hardware_fallback"));
    assert (stats.get_string_member ("decoder") == "software");
    assert (stats.get_string_member ("renderer").has_prefix ("OpenGL"));
    assert (stats.get_int_member ("width") == 64 && stats.get_int_member ("height") == 36);
    assert (stats.get_double_member ("fps") == 25);
    assert (stats.has_member ("video_codec") && !stats.has_member ("audio_codec"));
    assert (stats.has_member ("renderer_dropped_frames") && stats.has_member ("decoder_dropped_frames"));

    // Raw YUV cannot be hardware-decoded. Both lists must settle on
    // software without a media reload or a seek back to the start.
    backend.seek (4);
    yield delay (250);
    backend.hardware_decoding (true);
    yield delay (250);
    foreach (bool compatibility in new bool[] { false, true }) {
        backend.copy_only = compatibility;
        yield delay (250);
        stats = backend.statistics ();
        assert (stats.get_boolean_member ("hardware_enabled") && stats.get_boolean_member ("hardware_fallback"));
        assert (stats.get_string_member ("decoder") == "software");
        assert (backend.position >= 4 && !failed && first_frames == 1);
    }
    backend.copy_only = false;
    var context = backend.view.get_context ();
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = scheme;
        yield statistics_cycle (window, backend);
        // Resizing across the breakpoint reparents the video via the split.
        double position = backend.position;
        window.set_default_size (480, 360); yield delay (300);
        assert (split.collapsed && unrealizations > 0);
        assert_video_visible (window, paintable, "narrow playback");
        assert (backend.view.get_context () == context && !failed && backend.position > position);
        window.set_default_size (1000, 600); yield delay (300);
        assert (!split.collapsed);
        assert_video_visible (window, paintable, "wide playback");
        // The application moves the live surface into a bottom-right overlay.
        split.content.child = null; floating.append (backend.view); yield delay (300);
        assert_video_visible (window, paintable, "floating playback");
        assert (backend.view.get_context () == context && !failed && backend.position > position);
        floating.remove (backend.view); split.content.child = backend.view; yield delay (300);
        assert_video_visible (window, paintable, "expanded playback");
        // Fullscreen applies the same split transition as the application.
        window.resizable = true;
        split.collapsed = true; window.fullscreen (); yield wait_fullscreen (window, true);
        yield delay (300);
        assert_video_visible (window, paintable, "fullscreen playback");
        window.unfullscreen (); yield wait_fullscreen (window, false);
        split.collapsed = false; yield delay (300);
        window.resizable = false;
        // A paused frame must survive context reattachment without a decoder wakeup.
        backend.set_paused (true); yield delay ();
        assert (backend.paused);
        position = backend.position;
        window.set_default_size (480, 360); yield delay (300);
        assert (split.collapsed);
        assert_video_visible (window, paintable, "narrow paused frame");
        assert (backend.paused && (backend.position - position).abs () < 0.1);
        window.set_default_size (1000, 600); yield delay (300);
        assert_video_visible (window, paintable, "wide paused frame");
        split.content.child = null; floating.append (backend.view); yield delay (300);
        assert_video_visible (window, paintable, "floating paused frame");
        assert (backend.paused && (backend.position - position).abs () < 0.1);
        floating.remove (backend.view); split.content.child = backend.view; yield delay (300);
        assert_video_visible (window, paintable, "expanded paused frame");
        assert (backend.view.get_context () == context && !failed);
        backend.set_paused (false); yield delay ();
    }
    assert (realizations > 4 && unrealizations > 4 && first_frames == 1);
    if (Environment.get_variable ("ANTHOLOGY_RENDER_STRESS") == "1") {
        window.resizable = true;
        for (int i = 1; i <= 200; i++) {
            loaded = false;
            backend.load_local (path);
            for (int j = 0; j < 200 && (!loaded || first_frames != i + 1) && !failed; j++)
                yield delay (10);
            assert (loaded && first_frames == i + 1 && !failed);
            backend.set_paused (true);
            backend.seek (i % 20);
            backend.hardware_decoding (i % 2 == 0);
            backend.copy_only = i % 4 == 0;
            split.content.child = null;
            floating.append (backend.view);
            yield painted (window);
            assert (backend.view.get_mapped () && backend.view.get_context () == context);
            floating.remove (backend.view);
            split.content.child = backend.view;
            window.fullscreen ();
            yield wait_fullscreen (window, true);
            window.unfullscreen ();
            yield wait_fullscreen (window, false);
            yield statistics_cycle (window, backend);
            assert (backend.paused && backend.hardware_decoder == "no" && !failed);
            if (i % 20 == 0) {
                string status;
                FileUtils.get_contents ("/proc/self/status", out status);
                foreach (string line in status.split ("\n"))
                    if (line.has_prefix ("VmRSS:")) Test.message ("cycle %d %s", i, line);
            }
        }
    }
    // Shutdown must also release the renderer when its widget is unrealized.
    split.content = null;
    assert (!backend.view.get_realized ());
    yield backend.close ();
    assert (backend.statistics ().get_size () == 0);
    window.destroy ();
    FileUtils.unlink (path); DirUtils.remove (directory);
}

int main (string[] args) {
    Environment.set_variable ("GTK_A11Y", "none", false);
    Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    Test.init (ref args);
    Intl.setlocale (LocaleCategory.NUMERIC, "C");
    Gtk.disable_setlocale ();
    Adw.init ();
    Test.add_func ("/video/rendering-resize-fullscreen-and-paused-frame", () => {
        var loop = new MainLoop ();
        exercise.begin ((source, result) => {
            try { exercise.end (result); } catch (Error e) { error ("Video rendering fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
