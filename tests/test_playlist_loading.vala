using Anthology;

private class LoadingPlaylistProvider : FakeProvider {
    public bool hold = true;
    public bool fail;
    public bool empty;
    public int playlist_calls;
    public int pending;
    public int cancelled;

    public override async Json.Object request_page (string mode, string operation, string value,
                                                  Json.Object? options = null, Cancellable? cancel = null) throws Error {
        if (!operation.has_suffix ("_playlist"))
            return yield base.request_page (mode, operation, value, options, cancel);
        playlist_calls++; pending++;
        bool failure = fail, no_items = empty;
        try {
            while (hold) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                yield delay (5);
            }
            if (cancel != null) cancel.set_error_if_cancelled ();
            if (failure) throw new HelperError.NETWORK ("Sanitized playlist fixture failure");
            var parser = new Json.Parser ();
            parser.load_from_data ("""{"title":"Loaded fixture playlist","items":[],"continuation":null,"complete":true}""");
            var response = parser.get_root ().get_object ();
            if (!no_items) {
                var song = new Json.Object ();
                song.set_string_member ("id", "bbbbbbbbbbb"); song.set_string_member ("kind", "song");
                song.set_string_member ("title", "Imported fixture song");
                song.set_boolean_member ("is_live", false); song.set_string_member ("shorts_status", "unknown");
                song.set_array_member ("creators", new Json.Array ());
                response.get_array_member ("items").add_object_element (song);
            }
            return response;
        } catch (IOError.CANCELLED e) { cancelled++; throw e; }
        finally { pending--; }
    }
}

private async void delay (uint milliseconds = 10) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private Gtk.Button? button (Gtk.Widget widget, string text) {
    if (widget is Gtk.Button) {
        var candidate = (Gtk.Button) widget;
        var content = candidate.child as Adw.ButtonContent;
        if (candidate.label == text || (content != null && content.label == text)) return candidate;
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = button (child, text); if (found != null) return found;
    }
    return null;
}

private Gtk.Widget? find_type (Gtk.Widget widget, Type type) {
    if (widget.get_type ().is_a (type)) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_type (child, type); if (found != null) return found;
    }
    return null;
}

private bool visible_text (Gtk.Widget widget, string text) {
    if (widget is Gtk.Label && widget.get_mapped () && ((Gtk.Label) widget).label.contains (text)) return true;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        if (visible_text (child, text)) return true;
    return false;
}

private LoadingIndicator indicator (Adw.NavigationPage page) {
    var loading = find_type (page, typeof (LoadingIndicator)) as LoadingIndicator;
    assert (loading != null); return loading;
}

private async void wait_local (LibraryPane pane) {
    int64 deadline = get_monotonic_time () + 3000000;
    while (pane.working && get_monotonic_time () < deadline) yield delay ();
    assert (!pane.working); yield delay (30);
}

private async void wait_request (LoadingPlaylistProvider provider, int calls) {
    int64 deadline = get_monotonic_time () + 3000000;
    while ((provider.playlist_calls < calls || provider.pending == 0) && get_monotonic_time () < deadline) yield delay ();
    assert (provider.playlist_calls == calls && provider.pending > 0);
}

private async void settle (LibraryPane pane, LibraryService service) {
    int64 deadline = get_monotonic_time () + 3000000;
    while ((pane.working || service.working) && get_monotonic_time () < deadline) yield delay ();
    assert (!pane.working && !service.working); yield delay (100);
}

private async Storage.Playlist create_playlist (Storage.Library library, string title, string? service_id) throws Error {
    Storage.Playlist? playlist = null;
    yield library.run ((r) => { playlist = r.playlists.create (title, "music", service_id); });
    return playlist;
}

private async void capture (Gtk.Widget widget, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS"); if (directory == null) return;
    widget.queue_draw (); yield delay (100);
    var paintable = new Gtk.WidgetPaintable (widget);
    var snapshot = new Gtk.Snapshot (); paintable.snapshot (snapshot, widget.get_width (), widget.get_height ());
    var node = snapshot.to_node (); assert (node != null);
    assert (widget.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (directory, name + ".png")));
}

