using Anthology;

private async void delay (uint milliseconds = 20) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}
private async ShareDialog wait_dialog (Adw.Window window) {
    for (int attempt = 0; attempt < 50; attempt++) {
        var dialog = window.get_visible_dialog () as ShareDialog;
        if (dialog != null && dialog.get_mapped ()) return dialog;
        yield delay ();
    }
    assert_not_reached ();
}
private async Adw.Window open_window (Gtk.Widget content, int width) {
    // Give each size a fresh surface, then allow embedded dialogs.
    var window = new Adw.Window ();
    window.resizable = false;
    window.set_default_size (width, 640);
    window.content = content;
    window.present ();
    for (int attempt = 0; attempt < 50 && window.get_width () != width; attempt++) yield delay ();
    Test.message ("Share fixture width: requested=%d actual=%d", width, window.get_width ());
    assert (window.get_width () == width);
    window.resizable = true;
    yield delay ();
    return window;
}
private Gtk.Button? button (Gtk.Widget widget, string label) {
    if (widget is Gtk.Button && ((Gtk.Button) widget).label == label) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = button (child, label); if (found != null) return found;
    }
    return null;
}
private async void capture (Gtk.Widget window, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
    if (directory == null) return;
    var paintable = new Gtk.WidgetPaintable (window); window.queue_draw ();
    for (int frame = 0; frame < 5; frame++) yield delay ();
    var snapshot = new Gtk.Snapshot (); paintable.snapshot (snapshot, window.get_width (), window.get_height ());
    var node = snapshot.to_node (); assert (node != null);
    assert (window.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (directory, name + ".png")));
}
private async void exercise () throws Error {
    ArtworkCache.network_enabled = false; HoverPreviews.get_default ().network_enabled = false;
    // The animated sheet transition can snapshot its old allocation during
    // a Wayland resize. Use the reduced-motion path for this layout fixture.
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    string directory = DirUtils.make_tmp ("anthology-share-ui-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer (); var provider = new FakeProvider ();
    var coordinator = new PlaybackCoordinator (library, provider, player); yield coordinator.restore ();
    var item = new MediaItem ("aaaaaaaaaaa", "video", "Share fixture video");
    yield coordinator.add (item, "video", true); player.seconds = 83.9;
    var source = new BrowsePane ("video", provider);
    var details = new WatchDetails (source, provider, null); details.playback = coordinator;
    details.set_item (item);
    var window = yield open_window (details, 720);
    assert (details.activate_action ("watch.share", null));
    var dialog = yield wait_dialog (window);
    assert (dialog != null && dialog.timestamp_available && !dialog.include_timestamp);
    assert (dialog.link == "https://www.youtube.com/watch?v=aaaaaaaaaaa");
    player.seconds = 99; dialog.include_timestamp = true;
    assert (dialog.link == "https://www.youtube.com/watch?v=aaaaaaaaaaa&t=83s"); // Captured when opened.
    var copy = button (dialog, "Copy Link"); assert (copy != null);
    assert (copy.grab_focus ()); copy.clicked ();
    assert ((yield dialog.get_clipboard ().read_text_async (null)) == dialog.link);
    assert (button (dialog, "Copied") == copy);
    dialog.include_timestamp = false;
    assert (dialog.link == "https://www.youtube.com/watch?v=aaaaaaaaaaa" && button (dialog, "Copy Link") == copy);
    foreach (int width in new int[] {720, 360}) {
        if (width == 360) {
            dialog.force_close (); yield delay ();
            window.content = null;
            window.destroy ();
            window = yield open_window (details, width);
            assert (details.activate_action ("watch.share", null));
            dialog = yield wait_dialog (window);
        }
        foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = scheme;
            dialog.include_timestamp = true;
            yield capture (window, "video-share-%d-%s".printf (width, scheme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
        }
    }
    dialog.force_close (); yield delay ();
    var live = new MediaItem ("bbbbbbbbbbb", "live", "Live sharing fixture"); details.set_item (live);
    assert (details.activate_action ("watch.share", null));
    dialog = yield wait_dialog (window);
    assert (dialog != null && !dialog.timestamp_available);
    dialog.include_timestamp = true;
    assert (!dialog.include_timestamp && dialog.link == "https://www.youtube.com/watch?v=bbbbbbbbbbb");
    dialog.force_close (); yield delay ();
    var song = ShareDialog.create (new MediaItem ("ccccccccccc", "song", "Song sharing fixture"), 99);
    assert (!song.timestamp_available && song.link == "https://www.youtube.com/watch?v=ccccccccccc");
    try { ShareDialog.create (new MediaItem ("https://PRIVATE.invalid", "video", "Rejected fixture")); assert_not_reached (); }
    catch (LinkError expected) {}
    details.stop (); source.cancel ();
    while (details.working) yield delay ();
    window.destroy (); yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    assert (DirUtils.remove (directory) == 0);
}
int main (string[] args) {
    Test.init (ref args); Adw.init ();
    Test.add_func ("/share/video-action-captured-timestamp-and-clipboard", () => {
        var loop = new MainLoop ();
        exercise.begin ((source, result) => {
            try { exercise.end (result); } catch (Error e) { error ("Share fixture failed (code=%d)", e.code); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
