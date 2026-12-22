using Anthology;

private Json.Object browse_page (int start, int length, string? cursor = null, bool mixed = false) {
    var items = new Json.Array ();
    for (int index = start; index < start + length; index++) {
        var item = new Json.Object ();
        bool channel = mixed && index % 3 == 1;
        item.set_string_member ("id", channel ? "UCfixture%08d".printf (index) : "%011d".printf (index));
        item.set_string_member ("kind", channel ? "channel" : "video");
        item.set_string_member ("title", "Synthetic result %d".printf (index));
        item.set_string_member ("byline", "Fixture creator");
        item.set_boolean_member ("is_live", false);
        item.set_string_member ("shorts_status", "unknown");
        item.set_array_member ("creators", new Json.Array ());
        if (!channel) item.set_double_member ("duration_seconds", 180);
        items.add_object_element (item);
    }
    var page = new Json.Object ();
    page.set_array_member ("items", items);
    if (cursor != null) page.set_string_member ("continuation", cursor);
    else page.set_null_member ("continuation");
    page.set_boolean_member ("complete", cursor == null);
    return page;
}

private class BrowseFixture : HelperProvider {
    public string failure = "";
    public string[] requests = {};

    protected override async Json.Object call_helper (string mode, string operation, string value,
                                                       Json.Object? options, Cancellable? cancel) throws Error {
        if (cancel != null) cancel.set_error_if_cancelled ();
        string filter = options != null && options.has_member ("filter") ? options.get_string_member ("filter") : "";
        string cursor = options != null && options.has_member ("continuation") ? options.get_string_member ("continuation") : "";
        string key = "%s:%s:%s:%s".printf (operation, value, filter, cursor);
        requests += key;
        if (failure == key) {
            failure = "";
            if (value == "limited") Protocol.response ("""{"version":1,"id":"fixture","ok":false,"error":{"code":"rate_limited","retry_after_seconds":1}}""", "fixture");
            throw new HelperError.NETWORK ("Fixture connection failed");
        }
        if (operation == "video_search" && value == "cursor fixture") {
            if (cursor == "") return browse_page (1, 2, "page-a");
            if (cursor == "page-a") return browse_page (2, 2, "page-b");
            assert (cursor == "page-b");
            return browse_page (3, 2, "page-a");
        }
        return browse_page (cursor == "" ? 1 : 33, cursor == "" ? 32 : 24,
            cursor == "" && operation == "video_search" && value == "exact fixture" ? "page-two" : null, operation == "video_search");
    }
}

private class BenchmarkProvider : Provider {
    private int length;
    public BenchmarkProvider (int length) { this.length = length; }
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        return browse_page (1, length);
    }
}

private class WatchCursorProvider : Provider {
    public string[] cursors = {};

    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        return yield request_page (mode, operation, value, null, cancel);
    }

    public override async Json.Object request_page (string mode, string operation, string value,
                                                    Json.Object? options = null, Cancellable? cancel = null) throws Error {
        assert (mode == "video" && operation == "related");
        string cursor = options != null && options.has_member ("continuation") ? options.get_string_member ("continuation") : "";
        cursors += cursor;
        yield delay (5);
        var page = browse_page (cursor == "b" ? 4 : 1, 1, cursor == "a" ? "b" : "a", true);
        return page;
    }
}

private async void delay (uint milliseconds = 25) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private Gtk.Button? button (Gtk.Widget root, string label) {
    if (root is Gtk.Button && ((Gtk.Button) root).label == label && root.get_mapped ()) return (Gtk.Button) root;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var match = button (child, label);
        if (match != null) return match;
    }
    return null;
}

private Gtk.ScrolledWindow? visible_scroll (Gtk.Widget root) {
    if (root is Gtk.ScrolledWindow && root.get_mapped ()) return (Gtk.ScrolledWindow) root;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var match = visible_scroll (child);
        if (match != null) return match;
    }
    return null;
}

private bool contains (Gtk.Widget root, string fragment) {
    if (root is Gtk.Label && ((Gtk.Label) root).label.contains (fragment) && root.get_mapped ()) return true;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ())
        if (contains (child, fragment)) return true;
    return false;
}

private MediaCard? card_with_id (Gtk.Widget root, string id) {
    var card = root as MediaCard;
    if (card != null && card.item.id == id && card.get_mapped ()) return card;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var match = card_with_id (child, id);
        if (match != null) return match;
    }
    return null;
}

