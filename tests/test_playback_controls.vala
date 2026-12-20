using Anthology;

private class BufferedPlayer : FakePlayer {
    public bool can_seek = true;
    public override bool seekable { get { return can_seek; } }
    public override double buffered_seconds { get { return 20; } }
}

private async void delay (uint milliseconds = 160) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private Gtk.Button? find_pause (Gtk.Widget widget) {
    var button = widget as Gtk.Button;
    if (button != null && button.icon_name == "media-playback-pause-symbolic") return button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_pause (child);
        if (found != null) return found;
    }
    return null;
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-seek-controls-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new BufferedPlayer ();
    var provider = new FakeProvider ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    var controls = new PlaybackControls (c);
    var window = new Gtk.Window (); window.default_width = 480; window.child = controls; window.present ();
    yield delay (200);
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "Fixture"), "video", true);
    controls.refresh ();
    var scale = controls.seek_bar;
    int initial = player.seeks;
    scale.change_value (Gtk.ScrollType.JUMP, 15);
    scale.change_value (Gtk.ScrollType.JUMP, 30);
    scale.change_value (Gtk.ScrollType.JUMP, 45);
    assert (player.seeks == initial);
    controls.refresh ();
    var elapsed = controls.progress_row.get_first_child () as Gtk.Label;
    assert (elapsed != null && elapsed.label == "0:45");
    for (int attempt = 0; player.seeks == initial && attempt < 100; attempt++) yield delay (20);
    assert (player.seeks == initial + 1 && player.seconds == 45);
    controls.refresh ();
    assert (scale.show_fill_level && scale.fill_level == 65);
    // A pending seek must never land on a different queue occurrence.
    scale.change_value (Gtk.ScrollType.JUMP, 70);
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "Same media, new occurrence"), "video", true);
    initial = player.seeks;
    controls.refresh ();
    assert (elapsed.label == PlaybackControls.clock (player.position));
    yield delay ();
    assert (player.seeks == initial);
    controls.visible = true; controls.refresh ();
    scale.change_value (Gtk.ScrollType.JUMP, 90);
    player.can_seek = false;
    controls.refresh (); yield delay ();
    assert (player.seeks == initial && !scale.sensitive);
    player.can_seek = true;
    controls.refresh ();
    scale.change_value (Gtk.ScrollType.JUMP, 80);
    controls.visible = false;
    initial = player.seeks;
    yield delay ();
    assert (player.seeks == initial);
    controls.visible = true;
    provider.slow = true;
    provider.response_delay_ms = 600;
    c.add.begin (new MediaItem ("bbbbbbbbbbb", "song", "Song"), "music", true);
    while (!provider.resolving) yield delay (5);
    controls.refresh ();
    var pause = find_pause (controls);
    assert (pause != null && pause.is_sensitive () && pause.grab_focus ());
    pause.activate ();
    while (c.busy) yield delay (10);
    assert (player.paused && c.loaded && c.mode == "video" && provider.cancelled);
    window.destroy ();
    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private void sampled_music_backdrop () {
    var backdrop = new MusicBackdrop (new Gtk.Box (Gtk.Orientation.VERTICAL, 0));
    assert (!backdrop.has_accent);
    var opaque = new Gdk.Pixbuf (Gdk.Colorspace.RGB, true, 8, 16, 16);
    opaque.fill (0x3584e4ff);
    backdrop.set_texture (Gdk.Texture.for_pixbuf (opaque));
    assert (backdrop.has_accent);
    var transparent = new Gdk.Pixbuf (Gdk.Colorspace.RGB, true, 8, 16, 16);
    transparent.fill (0x00000000);
    backdrop.set_texture (Gdk.Texture.for_pixbuf (transparent));
    assert (!backdrop.has_accent);
    backdrop.set_texture (Gdk.Texture.for_pixbuf (opaque));
    backdrop.set_texture (null);
    assert (!backdrop.has_accent);
}

int main (string[] args) {
    Environment.set_variable ("GTK_A11Y", "none", true);
    Test.init (ref args); Adw.init ();
    Test.add_func ("/playback-controls/sampled-music-backdrop", sampled_music_backdrop);
    Test.add_func ("/playback-controls/coalesced-seek-and-buffer", () => {
        var loop = new MainLoop ();
        exercise.begin ((source, result) => {
            try { exercise.end (result); } catch (Error e) { error ("Playback controls fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
