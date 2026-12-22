using Anthology;

private string fixture_directory;

private async void delay (uint milliseconds = 10) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private async void wait_pane (BrowsePane pane) {
    for (int i = 0; i < 500 && pane.working; i++) yield delay ();
    assert (!pane.working);
    yield delay (100);
}

private Gtk.Label? find_label (Gtk.Widget widget, string text) {
    if (widget is Gtk.Label && ((Gtk.Label) widget).label == text && widget.get_mapped ()) return widget as Gtk.Label;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_label (child, text); if (found != null) return found;
    }
    return null;
}

private MediaCard[] creator_cards (Gtk.Widget widget) {
    MediaCard[] cards = {};
    if (widget is MediaCard && ((MediaCard) widget).item.kind == "channel" && widget.get_mapped ())
        cards += widget as MediaCard;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        foreach (var card in creator_cards (child)) cards += card;
    return cards;
}

private Gtk.Button? find_button (Gtk.Widget widget, string label) {
    if (widget is Gtk.Button && ((Gtk.Button) widget).label == label && widget.get_mapped ()) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_button (child, label); if (found != null) return found;
    }
    return null;
}

private Gtk.ScrolledWindow? upload_scroll (Gtk.Widget widget) {
    if (widget is Gtk.ScrolledWindow) {
        var scroll = (Gtk.ScrolledWindow) widget;
        if (scroll.child != null && scroll.child.has_css_class ("library-results") &&
            !scroll.child.has_css_class ("library-creators")) return scroll;
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = upload_scroll (child); if (found != null) return found;
    }
    return null;
}

private MediaCard? visible_video (Gtk.Widget widget, Gtk.ScrolledWindow scroll, string? id = null) {
    if (widget is MediaCard && ((MediaCard) widget).item.playable) {
        Graphene.Rect bounds = Graphene.Rect (); var card = (MediaCard) widget;
        if (card.get_mapped () && (id == null || card.item.id == id) && card.compute_bounds (scroll, out bounds) &&
            bounds.origin.y + bounds.size.height > 0 && bounds.origin.y < scroll.get_height ()) return card;
    }
    MediaCard? first = null; float top = float.MAX;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = visible_video (child, scroll, id); if (found == null) continue;
        if (id != null) return found;
        Graphene.Rect bounds; assert (found.compute_bounds (scroll, out bounds));
        if (first == null || bounds.origin.y < top) { first = found; top = bounds.origin.y; }
    }
    return first;
}

private void scroll_down (Gtk.ScrolledWindow scroll) {
    var controllers = scroll.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var controller = controllers.get_item (i) as Gtk.EventControllerScroll;
        if (controller != null) { controller.scroll (0, 1); return; }
    }
    assert_not_reached ();
}

private class OlderProvider : FakeProvider {
    public int channel_calls;
    public bool hold_pages;
    public bool fail_pages;
    public bool repeated;
    public bool page_cancelled;
    public string[] requested_cursors = {};
    public int64 publication = get_real_time () / 1000000;

    public override async Json.Object request_page (string mode, string operation, string value,
                                                  Json.Object? options = null, Cancellable? cancel = null) throws Error {
        if (operation != "channel") return yield base.request_page (mode, operation, value, options, cancel);
        assert (mode == "video" && value == "UCpagingfixture");
        channel_calls++;
        string cursor = options != null && options.has_member ("continuation") ? options.get_string_member ("continuation") : "";
        requested_cursors += cursor;
        while (hold_pages) {
            if (cancel != null && cancel.is_cancelled ()) { page_cancelled = true; cancel.set_error_if_cancelled (); }
            Timeout.add (5, () => { request_page.callback (); return Source.REMOVE; }); yield;
        }
        if (cancel != null) cancel.set_error_if_cancelled ();
        if (fail_pages) throw new HelperError.NETWORK ("Sanitized paging failure");
        int page = cursor == "" ? 0 : int.parse (cursor.substring (6));
        var items = new Json.Array ();
        for (int i = 0; i < (repeated ? 15 : 20); i++) {
            int ordinal = repeated ? i : page * 20 + i;
            var item = new Json.Object (); item.set_string_member ("id", "%011d".printf (ordinal));
            item.set_string_member ("title", "Older upload %d".printf (ordinal)); item.set_string_member ("kind", "video");
            item.set_boolean_member ("is_live", false); item.set_string_member ("shorts_status", "unknown");
            item.set_string_member ("published_text", new DateTime.from_unix_utc (publication - ordinal * 3600).format ("%Y-%m-%dT%H:%M:%SZ"));
            var creators = new Json.Array (); var creator = new Json.Object ();
            creator.set_string_member ("id", value); creator.set_string_member ("name", "Paging fixture");
            creators.add_object_element (creator); item.set_array_member ("creators", creators); items.add_object_element (item);
        }
        var result = new Json.Object (); result.set_array_member ("items", items);
        result.set_string_member ("title", "Paging fixture"); result.set_boolean_member ("complete", false);
        result.set_string_member ("continuation", "older-%d".printf (page + 1));
        return result;
    }
}