private async void wait_for (BrowsePane pane) {
    int64 deadline = get_monotonic_time () + 4500000;
    while (pane.working && get_monotonic_time () < deadline) yield delay ();
    assert (!pane.working);
    yield delay (100);
}

private async void click (Gtk.Widget root, string label) {
    var target = button (root, label);
    assert (target != null);
    target.clicked ();
    yield delay ();
}

private async void screenshot (Gtk.Window window, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
    if (directory == null) return;
    var paintable = new Gtk.WidgetPaintable (window);
    for (int attempt = 0; attempt < 5; attempt++) {
        window.queue_draw (); yield delay (50);
        var snapshot = new Gtk.Snapshot ();
        paintable.snapshot (snapshot, window.get_width (), window.get_height ());
        var node = snapshot.to_node ();
        if (node != null) {
            assert (window.get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (directory, name + ".png")));
            return;
        }
    }
    assert_not_reached ();
}

private Gtk.Widget? find_widget (Gtk.Widget widget, string css) {
    if (widget.has_css_class (css)) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_widget (child, css);
        if (found != null) return found;
    }
    return null;
}

private async void exercise_retries () throws Error {
    string directory = DirUtils.make_tmp ("anthology-browse-XXXXXX");
    string path = Path.build_filename (directory, "library.db");
    var library = yield Storage.Library.open (path);
    var fixture = new BrowseFixture ();
    // Fresh providers can reuse public detail pages across sessions, but
    // invalidation, cache clearing and searches must never return stale data.
    var initial = new BrowseFixture ();
    initial.snapshot_library = library;
    yield initial.request ("video", "video_playlist", "PLfixture");
    yield initial.request ("video", "video_search", "synthetic");
    yield library.run ((r) => {});
    var reopened = new BrowseFixture ();
    reopened.snapshot_library = library;
    var saved = yield reopened.request ("video", "video_playlist", "PLfixture");
    assert (saved.get_array_member ("items").get_length () == 32 && reopened.requests.length == 0);
    yield reopened.request ("video", "video_search", "synthetic");
    assert (reopened.requests.length == 1);
    reopened.invalidate_browsing ("video", "video_playlist", "PLfixture");
    yield library.run ((r) => {});
    yield reopened.request ("video", "video_playlist", "PLfixture");
    assert (reopened.requests.length == 2);
    reopened.clear_browsing_cache ();
    yield library.run ((r) => {});
    yield reopened.request ("video", "video_playlist", "PLfixture");
    assert (reopened.requests.length == 3);
    var provider = new MusicFallbackProvider (library, fixture);
    var pane = new BrowsePane ("video", provider);
    var window = new Gtk.Window ();
    window.child = pane; window.set_default_size (860, 660); window.present ();
    yield delay (100);

    // Search retry uses the failed filter and query even when the entry contains
    // a new, unsubmitted edit. The successful page provides a failing cursor.
    fixture.failure = "video_search:exact fixture:channel:";
    pane.search.text = "exact fixture";
    yield pane.find (); yield wait_for (pane);
    var category = find_widget (pane, "search-categories") as Gtk.DropDown;
    assert (category != null && category.grab_focus ());
    category.selected = 2; yield wait_for (pane);
    assert (pane.state_name == "status" && contains (pane, "Check your connection"));
    int failed = fixture.requests.length;
    yield pane.find ();
    assert (fixture.requests.length == failed);
    pane.search.text = "Unsubmitted edit";
    fixture.failure = "video_search:exact fixture:channel:page-two";
    yield click (pane, "Try Again"); yield wait_for (pane);
    assert (fixture.requests[failed] == "video_search:exact fixture:channel:");
    assert (pane.search.text == "exact fixture");
    assert (pane.result_count == 32);
    yield pane.find (true); yield wait_for (pane);
    int before_retry = fixture.requests.length;
    yield pane.find (true);
    assert (fixture.requests.length == before_retry);
    var scroll = visible_scroll (pane);
    assert (scroll != null);
    scroll.vadjustment.value = scroll.vadjustment.upper - scroll.vadjustment.page_size;
    yield delay (150);
    pane.search.text = "Another draft";
    yield click (pane, "Retry Loading Results"); yield wait_for (pane);
    assert (pane.search.text == "exact fixture");
    assert (fixture.requests[before_retry] == "video_search:exact fixture:channel:page-two");
    assert (pane.result_count == 56 && scroll.vadjustment.value > 0);
    scroll.vadjustment.value = 0; yield delay (120);
    string first_id = "UCfixture00000001";
    var card = card_with_id (pane, first_id);
    assert (card != null && contains (pane, "Synthetic result 1"));
    yield screenshot (window, "virtual-browse-light");
    assert (card.options.grab_focus ());
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_DARK;
    window.set_default_size (390, 650); yield delay (150);
    assert (window.get_width () <= 390);
    card = card_with_id (pane, first_id);
    var focus = window.get_focus ();
    assert (card != null && focus != null && (focus == card.options || focus.is_ancestor (card.options)));
    yield screenshot (window, "virtual-browse-narrow-dark");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;

    fixture.failure = "video_playlist:PLfixture::";
    pane.show_item (new MediaItem ("PLfixture", "playlist", "Fixture collection"));
    yield wait_for (pane);
    yield click (pane, "Try Again"); yield wait_for (pane);
    assert (fixture.requests[fixture.requests.length - 1] == "video_playlist:PLfixture::");
    assert (contains (pane, "Synthetic result 1"));
    assert (pane.navigate_back ()); yield delay (150);

    var watch = pane.create_watch_details ();
    window.child = null;
    var watch_content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
    watch_content.append (watch);
    watch_content.append (watch.suggestions);
    var watch_scroll = new Gtk.ScrolledWindow ();
    watch_scroll.child = watch_content; window.child = watch_scroll;
    fixture.failure = "related:11111111111::";
    watch.set_item (new MediaItem ("11111111111", "video", "Fixture watch item"));
    yield wait_for (pane);
    yield click (watch.suggestions, "Try Again"); yield wait_for (pane);
    assert (fixture.requests[fixture.requests.length - 1] == "related:11111111111::");
    assert (contains (watch.suggestions, "Synthetic result 1"));
    window.child = pane;

    fixture.failure = "video_search:limited:channel:";
    pane.search.text = "limited";
    yield pane.find (); yield wait_for (pane);
    assert (contains (pane, "Try again after"));
    int rate_limited = fixture.requests.length;
    yield click (pane, "Try Again"); yield wait_for (pane);
    assert (fixture.requests.length == rate_limited);
    yield delay (1050);
    yield click (pane, "Try Again"); yield wait_for (pane);
    assert (fixture.requests.length == rate_limited + 1 && pane.result_count == 32);

    pane.cancel ();
    yield exercise_watch_state (window, library);
    window.destroy (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void exercise_cursor_cycle () {
    var fixture = new BrowseFixture ();
    var pane = new BrowsePane ("video", fixture);
    pane.search.text = "cursor fixture";
    yield pane.find ();
    assert (pane.result_count == 2);
    yield pane.find (true);
    assert (pane.result_count == 3);
    yield pane.find (true);
    assert (pane.result_count == 4 && fixture.requests.length == 3);
    yield pane.find (true);
    assert (pane.result_count == 4 && fixture.requests.length == 3);
    yield pane.find ();
    yield pane.find (true);
    assert (pane.result_count == 3);
    pane.cancel ();
}

private async void exercise_watch_state (Gtk.Window window, Storage.Library library) throws Error {
    var item = new MediaItem ("wwwwwwwwwww", "video", "Watch-state fixture");
    string media_id = "";
    yield library.run ((r) => {
        media_id = r.catalog.save_media (item.id, "video", item.title, 60).id;
    });
    var view = new VirtualMediaView (library, "video", true);
    MediaCard[] cards = {};
    view.card_bound.connect ((card, result) => { cards += card; });
    view.append (new LibraryResult (item));
    view.append (new LibraryResult (item));
    var scroll = new Gtk.ScrolledWindow ();
    scroll.child = view.widget;
    window.child = scroll;
    yield delay (100);
    assert (cards.length == 2);
    foreach (var card in cards) assert (card.get_mapped () && !contains (card, "Watched"));

    yield library.run ((r) => { r.activity.edit_watch_state (media_id, "video", "watched"); });
    library.activity_changed ("*", "video");
    yield delay (100);
    foreach (var card in cards) assert (contains (card, "Watched"));

    scroll.hide ();
    yield library.run ((r) => { r.activity.edit_watch_state (media_id, "video", "unwatched"); });
    scroll.show ();
    yield delay (100);
    int mapped = 0;
    foreach (var card in cards) if (card.get_mapped ()) {
        assert (!contains (card, "Watched"));
        mapped++;
    }
    assert (mapped == 2);
    view.stop ();
}

private uint widgets (Gtk.Widget root) {
    uint count = 1;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) count += widgets (child);
    return count;
}

private async void exercise_watch_cursor_cycle () {
    var fixture = new WatchCursorProvider ();
    var pane = new BrowsePane ("video", fixture);
    var details = new WatchDetails (pane, fixture, null);
    var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
    content.append (details); content.append (details.suggestions);
    var scroll = new Gtk.ScrolledWindow ();
    scroll.child = content;
    var window = new Gtk.Window ();
    window.set_default_size (550, 560); window.child = scroll;
    details.set_item (new MediaItem ("aaaaaaaaaaa", "video", "Fixture video"));
    window.present ();
    yield delay (120);
    assert (details.get_mapped () && details.suggestions.get_mapped ());
    for (int i = 0; i < 10; i++) {
        var adjustment = scroll.vadjustment;
        adjustment.value = adjustment.upper - adjustment.page_size;
        adjustment.changed ();
        yield delay (40);
    }
    assert (fixture.cursors.length == 3 && fixture.cursors[0] == "" && fixture.cursors[1] == "a" && fixture.cursors[2] == "b");
    details.stop (); pane.cancel (); window.destroy ();
}

private int rss_kib () throws Error {
    string status;
    FileUtils.get_contents ("/proc/self/status", out status);
    foreach (string line in status.split ("\n")) if (line.has_prefix ("VmRSS:")) {
        int result;
        if (int.try_parse (line.substring (6).strip ().split (" ")[0], out result)) return result;
    }
    throw new IOError.FAILED ("Could not read resident memory");
}

private int64 thread_microseconds () {
    Posix.timespec stamp;
    assert (Posix.clock_gettime (Posix.CLOCK_THREAD_CPUTIME_ID, out stamp) == 0);
    return (int64) stamp.tv_sec * 1000000 + stamp.tv_nsec / 1000;
}

private async void benchmark (int length) throws Error {
    var pane = new BrowsePane ("video", new BenchmarkProvider (length));
    var window = new Gtk.Window ();
    window.child = pane; window.set_default_size (1000, 760); window.present ();
    yield delay (300);
    uint empty_widgets = widgets (pane);
    int empty_rss = rss_kib ();
    pane.search.text = "synthetic results";
    int64 elapsed = get_monotonic_time (), cpu = thread_microseconds ();
    yield pane.find ();
    int64 submit_cpu = thread_microseconds () - cpu;
    yield delay (500);
    int64 settled_cpu = thread_microseconds () - cpu;
    assert (pane.result_count == length && pane.state_name == "results");
    stdout.printf ("%d results: +%u widgets, +%.2f MiB RSS, %.2f ms submit CPU, %.2f ms settled CPU, %.2f ms elapsed\n",
        length, widgets (pane) - empty_widgets, (rss_kib () - empty_rss) / 1024.0, submit_cpu / 1000.0,
        settled_cpu / 1000.0, (get_monotonic_time () - elapsed) / 1000.0);
    pane.cancel (); window.destroy ();
}

int main (string[] args) {
    Adw.init ();
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    var css = new Gtk.CssProvider ();
    css.load_from_resource ("/com/vysp3r/Anthology/style.css");
    Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
    var loop = new MainLoop ();
    int status = 0;
    if (args.length == 3 && args[1] == "--benchmark") benchmark.begin (int.parse (args[2]), (object, result) => {
        try { benchmark.end (result); } catch (Error e) { stderr.printf ("%s\n", e.message); status = 1; }
        loop.quit ();
    });
    else if (args.length == 2 && args[1] == "--cursor-cycle") exercise_cursor_cycle.begin ((object, result) => {
        exercise_cursor_cycle.end (result);
        loop.quit ();
    });
    else if (args.length == 2 && args[1] == "--watch-cursor-cycle") exercise_watch_cursor_cycle.begin ((object, result) => {
        exercise_watch_cursor_cycle.end (result);
        loop.quit ();
    });
    else exercise_retries.begin ((object, result) => {
        try { exercise_retries.end (result); } catch (Error e) { stderr.printf ("%s\n", e.message); status = 1; }
        loop.quit ();
    });
    loop.run ();
    return status;
}
