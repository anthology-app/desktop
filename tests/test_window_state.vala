using Anthology;

private Adw.Application fixture_app;

private async void delay (uint milliseconds = 180) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private Gtk.Widget? find_type (Gtk.Widget widget, Type type, bool mapped_only = false) {
    if (widget.get_type ().is_a (type) && (!mapped_only || widget.get_mapped ())) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_type (child, type, mapped_only); if (found != null) return found;
    }
    return null;
}

private Gtk.Widget? find_css (Gtk.Widget widget, string css) {
    if (widget.has_css_class (css)) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_css (child, css); if (found != null) return found;
    }
    return null;
}

private Gtk.Button? find_button (Gtk.Widget widget, string tooltip) {
    if (widget is Gtk.Button && widget.tooltip_text == tooltip && widget.get_mapped ()) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_button (child, tooltip); if (found != null) return found;
    }
    return null;
}

private async void capture (Gtk.Widget window, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
    if (directory == null) return;
    var paintable = new Gtk.WidgetPaintable (window);
    window.queue_draw (); yield delay (80);
    var snapshot = new Gtk.Snapshot ();
    paintable.snapshot (snapshot, window.get_width (), window.get_height ());
    var node = snapshot.to_node (); assert (node != null);
    assert (window.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (directory, name + ".png")));
}