private async void wait_channel (OlderProvider provider, int previous) {
    for (int i = 0; i < 500 && provider.channel_calls <= previous; i++) yield delay ();
    assert (provider.channel_calls > previous);
}

private async void exercise_older (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-older-ui-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new OlderProvider ();
    string owner = "";
    yield library.run ((r) => {
        var creator = r.catalog.save_creator ("UCpagingfixture", "channel", "Paging fixture");
        owner = creator.id; r.catalog.follow (owner);
        for (int i = 0; i < 15; i++) {
            var media = r.catalog.save_media ("%011d".printf (i), "video", "Older upload %d".printf (i), 120, false,
                null, null, null, provider.publication - i * 3600);
            r.catalog.link_creator (media.id, owner);
            r.state.cache ("feed." + owner + "." + media.service_id, media.id, get_real_time () + 86400000000);
        }
    });
    var service = new LibraryService (library, provider);
    var pane = new BrowsePane ("video", provider, service);
    var window = new Adw.ApplicationWindow (app); window.resizable = false;
    window.set_default_size (900, 650); window.content = pane; window.present ();
    pane.show_following (); yield wait_pane (pane);
    assert (pane.library_pane.result_count == 15 && provider.channel_calls == 0);
    var button = find_button (pane.library_pane, "Load Older Uploads"); assert (button != null && button.sensitive);
    var scroll = upload_scroll (pane.library_pane); assert (scroll != null);

    // Layout, refresh, and reaching a programmatic adjustment boundary never
    // issue an older-page request without user scrolling or an explicit action.
    scroll.vadjustment.value = scroll.vadjustment.upper; yield delay (200);
    pane.show_following (); yield wait_pane (pane);
    assert (provider.channel_calls == 0);
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_for_display (window.get_display ()).color_scheme = theme; yield delay (150);
        button = find_button (pane.library_pane, "Load Older Uploads"); assert (button != null && button.grab_focus ());
        Graphene.Rect bounds; assert (button.compute_bounds (window, out bounds));
        assert (bounds.origin.y >= 0 && bounds.origin.y + bounds.size.height <= window.get_height ());
        yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "subscriptions-older-light" : "subscriptions-older-dark");
    }
    button.clicked (); yield wait_channel (provider, 0); yield wait_pane (pane);
    assert (provider.channel_calls <= 2 && pane.library_pane.result_count > 15);
    uint loaded = pane.library_pane.result_count;
    int previous = provider.channel_calls;
    scroll.vadjustment.value = scroll.vadjustment.upper; yield delay (150);
    assert (provider.channel_calls == previous);
    scroll_down (scroll); yield wait_channel (provider, previous); yield wait_pane (pane);
    assert (provider.channel_calls <= previous + 2 && pane.library_pane.result_count > loaded);

    // Refreshing the top of a loaded feed retains the visible row and its
    // position, including when insertion changes the grid row containing it.
    scroll.vadjustment.value = (scroll.vadjustment.upper - scroll.vadjustment.page_size) / 2; yield delay (150);
    var anchor = visible_video (scroll.child, scroll); assert (anchor != null);
    string anchor_id = anchor.item.id; Graphene.Rect before; assert (anchor.compute_bounds (scroll, out before));
    yield library.run ((r) => {
        var media = r.catalog.save_media ("zzzzzzzzzzz", "video", "New fixture upload", 120, false, null, null, null, provider.publication + 60);
        r.catalog.link_creator (media.id, owner);
        r.state.cache ("feed." + owner + "." + media.service_id, media.id, get_real_time () + 86400000000);
    });
    service.changed (); yield wait_pane (pane); yield delay (150);
    anchor = visible_video (scroll.child, scroll, anchor_id); assert (anchor != null);
    Graphene.Rect after; assert (anchor.compute_bounds (scroll, out after));
    assert ((after.origin.y - before.origin.y).abs () <= 2);
    assert (provider.channel_calls <= previous + 2);

    // A duplicate-only page leaves the explicit action available, but does not
    // turn subsequent geometry/scroll events into a hidden retry loop.
    provider.repeated = true;
    button = find_button (pane.library_pane, "Load Older Uploads"); assert (button != null);
    previous = provider.channel_calls; button.clicked (); yield wait_channel (provider, previous); yield wait_pane (pane);
    previous = provider.channel_calls;
    scroll.vadjustment.value = scroll.vadjustment.upper; scroll_down (scroll); yield delay (200);
    assert (provider.channel_calls == previous);

    // A category change cancels active extraction and never applies late rows.
    provider.repeated = false; provider.hold_pages = true;
    button = find_button (pane.library_pane, "Load Older Uploads"); assert (button != null);
    button.clicked (); yield wait_channel (provider, previous);
    assert (find_label (pane.library_pane, "Loading older uploads…") != null);
    pane.show_library_category (1); yield wait_pane (pane);
    assert (provider.page_cancelled && pane.library_pane.active_category == 1 && pane.library_pane.result_count == 0);
    provider.hold_pages = false; pane.show_following (); yield wait_pane (pane);
    loaded = pane.library_pane.result_count;

    provider.fail_pages = true;
    button = find_button (pane.library_pane, "Load Older Uploads"); assert (button != null);
    previous = provider.channel_calls; button.clicked (); yield wait_channel (provider, previous); yield wait_pane (pane);
    assert (pane.library_pane.result_count == loaded && find_button (pane.library_pane, "Try Again") != null);
    previous = provider.channel_calls;
    scroll.vadjustment.value = scroll.vadjustment.upper; scroll_down (scroll); yield delay (200);
    assert (provider.channel_calls == previous);
    pane.cancel (); window.destroy ();
    yield service.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void capture (Gtk.Widget widget, string name) {
    string? folder = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS"); if (folder == null) return;
    var paintable = new Gtk.WidgetPaintable (widget);
    var clock = widget.get_frame_clock ();
    bool painted = false;
    ulong handler = clock.after_paint.connect (() => {
        if (!painted) { painted = true; capture.callback (); }
    });
    widget.queue_draw (); clock.request_phase (Gdk.FrameClockPhase.PAINT);
    yield;
    clock.disconnect (handler);
    // WidgetPaintable publishes its freshly painted image from an idle.
    Idle.add (() => { capture.callback (); return Source.REMOVE; }); yield;
    var snapshot = new Gtk.Snapshot (); paintable.snapshot (snapshot, widget.get_width (), widget.get_height ());
    var node = snapshot.to_node (); assert (node != null);
    assert (widget.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (folder, name + ".png")));
}

