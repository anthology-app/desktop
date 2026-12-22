using Anthology;

private string fixture_directory;

private async void delay () { Timeout.add (10, () => { delay.callback (); return Source.REMOVE; }); yield; }

private bool menu_has (MenuModel menu, string text) {
    for (int i = 0; i < menu.get_n_items (); i++) {
        var label = menu.get_item_attribute_value (i, Menu.ATTRIBUTE_LABEL, VariantType.STRING);
        if (label != null && label.get_string () == text) return true;
        var section = menu.get_item_link (i, Menu.LINK_SECTION);
        if (section != null && menu_has (section, text)) return true;
    }
    return false;
}

private async void wait_actions (MediaLibraryActions actions, string label) {
    for (int i = 0; i < 500 && (actions.working || !menu_has (actions.menu, label)); i++) yield delay ();
    assert (!actions.working && menu_has (actions.menu, label));
}

private async void wait_service (LibraryService service) {
    for (int i = 0; i < 500 && service.working; i++) yield delay ();
    assert (!service.working);
}

private async void wait_button (MediaLikeButton button, string text) {
    var content = button.child as Adw.ButtonContent;
    for (int i = 0; i < 500 && (button.working || !button.sensitive || content.label != text); i++) yield delay ();
    assert (!button.working && button.sensitive && content.label == text);
}