private async void exercise_floating (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-floating-player-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); var backend = new FakePlayer ();
    provider.empty = true;
    var coordinator = new PlaybackCoordinator (library, provider, backend); yield coordinator.restore ();
    var surface = new Gtk.DrawingArea ();
    surface.set_draw_func ((area, cr, width, height) => {
        cr.set_source_rgb (0.12, 0.25, 0.35); cr.paint ();
    });
    var window = new Anthology.Window (app, coordinator, provider, surface);
    window.resizable = false; window.set_default_size (960, 640); window.present (); yield delay ();
    yield coordinator.add (new MediaItem ("bbbbbbbbbbb", "video", "Floating video fixture"), "video", true);
    window.show_player (); yield delay (250);
    var floating = find_css (window, "floating-video-player"); assert (floating != null);
    var revealer = floating.get_parent () as Gtk.Revealer; assert (revealer != null && !revealer.reveal_child);
    var music_bar = find_css (window, "compact-player").get_parent () as Gtk.Revealer;
    int loads = backend.loads;
    coordinator.seek (37);
    foreach (int width in new int[] {960, 360}) {
        window.set_default_size (width, 640);
        foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = scheme;
            window.show_browser ();
            for (int i = 0; i < 150; i++) {
                Graphene.Rect placed = {};
                if (revealer.child_revealed && window.get_width () == width && surface.get_mapped () &&
                    surface.is_ancestor (floating) && floating.compute_bounds (window, out placed) &&
                    (placed.origin.y + placed.size.height - window.get_height () + 16).abs () < 2) break;
                yield delay (10);
            }
            assert (revealer.reveal_child && !music_bar.reveal_child);
            assert (surface.get_mapped () && surface.is_ancestor (floating));
            assert (backend.loads == loads && backend.seconds == 37 && !backend.stopped);
            Graphene.Rect bounds, toast_bounds;
            assert (floating.compute_bounds (window, out bounds));
            var toasts = find_type (window, typeof (Adw.ToastOverlay));
            assert (toasts.compute_bounds (window, out toast_bounds));
            assert (bounds.size.width <= 360 && bounds.size.width >= 300);
            assert ((bounds.size.height - bounds.size.width * 9 / 16).abs () < 2);
            assert ((bounds.origin.x + bounds.size.width - window.get_width () + 16).abs () < 2);
            assert ((bounds.origin.y + bounds.size.height - window.get_height () + 16).abs () < 2);
            assert ((toast_bounds.origin.y + toast_bounds.size.height - window.get_height ()).abs () < 2);
            var volume = find_type (floating, typeof (Gtk.VolumeButton), true);
            assert (volume != null && volume.get_mapped () && volume.grab_focus ());
            coordinator.message ("Playback continues while browsing");
            // A toast slides in from below its final position.
            var toast_type = Type.from_name ("AdwToastWidget");
            Gtk.Widget? toast = null;
            for (int i = 0; i < 150; i++) {
                toast = find_type (toasts, toast_type, true);
                if (toast != null && toast.compute_bounds (window, out toast_bounds) &&
                    toast_bounds.origin.y + toast_bounds.size.height <= bounds.origin.y) break;
                yield delay (10);
            }
            assert (toast != null);
            assert (toast.compute_bounds (window, out toast_bounds));
            assert (toast_bounds.origin.y + toast_bounds.size.height <= bounds.origin.y);
            yield capture (window, "floating-video-%d-%s".printf (width,
                scheme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
            var expand = find_button (floating, "Show Player (Ctrl+P)"); assert (expand != null);
            assert (expand.grab_focus ()); expand.clicked ();
            for (int i = 0; i < 150 && (revealer.child_revealed || window.get_focus () != surface); i++) yield delay (10);
            assert (window.visible_page == "player" && !revealer.reveal_child);
            assert (surface.get_mapped () && !surface.is_ancestor (floating));
            assert (window.get_focus () == surface);
            assert (backend.loads == loads && backend.seconds == 37);
        }
    }
    // The same video surface and seek controls stay usable while paused.
    window.show_browser (); yield delay (250);
    var controls = find_type (floating, typeof (PlaybackControls), true) as PlaybackControls;
    assert (controls != null);
    var play = find_button (controls, "Play or Pause (Ctrl+Space)"); assert (play != null);
    play.clicked (); assert (backend.paused);
    controls.seek_bar.change_value (Gtk.ScrollType.JUMP, 61); yield delay (250);
    assert (backend.seconds == 61);
    surface.grab_focus ();
    var player = find_type (window, typeof (PlayerPane)) as PlayerPane;
    assert (player.handle_video_key (Gdk.Key.Left, 0) && backend.seconds == 56);
    window.show_player (); yield delay (250);
    assert (backend.paused && backend.seconds == 56 && backend.loads == loads);
    window.show_browser (); yield delay (250);
    var close = find_button (floating, "Close Mini Player"); assert (close != null);
    close.clicked (); yield delay (250);
    assert (!revealer.reveal_child && !music_bar.reveal_child && backend.stopped);
    yield coordinator.play_pause (); yield delay (250);
    assert (revealer.reveal_child && !backend.stopped);
    // Closing during extraction must cancel loading and keep the overlay shut.
    provider.slow = true; provider.response_delay_ms = 180;
    bool selection_done = false;
    coordinator.add.begin (new MediaItem ("eeeeeeeeeee", "video", "Loading video fixture"), "video", true, null,
        (source, result) => { coordinator.add.end (result); selection_done = true; });
    for (int i = 0; i < 100 && !provider.resolving; i++) yield delay (10);
    assert (provider.resolving); yield delay (40);
    close = find_button (floating, "Close Mini Player"); assert (close != null); close.clicked ();
    for (int i = 0; i < 100 && (!selection_done || coordinator.busy); i++) yield delay (10);
    yield delay (250);
    assert (selection_done && !coordinator.busy && backend.stopped && !revealer.reveal_child);
    provider.slow = false;
    // A music video uses the floating video UI too; a song restores the bar.
    yield coordinator.add (new MediaItem ("ccccccccccc", "video", "Music video fixture"), "music", true);
    yield delay (250); assert (revealer.reveal_child && !music_bar.reveal_child);
    yield coordinator.add (new MediaItem ("ddddddddddd", "song", "Music fixture"), "music", true);
    yield delay (250);
    assert (!revealer.reveal_child && music_bar.reveal_child && !surface.is_ancestor (floating));
    yield window.prepare_close (); window.destroy ();
    yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void exercise (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-window-state-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); var backend = new FakePlayer ();
    var coordinator = new PlaybackCoordinator (library, provider, backend); yield coordinator.restore ();
    yield library.run ((r) => {
        r.state.set_setting ("window_width", "960"); r.state.set_setting ("window_height", "640");
    });
    var window = new Anthology.Window (app, coordinator, provider, new Gtk.DrawingArea ());
    yield window.restore_window_state ();
    int width, height; window.get_default_size (out width, out height);
    assert (width == 960 && height == 640);
    assert (window.section == "video");
    window.lookup_action ("section").activate (new Variant.string ("music"));
    assert (app.get_accels_for_action ("win.back")[0] == "<Alt>Left");
    assert (app.get_accels_for_action ("win.previous")[0] == "<Control><Alt>Left");
    assert (app.get_accels_for_action ("win.next")[0] == "<Control><Alt>Right");
    window.resizable = false; window.present (); yield delay ();
    yield coordinator.add (new MediaItem ("aaaaaaaaaaa", "song", "Local fixture"), "music", true);
    window.show_browser (); yield delay ();
    var mini = find_css (window, "compact-player"); var toasts = find_type (window, typeof (Adw.ToastOverlay));
    assert (mini != null && toasts != null && !mini.is_ancestor (toasts));
    foreach (int size in new int[] {960, 360}) {
        window.set_default_size (size, 640); yield delay ();
        foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = scheme;
            coordinator.message ("Fixture notification"); yield delay ();
            Graphene.Rect mini_bounds, toast_bounds;
            assert (mini.compute_bounds (window, out mini_bounds));
            assert (toasts.compute_bounds (window, out toast_bounds));
            assert (toast_bounds.origin.y + toast_bounds.size.height <= mini_bounds.origin.y + 1);
            var volume = find_type (mini, typeof (Gtk.VolumeButton)); assert (volume != null);
            if (size > 550) {
                assert (volume.get_mapped () && volume.grab_focus ());
            } else {
                var options = find_css (mini, "mini-player-options") as Gtk.MenuButton;
                assert (!volume.get_mapped () && options != null && options.get_mapped () && options.sensitive);
                var play = find_button (mini, "Play or Pause (Ctrl+Space)");
                assert (play != null && play.grab_focus ());
            }
            assert (window.get_focus () != null);
            assert (window.get_width () <= size);
        }
    }
    window.resizable = true; window.set_default_size (960, 640); yield delay ();
    bool maximized = true;