private async void exercise (Adw.Application app) throws Error {
    string folder = fixture_directory;
    string path = Path.build_filename (folder, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        var liked = r.catalog.save_media ("zzzzzzzzzzz", "video", "Liked-only fixture", 120);
        r.catalog.like (liked.id, "video");
        string[] names = {"Short", "A much longer fixture channel name that wraps onto two lines", "Third channel"};
        for (int i = 0; i < names.length; i++) {
            var creator = r.catalog.save_creator ("UCfixture%d".printf (i), "channel", names[i]);
            r.catalog.follow (creator.id);
            var video = r.catalog.save_media ("%011d".printf (i), "video", "Fixture upload %d".printf (i), 120);
            r.catalog.link_creator (video.id, creator.id);
            r.state.cache ("feed." + creator.id + "." + video.service_id, video.id, get_real_time () + 86400000000);
        }
    });
    var provider = new FakeProvider ();
    var service = new LibraryService (library, provider);
    var pane = new BrowsePane ("video", provider, service);
    var window = new Adw.ApplicationWindow (app); window.resizable = false;
    window.set_default_size (900, 650); window.content = pane; window.present ();
    yield delay (100);

    // The creator read is already queued when show_following returns. Delay
    // the subsequent upload read, while an unrelated writer is also busy.
    bool disk_done = false;
    var writer_gate = new AsyncQueue<string> ();
    var reader_gate = new AsyncQueue<string> ();
    library.run.begin ((r) => { assert (writer_gate.timeout_pop (5000000) != null); }, null, (source, result) => {
        try { library.run.end (result); disk_done = true; }
        catch (Error e) { error ("Delayed library fixture failed (code=%d)", e.code); }
    });
    pane.show_following ();
    library.run_read.begin ((r) => { assert (reader_gate.timeout_pop (5000000) != null); }, null, "fixture", (source, result) => {
        try { library.run_read.end (result); }
        catch (Error e) { error ("Delayed feed fixture failed (code=%d)", e.code); }
    });
    for (int i = 0; i < 200 && creator_cards (pane.library_pane).length != 3; i++) yield delay (10);
    assert (!disk_done && pane.working && creator_cards (pane.library_pane).length == 3);
    assert (find_label (pane, "Loading library…") != null);
    assert (pane.navigation.visible_page.tag == "library" && pane.destination == "following");
    if (Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS") != null) yield delay (500);
    yield capture (window, "subscriptions-creators-first");
    reader_gate.push ("continue");
    yield wait_pane (pane);
    assert (!disk_done && pane.library_pane.result_count == 3);
    writer_gate.push ("continue");
    while (!disk_done) yield delay (10);
    assert (find_label (pane, "Loading library…") == null);

    var page = pane.navigation.visible_page;
    int popped = 0;
    pane.navigation.popped.connect (() => { popped++; });
    // Re-selecting a visible destination updates the existing page rather than
    // starting a pop/push transition that briefly hides its contents.
    for (int i = 0; i < 8; i++) {
        pane.show_following ();
        assert (pane.navigation.visible_page == page && pane.destination == "following");
    }
    yield wait_pane (pane);
    assert (popped == 0 && pane.library_pane.result_count == 3);

    // A slow read after switching categories must never show the previous
    // category's cards under the newly selected heading.
    pane.show_library_category (1); yield wait_pane (pane);
    assert (pane.library_pane.result_count == 1 && find_label (pane, "Liked-only fixture") != null);
    disk_done = false;
    library.run_read.begin ((r) => { Thread.usleep (400000); }, null, "fixture", (source, result) => {
        try { library.run_read.end (result); disk_done = true; }
        catch (Error e) { error ("Delayed category fixture failed (code=%d)", e.code); }
    });
    pane.show_following ();
    assert (pane.library_pane.result_count == 3);
    yield delay (50);
    assert (!disk_done && find_label (pane, "Liked-only fixture") == null);
    assert (find_label (pane, "Loading library…") == null);
    // Per-channel refresh notifications must not cancel the accepted read.
    for (int i = 0; i < 5; i++) pane.library_pane.invalidate ();
    yield wait_pane (pane);
    assert (pane.library_pane.result_count == 3 && find_label (pane, "Loading library…") == null);

    // Superseded category reads must not replace the last selected category.
    for (int i = 0; i < 5; i++) {
        pane.show_library_category (1); pane.show_library_category (2); pane.show_following ();
    }
    yield wait_pane (pane);
    assert (popped == 0 && pane.navigation.visible_page == page);
    assert (pane.library_pane.active_category == 0 && pane.library_pane.result_count == 3);
    var style = Adw.StyleManager.get_for_display (window.get_display ());
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        style.color_scheme = theme; yield delay (350);
        assert (style.dark == (theme == Adw.ColorScheme.FORCE_DARK));
        var cards = creator_cards (pane.library_pane); assert (cards.length == 3);
        foreach (var card in cards) {
            int minimum, natural;
            card.measure (Gtk.Orientation.HORIZONTAL, -1, out minimum, out natural, null, null);
            assert (card.get_width () <= natural);
            assert (card.get_width () == cards[0].get_width ());
            assert (card.get_height () == cards[0].get_height ());
        }
        yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "subscriptions-uniform-light" : "subscriptions-uniform-dark");
    }
    pane.cancel (); window.destroy ();
    yield service.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (folder);
}

