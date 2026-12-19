using Anthology;

private class CoverTransport : ArtworkTransport {
    public int calls;
    public bool waiting;
    public bool finished;
    public bool release;
    public override async ArtworkResponse fetch (string uri, string? etag, string? modified, Cancellable cancel) throws Error {
        calls++;
        if (uri.contains ("missing-cover")) throw new IOError.NOT_FOUND ("Fixture thumbnail unavailable");
        if (uri.contains ("slow-cover")) {
            waiting = true;
            while (!release) { Timeout.add (10, () => { fetch.callback (); return Source.REMOVE; }); yield; }
            finished = true;
        }
        cancel.set_error_if_cancelled ();
        var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 32, 32);
        pixbuf.fill (uri.contains ("second") ? 0xe66100ffU : 0x3584e4ffU);
        uint8[] data; pixbuf.save_to_buffer (out data, "png");
        var response = new ArtworkResponse (); response.bytes = new Bytes.take ((owned) data); return response;
    }
}

private async void delay () { Timeout.add (10, () => { delay.callback (); return Source.REMOVE; }); yield; }

private async void exercise () throws Error {
    var transport = new CoverTransport ();
    ArtworkCache.transport = transport;
    yield ArtworkCache.configure (256);
    string first = "https://i.ytimg.com/vi/first-cover/hqdefault.jpg";
    string second = "https://i.ytimg.com/vi/second-cover/hqdefault.jpg";
    var one = yield ArtworkCache.load (first);
    var two = yield ArtworkCache.load (second);
    var art = new Artwork (first, true, 160);
    var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); box.append (art);
    var window = new Gtk.Window (); window.child = box; window.present ();
    int64 deadline = get_monotonic_time () + 3000000;
    while (!art.loaded && get_monotonic_time () < deadline) yield delay ();
    assert (art.loaded && art.texture == one);
    // A warm item change presents its matching image synchronously: no empty
    // frame, spinner, second decode, or obsolete cover awaiting a callback.
    art.set_uri (second);
    assert (art.loaded && art.texture == two && transport.calls == 2);
    box.remove (art); assert (art.texture == null);
    box.append (art);
    deadline = get_monotonic_time () + 3000000;
    while (!art.loaded && get_monotonic_time () < deadline) yield delay ();
    assert (art.loaded && art.texture == two && transport.calls == 2);
    art.set_uri ("https://i.ytimg.com/vi/slow-cover/hqdefault.jpg");
    deadline = get_monotonic_time () + 3000000;
    while (!transport.waiting && get_monotonic_time () < deadline) yield delay ();
    assert (transport.waiting);
    art.set_uri (first); assert (art.loaded && art.texture == one);
    transport.release = true;
    deadline = get_monotonic_time () + 3000000;
    while (!transport.finished && get_monotonic_time () < deadline) yield delay ();
    assert (transport.finished);
    yield delay ();
    assert (art.loaded && art.texture == one);
    var item = new MediaItem ("aaaaaaaaaaa", "video", "History fixture");
    item.artwork_uri = "https://i.ytimg.com/vi/missing-cover/hqdefault.jpg";
    int before_fallback = transport.calls;
    art.set_item (item);
    deadline = get_monotonic_time () + 3000000;
    while (!art.loaded && get_monotonic_time () < deadline) yield delay ();
    assert (art.loaded && transport.calls == before_fallback + 2);
    assert (art.texture == ArtworkCache.peek ("https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg"));
    window.destroy ();
    yield ArtworkCache.clear ();
    assert (ArtworkCache.peek (first) == null);
    ArtworkCache.transport = null;
}

int main (string[] args) {
    string temporary;
    try { temporary = DirUtils.make_tmp ("anthology-continuity-XXXXXX"); }
    catch (Error e) { return 1; }
    Environment.set_variable ("XDG_CACHE_HOME", temporary, true);
    Environment.set_variable ("GTK_A11Y", "none", true);
    Test.init (ref args); Adw.init ();
    var loop = new MainLoop (); int result = 0;
    exercise.begin ((o, r) => {
        try { exercise.end (r); } catch (Error e) { stderr.printf ("Artwork continuity fixture: %s\n", e.message); result = 1; }
        loop.quit ();
    });
    loop.run ();
    DirUtils.remove (ArtworkCache.directory ());
    DirUtils.remove (Path.build_filename (temporary, "anthology")); DirUtils.remove (temporary);
    return result;
}