#if GTK_HAS_TOPLEVEL_CAPABILITIES
    var toplevel = window.get_surface () as Gdk.Toplevel;
    if (toplevel != null) maximized = (toplevel.get_capabilities () & Gdk.ToplevelCapabilities.MAXIMIZE) != 0;
#endif
    if (maximized) {
        window.maximize ();
        for (int frame = 0; frame < 100 && !window.maximized; frame++) yield delay (20);
        assert (window.maximized);
    }
    window.lookup_action ("fullscreen").activate (null);
    for (int frame = 0; frame < 100 && !window.fullscreened; frame++) yield delay (20);
    assert (window.fullscreened);
    yield window.prepare_close (); window.destroy ();
    yield library.run ((r) => {
        assert (r.state.setting ("window_width") == "960" && r.state.setting ("window_height") == "640");
        assert (r.state.setting ("window_maximized") == (maximized ? "true" : "false"));
    });
    var restored = new Anthology.Window (app, coordinator, provider, new Gtk.DrawingArea ());
    yield restored.restore_window_state ();
    assert (restored.section == "music");
    restored.present ();
    for (int frame = 0; frame < 100 && (!restored.get_mapped () || restored.maximized != maximized); frame++) yield delay (20);
    assert (restored.get_mapped () && restored.maximized == maximized && !restored.fullscreened);
    restored.lookup_action ("section").activate (new Variant.string ("video"));
    yield restored.prepare_close (); restored.destroy ();
    // The previous display's dimensions must never force an oversized window.
    yield library.run ((r) => {
        r.state.set_setting ("window_width", "8192"); r.state.set_setting ("window_height", "8192");
        r.state.set_setting ("window_maximized", "false");
    });
    var bounded = new Anthology.Window (app, coordinator, provider, new Gtk.DrawingArea ());
    yield bounded.restore_window_state (); bounded.get_default_size (out width, out height);
    assert (bounded.section == "video");
    var monitor = bounded.get_display ().get_monitors ().get_item (0) as Gdk.Monitor;
    assert (width <= monitor.get_geometry ().width && height <= monitor.get_geometry ().height);
    yield bounded.prepare_close (); bounded.destroy ();
    yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    ArtworkCache.network_enabled = false; HoverPreviews.get_default ().network_enabled = false;
    Environment.set_variable ("GTK_A11Y", "none", true);
    Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    string config_directory;
    try { config_directory = DirUtils.make_tmp ("anthology-window-config-XXXXXX"); }
    catch (Error e) { error ("Could not create fixture configuration: %s", e.message); }
    Environment.set_variable ("XDG_CONFIG_HOME", config_directory, true);
    Test.init (ref args); Adw.init ();
    ArtworkCache.network_enabled = false;
    var css = new Gtk.CssProvider (); css.load_from_resource ("/com/vysp3r/Anthology/style.css");
    Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
    fixture_app = new Adw.Application ("com.vysp3r.Anthology.WindowFixture", ApplicationFlags.NON_UNIQUE);
    try { fixture_app.register (); } catch (Error e) { error ("Window fixture registration failed"); }
    Test.add_func ("/window/restoration-shortcuts-and-notifications", () => {
        var loop = new MainLoop ();
        exercise.begin (fixture_app, (source, result) => {
            try { exercise.end (result); } catch (Error e) { error ("Window fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/window/floating-video-player", () => {
        var loop = new MainLoop ();
        exercise_floating.begin (fixture_app, (source, result) => {
            try { exercise_floating.end (result); } catch (Error e) { error ("Floating player fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    int result = Test.run ();
    DirUtils.remove (config_directory);
    return result;
}
