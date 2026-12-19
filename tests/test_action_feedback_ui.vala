using Anthology;

private async void delay () { Timeout.add (10, () => { delay.callback (); return Source.REMOVE; }); yield; }

private bool has_text (Gtk.Widget widget, string text) {
    if (widget is Gtk.Label && ((Gtk.Label) widget).label == text) return true;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        if (has_text (child, text)) return true;
    return false;
}

private Gtk.Button? button_with_text (Gtk.Widget widget, string text) {
    if (widget is Gtk.Button && has_text (widget, text)) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = button_with_text (child, text); if (found != null) return found;
    }
    return null;
}

private async void wait_like (MediaLikeButton button, string label) {
    int64 deadline = get_monotonic_time () + 5000000;
    while ((button.working || !button.sensitive || ((Adw.ButtonContent) button.child).label != label) && get_monotonic_time () < deadline) yield delay ();
    assert (!button.working && button.sensitive && ((Adw.ButtonContent) button.child).label == label);
}

private async void wait_follow (CreatorFollowButton button, string label) {
    int64 deadline = get_monotonic_time () + 5000000;
    while ((button.working || !button.sensitive || ((Adw.ButtonContent) button.child).label != label) && get_monotonic_time () < deadline) yield delay ();
    assert (!button.working && button.sensitive && ((Adw.ButtonContent) button.child).label == label);
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-feedback-ui-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); provider.empty = true;
    var service = new LibraryService (library, provider);
    var coordinator = new PlaybackCoordinator (library, provider, new FakePlayer ()); yield coordinator.restore ();
    var app = new Adw.Application ("com.vysp3r.Anthology.FeedbackFixture", ApplicationFlags.NON_UNIQUE); app.register ();
    var window = new Anthology.Window (app, coordinator, provider, new Gtk.Box (Gtk.Orientation.VERTICAL, 0), service);
    window.present (); window.focus_search ();
    int64 deadline = get_monotonic_time () + 5000000;
    while (window.get_focus () == null && get_monotonic_time () < deadline) yield delay ();
    var focus = window.get_focus (); assert (focus != null);
    var item = new MediaItem ("aaaaaaaaaaa", "video", "Feedback fixture");
    yield service.set_media_liked (item, "video", true);
    Gtk.Button? undo = null;
    while (undo == null && get_monotonic_time () < deadline) { yield delay (); undo = button_with_text (window, "Undo"); }
    assert (undo != null && window.get_focus () == focus);
    undo.clicked ();
    while ((yield service.media_is_liked (item, "video")) && get_monotonic_time () < deadline) yield delay ();
    assert (!(yield service.media_is_liked (item, "video")));
    yield window.prepare_close (); window.destroy ();

    var like = new MediaLikeButton (service, item, "video");
    var creator = new MediaItem ("UCfeedback", "channel", "Feedback creator");
    var follow = new CreatorFollowButton (service, creator);
    var outside = new Gtk.Button.with_label ("Keep focus here");
    var controls = new Gtk.Box (Gtk.Orientation.VERTICAL, 12); controls.append (like); controls.append (follow); controls.append (outside);
    var host = new Adw.ApplicationWindow (app); host.content = controls; host.present ();
    yield wait_like (like, "Like"); yield wait_follow (follow, "Subscribe");
    var gate = new AsyncQueue<string> ();
    bool drained = false;
    library.run.begin ((r) => { gate.pop (); }, null, (o, r) => {
        try { library.run.end (r); } catch (Error e) { error ("Feedback gate failed: %s", e.message); } drained = true;
    });
    like.grab_focus (); like.clicked (); like.clicked ();
    assert (like.working && !like.sensitive && ((Adw.ButtonContent) like.child).label == "Saving like…");
    outside.grab_focus (); gate.push ("continue");
    yield wait_like (like, "Unlike"); assert (drained && host.get_focus () == outside);
    drained = false;
    library.run.begin ((r) => { gate.pop (); }, null, (o, r) => {
        try { library.run.end (r); } catch (Error e) { error ("Follow gate failed: %s", e.message); } drained = true;
    });
    follow.clicked ();
    assert (follow.working && !follow.sensitive && ((Adw.ButtonContent) follow.child).label == "Subscribing…");
    outside.grab_focus (); gate.push ("continue");
    yield wait_follow (follow, "Unsubscribe"); assert (drained && host.get_focus () == outside);
    var invalid = new MediaItem ("UCinvalid", "channel", "Invalid fixture"); invalid.artwork_uri = "https://private.invalid/fixture";
    var rejected = new CreatorFollowButton (service, invalid); controls.append (rejected);
    int errors = 0; service.action_failed.connect ((text) => { assert (!text.contains ("private.invalid")); errors++; });
    yield wait_follow (rejected, "Subscribe"); rejected.clicked ();
    yield wait_follow (rejected, "Subscribe"); assert (errors == 1 && !rejected.followed);
    host.destroy (); yield service.close (); yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    Environment.set_variable ("GTK_A11Y", "none", true); Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    Test.init (ref args); Adw.init (); ArtworkCache.network_enabled = false;
    var loop = new MainLoop (); int result = 0;
    exercise.begin ((o, r) => {
        try { exercise.end (r); } catch (Error e) { stderr.printf ("Action feedback UI fixture failed: %s\n", e.message); result = 1; }
        loop.quit ();
    }); loop.run (); return result;
}
