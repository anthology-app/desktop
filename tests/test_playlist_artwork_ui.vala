using Anthology;

private class CollageTransport : ArtworkTransport {
    public bool hold;
    public int active;
    public int cancelled;
    public override async ArtworkResponse fetch (string uri, string? etag, string? modified, Cancellable cancel) throws Error {
        active++;
        try {
            while (hold) { cancel.set_error_if_cancelled (); yield delay (); }
            cancel.set_error_if_cancelled ();
            uint32 color = (uint32) (uri.contains ("red") ? 0xff0000ff : uri.contains ("green") ? 0x00ff00ff :
                uri.contains ("blue") ? 0x0000ffff : 0xffff00ff);
            var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 16, 16); pixbuf.fill (color);
            uint8[] bytes; pixbuf.save_to_buffer (out bytes, "png");
            var response = new ArtworkResponse (); response.bytes = new Bytes (bytes); return response;
        } catch (IOError.CANCELLED e) { cancelled++; throw e; }
        finally { active--; }
    }
}

private async void delay (uint milliseconds = 10) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private int loaded_tiles (Gtk.Widget widget) {
    int count = widget is Artwork && ((Artwork) widget).loaded ? 1 : 0;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) count += loaded_tiles (child);
    return count;
}

private async Gdk.Texture render (Artwork artwork, string name) {
    artwork.queue_draw (); yield delay (100);
    var paintable = new Gtk.WidgetPaintable (artwork);
    yield delay (30);
    var snapshot = new Gtk.Snapshot (); paintable.snapshot (snapshot, artwork.get_width (), artwork.get_height ());
    var node = snapshot.to_node (); assert (node != null);
    var texture = artwork.get_native ().get_renderer ().render_texture (node, null);
    assert (texture.get_width () == artwork.get_width () && texture.get_height () == artwork.get_height ());
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
    if (directory != null) assert (texture.save_to_png (Path.build_filename (directory, name + ".png")));
    return texture;
}

private void pixel (Gdk.Texture texture, double x, double y, int red, int green, int blue) {
    var downloader = new Gdk.TextureDownloader (texture); downloader.set_format (Gdk.MemoryFormat.R8G8B8A8);
    size_t stride; var bytes = downloader.download_bytes (out stride); unowned uint8[] data = bytes.get_data ();
    int offset = (int) (texture.get_height () * y) * (int) stride + (int) (texture.get_width () * x) * 4;
    assert (Math.fabs (data[offset] - red) < 3 && Math.fabs (data[offset + 1] - green) < 3 && Math.fabs (data[offset + 2] - blue) < 3);
    assert (data[offset + 3] == 255);
}

private void remove_tree (string path) throws Error {
    var directory = Dir.open (path); string? name;
    while ((name = directory.read_name ()) != null) {
        string child = Path.build_filename (path, name);
        if (FileUtils.test (child, FileTest.IS_DIR)) remove_tree (child);
        else FileUtils.unlink (child);
    }
    DirUtils.remove (path);
}

private async void exercise () throws Error {
    var transport = new CollageTransport (); ArtworkCache.transport = transport; ArtworkCache.network_enabled = true;
    var artwork = new Artwork (null, true, 192);
    artwork.hexpand = artwork.vexpand = true; artwork.halign = artwork.valign = Gtk.Align.FILL;
    var window = new Adw.Window (); window.resizable = false; window.default_width = window.default_height = 192;
    window.content = artwork; window.present (); yield delay (100);
    string[] covers = {"https://i.ytimg.com/vi/red/hqdefault.jpg", "https://i.ytimg.com/vi/green/hqdefault.jpg",
        "https://i.ytimg.com/vi/blue/hqdefault.jpg", "https://i.ytimg.com/vi/yellow/hqdefault.jpg"};
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme;
        for (int count = 1; count <= 4; count++) {
            var item = new MediaItem ("fixture-playlist", "playlist", "Fixture playlist"); item.local_playlist = true;
            item.artwork_uris = covers[0:count]; artwork.set_item (item);
            for (int i = 0; i < 300 && loaded_tiles (artwork) < (count == 1 ? 1 : count + 1); i++) yield delay ();
            assert (loaded_tiles (artwork) == (count == 1 ? 1 : count + 1));
            var texture = yield render (artwork, "playlist-cover-%d-%s".printf (count,
                theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
            pixel (texture, 0.25, 0.25, 255, 0, 0);
            if (count == 1) pixel (texture, 0.75, 0.75, 255, 0, 0);
            if (count == 2) { pixel (texture, 0.75, 0.25, 0, 255, 0); pixel (texture, 0.75, 0.75, 0, 255, 0); }
            if (count == 3) { pixel (texture, 0.25, 0.75, 255, 0, 0); pixel (texture, 0.75, 0.75, 0, 0, 255); }
            if (count == 4) { pixel (texture, 0.25, 0.75, 0, 0, 255); pixel (texture, 0.75, 0.75, 255, 255, 0); }
        }
    }
    artwork.set_uris ({}); assert (!artwork.loaded && artwork.texture == null);
    assert (loaded_tiles (artwork) == 0);
    // Rebinding/unmapping releases every obsolete tile request. Its completion
    // cannot replace the single cover that is shown after mapping again.
    transport.hold = true;
    artwork.set_uris ({"https://i.ytimg.com/vi/slow-red/hqdefault.jpg", "https://i.ytimg.com/vi/slow-green/hqdefault.jpg"});
    for (int i = 0; i < 300 && transport.active < 2; i++) yield delay ();
    assert (transport.active == 2);
    window.hide (); yield delay (); artwork.set_uri (covers[0]); transport.hold = false;
    window.present ();
    for (int i = 0; i < 300 && (!artwork.loaded || transport.active > 0); i++) yield delay ();
    assert (artwork.loaded && artwork.texture != null && transport.active == 0 && transport.cancelled == 2);
    pixel (yield render (artwork, "playlist-cover-rebound"), 0.75, 0.75, 255, 0, 0);
    artwork.set_uris ({}); assert (!artwork.loaded && artwork.texture == null);
    window.destroy (); yield ArtworkCache.clear ();
}

int main (string[] args) {
    string directory;
    try { directory = DirUtils.make_tmp ("anthology-playlist-cover-ui-XXXXXX"); }
    catch (Error e) { return 1; }
    Environment.set_variable ("XDG_CACHE_HOME", directory, true);
    Environment.set_variable ("GTK_A11Y", "none", true);
    Test.init (ref args); Adw.init (); Gtk.Settings.get_default ().gtk_enable_animations = false;
    var loop = new MainLoop (); int result = 0;
    exercise.begin ((source, response) => {
        try { exercise.end (response); }
        catch (Error e) { stderr.printf ("Playlist cover UI failed: %s\n", e.message); result = 1; }
        loop.quit ();
    }); loop.run ();
    try { remove_tree (directory); } catch (Error e) { result = 1; }
    return result;
}
