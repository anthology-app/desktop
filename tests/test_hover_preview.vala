using Anthology;

[CCode (cname = "anthology_test_decodes")]
private extern int decodes ();

private class PreviewFixture : HoverPreviews {
    public int calls;
    public int images;
    public int cancellations;
    public bool blocked;
    public bool fail;
    private signal void unblocked ();

    public void release () { blocked = false; unblocked (); }

    public override async Json.Object describe (string id, Cancellable cancel) throws Error {
        calls++;
        try {
            if (blocked) {
                var ready = new ProviderCompletion ();
                ulong handler = unblocked.connect (() => { ready.mark_completed (); });
                try { yield ready.wait (cancel); }
                finally { disconnect (handler); }
            }
            cancel.set_error_if_cancelled ();
            if (fail) throw new HelperError.UNAVAILABLE ("Preview fixture unavailable");
            var result = new Json.Object (); result.set_string_member ("id", id);
            result.set_string_member ("uri", "https://i.ytimg.com/sb/" + id + "/0.jpg");
            result.set_int_member ("columns", 2); result.set_int_member ("rows", 1); result.set_int_member ("frames", 2);
            return result;
        } catch (IOError.CANCELLED e) { cancellations++; throw e; }
    }

    public override async Bytes image (string uri, Cancellable cancel) throws Error {
        images++; cancel.set_error_if_cancelled ();
        var pixels = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 320, 90); pixels.fill (0x3584e4ff);
        uint8[] data; pixels.save_to_buffer (out data, "png"); return new Bytes.take ((owned) data);
    }
}

private async void delay (uint milliseconds = 10) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private async void wait_playing (HoverPreview preview) {
    int64 deadline = get_monotonic_time () + 5000000;
    while (!preview.playing && get_monotonic_time () < deadline) yield delay ();
    assert (preview.playing);
}

private async void responsiveness () throws Error {
    var settings = Gtk.Settings.get_default ();
    bool animations = settings.gtk_enable_animations; settings.gtk_enable_animations = true;
    var service = new PreviewFixture (); service.blocked = true;
    var background = new Gtk.DrawingArea (); background.set_size_request (320, 180);
    var overlay = new Gtk.Overlay (); overlay.child = background;
    var first = new HoverPreview ("aaaaaaaaaaa", overlay, overlay, service); overlay.add_overlay (first);
    var window = new Gtk.Window (); window.default_width = 360; window.default_height = 240; window.resizable = false;
    window.child = overlay; window.present ();
    int64 deadline = get_monotonic_time () + 5000000;
    while ((!first.get_mapped () || first.get_width () == 0) && get_monotonic_time () < deadline) yield delay ();
    assert (first.get_mapped () && first.get_width () > 0);
    first.schedule ();
    for (int i = 0; i < 3; i++) { yield delay (80); first.schedule (); }
    assert (service.calls == 1 && !first.playing); // Repeated events cannot reset the 200ms dwell.
    yield delay (80); first.schedule (); assert (service.calls == 1);
    service.release (); yield wait_playing (first);
    first.schedule (); assert (first.playing && service.calls == 1); // Playing previews are not rewound or hidden.
    first.stop (); first.schedule ();
    assert (first.playing && service.calls == 1); // Warm sheets start synchronously, with no dwell or request.
    service.network_enabled = false; assert (!first.playing);
    first.schedule (); assert (!first.playing && service.calls == 1);
    service.network_enabled = true; first.schedule (); assert (first.playing);
    settings.gtk_enable_animations = false; assert (!first.playing);
    first.schedule (); assert (!first.playing && service.calls == 1);
    settings.gtk_enable_animations = true; first.schedule (); assert (first.playing);
    var second = new HoverPreview ("bbbbbbbbbbb", overlay, overlay, service); overlay.add_overlay (second);
    yield delay ();
    second.schedule (); assert (!first.playing);
    second.stop (); yield delay (250); assert (service.calls == 1);

    // A mapped card below the viewport must not start provider work.
    service.enabled = false; // Reparenting can generate real enter events on the existing cards.
    var offscreen_service = new PreviewFixture ();
    window.child = null;
    var body = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); body.append (overlay);
    var spacer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); spacer.height_request = 10000; body.append (spacer);
    var distant = new Gtk.Overlay (); distant.child = new Gtk.DrawingArea (); distant.height_request = 180;
    var offscreen = new HoverPreview ("ccccccccccc", distant, distant, offscreen_service); distant.add_overlay (offscreen); body.append (distant);
    var scroll = new Gtk.ScrolledWindow (); scroll.child = body; window.child = scroll;
    yield delay (100); offscreen.schedule (); yield delay (250);
    assert (scroll.vadjustment.upper > scroll.vadjustment.page_size && !offscreen.playing && offscreen_service.calls == 0);
    window.destroy (); settings.gtk_enable_animations = animations;
}