private async void exercise (Adw.Application app) throws Error {
    // Menu callbacks must not keep recycled cards alive through their actions.
    foreach (string kind in new string[] {"song", "video"}) {
        MediaCard? detached = new MediaCard (new MediaItem ("ddddddddddd", kind, "Detached fixture"));
        var weak_card = WeakRef (detached); detached = null;
        assert (weak_card.get () == null);
    }
    string path = Path.build_filename (fixture_directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var service = new LibraryService (library, provider);
    var downloads = new DownloadManager (library); service.downloads = downloads;
    var song = new MediaItem ("aaaaaaaaaaa", "song", "Fixture song");
    var video = new MediaItem (song.id, "video", "Fixture video");
    var first = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
    var second = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
    var video_owner = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
    int chosen = 0, events = 0;
    service.media_like_changed.connect (() => { events++; });
    var a = new MediaLibraryActions (first, service, song, "music", () => { chosen++; });
    var b = new MediaLibraryActions (second, service, song, "music", () => {});
    var c = new MediaLibraryActions (video_owner, service, video, "video", () => {});
    var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
    content.append (first); content.append (second); content.append (video_owner);
    var button = new MediaLikeButton (service, song, "music"); button.set_count (123);
    int button_operations = 0;
    button.operation_started.connect (() => { button_operations++; });
    button.operation_finished.connect (() => { button_operations--; }); content.append (button);
    var window = new Adw.ApplicationWindow (app); window.set_default_size (400, 250); window.content = content;
    window.present ();
    yield wait_actions (a, "Like"); yield wait_actions (b, "Like"); yield wait_actions (c, "Like");
    yield wait_button (button, "Like · 123");
    assert (menu_has (a.menu, "Add to Playlist…") && menu_has (a.menu, "Download…"));
    assert (first.activate_action_variant ("library.save", null) && chosen == 1);
    assert (first.activate_action_variant ("library.like", null));
    yield wait_actions (a, "Unlike"); yield wait_actions (b, "Unlike");
    yield wait_button (button, "Unlike · 123"); assert (button.active && button_operations == 0);
    assert (menu_has (c.menu, "Like") && events == 1);
    assert ((yield service.media_is_liked (song, "music")) && !(yield service.media_is_liked (video, "video")));
    yield service.set_media_liked (video, "video", true); yield wait_actions (c, "Unlike");
    // Unlike is the same shared action, and a saved state is independent by mode.
    button.clicked ();
    yield wait_actions (a, "Like"); yield wait_actions (b, "Like");
    yield wait_button (button, "Like · 123"); assert (!button.active && button_operations == 0);
    assert ((yield service.media_is_liked (video, "video")));
    first.visible = false; yield delay ();
    yield service.set_media_liked (song, "music", true); yield wait_actions (b, "Unlike");
    assert (menu_has (a.menu, "Like"));
    // Unmapped controls do not write or listen, and read committed state on remap.
    assert (first.activate_action_variant ("library.like", null));
    assert ((yield service.media_is_liked (song, "music")));
    first.visible = true; yield wait_actions (a, "Unlike");

    var live = new MediaItem ("bbbbbbbbbbb", "live", "Fixture live");
    var live_owner = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); content.append (live_owner);
    var live_actions = new MediaLibraryActions (live_owner, service, live, "video", () => {});
    yield wait_actions (live_actions, "Like"); assert (!menu_has (live_actions.menu, "Download…"));
    service.downloads = null;
    var offline_owner = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); content.append (offline_owner);
    var offline = new MediaLibraryActions (offline_owner, service, song, "music", () => {});
    yield wait_actions (offline, "Unlike"); assert (!menu_has (offline.menu, "Download…"));
    var unavailable = new MediaItem ("unavailable", "unavailable", "Unavailable fixture");
    var unavailable_owner = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); content.append (unavailable_owner);
    var unavailable_actions = new MediaLibraryActions (unavailable_owner, service, unavailable, "music", () => {});
    assert (unavailable_actions.menu.get_n_items () == 0);

    // Rejected metadata does not change either the menu or persisted like state.
    var invalid = new MediaItem ("ccccccccccc", "song", "Invalid fixture");
    invalid.artwork_uri = "https://private.invalid/fixture";
    var invalid_owner = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); content.append (invalid_owner);
    var invalid_actions = new MediaLibraryActions (invalid_owner, service, invalid, "music", () => {});
    int errors = 0;
    invalid_actions.message.connect (() => { errors++; });
    yield wait_actions (invalid_actions, "Like");
    int before = events;
    assert (invalid_owner.activate_action_variant ("library.like", null));
    yield wait_actions (invalid_actions, "Like");
    assert (errors == 1 && events == before && !(yield service.media_is_liked (invalid, "music")));
    yield library.run ((r) => { assert (r.catalog.find_media (invalid.id) == null); });

    // Recycled owners release their subscriptions and cancel queued state reads.
    bool blocked = true;
    library.run_read.begin ((r) => { Thread.usleep (120000); }, null, "fixture", (source, result) => {
        try { library.run_read.end (result); blocked = false; } catch (Error e) { error ("Fixture worker failed"); }
    });
    Gtk.Box? recycled_owner = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); content.append (recycled_owner);
    var recycled = new MediaLibraryActions (recycled_owner, service, song, "music", () => {});
    var weak_owner = WeakRef (recycled_owner);
    assert (recycled.working && blocked);
    content.remove (recycled_owner); recycled_owner = null;
    yield wait_service (service); yield delay ();
    assert (!recycled.working && weak_owner.get () == null);

    // A destroyed header releases the parent's request count immediately; its
    // cancelled read can finish later without a second completion signal.
    blocked = true;
    library.run_read.begin ((r) => { Thread.usleep (150000); }, null, "fixture", (source, result) => {
        try { library.run_read.end (result); blocked = false; } catch (Error e) { error ("Fixture worker failed"); }
    });
    MediaLikeButton? transient_like = new MediaLikeButton (service, song, "music");
    CreatorFollowButton? transient_follow = new CreatorFollowButton (service,
        new MediaItem ("UCpending", "artist", "Pending fixture artist"));
    int pending_headers = 0, finished_headers = 0;
    transient_like.operation_started.connect (() => { pending_headers++; });
    transient_like.operation_finished.connect (() => { pending_headers--; finished_headers++; });
    transient_follow.operation_started.connect (() => { pending_headers++; });
    transient_follow.operation_finished.connect (() => { pending_headers--; finished_headers++; });
    content.append (transient_like); content.append (transient_follow);
    var weak_like = WeakRef (transient_like), weak_follow = WeakRef (transient_follow);
    assert (blocked && pending_headers == 2);
    content.remove (transient_like); content.remove (transient_follow);
    // GTK may retain an unparented widget until a later frame. Explicitly
    // dispose it here to test destruction while the worker is still blocked.
    transient_like.dispose (); transient_follow.dispose ();
    if (pending_headers != 0 || finished_headers != 2) {
        stderr.printf ("Header disposal: blocked=%s pending=%d finished=%d like_alive=%s follow_alive=%s\n",
            blocked.to_string (), pending_headers, finished_headers,
            (weak_like.get () != null).to_string (), (weak_follow.get () != null).to_string ());
    }
    assert (blocked && pending_headers == 0 && finished_headers == 2);
    transient_like = null; transient_follow = null;
    yield wait_service (service); yield delay ();
    assert (!blocked && pending_headers == 0 && finished_headers == 2);
    for (int i = 0; i < 100 && (weak_like.get () != null || weak_follow.get () != null); i++) yield delay ();
    assert (weak_like.get () == null && weak_follow.get () == null);
    window.destroy ();
    // Shutdown drains accepted writes rather than dropping the last user edit.
    bool finished = false, follow_finished = false;
    service.set_media_liked.begin (song, "music", false, null, (source, result) => {
        try { service.set_media_liked.end (result); } catch (Error e) { error ("Fixture close failed"); }
        finished = true;
    });
    service.set_creator_followed.begin (new MediaItem ("UCclose", "channel", "Closing fixture"), true, null, (source, result) => {
        try { service.set_creator_followed.end (result); } catch (Error e) { error ("Fixture follow close failed"); }
        follow_finished = true;
    });
    yield service.close ();
    assert (finished && follow_finished && !service.working);
    yield library.run ((r) => {
        assert (!r.catalog.is_liked (r.catalog.find_media (song.id).id, "music"));
        assert (r.catalog.is_followed ("UCclose", "channel"));
    });
    yield downloads.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (fixture_directory);
}

int main (string[] args) {
    try { fixture_directory = DirUtils.make_tmp ("anthology-media-actions-XXXXXX"); }
    catch (Error e) { stderr.printf ("Could not create media-action fixture.\n"); return 1; }
    Environment.set_variable ("XDG_CONFIG_HOME", Path.build_filename (fixture_directory, "config"), true);
    Environment.set_variable ("XDG_CACHE_HOME", Path.build_filename (fixture_directory, "cache"), true);
    Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (fixture_directory, "data"), true);
    Adw.init ();
    int result = 0;
    var app = new Adw.Application ("com.vysp3r.Anthology.MediaActionsTest", ApplicationFlags.NON_UNIQUE);
    app.activate.connect (() => {
        app.hold ();
        exercise.begin (app, (source, async_result) => {
            try { exercise.end (async_result); }
            catch (Error e) { stderr.printf ("Media-action fixture failed (code=%d).\n", e.code); result = 1; }
            app.release (); app.quit ();
        });
    });
    app.run (args); return result;
}