private async void exercise_all (Adw.Application app) throws Error {
    yield exercise (app);
    yield exercise_older (app);
}

int main (string[] args) {
    try { fixture_directory = DirUtils.make_tmp ("anthology-subscriptions-XXXXXX"); }
    catch (Error e) { stderr.printf ("Could not create subscriptions fixture.\n"); return 1; }
    Environment.set_variable ("XDG_CONFIG_HOME", Path.build_filename (fixture_directory, "config"), true);
    Environment.set_variable ("XDG_CACHE_HOME", Path.build_filename (fixture_directory, "cache"), true);
    Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (fixture_directory, "data"), true);
    Adw.init ();
    ArtworkCache.network_enabled = false; HoverPreviews.get_default ().network_enabled = false;
    var app = new Adw.Application ("com.vysp3r.Anthology.SubscriptionsTest", ApplicationFlags.NON_UNIQUE);
    int result = 0;
    app.activate.connect (() => {
        Gtk.IconTheme.get_for_display (Gdk.Display.get_default ()).add_resource_path ("/com/vysp3r/Anthology/icons");
        var css = new Gtk.CssProvider (); css.load_from_resource ("/com/vysp3r/Anthology/style.css");
        Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
        app.hold ();
        exercise_all.begin (app, (source, async_result) => {
            try { exercise_all.end (async_result); }
            catch (Error e) { stderr.printf ("Subscriptions fixture failed (code=%d).\n", e.code); result = 1; }
            app.release (); app.quit ();
        });
    });
    app.run (args); return result;
}