private async void shared_loads () throws Error {
    int before = decodes ();
    var service = new PreviewFixture (); service.blocked = true;
    var first = new Cancellable (); var second = new Cancellable ();
    bool first_done = false, second_done = false; Storyboard? sheet = null;
    service.load.begin ("aaaaaaaaaaa", first, (o, r) => {
        try { service.load.end (r); assert_not_reached (); }
        catch (IOError.CANCELLED expected) {} catch (Error e) { error ("Unexpected preview error"); }
        first_done = true;
    });
    service.load.begin ("aaaaaaaaaaa", second, (o, r) => {
        try { sheet = service.load.end (r); } catch (Error e) { error ("Shared preview failed: %s", e.message); }
        second_done = true;
    });
    assert (service.calls == 1); first.cancel ();
    int64 deadline = get_monotonic_time () + 5000000;
    while (!first_done && get_monotonic_time () < deadline) yield delay ();
    assert (first_done && !second_done && service.cancellations == 0);
    service.release ();
    while (!second_done && get_monotonic_time () < deadline) yield delay ();
    assert (second_done && sheet != null && service.calls == 1 && service.images == 1);
    assert (decodes () == before + 1);
    assert ((yield service.load ("aaaaaaaaaaa", new Cancellable ())) == sheet);

    service.blocked = true;
    var abandoned = new Cancellable (); bool abandoned_done = false;
    service.load.begin ("bbbbbbbbbbb", abandoned, (o, r) => {
        try { service.load.end (r); assert_not_reached (); }
        catch (IOError.CANCELLED expected) {} catch (Error e) { error ("Unexpected abandoned preview error"); }
        abandoned_done = true;
    });
    abandoned.cancel ();
    while ((!abandoned_done || service.cancellations == 0) && get_monotonic_time () < deadline) yield delay ();
    assert (abandoned_done && service.cancellations == 1);
    service.release ();
    yield service.load ("bbbbbbbbbbb", new Cancellable ()); assert (service.calls == 3); // Cancellation has no failure cooldown.
    service.fail = true;
    try { yield service.load ("ccccccccccc", new Cancellable ()); assert_not_reached (); }
    catch (HelperError.UNAVAILABLE expected) {}
    int calls = service.calls;
    try { yield service.load ("ccccccccccc", new Cancellable ()); assert_not_reached (); }
    catch (IOError.NOT_FOUND expected) {}
    assert (service.calls == calls); service.fail = false;
    for (int i = 0; i < 9; i++) yield service.load ("%011d".printf (i), new Cancellable ());
    assert (service.peek ("00000000000") == null && service.peek ("00000000008") != null);
    try { yield service.load ("https://private.invalid/preview", new Cancellable ()); assert_not_reached (); }
    catch (IOError.INVALID_ARGUMENT expected) {}
}

int main (string[] args) {
    Test.init (ref args); Adw.init ();
    Test.add_func ("/previews/responsive-dwell-cache-and-visibility", () => {
        var loop = new MainLoop ();
        responsiveness.begin ((o, r) => { try { responsiveness.end (r); } catch (Error e) { error ("Preview responsiveness failed: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/previews/coalescing-cancellation-cooldown-and-bounds", () => {
        var loop = new MainLoop ();
        shared_loads.begin ((o, r) => { try { shared_loads.end (r); } catch (Error e) { error ("Shared previews failed: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    return Test.run ();
}