private async void exercise_queued_retry () throws Error {
    string directory = DirUtils.make_tmp ("anthology-playlist-retry-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new LoadingPlaylistProvider ();
    var service = new LibraryService (library, provider);
    var first = yield create_playlist (library, "First blocking playlist", "PLblockfirst");
    var second = yield create_playlist (library, "Second blocking playlist", "PLblocksecond");
    var target = yield create_playlist (library, "Queued retry playlist", "PLqueuedretry");
    yield library.run ((r) => {
        r.playlists.refresh_failed (target.id);
        var check = new Storage.RefreshCheck ();
        check.failures = 1; check.next_attempt = get_real_time () + 60000000;
        r.state.save_refresh_check (target.id, check);
    });
    yield service.refresh_playlist (first.id, true);
    yield service.refresh_playlist (second.id, true);
    yield wait_request (provider, 2);
    assert (provider.pending == 2);
    // An automatic request received while the manual retry is queued must
    // preserve the retry's intent instead of restoring its one-minute backoff.
    yield service.refresh_playlist (target.id, true);
    yield service.refresh_playlist (target.id, false);
    assert (service.playlist_refreshing (target.id) && provider.playlist_calls == 2);
    provider.hold = false;
    int64 deadline = get_monotonic_time () + 3000000;
    while (service.working && get_monotonic_time () < deadline) yield delay ();
    assert (!service.working && provider.playlist_calls == 3);
    yield library.run ((r) => { assert (r.playlists.get_playlist (target.id).refresh_state == "ok"); });
    yield service.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void exercise () throws Error {
    yield exercise_queued_retry ();
    string directory = DirUtils.make_tmp ("anthology-playlist-loading-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new LoadingPlaylistProvider ();
    var service = new LibraryService (library, provider);
    var navigation = new Adw.NavigationView ();
    var pane = new LibraryPane ("music", service, navigation);
    navigation.add (new Adw.NavigationPage (pane, "Library"));
    var window = new Adw.Window (); window.resizable = false;
    window.set_default_size (720, 760); window.content = navigation; window.present (); yield delay (100);

    yield create_playlist (library, "Other saved playlist", "PLunrelated");
    pane.show_category (3); yield wait_local (pane);
    yield pane.save_mirror (new MediaItem ("PLpending", "playlist", "Pending fixture playlist"));
    yield wait_request (provider, 1); yield wait_local (pane);
    Storage.Playlist? initial = null;
    yield library.run ((r) => {
        foreach (var playlist in r.playlists.list ("music"))
            if (playlist.service_id == "PLpending") initial = playlist;
    });
    assert (initial != null && visible_text (pane, "Loading playlist…"));
    // Starting an as-yet-empty saved playlist opens its pending detail view
    // rather than showing the misleading "No playable items" toast.
    string last_message = "";
    pane.message.connect ((text) => { last_message = text; });
    var origin = new MediaItem (initial.id, "playlist", initial.title); origin.local_playlist = true;
    yield pane.activate_saved_collection (origin, "play");
    yield wait_request (provider, 1); yield wait_local (pane); yield delay (200);
    var page = navigation.visible_page;
    assert (page.title == "Pending fixture playlist" && last_message == "");
    assert (indicator (page).loading && indicator (page).get_mapped ());
    var placeholders = find_type (page, typeof (MediaSkeletons));
    assert (placeholders != null && placeholders.get_mapped ());
    assert (visible_text (page, "Loading playlist…"));
    assert (!visible_text (page, "Refresh incomplete") && !visible_text (page, "Could not load"));
    assert (!button (page, "Play").sensitive && !button (page, "Shuffle").sensitive);
    assert (!button (page, "Try Again").visible);
    var filter = find_type (page, typeof (Gtk.SearchEntry)) as Gtk.SearchEntry; assert (filter != null);
    filter.text = "Not imported yet"; yield delay (350); yield wait_local (pane);
    assert (indicator (page).loading && !visible_text (page, "No matching items"));
    filter.text = ""; yield delay (350); yield wait_local (pane);
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = scheme;
        int width = scheme == Adw.ColorScheme.FORCE_LIGHT ? 720 : 360;
        window.set_default_size (width, 760);
        for (int i = 0; i < 100 && window.get_width () != width; i++) yield delay ();
        assert (window.get_width () == width); yield delay (200);
        assert (indicator (page).get_mapped () && indicator (page).get_width () <= width);
        var hero = find_type (page, typeof (DetailHeader));
        var cover = find_type (hero, typeof (Artwork));
        var title = (PageHeading) find_type (hero, typeof (PageHeading));
        Graphene.Rect cover_bounds, title_bounds, filter_bounds, hero_bounds;
        assert (cover.compute_bounds (page, out cover_bounds));
        assert (title.compute_bounds (page, out title_bounds));
        if (width == 720) assert ((title_bounds.origin.x - cover_bounds.origin.x - cover_bounds.size.width - 24).abs () <= 2);
        else assert (title_bounds.origin.y >= cover_bounds.origin.y + cover_bounds.size.height);
        assert (hero.compute_bounds (page, out hero_bounds));
        assert (filter.compute_bounds (page, out filter_bounds));
        assert (filter_bounds.origin.y >= hero_bounds.origin.y + hero_bounds.size.height);
        yield capture (window, scheme == Adw.ColorScheme.FORCE_LIGHT ? "playlist-import-light" : "playlist-import-dark-narrow");
    }
    assert (provider.playlist_calls == 1); // Saving refreshes this playlist, not every saved mirror.
    provider.hold = false; yield settle (pane, service);
    assert (navigation.visible_page == page && page.title == "Loaded fixture playlist");
    assert (visible_text (page, "Imported fixture song") && button (page, "Play").sensitive);
    assert (visible_text (page, "1 track · Saved YouTube playlist · up to date"));
    assert (!indicator (page).loading && !button (page, "Try Again").visible);
    assert (!placeholders.get_mapped ());
    // A callback belonging to an older view of this same playlist must not
    // replace its detached rows or take ownership of the current page's load.
    var stale_rows = new VirtualMediaView (library, "music", true);
    stale_rows.reconcile ({new LibraryResult (new MediaItem ("ccccccccccc", "song", "Detached fixture song"))});
    var stale_status = new Gtk.Label ("Detached status must remain unchanged");
    yield pane.load_playlist (initial.id, stale_rows, stale_status);
    assert (stale_status.label == "Detached status must remain unchanged");
    assert (stale_rows.count == 1 && ((LibraryResult) stale_rows.model.get_item (0)).item.id == "ccccccccccc");
    assert (navigation.visible_page == page && button (page, "Play").sensitive);
    stale_rows.stop ();
    yield capture (window, "playlist-import-complete");

    navigation.pop (); yield delay (30);
    provider.hold = true; provider.empty = true;
    var empty = yield create_playlist (library, "Empty fixture playlist", "PLempty");
    pane.show_playlist (empty); yield wait_request (provider, 2);
    provider.hold = false; yield settle (pane, service);
    page = navigation.visible_page;
    assert (visible_text (page, "Playlist is empty") && !indicator (page).loading);
    assert (!button (page, "Play").sensitive && !button (page, "Try Again").visible);

    navigation.pop (); yield delay (30);
    provider.hold = true; provider.empty = false; provider.fail = true;
    var failed = yield create_playlist (library, "Retry fixture playlist", "PLretry");
    pane.show_playlist (failed); yield wait_request (provider, 3);
    provider.hold = false; yield settle (pane, service);
    page = navigation.visible_page;
    assert (visible_text (page, "Could not load playlist") && !indicator (page).loading);
    var retry = button (page, "Try Again"); assert (retry.visible && !button (page, "Play").sensitive);
    yield capture (window, "playlist-import-retry");
    provider.fail = false; provider.hold = true;
    int64 retry_started = get_monotonic_time ();
    retry.clicked (); yield wait_request (provider, 4); yield wait_local (pane);
    assert (get_monotonic_time () - retry_started < 3000000); // Explicit retry bypasses automatic backoff.
    assert (indicator (page).loading && !retry.visible && !visible_text (page, "Could not load"));
    provider.hold = false; yield settle (pane, service);
    assert (visible_text (page, "Imported fixture song") && button (page, "Play").sensitive);

    // A subsequent refresh retains the usable saved snapshot, even if the
    // refresh eventually fails. No completed row disappears behind a spinner.
    provider.hold = true; provider.fail = true;
    yield service.refresh_playlist (failed.id, true); yield wait_request (provider, 5); yield wait_local (pane); yield delay (200);
    assert (indicator (page).loading && visible_text (page, "Refreshing playlist…"));
    assert (visible_text (page, "Imported fixture song") && button (page, "Play").sensitive);
    assert (!visible_text (page, "Refresh incomplete") && !retry.visible);
    yield capture (window, "playlist-refresh-retained");
    provider.hold = false; yield settle (pane, service);
    assert (visible_text (page, "Refresh incomplete") && visible_text (page, "Imported fixture song"));
    assert (retry.visible && button (page, "Play").sensitive && !indicator (page).loading);

    // Completing an old refresh after navigation must not replace the new
    // playlist's title, tracks, status, or controls.
    provider.hold = true; provider.fail = false;
    yield service.refresh_playlist (failed.id, true); yield wait_request (provider, 6);
    navigation.pop (); yield delay (30);
    var local = yield create_playlist (library, "Unrelated local playlist", null);
    pane.show_playlist (local); yield wait_local (pane);
    var local_page = navigation.visible_page;
    assert (local_page.title == local.title && !indicator (local_page).loading);
    provider.hold = false; yield settle (pane, service);
    assert (navigation.visible_page == local_page && local_page.title == local.title);
    assert (!visible_text (local_page, "Imported fixture song") && !indicator (local_page).loading);
    assert (!button (local_page, "Try Again").visible);

    // The first page stays bounded, but Play and Shuffle must still cover
    // every occurrence. A filter must also reach beyond the visible page.
    yield library.run ((r) => {
        var song = r.catalog.save_media ("aaaaaaaaaaa", "song", "Repeated song", 180);
        var last = r.catalog.save_media ("bbbbbbbbbbb", "song", "Last unique song", 180);
        string[] ids = {};
        for (int i = 0; i < 205; i++) ids += song.id;
        ids += last.id;
        r.playlists.append_many (local.id, ids);
    });
    service.playlist_changed ("music", local.id);
    yield wait_local (pane);
    var list = find_type (local_page, typeof (Gtk.ListView)) as Gtk.ListView;
    assert (list != null && list.model.get_n_items () == 100);
    int played = 0;
    pane.play_collection_requested.connect ((items, shuffle, origin) => {
        assert (items.length == 206 && items[205].id == "bbbbbbbbbbb" && origin.id == local.id);
        assert (shuffle == (played == 1));
        played++;
    });
    button (local_page, "Play").clicked (); yield wait_local (pane);
    assert (played == 1);
    var search = find_type (local_page, typeof (Gtk.SearchEntry)) as Gtk.SearchEntry;
    search.text = "Last unique"; yield delay (250); yield wait_local (pane);
    assert (list.model.get_n_items () == 1 && visible_text (local_page, "Last unique song"));
    button (local_page, "Shuffle").clicked (); yield wait_local (pane);
    assert (played == 2);

    navigation.pop (); yield delay (30);
    provider.hold = true;
    var closing = yield create_playlist (library, "Closing fixture playlist", "PLclosing");
    pane.show_playlist (closing); yield wait_request (provider, 7); yield wait_local (pane);
    var stopped_indicator = indicator (navigation.visible_page);
    assert (stopped_indicator.loading);
    pane.stop (); assert (!stopped_indicator.loading);
    yield service.close (); assert (provider.cancelled == 1 && provider.pending == 0);
    window.destroy (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    Environment.set_variable ("GTK_A11Y", "none", true);
    Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    Test.init (ref args); Adw.init (); Gtk.Settings.get_default ().gtk_enable_animations = false;
    var css = new Gtk.CssProvider ();
    css.load_from_resource ("/com/vysp3r/Anthology/style.css");
    Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
    ArtworkCache.network_enabled = false; HoverPreviews.get_default ().network_enabled = false;
    var loop = new MainLoop (); int result = 0;
    exercise.begin ((source, response) => {
        try { exercise.end (response); }
        catch (Error e) { stderr.printf ("Playlist loading fixture failed: %s\n", e.message); result = 1; }
        loop.quit ();
    });
    loop.run (); return result;
}
