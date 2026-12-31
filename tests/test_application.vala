using Anthology;

private class MusicDetailsProvider : FakeProvider {
    public string channel_tab = "videos";
    public string channel_sort = "newest";
    public bool incomplete_album;
    public bool looping_album;
    public bool delayed_album;
    public bool waiting_album;
    public bool cancelled_album;
    public override async Json.Object request_page (string mode, string operation, string value,
                                                   Json.Object? options = null, Cancellable? cancel = null) throws Error {
        if (operation == "channel" && options != null) {
            channel_tab = options.get_string_member ("channel_tab");
            channel_sort = options.get_string_member ("channel_sort");
        }
        if (delayed_album && operation == "album" && options != null && options.has_member ("continuation")) {
            waiting_album = true;
            Timeout.add (250, () => { request_page.callback (); return Source.REMOVE; }); yield;
            if (cancel != null && cancel.is_cancelled ()) { cancelled_album = true; cancel.set_error_if_cancelled (); }
        }
        return yield base.request_page (mode, operation, value, options, cancel);
    }

    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        if (operation.has_prefix ("resolve_") || operation == "comments") return yield base.request (mode, operation, value, cancel);
        last_operation = operation;
        var result = new Json.Object ();
        result.set_null_member ("continuation"); result.set_boolean_member ("complete", true);
        var tracks = new Json.Array ();
        for (int i = 0; i < 3; i++) tracks.add_object_element (record ("%011d".printf (i), "song", "Popular fixture song %d".printf (i + 1), i));
        result.set_array_member ("items", tracks);
        if (operation == "channel") {
            result.set_string_member ("title", "Anthology Studio");
            result.set_string_member ("handle", "@anthology-fixture");
            result.set_string_member ("subscriber_count_text", "125K subscribers");
            result.set_string_member ("video_count_text", "42 videos");
            result.set_string_member ("description", "A public fixture channel for responsive native browsing.");
            var tabs = new Json.Array (); foreach (string tab in new string[] {"videos", "live", "playlists"}) tabs.add_string_element (tab);
            result.set_array_member ("channel_tabs", tabs);
            var sorts = new Json.Array (); foreach (string sort in new string[] {"newest", "popular", "oldest"}) sorts.add_string_element (sort);
            result.set_array_member ("channel_sorts", sorts);
            result.set_string_member ("channel_tab", channel_tab); result.set_string_member ("channel_sort", channel_sort);
            tracks = new Json.Array ();
            string kind = channel_tab == "playlists" ? "playlist" : channel_tab == "live" ? "live" : "video";
            for (int i = 0; i < 3; i++) {
                var video = record (channel_tab == "playlists" ? "PLfixture-%d".printf (i) : "%011d".printf (i), kind,
                    "Channel fixture %s %d".printf (channel_tab, i + 1), i);
                video.set_boolean_member ("is_live", channel_tab == "live");
                video.set_string_member ("view_count_text", "125K views"); video.set_string_member ("published_text", "2 days ago");
                tracks.add_object_element (video);
            }
            result.set_array_member ("items", tracks);
        } else if (operation == "artist") {
            result.set_string_member ("title", "Anthology Sessions");
            result.set_string_member ("description", "A fixture artist biography with <public> information at https://example.com/artist?a=1&b=2.\n" +
                "This artist makes music for testing responsive native layouts.\n" +
                "The longer biography can be expanded without opening another page.\n" +
                "Collaborations and releases are kept together on this page.\n" +
                "License (https://example.com/license).");
            result.set_string_member ("monthly_listeners", "125K");
            result.set_string_member ("songs_playlist", "PLfixture-popular");
            var albums = new Json.Array (); albums.add_object_element (record ("MPREfixture", "album", "Fixture album", 0));
            result.set_array_member ("albums", albums);
            var singles = new Json.Array (); singles.add_object_element (record ("MPREsingle", "album", "Fixture single", 1));
            result.set_array_member ("singles", singles);
            var related = new Json.Array (); related.add_object_element (record ("UCguest", "artist", "Guest artist", 2));
            result.set_array_member ("related_artists", related);
        } else if (operation == "album") {
            result.set_string_member ("title", "Fixture album");
            var metadata = record (value, "album", "Fixture album", 0);
            metadata.set_int_member ("duration_seconds", 378);
            result.set_object_member ("metadata", metadata);
            result.set_int_member ("total_items", 3);
            if (value == "MPREsingle") {
                result.set_string_member ("title", "Fixture single");
                result.set_string_member ("release_type", "single");
                result.set_int_member ("total_items", 1);
                metadata.set_int_member ("duration_seconds", 126);
                tracks.remove_element (2); tracks.remove_element (1);
            } else if (value == "MPREep") {
                result.set_string_member ("title", "Fixture EP");
                result.set_string_member ("release_type", "ep");
            }
            if (incomplete_album || looping_album) result.set_boolean_member ("complete", false);
            if (looping_album) result.set_string_member ("continuation", "fixture-repeated-cursor");
            if (delayed_album) {
                for (int i = 3; i < 20; i++) tracks.add_object_element (record ("%011d".printf (i), "song", "Long album fixture %d".printf (i), i % 3));
                result.set_int_member ("total_items", 23); result.set_boolean_member ("complete", false);
                result.set_string_member ("continuation", "fixture-pending-album");
            }
        } else if (operation == "music_playlist") {
            var metadata = record (value, "playlist", "Fixture community playlist", 1);
            metadata.set_string_member ("byline", "Fixture curator");
            metadata.set_array_member ("creators", new Json.Array ());
            metadata.remove_member ("published_text");
            metadata.remove_member ("duration_seconds");
            result.set_string_member ("title", "Fixture community playlist");
            result.set_string_member ("description", "A short community playlist description.");
            result.set_int_member ("total_items", 3);
            result.set_object_member ("metadata", metadata);
        } else if (operation == "related") {
            var seed = record (value, "song", "Fixture detail song", 0);
            seed.set_string_member ("album_id", "MPREfixture"); seed.set_string_member ("album_title", "Fixture album");
            result.set_object_member ("metadata", seed);
            tracks.add_object_element (seed);
        }
        result.set_string_member ("artwork_uri", "https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg");
        return result;
    }

    private Json.Object record (string id, string kind, string title, int cover) {
        var item = new Json.Object ();
        item.set_string_member ("id", id); item.set_string_member ("kind", kind); item.set_string_member ("title", title);
        item.set_boolean_member ("is_live", false); item.set_string_member ("shorts_status", "unknown");
        item.set_int_member ("duration_seconds", 126); item.set_string_member ("published_text", "2026");
        item.set_string_member ("artwork_uri", "https://i.ytimg.com/vi/fixture-art-%d/hqdefault.jpg".printf (cover));
        var creators = new Json.Array ();
        var artist = new Json.Object (); artist.set_string_member ("id", "UCfixture"); artist.set_string_member ("name", "Anthology Sessions");
        creators.add_object_element (artist);
        if (kind == "song" || kind == "album") {
            var guest = new Json.Object (); guest.set_null_member ("id"); guest.set_string_member ("name", "Guest without link");
            creators.add_object_element (guest);
        }
        item.set_array_member ("creators", creators);
        return item;
    }
}

private class LoadingProvider : MusicDetailsProvider {
    public bool hold;
    public bool waiting;
    public bool fail_requests;

    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        waiting = true;
        try {
            while (hold) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                yield delay (10);
            }
            if (cancel != null) cancel.set_error_if_cancelled ();
            if (fail_requests) throw new HelperError.NETWORK ("sanitized loading fixture");
            return yield base.request (mode, operation, value, cancel);
        } finally { waiting = false; }
    }
}

private class UserFlowProvider : FakeProvider {
    public bool hold_search;
    public bool waiting_search;
    public string last_search = "";
    public string last_category = "";
    public string? last_cursor;

    public override async Json.Object request_page (string mode, string operation, string value,
                                                   Json.Object? options = null, Cancellable? cancel = null) throws Error {
        if (operation.has_suffix ("search")) {
            last_search = value;
            last_category = options != null && options.has_member ("filter") ? options.get_string_member ("filter") : "";
            last_cursor = options != null && options.has_member ("continuation") ? options.get_string_member ("continuation") : null;
            waiting_search = true;
            try {
                while (hold_search) {
                    if (cancel != null) cancel.set_error_if_cancelled ();
                    yield delay (10);
                }
            } finally { waiting_search = false; }
        }
        return yield base.request_page (mode, operation, value, options, cancel);
    }
}

private class FixturePreviews : HoverPreviews {
    public int calls;
    public override async Json.Object describe (string id, Cancellable cancel) throws Error {
        calls++;
        var result = new Json.Object (); result.set_string_member ("id", id);
        result.set_string_member ("uri", "https://i.ytimg.com/sb/aaaaaaaaaaa/0.jpg");
        result.set_int_member ("columns", 2); result.set_int_member ("rows", 1); result.set_int_member ("frames", 2);
        return result;
    }
    public override async Bytes image (string uri, Cancellable cancel) throws Error {
        var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 320, 90); pixbuf.fill (0x3584e4ff);
        uint8[] data; pixbuf.save_to_buffer (out data, "png"); return new Bytes.take ((owned) data);
    }
}

private async void exercise_hover_previews () throws Error {
    bool animations = Gtk.Settings.get_default ().gtk_enable_animations;
    Gtk.Settings.get_default ().gtk_enable_animations = true;
    var service = new FixturePreviews (); service.enabled = false;
    var host = new Gtk.Window (); host.set_default_size (360, 240); host.resizable = false;
    var base_image = new Gtk.DrawingArea (); base_image.set_size_request (320, 180);
    var overlay = new Gtk.Overlay (); overlay.child = base_image;
    var first = new HoverPreview ("aaaaaaaaaaa", overlay, overlay, service); overlay.add_overlay (first);
    host.child = overlay; host.present (); yield delay ();
    // Mapping can deliver a real pointer enter before the explicit dwell check.
    service.enabled = true;
    first.schedule (); first.stop (); yield delay ();
    assert (service.calls == 0 && !first.playing);
    first.schedule ();
    int64 deadline = get_monotonic_time () + 2000000;
    while (!first.playing && get_monotonic_time () < deadline) { Timeout.add (20, () => { exercise_hover_previews.callback (); return Source.REMOVE; }); yield; }
    assert (first.playing && service.calls == 1); yield capture (host, "hover-preview");
    first.stop (); first.schedule ();
    deadline = get_monotonic_time () + 2000000;
    while (!first.playing && get_monotonic_time () < deadline) { Timeout.add (20, () => { exercise_hover_previews.callback (); return Source.REMOVE; }); yield; }
    assert (first.playing && service.calls == 1); // Same sheet is reused from memory.
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    assert (!first.playing);
    first.schedule (); yield delay (700);
    assert (!first.playing && service.calls == 1);
    Gtk.Settings.get_default ().gtk_enable_animations = true;
    first.schedule ();
    // Changing the setting also cancels the dwell before any request starts.
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    yield delay (700);
    assert (!first.playing && service.calls == 1);
    Gtk.Settings.get_default ().gtk_enable_animations = true;
    first.schedule ();
    deadline = get_monotonic_time () + 2000000;
    while (!first.playing && get_monotonic_time () < deadline) yield delay (20);
    assert (first.playing);
    var second = new HoverPreview ("bbbbbbbbbbb", overlay, overlay, service); overlay.add_overlay (second);
    second.schedule (); assert (!first.playing);
    service.enabled = false; assert (!second.playing);
    host.destroy (); Gtk.Settings.get_default ().gtk_enable_animations = animations;
}

private string fixture_cache_directory;

private void seed_artwork () throws Error {
    DirUtils.create_with_parents (ArtworkCache.directory (), 0700);
    for (int i = 0; i < 3; i++) {
        string uri = "https://i.ytimg.com/vi/fixture-art-%d/hqdefault.jpg".printf (i);
        string filename = Path.build_filename (ArtworkCache.directory (), Checksum.compute_for_string (ChecksumType.SHA256, uri) + ".image");
        var surface = new Cairo.ImageSurface (Cairo.Format.ARGB32, 640, 480);
        var context = new Cairo.Context (surface);
        context.set_source_rgb (i == 0 ? 0.12 : 0.24, i == 1 ? 0.34 : 0.12, i == 2 ? 0.35 : 0.25);
        context.paint ();
        context.set_source_rgba (0.65, 0.8, 1, 0.22);
        context.arc (460, 100, 210, 0, Math.PI * 2); context.fill ();
        context.set_source_rgba (0.9, 0.5, 0.75, 0.32);
        context.arc (110, 390, 230, 0, Math.PI * 2); context.fill ();
        context.set_source_rgba (1, 1, 1, 0.9);
        context.set_line_width (5);
        for (int bar = 0; bar < 24; bar++) {
            double height = 25 + ((bar * 37 + i * 17) % 135);
            context.move_to (70 + bar * 21, 250 - height / 2);
            context.line_to (70 + bar * 21, 250 + height / 2); context.stroke ();
        }
        context.select_font_face ("Sans", Cairo.FontSlant.NORMAL, Cairo.FontWeight.BOLD);
        context.set_font_size (28); context.move_to (54, 75); context.show_text ("ANTHOLOGY SESSIONS");
        context.set_font_size (17); context.move_to (54, 418); context.show_text ("SYNTHETIC ARTWORK / %02d".printf (i + 1));
        assert (surface.write_to_png (filename) == Cairo.Status.SUCCESS);
    }
}

private uint mapped_headers (Gtk.Widget widget) {
    uint result = widget is Adw.HeaderBar && widget.get_mapped () ? 1 : 0;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) result += mapped_headers (child);
    return result;
}

private void assert_window_headers (Gtk.Widget window) {
    var split = find_type (window, typeof (Adw.NavigationSplitView)) as Adw.NavigationSplitView;
    assert (split != null && mapped_headers (window) == (split.collapsed || !split.sidebar.visible ? 1 : 2));
}

private void assert_inside_window (Gtk.Widget widget, Gtk.Widget window) {
    if (!widget.get_mapped ()) stderr.printf ("Unmapped widget: type=%s tooltip=%s\n", widget.get_type ().name (), widget.tooltip_text ?? "");
    assert (widget.get_mapped ());
    Graphene.Rect bounds;
    assert (widget.compute_bounds (window, out bounds));
    assert (bounds.origin.x >= -1);
    if (bounds.origin.x + bounds.size.width > window.get_width () + 1)
        stderr.printf ("Widget exceeds window: type=%s x=%.1f width=%.1f window=%d\n", widget.get_type ().name (), bounds.origin.x, bounds.size.width, window.get_width ());
    assert (bounds.origin.x + bounds.size.width <= window.get_width () + 1);
    if (bounds.origin.y < -1 || bounds.origin.y + bounds.size.height > window.get_height () + 1)
        stderr.printf ("Widget exceeds window vertically: type=%s y=%.1f height=%.1f window=%d\n", widget.get_type ().name (), bounds.origin.y, bounds.size.height, window.get_height ());
    assert (bounds.origin.y >= -1 && bounds.origin.y + bounds.size.height <= window.get_height () + 1);
}

private void assert_scroll_fits_window (Gtk.Window window, Gtk.Widget scope) {
    var scroll = mapped_scroll (scope);
    assert (scroll != null);
    assert_inside_window (scroll, window);
    assert (scroll.vadjustment.page_size <= scroll.get_height () + 1);
    assert (scroll.vadjustment.page_size <= window.get_height () - 40);
}

private MediaCard? find_card (Gtk.Widget widget, string? kind = null, string? id = null) {
    if (widget is MediaCard && (kind == null || ((MediaCard) widget).item.kind == kind) &&
        (id == null || ((MediaCard) widget).item.id == id)) return widget as MediaCard;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_card (child, kind, id); if (found != null) return found;
    }
    return null;
}

private MediaCard[] mapped_grid_cards (Gtk.Widget widget) {
    MediaCard[] cards = {};
    if (widget is MediaCard && widget.has_css_class ("media-card") && widget.get_mapped ()) cards += widget as MediaCard;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        foreach (var card in mapped_grid_cards (child)) cards += card;
    }
    return cards;
}

private void assert_uniform_grid (Gtk.Widget widget) {
    var cards = mapped_grid_cards (widget);
    assert (cards.length > 0);
    foreach (var card in cards) {
        assert (card.get_height () > 0);
        var grid = card.get_ancestor (typeof (Gtk.FlowBox)) ?? card.get_ancestor (typeof (Gtk.GridView)) ??
            card.get_ancestor (typeof (Gtk.Box));
        assert (grid != null);
        foreach (var sibling in mapped_grid_cards (grid)) {
            assert ((sibling.get_height () - card.get_height ()).abs () <= 1);
            assert (sibling.item.kind == card.item.kind || (sibling.item.kind in new string[] {"video", "live"} &&
                card.item.kind in new string[] {"video", "live"}));
        }
    }
}

private uint loaded_artwork (Gtk.Widget widget) {
    uint count = widget is Artwork && ((Artwork) widget).loaded ? 1 : 0;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) count += loaded_artwork (child);
    return count;
}

private Gtk.ScrolledWindow? mapped_scroll (Gtk.Widget widget) {
    if (widget is Gtk.ScrolledWindow && widget.get_mapped ()) return widget as Gtk.ScrolledWindow;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = mapped_scroll (child); if (found != null) return found;
    }
    return null;
}

private async void wait_preferences (PreferencesDialog dialog) {
    for (int attempt = 0; dialog.working && attempt < 500; attempt++) yield delay (10);
    assert (!dialog.working);
}

private async void wait_playback (PlaybackCoordinator coordinator) {
    while (coordinator.busy) yield delay (10);
}

private Gtk.Widget? find_css_widget (Gtk.Widget widget, string name, bool mapped_only = false) {
    if (widget.has_css_class (name) && (!mapped_only || widget.get_mapped ())) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_css_widget (child, name, mapped_only); if (found != null) return found;
    }
    return null;
}

private async void assert_collapsed_player (Gtk.Widget window, PlaybackCoordinator coordinator) {
    if (coordinator.mode == "video" || (coordinator.current_item != null && coordinator.current_item.kind == "video")) {
        Gtk.Widget? floating = null;
        for (int attempt = 0; attempt < 150; attempt++) {
            floating = find_css_widget (window, "floating-video-player", true);
            var revealer = floating == null ? null : floating.get_parent () as Gtk.Revealer;
            if (floating != null && floating.get_height () > 0 && revealer != null && revealer.child_revealed) break;
            yield delay (10);
        }
        assert (floating != null && floating.get_width () <= 360 && floating.get_height () <= 203);
        assert_inside_window (floating, window);
        assert (find_css_widget (window, "compact-player", true) == null);
        Graphene.Rect bounds;
        assert (floating.compute_bounds (window, out bounds));
        assert ((bounds.origin.x + bounds.size.width - window.get_width () + 16).abs () < 2);
        assert ((bounds.origin.y + bounds.size.height - window.get_height () + 16).abs () < 2);
        var transport = find_css_widget (floating, "transport-buttons", true);
        var timeline = find_css_widget (floating, "playback-timeline", true);
        var elapsed = find_css_widget (floating, "elapsed-time", true) as Gtk.Label;
        assert (transport != null && timeline != null && elapsed != null && elapsed.label.contains (":"));
        assert_inside_window (transport, window); assert_inside_window (timeline, window);
        assert_inside_window (elapsed, window);
        assert (find_icon_button (floating, "Show Player (Ctrl+P)", true) != null);
        assert (find_icon_button (floating, "Close Mini Player", true) != null);
        stdout.printf ("Floating video player at %dpx: %dx%d.\n", window.get_width (), floating.get_width (), floating.get_height ());
        return;
    }
    Gtk.Widget? mini = null;
    for (int attempt = 0; attempt < 150; attempt++) {
        mini = find_css_widget (window, "compact-player", true);
        var revealer = mini == null ? null : mini.get_parent () as Gtk.Revealer;
        if (mini != null && mini.get_height () > 0 && mini.get_height () <= 100 && revealer != null && revealer.child_revealed) break;
        yield delay (10);
    }
    if (mini == null || mini.get_height () > 100) {
        var existing = mini ?? find_css_widget (window, "compact-player");
        var revealer = existing == null ? null : existing.get_parent () as Gtk.Revealer;
        stderr.printf ("Compact player diagnostic: window=%dx%d existing=%s mapped=%s visible=%s size=%dx%d reveal=%s revealed=%s\n",
            window.get_width (), window.get_height (), (existing != null).to_string (),
            existing == null ? "false" : existing.get_mapped ().to_string (), existing == null ? "false" : existing.visible.to_string (),
            existing == null ? -1 : existing.get_width (), existing == null ? -1 : existing.get_height (),
            revealer == null ? "none" : revealer.reveal_child.to_string (), revealer == null ? "none" : revealer.child_revealed.to_string ());
    }
    assert (mini != null && mini.get_height () <= 100);
    assert_inside_window (mini, window);
    var art = find_css_widget (mini, "artwork", true);
    assert (art != null && art.get_height () <= 52);
    var transport = find_css_widget (mini, "transport-buttons");
    var timeline = find_css_widget (mini, "playback-timeline");
    assert_inside_window (transport, window);
    assert_inside_window (timeline, window);
    var elapsed = find_css_widget (mini, "elapsed-time", true) as Gtk.Label;
    var duration = find_css_widget (mini, "duration-time", true) as Gtk.Label;
    assert (elapsed != null && duration != null && elapsed.label.contains (":") && (duration.label.contains (":") || duration.label == "Live"));
    assert_inside_window (elapsed, window); assert_inside_window (duration, window);
    Graphene.Rect transport_bounds, timeline_bounds, mini_art_bounds;
    assert (transport.compute_bounds (window, out transport_bounds));
    assert (timeline.compute_bounds (window, out timeline_bounds));
    assert (art.compute_bounds (window, out mini_art_bounds));
    assert ((transport_bounds.origin.y + transport_bounds.size.height / 2 - mini_art_bounds.origin.y - mini_art_bounds.size.height / 2).abs () <= 1);
    double transport_center = transport_bounds.origin.x + transport_bounds.size.width / 2;
    double timeline_center = timeline_bounds.origin.x + timeline_bounds.size.width / 2;
    assert ((timeline_center - window.get_width () / 2.0).abs () <= 1);
    assert (timeline_bounds.origin.y + timeline_bounds.size.height <= transport_bounds.origin.y);
    if (window.get_width () >= 900) assert ((transport_center - window.get_width () / 2.0).abs () <= 1);
    stdout.printf ("Compact player at %dpx: %dpx tall, artwork %dpx.\n", window.get_width (), mini.get_height (), art.get_height ());
}

private Gtk.MenuButton? find_menu (Gtk.Widget widget, string tooltip, bool mapped_only = false) {
    if (widget is Gtk.MenuButton && widget.tooltip_text == tooltip && (!mapped_only || widget.get_mapped ())) return widget as Gtk.MenuButton;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_menu (child, tooltip, mapped_only); if (found != null) return found;
    }
    return null;
}

private Gtk.VolumeButton? find_volume (Gtk.Widget widget) {
    if (widget is Gtk.VolumeButton && widget.get_mapped ()) return widget as Gtk.VolumeButton;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_volume (child); if (found != null) return found;
    }
    return null;
}

private Gtk.DropDown? find_dropdown (Gtk.Widget widget, string tooltip) {
    if (widget is Gtk.DropDown && widget.tooltip_text == tooltip) return widget as Gtk.DropDown;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_dropdown (child, tooltip); if (found != null) return found;
    }
    return null;
}

private Gtk.DropDown? find_speed (Gtk.Widget widget) {
    if (widget is Gtk.DropDown && widget.tooltip_text == "Playback speed") return widget as Gtk.DropDown;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_speed (child); if (found != null) return found;
    }
    return null;
}

private async void exercise_mixed_grids () {
    foreach (int width in new int[] {1240, 390}) {
        var collection = new MediaCollection (false, true);
        string[] kinds = {"video", "song", "album", "playlist", "artist"};
        for (int index = 0; index < kinds.length; index++) {
            var item = new MediaItem (index == 0 ? "aaaaaaaaaaa" : index == 1 ? "bbbbbbbbbbb" : "fixture", kinds[index],
                index == 2 ? "A longer fixture album title that wraps" : "Fixture " + kinds[index]);
            item.artwork_uri = "https://i.ytimg.com/vi/fixture-art-%d/hqdefault.jpg".printf (index % 3);
            if (item.playable) item.duration = 120;
            collection.add_item (item);
        }
        var scroll = new Gtk.ScrolledWindow (); scroll.child = collection;
        var host = new Gtk.Window (); host.resizable = false; host.set_default_size (width, 600); host.child = scroll;
        host.present (); yield delay ();
        assert_uniform_grid (collection);
        yield capture (host, width > 500 ? "mixed-grid-wide" : "mixed-grid-narrow");
        host.destroy ();
    }
}

private Adw.StatusPage? find_status (Gtk.Widget widget) {
    if (widget is Adw.StatusPage) return widget as Adw.StatusPage;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_status (child); if (found != null) return found;
    }
    return null;
}

private async void exercise_viewport_artwork () {
    var top = new Artwork ("https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg", false, 160);
    var bottom = new Artwork ("https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg", false, 160);
    var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
    content.append (top);
    var spacer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); spacer.height_request = 1000;
    content.append (spacer); content.append (bottom);
    var scroll = new Gtk.ScrolledWindow (); scroll.child = content;
    var host = new Gtk.Window (); host.set_default_size (400, 300); host.resizable = false; host.child = scroll;
    host.present (); yield delay (600);
    if (!top.loaded || bottom.loaded) {
        stderr.printf ("Artwork initial: top=%s (%dx%d), bottom=%s (%dx%d), adjustment=%.0f/%.0f page=%.0f content=%d host=%dx%d\n",
            top.loaded.to_string (), top.get_width (), top.get_height (), bottom.loaded.to_string (), bottom.get_width (), bottom.get_height (),
            scroll.vadjustment.value, scroll.vadjustment.upper, scroll.vadjustment.page_size, content.get_height (), host.get_width (), host.get_height ());
        Graphene.Rect top_content, bottom_content, top_scroll, bottom_scroll;
        top.compute_bounds (content, out top_content); bottom.compute_bounds (content, out bottom_content);
        top.compute_bounds (scroll, out top_scroll); bottom.compute_bounds (scroll, out bottom_scroll);
        stderr.printf ("Artwork mapped=%s/%s viewport-child=%s scroll=%dx%d content-y=%.0f/%.0f scroll-y=%.0f/%.0f\n",
            top.get_mapped ().to_string (), bottom.get_mapped ().to_string (), scroll.child.get_type ().name (), scroll.get_width (), scroll.get_height (),
            top_content.origin.y, bottom_content.origin.y, top_scroll.origin.y, bottom_scroll.origin.y);
        yield capture (host, "viewport-initial-failure");
    }
    assert (top.loaded && !bottom.loaded);
    scroll.vadjustment.value = scroll.vadjustment.upper - scroll.vadjustment.page_size;
    yield delay (600);
    if (top.loaded || !bottom.loaded) {
        stderr.printf ("Artwork scrolled: top=%s bottom=%s adjustment=%.0f/%.0f page=%.0f\n", top.loaded.to_string (), bottom.loaded.to_string (),
            scroll.vadjustment.value, scroll.vadjustment.upper, scroll.vadjustment.page_size);
        yield capture (host, "viewport-scrolled-failure");
    }
    assert (!top.loaded && bottom.loaded);
    host.destroy (); yield delay ();
    assert (!top.loaded && !bottom.loaded);
}

private uint assert_visible_artwork (Gtk.Widget widget, Gtk.ScrolledWindow scroll) {
    uint visible = 0;
    if (widget is Artwork && widget.get_mapped ()) {
        Graphene.Rect bounds;
        assert (widget.compute_bounds (scroll, out bounds));
        if (bounds.origin.y < scroll.get_height () && bounds.origin.y + bounds.size.height > 0 &&
            bounds.origin.x < scroll.get_width () && bounds.origin.x + bounds.size.width > 0) {
            assert (((Artwork) widget).loaded);
            visible++;
        }
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        visible += assert_visible_artwork (child, scroll);
    return visible;
}

private async void exercise_scrollable_artwork () {
    for (int presentation = 0; presentation < 3; presentation++) {
        bool grid = presentation == 1, horizontal = presentation == 2;
        var model = new ListStore (typeof (MediaItem));
        for (int i = 0; i < 100; i++) {
            var item = new MediaItem ("%011d".printf (i), "song", "Fixture song %d".printf (i));
            item.artwork_uri = "https://i.ytimg.com/vi/fixture-art-%d/hqdefault.jpg".printf (i % 3);
            model.append (item);
        }
        var factory = new Gtk.SignalListItemFactory ();
        factory.bind.connect ((object) => {
            var row = (Gtk.ListItem) object;
            row.child = new MediaCard ((MediaItem) row.item, !grid && !horizontal);
        });
        factory.unbind.connect ((object) => { ((Gtk.ListItem) object).child = null; });
        var selection = new Gtk.NoSelection (model);
        Gtk.Widget view = grid ? (Gtk.Widget) new Gtk.GridView (selection, factory) : new Gtk.ListView (selection, factory);
        if (grid) { ((Gtk.GridView) view).min_columns = 2; ((Gtk.GridView) view).max_columns = 2; }
        if (horizontal) ((Gtk.ListView) view).orientation = Gtk.Orientation.HORIZONTAL;
        var scroll = new Gtk.ScrolledWindow (); scroll.child = view;
        var host = new Gtk.Window (); host.resizable = false; host.set_default_size (600, 400); host.child = scroll;
        host.present ();
        foreach (double offset in new double[] {0, 70, 210, 750, 1500, 0}) {
            (horizontal ? scroll.hadjustment : scroll.vadjustment).value = offset;
            yield delay (600);
            assert (assert_visible_artwork (view, scroll) > 0);
        }
        yield capture (host, horizontal ? "artwork-horizontal-list" : grid ? "artwork-grid" : "artwork-list");
        host.destroy (); yield delay ();
    }
}


private async void delay (uint milliseconds = 350) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; });
    yield;
}

private async void wait_fullscreen (Gtk.Window window, bool fullscreen, int restored_width = 0) {
    // Wayland configures the toplevel asynchronously, including its restored size.
    for (int i = 0; i < 200; i++) {
        // The compositor can confirm fullscreen while libadwaita is still
        // showing the old breakpoint snapshot. Navigation updates on remap.
        var adaptive = window as Adw.ApplicationWindow;
        if (window.fullscreened == fullscreen && (restored_width == 0 || window.get_width () == restored_width) &&
            (adaptive == null || adaptive.content == null || adaptive.content.get_mapped ())) return;
        yield delay (10);
    }
    Test.message ("Fullscreen state %s, width %d, expected %s and width %d",
        window.fullscreened.to_string (), window.get_width (), fullscreen.to_string (), restored_width);
    assert_not_reached ();
}

private async void open_playback_popover (Gtk.MenuButton button) {
    var popover = button.popover;
    assert (popover != null && button.get_mapped () && button.grab_focus ());
    // These fixtures check the menu contents and actions. A shared Wayland
    // session can dismiss a grabbing popover when another window takes focus.
    popover.autohide = false;
    button.popup ();
    for (int attempt = 0; attempt < 100; attempt++) {
        if (button.active && popover.get_mapped () && popover.get_width () > 0 && popover.get_height () > 0) return;
        yield delay (20);
    }
    Test.message ("Could not open %s (button mapped: %s, active: %s, popover mapped: %s, size: %dx%d)",
        button.tooltip_text, button.get_mapped ().to_string (), button.active.to_string (),
        popover.get_mapped ().to_string (), popover.get_width (), popover.get_height ());
    assert_not_reached ();
}

private async void paint_frame (Gtk.Widget widget) {
    // Painting must not present the root window: presenting it can dismiss
    // an open popover and turn screenshot capture into an input action.
    var clock = widget.get_frame_clock ();
    assert (clock != null);
    bool completed = false;
    bool painted = false;
    uint timeout = 0;
    ulong handler = clock.after_paint.connect (() => {
        if (completed) return;
        completed = true; painted = true;
        if (timeout != 0) { Source.remove (timeout); timeout = 0; }
        paint_frame.callback ();
    });
    timeout = Timeout.add (1500, () => {
        timeout = 0;
        if (!completed) { completed = true; paint_frame.callback (); }
        return Source.REMOVE;
    });
    widget.queue_draw ();
    clock.request_phase (Gdk.FrameClockPhase.PAINT);
    yield;
    clock.disconnect (handler);
    if (timeout != 0) Source.remove (timeout);
    assert (painted);
    // GtkWidgetPaintable publishes its pending image from a high-priority idle.
    Idle.add (() => { paint_frame.callback (); return Source.REMOVE; });
    yield;
}

private async void capture (Gtk.Widget window, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
    if (directory == null) return;
    if (!window.get_mapped ()) stderr.printf ("Screenshot widget is unmapped: %s\n", name);
    assert (window.get_mapped () && window.get_width () > 0 && window.get_height () > 0);
    // Subscribe before painting: a newly-created paintable otherwise snapshots
    // the widget's old cached render node, including obsolete viewport offsets.
    var paintable = new Gtk.WidgetPaintable (window);
    yield paint_frame (window);
    Gsk.RenderNode? node = null;
    for (int attempt = 0; attempt < 5; attempt++) {
        var snapshot = new Gtk.Snapshot ();
        paintable.snapshot (snapshot, window.get_width (), window.get_height ());
        node = snapshot.to_node ();
        if (node != null) break;
        yield paint_frame (window);
    }
    if (node == null) stderr.printf ("No render node for screenshot %s (%dx%d).\n", name, window.get_width (), window.get_height ());
    assert (node != null);
    assert (window.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (directory, name + ".png")));

}

private Gtk.Button? find_button (Gtk.Widget widget, string label, bool mapped_only = false) {
    if (widget is Gtk.Button && (!mapped_only || widget.get_mapped ()) &&
        (((Gtk.Button) widget).label == label || has_label (widget, label))) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_button (child, label, mapped_only);
        if (found != null) return found;
    }
    return null;
}

private Gtk.Button? find_icon_button (Gtk.Widget widget, string label, bool mapped_only = false) {
    if (widget is Gtk.Button && widget.tooltip_text == label && (!mapped_only || widget.get_mapped ())) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_icon_button (child, label, mapped_only);
        if (found != null) return found;
    }
    return null;
}


private Adw.SwitchRow? find_autoplay (Gtk.Widget widget) {
    if (widget is Adw.SwitchRow && ((Adw.SwitchRow) widget).title == "Autoplay") return widget as Adw.SwitchRow;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_autoplay (child); if (found != null) return found;
    }
    return null;
}

private async void wait_pane (BrowsePane pane) {
    while (pane.working) yield delay (10);
}

private Gtk.MenuButton? find_main_menu (Gtk.Widget widget) {
    var menu = widget as Gtk.MenuButton;
    if (menu != null && menu.get_mapped () && menu.tooltip_text == "Main Menu") return menu;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_main_menu (child);
        if (found != null) return found;
    }
    return null;
}

private Adw.AboutDialog? find_about_in (Gtk.Widget widget) {
    if (widget is Adw.AboutDialog) return widget as Adw.AboutDialog;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_about_in (child); if (found != null) return found;
    }
    return null;
}

private Adw.AboutDialog? find_about (Anthology.Window window) {
    var found = find_about_in (window);
    if (found != null) return found;
    var windows = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        var root = windows.get_item (i) as Gtk.Widget;
        found = find_about_in (root);
        if (found != null && found.get_mapped ()) return found;
    }
    return null;
}

private PreferencesDialog? find_preferences_in (Gtk.Widget widget) {
    if (widget is PreferencesDialog) return widget as PreferencesDialog;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_preferences_in (child); if (found != null) return found;
    }
    return null;
}

private PreferencesDialog? find_preferences (Anthology.Window window) {
    var found = find_preferences_in (window);
    if (found != null) return found;
    // Adw.Dialog can use a separate native window on some desktops.
    var windows = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        var root = windows.get_item (i) as Gtk.Widget;
        found = find_preferences_in (root);
        if (found != null && found.get_mapped ()) return found;
    }
    return null;
}

private void assert_video_control_row (Gtk.Widget window) {
    var controls = find_css_widget (window, "inline-video-controls", true);
    assert (controls != null);
    bool stacked = controls.get_width () <= 450;
    assert (controls.get_height () <= (stacked ? 80 : 56));
    var play = find_icon_button (controls, "Play or Pause (Ctrl+Space)", true);
    var seek = find_css_widget (controls, "playback-timeline", true);
    var volume = find_volume (controls);
    var settings = find_menu (controls, "Playback Settings", true);
    var fullscreen = find_icon_button (controls, "Toggle Fullscreen (F11)", true);
    var theater = find_icon_button (controls, "Theater Mode (T)", true);
    Gtk.Widget[] buttons = theater == null ? new Gtk.Widget[] {play, seek, volume, settings, fullscreen} :
        new Gtk.Widget[] {play, seek, volume, settings, theater, fullscreen};
    Graphene.Rect reference;
    assert (play.compute_bounds (window, out reference));
    foreach (var widget in buttons) {
        assert (widget != null);
        assert_inside_window (widget, window);
        Graphene.Rect bounds;
        assert (widget.compute_bounds (window, out bounds));
        if (stacked && widget == seek) {
            assert (bounds.origin.y + bounds.size.height <= reference.origin.y + 1);
            assert (bounds.size.width >= controls.get_width () / 2);
            assert (find_css_widget (controls, "duration-time", true) != null);
        } else
            assert ((bounds.origin.y + bounds.size.height / 2 - reference.origin.y - reference.size.height / 2).abs () <= 2);
    }
    assert (find_icon_button (controls, "Collapse Player") == null);
    assert (find_icon_button (controls, "View Media Details") == null);
    assert (find_icon_button (controls, "Up Next (Ctrl+J)") == null);
}

private Gtk.Widget? find_video_surface (Gtk.Widget widget) {
    if (widget is Gtk.DrawingArea && !widget.has_css_class ("sponsor-markers")) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_video_surface (child); if (found != null) return found;
    }
    return null;
}

private Adw.AlertDialog? find_alert_in (Gtk.Widget widget) {
    if (widget is Adw.AlertDialog) return widget as Adw.AlertDialog;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_alert_in (child); if (found != null) return found;
    }
    return null;
}

private Adw.AlertDialog? find_confirmation () {
    var windows = Gtk.Window.get_toplevels ();
    for (int i = (int) windows.get_n_items () - 1; i >= 0; i--) {
        var found = find_alert_in ((Gtk.Widget) windows.get_item ((uint) i));
        if (found != null && found.get_mapped ()) return found;
    }
    return null;
}

private Adw.ActionRow? find_action_row (Gtk.Widget widget, string title) {
    if (widget is Adw.ActionRow && ((Adw.ActionRow) widget).title == title) return widget as Adw.ActionRow;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_action_row (child, title); if (found != null) return found;
    }
    return null;
}

private bool has_toast (Gtk.Widget widget, string text) {
    if (widget.get_type ().name () == "AdwToastWidget" && has_label (widget, text)) return true;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        if (has_toast (child, text)) return true;
    return false;
}

private void print_toast_diagnostic (Gtk.Widget widget, bool in_toast = false) {
    in_toast = in_toast || widget.get_type ().name () == "AdwToastWidget";
    if (in_toast && widget is Gtk.Label)
        stderr.printf ("Toast label: %s (mapped=%s)\n", ((Gtk.Label) widget).get_text (), widget.get_mapped ().to_string ());
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) print_toast_diagnostic (child, in_toast);
}

private async void wait_toast (Gtk.Widget widget, string text) {
    int64 deadline = get_monotonic_time () + 10000000;
    while (!has_toast (widget, text) && get_monotonic_time () < deadline) yield delay (25);
    if (!has_toast (widget, text)) {
        stderr.printf ("Expected toast: %s\n", text);
        print_toast_diagnostic (widget);
    }
    assert (has_toast (widget, text));
}

private Gtk.Label? find_visible_label (Gtk.Widget widget, string text) {
    if (widget is Gtk.Label && widget.visible && ((Gtk.Label) widget).label == text) return (Gtk.Label) widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_visible_label (child, text); if (found != null) return found;
    }
    return null;
}

private bool has_label (Gtk.Widget widget, string text) {
    if (widget is Gtk.Label && ((Gtk.Label) widget).get_text () == text) return true;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        if (has_label (child, text)) return true;
    return false;
}

private void assert_carousel_content (Gtk.Widget widget, Gtk.ScrolledWindow scroll) {
    if (widget.get_mapped () && (widget is Artwork || widget is Gtk.Label || widget is Gtk.MenuButton)) {
        Graphene.Rect bounds;
        assert (widget.compute_bounds (scroll, out bounds));
        if (bounds.origin.y < 0 || bounds.origin.y + bounds.size.height > scroll.get_height ())
            stderr.printf ("Clipped carousel content: type=%s y=%.1f height=%.1f viewport=%d\n", widget.get_type ().name (), bounds.origin.y, bounds.size.height, scroll.get_height ());
        assert (bounds.origin.y >= 0 && bounds.origin.y + bounds.size.height <= scroll.get_height ());
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        if (child.visible) assert_carousel_content (child, scroll);
}

private async void exercise_collection_carousel () {
    foreach (int count in new int[] {1, 4}) {
        var carousel = new CreatorCarousel ();
        MediaCard? last = null;
        for (int i = 0; i < count; i++) {
            var item = new MediaItem ("PLfixture%d".printf (i), i % 2 == 0 ? "playlist" : "album",
                i % 2 == 0 ? "Chillstep" : "A collection title that wraps onto a second line");
            item.byline = "Fixture collection creator";
            item.published_text = "2026";
            item.artwork_uri = "https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg";
            last = carousel.add_item (item);
        }
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
        box.append (carousel);
        box.append (new Gtk.Label ("Followed Artists"));
        var host = new Gtk.Window (); host.resizable = false; host.set_default_size (760, 550); host.child = box;
        host.present (); yield delay ();
        var scroll = mapped_scroll (carousel); assert (scroll != null);
        foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = theme;
            foreach (int width in new int[] {760, 360}) {
                host.set_default_size (width, 550); host.present (); yield delay ();
                foreach (var card in mapped_grid_cards (carousel)) assert_carousel_content (card, scroll);
                assert (last.options.grab_focus ()); yield delay ();
                if (count > 1) assert (scroll.hadjustment.value > 0);
                assert_carousel_content (last, scroll);
                yield capture (host, "collection-carousel-%s-%d-%d".printf (theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark", width, count));
            }
        }
        Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
        host.destroy ();
    }
}

private async void exercise_creator_carousel () {
    var carousel = new CreatorCarousel ();
    MediaCard? last = null;
    for (int i = 0; i < 30; i++) {
        var item = new MediaItem ("UCfixture%d".printf (i), "channel",
            i % 2 == 0 ? "Fixture channel %d".printf (i) : "A longer channel name that wraps onto two lines");
        item.artwork_uri = "https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg";
        last = carousel.add_item (item);
    }
    var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
    box.append (carousel);
    var uploads = new Gtk.Label ("Recent uploads"); box.append (uploads);
    var host = new Gtk.Window (); host.resizable = false; host.set_default_size (760, 320); host.child = box;
    host.present (); yield delay ();
    assert (carousel.get_height () < 280);
    var scroll = mapped_scroll (carousel);
    assert (scroll != null && scroll.hadjustment.upper > scroll.hadjustment.page_size);
    foreach (var card in mapped_grid_cards (carousel)) {
        assert (card.get_width () == last.get_width () && card.get_height () == last.get_height ());
        Graphene.Rect bounds;
        assert (card.compute_bounds (scroll, out bounds));
        assert (bounds.origin.y >= 0 && bounds.origin.y + bounds.size.height <= scroll.get_height ());
        if (scroll.get_hscrollbar ().get_mapped ()) {
            Graphene.Rect scrollbar_bounds;
            assert (scroll.get_hscrollbar ().compute_bounds (scroll, out scrollbar_bounds));
            assert (bounds.origin.y + bounds.size.height <= scrollbar_bounds.origin.y);
        }
    }
    var next = find_icon_button (carousel, "Next Creators");
    assert (next != null && next.sensitive); next.clicked (); yield delay ();
    assert (scroll.hadjustment.value > 0);
    yield delay (600);
    assert (assert_visible_artwork (carousel, scroll) > 0);
    // Repeated requests accumulate, and disabled motion settles immediately.
    bool animations = Gtk.Settings.get_default ().gtk_enable_animations;
    Gtk.Settings.get_default ().gtk_enable_animations = true;
    double origin = scroll.hadjustment.value;
    next.clicked (); next.clicked (); yield delay ();
    assert (scroll.hadjustment.value > origin + scroll.hadjustment.page_size);
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    var previous = find_icon_button (carousel, "Previous Creators");
    origin = scroll.hadjustment.value;
    previous.clicked ();
    assert ((scroll.hadjustment.value - (origin - scroll.hadjustment.page_size * 0.8)).abs () < 1);
    Gtk.Settings.get_default ().gtk_enable_animations = animations;
    assert_inside_window (uploads, host);
    yield delay (600);
    assert (assert_visible_artwork (carousel, scroll) > 0);
    yield capture (host, "creator-carousel-light");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_DARK;
    yield delay (); yield capture (host, "creator-carousel-dark");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    host.set_default_size (360, 320); yield delay ();
    assert_inside_window (carousel, host); assert_inside_window (uploads, host);
    assert (last.options.grab_focus ()); yield delay ();
    assert (scroll.hadjustment.value > 0);
    yield capture (host, "creator-carousel-narrow");
    host.destroy ();
}

private async void exercise_video_cards () throws Error {
    MediaCard? temporary_card = new MediaCard (new MediaItem ("ccccccccccc", "song", "Temporary card"));
    var observed_card = WeakRef (temporary_card);
    temporary_card = null;
    assert (observed_card.get () == null);
    string directory = DirUtils.make_tmp ("anthology-card-ui-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    string media_id = "";
    yield library.run ((r) => {
        media_id = r.catalog.save_media ("aaaaaaaaaaa", "video", "In progress video", 120).id;
        r.activity.save_position (media_id, "video", 30, false, true);
        string completed = r.catalog.save_media ("bbbbbbbbbbb", "video", "Completed video", 120).id;
        r.activity.save_position (completed, "video", 120, true, true);
    });
    var collection = new MediaCollection ();
    collection.bind_activity (library);
    var parser = new Json.Parser ();
    parser.load_from_data ("""{"id":"aaaaaaaaaaa","kind":"video","title":"In progress video", "is_live":false,
        "duration_seconds":120,"creators":[{"id":"UCfixture","name":"Fixture creator"}],
        "view_count_text":"1.2M views","published_text":"3 days ago",
        "artwork_uri":"https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg"}""");
    var in_progress = collection.add_item (new MediaItem.from_json (parser.get_root ().get_object ()));
    var completed = collection.add_item (new MediaItem ("bbbbbbbbbbb", "video", "Completed video"));
    var fresh = collection.add_item (new MediaItem ("ccccccccccc", "video", "Unwatched video"));
    bool activated = false;
    fresh.activated.connect (() => { activated = true; });
    var channel = collection.add_item (new MediaItem ("UCfixture", "channel", "Actual channel name"));
    var host = new Gtk.Window (); host.resizable = false; host.set_default_size (1240, 550);
    var scroll = new Gtk.ScrolledWindow (); scroll.child = collection; host.child = scroll;
    host.present (); yield delay ();
    assert (!has_label (in_progress, "In progress") && !has_label (in_progress, "Unwatched"));
    assert (has_label (in_progress, "1.2M views · 3 days ago"));
    assert (has_label (in_progress, "Fixture creator"));
    assert (!has_label (in_progress, "Video") && !has_label (channel, "Channel"));
    assert (has_label (channel, "Actual channel name"));
    assert (find_visible_label (completed, "Watched") != null && find_visible_label (fresh, "Watched") == null && !has_label (fresh, "Unwatched"));
    var progress = find_css_widget (in_progress, "watch-progress") as Gtk.ProgressBar;
    assert (progress != null && progress.visible && (progress.fraction - 0.25).abs () < 0.001);
    assert (!find_css_widget (fresh, "watch-progress").visible);
    var just_started = new Storage.WatchState (); just_started.watched = true;
    fresh.set_watch_state (just_started);
    assert (find_visible_label (fresh, "Watched") == null);
    yield capture (host, "video-card-states-light");
    assert (fresh.open_context_menu ());
    assert (fresh.options.active && fresh.options.popover.get_mapped () && !activated);
    fresh.options.popdown (); yield delay ();
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_DARK;
    yield delay (); yield capture (host, "video-card-states-dark");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    yield library.run ((r) => { r.activity.save_position (media_id, "video", 120, true, true); });
    library.activity_changed ("aaaaaaaaaaa", "video");
    yield delay ();
    assert (find_visible_label (in_progress, "Watched") != null && progress.fraction == 1 && !progress.visible);
    host.set_default_size (390, 600); yield delay ();
    yield capture (host, "video-card-states-narrow");
    host.destroy ();
    yield library.close ();
    foreach (string name in new string[] {"library.sqlite3", "library.sqlite3-wal", "library.sqlite3-shm"})
        FileUtils.unlink (Path.build_filename (directory, name));
    DirUtils.remove (directory);
}

private async void exercise_scroll_pager_lifecycle () {
    int calls = 0;
    Gtk.ScrolledWindow? scroll = new Gtk.ScrolledWindow ();
    ScrollPager? pager = new ScrollPager (scroll, () => { calls++; });
    var observed_pager = WeakRef (pager);
    scroll.vadjustment.upper = 2000;
    pager.stop (); pager = null;
    assert (observed_pager.get () == null);
    scroll.vadjustment.value = 100;
    yield delay (150);
    assert (calls == 0);
    // A live pager must not own its scroll widget through its subscriptions.
    pager = new ScrollPager (scroll, () => { calls++; });
    var observed_scroll = WeakRef (scroll);
    scroll = null;
    assert (observed_scroll.get () == null);
    pager.stop (); pager = null;
}

private int count_cards (Gtk.Widget widget) {
    int count = (widget is MediaCard) ? 1 : 0;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) count += count_cards (child);
    return count;
}

private int count_menu_buttons (Gtk.Widget widget) {
    int count = (widget is Gtk.MenuButton) ? 1 : 0;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) count += count_menu_buttons (child);
    return count;
}

private async void exercise_history_paging () throws Error {
    seed_artwork ();
    string directory = DirUtils.make_tmp ("anthology-history-paging-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    Storage.Playlist? playlist = null;
    yield library.run ((r) => {
        var creator = r.catalog.save_creator ("UCfixture", "channel", "Émilie fixture creator");
        playlist = r.playlists.create ("Searchable playlist", "video");
        for (int i = 0; i < 325; i++) {
            var media = r.catalog.save_media ("%011d".printf (i), "video", "History fixture %03d".printf (i), 120, false,
                "https://i.ytimg.com/vi/fixture-art-%d/hqdefault.jpg".printf (i % 3));
            r.activity.record_play (media.id, "video"); r.catalog.like (media.id, "video");
            if (i == 3) r.catalog.link_creator (media.id, creator.id);
            if (i < 4) r.playlists.append (playlist.id, media.id);
        }
    });
    var provider = new FakeProvider ();
    var service = new LibraryService (library, provider);
    var navigation = new Adw.NavigationView ();
    var pane = new LibraryPane ("video", service, navigation);
    navigation.add (new Adw.NavigationPage (pane, "History"));
    pane.show_category (2);
    var host = new Gtk.Window (); host.set_default_size (400, 600); host.resizable = false; host.child = navigation;
    host.present ();
    while (pane.working) yield delay (10);
    yield delay ();
    assert (pane.result_count == 100 && count_cards (pane) <= 100);
    var scroll = mapped_scroll (pane);
    assert (scroll != null && scroll.vadjustment.upper > scroll.vadjustment.page_size);
    foreach (uint expected in new uint[] {200, 300, 325}) {
        scroll.vadjustment.value = scroll.vadjustment.upper - scroll.vadjustment.page_size;
        yield delay (500);
        while (pane.working) yield delay (10);
        assert (pane.result_count == expected);
    }
    // Once all pages are loaded, widgets stay bounded by GTK's view cache.
    assert (count_cards (pane) < 325 && pane.bound_result_count < 325);
    scroll.vadjustment.value = scroll.vadjustment.upper - scroll.vadjustment.page_size;
    yield delay (); assert (pane.result_count == 325);
    var retained_card = find_card (pane); assert (retained_card != null);
    retained_card.options.grab_focus (); yield delay (); var retained_focus = host.get_focus ();
    double retained_position = scroll.vadjustment.value;
    service.changed ();
    while (pane.working) yield delay (10);
    yield delay ();
    assert (pane.result_count == 325 && find_card (pane) == retained_card);
    assert (host.get_focus () == retained_focus && Math.fabs (scroll.vadjustment.value - retained_position) <= 1);
    // Hidden background changes defer model work until the pane is mapped.
    host.child = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); yield delay ();
    service.changed (); yield delay ();
    assert (!pane.working && pane.result_count == 325);
    host.child = navigation;
    while (pane.working) yield delay (10);
    yield delay ();
    assert (pane.result_count == 325);
    pane.local_search.text = "ÉMILIE"; yield delay (400);
    while (pane.working) yield delay (10);
    yield delay ();
    assert (pane.result_count == 1 && find_card (pane).item.id == "00000000003");
    pane.show_category (1);
    while (pane.working) yield delay (10);
    yield delay (); assert (pane.local_search.text == "" && pane.result_count == 100);
    pane.local_search.text = "does not exist"; yield delay (400);
    while (pane.working) yield delay (10);
    yield delay (); assert (pane.result_count == 0 && find_status (pane).title == "No Matching Items");
    pane.local_search.text = ""; pane.local_sort.selected = 1; yield delay (400);
    while (pane.working) yield delay (10);
    yield delay ();
    assert (pane.result_count == 100 && find_card (pane).item.id == "00000000000");
    host.set_default_size (360, 600); yield delay ();
    foreach (var style in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = style; yield delay ();
        assert_inside_window (pane.local_search, host); assert_inside_window (pane.local_sort, host);
        yield capture (host, style == Adw.ColorScheme.FORCE_LIGHT ? "library-search-light" : "library-search-dark");
    }
    var music_navigation = new Adw.NavigationView ();
    var music_pane = new LibraryPane ("music", service, music_navigation);
    music_navigation.add (new Adw.NavigationPage (music_pane, "Music")); host.child = music_navigation;
    foreach (uint category in new uint[] {0, 3, 4}) {
        music_pane.show_category (category);
        while (music_pane.working) yield delay (10);
        foreach (int width in new int[] {1240, 360}) {
            host.set_default_size (width, 600); yield delay ();
            Gtk.Widget action = category == 0 ? (Gtk.Widget) find_icon_button (music_pane, "Refresh Saved Content") :
                category == 3 ? (Gtk.Widget) find_menu (music_pane, "Add Playlist") : find_button (music_pane, "Shuffle");
            if (category == 4) {
                assert (action != null && !action.get_mapped ());
                assert (find_button (music_pane, "Find Music").get_mapped ());
                yield capture (host, "library-actions-%u-%d".printf (category, width));
                continue;
            }
            Graphene.Rect action_bounds, sort_bounds;
            assert (action.compute_bounds (host, out action_bounds));
            assert (music_pane.local_sort.compute_bounds (host, out sort_bounds));
            double inset = sort_bounds.origin.x + sort_bounds.size.width - action_bounds.origin.x - action_bounds.size.width;
            stdout.printf ("Library action inset at %dpx, category %u: %.1f\n", width, category, inset);
            yield capture (host, "library-actions-%u-%d".printf (category, width));
            assert (Math.fabs (inset) <= 1);
        }
    }
    music_pane.stop (); host.child = navigation;
    pane.show_playlist (playlist);
    while (pane.working) yield delay (10);
    yield delay ();
    var filter = find_playlist_filter (navigation.visible_page); assert (filter != null);
    filter.text = "003"; yield delay (400);
    while (pane.working) yield delay (10);
    yield delay ();
    assert (count_cards (navigation.visible_page) == 1 && find_card (navigation.visible_page).item.id == "00000000003");
    assert_inside_window (filter, host);
    pane.stop (); host.destroy (); yield service.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private Gtk.SearchEntry? find_playlist_filter (Gtk.Widget widget) {
    var search = widget as Gtk.SearchEntry;
    if (search != null && search.placeholder_text == "Filter this playlist") return search;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_playlist_filter (child); if (found != null) return found;
    }
    return null;
}

private async void exercise_empty_library (LibraryService service) {
    foreach (string mode in new string[] {"video", "music"}) {
        var navigation = new Adw.NavigationView ();
        var pane = new LibraryPane (mode, service, navigation);
        navigation.add (new Adw.NavigationPage (pane, "Library"));
        var host = new Gtk.Window (); host.resizable = false;
        host.set_default_size (360, 600); host.child = navigation; host.present ();
        for (uint category = 0; category < 4; category++) {
            pane.show_category (category);
            while (pane.working) yield delay (10);
            yield delay ();
            var empty = find_status (pane);
            assert (empty != null && empty.get_mapped ());
            assert (empty.title != "" && empty.description != "" && empty.icon_name != null);
            assert (empty.child != null);
            if (category == 3) assert (find_button (empty, "New Playlist…").get_mapped () && find_button (empty, "Save Public Playlist…").get_mapped ());
            assert_inside_window (empty, host);
            var header = find_page_heading (pane);
            var scroll = mapped_scroll (pane);
            Graphene.Rect header_bounds, scroll_bounds;
            assert (header != null);
            assert (header.compute_bounds (pane, out header_bounds));
            assert (scroll.compute_bounds (pane, out scroll_bounds));
            assert (scroll_bounds.origin.y - header_bounds.origin.y - header_bounds.size.height <= 70);
            yield capture (host, "empty-%s-%u".printf (mode, category));
        }
        pane.stop (); host.destroy ();
    }
}

private async void exercise_card_sizing () throws Error {
    seed_artwork ();
    string directory = DirUtils.make_tmp ("anthology-card-sizing-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var host = new Gtk.Window (); host.resizable = false;
    foreach (int count in new int[] {1, 2, 8}) {
        var collection = new MediaCollection (false, true);
        var saved = new VirtualMediaView (library, "music", false);
        foreach (string kind in new string[] {"song", "album", "playlist"}) {
            for (int i = 0; i < count; i++) {
                var item = new MediaItem ("fixture-%s-%d".printf (kind, i), kind,
                    i == 0 ? "A short title" : "A longer collection title that wraps onto a second line");
                item.byline = "Fixture artist with a longer name";
                item.artwork_uri = "https://i.ytimg.com/vi/fixture-art-%d/hqdefault.jpg".printf (i % 3);
                collection.add_item (item);
                if (kind == "playlist") saved.append (new LibraryResult (item));
            }
        }
        foreach (bool virtualized in new bool[] {false, true}) {
            var scroll = new Gtk.ScrolledWindow (); scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.child = virtualized ? saved.widget : (Gtk.Widget) collection; host.child = scroll;
            foreach (int width in new int[] {360, 1000, 1800}) {
                host.set_default_size (width, 800); host.present (); yield delay ();
                foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
                    Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
                    var cards = mapped_grid_cards (host); assert (cards.length > 0);
                    foreach (var card in cards) {
                        assert (card.get_width () > 0 && card.get_width () <= 224);
                        assert (card.options.grab_focus ());
                    }
                    assert (scroll.hadjustment.upper <= scroll.hadjustment.page_size + 1);
                    if (!virtualized) assert_uniform_grid (collection);
                    yield capture (host, "square-cards-%s-%d-%d-%s".printf (virtualized ? "library" : "browse", count,
                        width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
                }
            }
            host.child = null; scroll.child = null;
        }
        saved.stop ();
    }
    var videos = new MediaCollection ();
    for (int i = 0; i < 12; i++) {
        videos.add_item (new MediaItem ("video-%d".printf (i), "video",
            i == 0 ? "Short" : "A longer video title that wraps onto a second line"));
    }
    var viewport = new Gtk.ScrolledWindow ();
    viewport.hscrollbar_policy = Gtk.PolicyType.NEVER;
    viewport.child = videos; host.child = viewport;
    foreach (int width in new int[] {360, 1020, 2300}) {
        host.set_default_size (width, 800); host.present (); yield delay ();
        int columns = 0;
        float first_y = -1;
        foreach (var card in mapped_grid_cards (videos)) {
            Graphene.Rect bounds;
            assert (card.compute_bounds (videos, out bounds));
            if (columns == 0) first_y = bounds.origin.y;
            if (bounds.origin.y == first_y) columns++;
            int thumbnail = find_css_widget (card, "artwork", true).get_width ();
            assert (thumbnail >= 280 && thumbnail <= 320);
            assert (card.options.grab_focus ());
        }
        assert (viewport.hadjustment.upper <= viewport.hadjustment.page_size + 1);
        assert (columns >= (viewport.get_width () >= 2200 ? 6 : viewport.get_width () >= 1020 ? 3 : 1));
    }
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    host.destroy (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void exercise_song_cards () {
    foreach (int width in new int[] {1000, 390}) {
        var collection = new MediaCollection (false, true);
        var short_song = new MediaItem ("aaaaaaaaaaa", "song", "A short title");
        short_song.byline = "Fixture & artist <duo>, Guest";
        short_song.creators = {new MediaItem ("UCfixture", "artist", "Fixture & artist <duo>"),
            new MediaItem ("UCguest", "artist", "Guest")};
        var long_song = new MediaItem ("bbbbbbbbbbb", "song", "A much longer song title with featured artists that wraps onto another line in the card");
        short_song.artwork_uri = "https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg";
        long_song.artwork_uri = "https://i.ytimg.com/vi/fixture-art-2/hqdefault.jpg";
        long_song.byline = short_song.byline; long_song.creators = short_song.creators;
        var first = collection.add_item (short_song);
        var second = collection.add_item (long_song);
        var scroll = new Gtk.ScrolledWindow (); scroll.child = collection;
        var host = new Gtk.Window (); host.set_default_size (width, 650); host.resizable = false; host.child = scroll;
        host.present (); yield delay ();
        var first_link = find_css_widget (first, "creator-links") as Gtk.Label;
        var second_link = find_css_widget (second, "creator-links") as Gtk.Label;
        assert (first_link != null && second_link != null);
        assert (first_link.get_text () == short_song.byline && first_link.get_ancestor (typeof (Gtk.Button)) == null);
        Graphene.Rect a, b;
        assert (first_link.compute_bounds (first, out a));
        assert (second_link.compute_bounds (second, out b));
        double first_bottom = first.get_height () - a.origin.y - a.size.height;
        double second_bottom = second.get_height () - b.origin.y - b.size.height;
        assert (Math.fabs (first_bottom - second_bottom) <= 1);
        string selected = "";
        int plays = 0;
        first.creator_requested.connect ((creator) => { selected = creator.id; assert (creator.kind == "artist"); });
        first.activated.connect (() => { plays++; });
        assert (first_link.grab_focus ());
        first_link.activate_link ("creator:1");
        assert (selected == "UCguest" && plays == 0);
        bool radio = false;
        collection.radio_requested.connect ((item) => { radio = item == short_song; });
        assert (first.activate_action ("mediacard.radio", null) && radio);
        foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
            yield capture (host, "song-cards-%d-%s".printf (width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
        }
        host.destroy ();
    }
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
}

private async void exercise_radio_ui (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-radio-ui-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); provider.fixture_artwork = true; provider.fixture_radio = true;
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore (); yield c.configure_music_preload (0);
    var window = new Anthology.Window (app, c, provider, new Gtk.Box (Gtk.Orientation.VERTICAL, 0));
    window.present ();
    window.lookup_action ("section").activate (new Variant.string ("music"));
    window.music.search.text = "Fixture"; yield window.music.find (); yield delay ();
    var search_page = window.music.navigation.visible_page;
    var card = find_card (search_page, "song"); assert (card != null);
    var link = find_css_widget (card, "creator-links") as Gtk.Label; assert (link != null);
    link.activate_link ("creator:0"); yield wait_pane (window.music); yield delay ();
    assert (window.music.navigation.visible_page != search_page && provider.last_operation == "artist" && player.loads == 0);
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.music.navigation.visible_page == search_page);
    assert (card.activate_action ("mediacard.radio", null)); yield wait_playback (c); yield delay ();
    assert (c.radio_seed != null && c.music.tracks.length == 2 && c.loaded);
    window.lookup_action ("queue").activate (null); yield delay ();
    assert (has_label (window, "Radio based on Fixture & song"));
    yield capture (window, "music-radio-queue");
    window.show_player (); yield delay ();
    var song_options = find_menu (window, "Song Options", true); assert (song_options != null);
    yield open_playback_popover (song_options);
    var radio_button = find_icon_button (song_options.popover, "Stop Radio", true); assert (radio_button != null);
    song_options.popdown (); yield delay ();
    int loads = player.loads;
    link = find_css_widget (window, "creator-links", true) as Gtk.Label;
    assert (link != null); link.activate_link ("creator:0"); yield wait_pane (window.music); yield delay ();
    assert (window.visible_page == "browse" && provider.last_operation == "artist" && player.loads == loads);
    window.show_player (); yield delay ();
    song_options = find_menu (window, "Song Options", true);
    assert (song_options != null);
    yield open_playback_popover (song_options);
    var stop = find_icon_button (song_options.popover, "Stop Radio", true); assert (stop != null); stop.clicked ();
    assert (c.radio_seed == null && c.loaded && c.music.tracks.length == 2);
    yield window.prepare_close (); yield c.close (); window.destroy (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void exercise_queue_clicks (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-queue-clicks-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, player); yield c.restore (); yield c.configure_music_preload (0);
    var service = new LibraryService (library, provider);
    var window = new Anthology.Window (app, c, provider, new Gtk.DrawingArea (), service);
    window.present (); yield delay ();
    foreach (string mode in new string[] {"music", "video"}) {
        yield c.add (new MediaItem ("aaaaaaaaaaa", mode == "music" ? "song" : "video", "First queue item"), mode, true);
        yield c.add (new MediaItem ("bbbbbbbbbbb", mode == "music" ? "song" : "video", "Second queue item"), mode);
        if (mode == "video") {
            assert (!window.lookup_action ("queue").get_enabled ());
            window.show_player ();
        } else window.lookup_action ("queue").activate (null);
        yield delay ();
        var queue = mode == "video" ? find_css_widget (window, "video-queue", true) : find_css_widget (window, "queue-pane", true);
        assert (queue != null);
        var list = find_css_widget (queue, "queue-list", true) as Gtk.ListView; assert (list != null);
        // ListView activates row space independently of the nested media buttons.
        list.activate (mode == "video" ? 1 : 0); yield wait_playback (c);
        assert (c.current_item.id == "bbbbbbbbbbb" && c.loaded && !c.backend.paused);
        if (mode == "music") {
            assert (queue.activate_action ("music-queue.show-full", null));
            assert (list.model.get_n_items () == 2);
        }
        list.activate (0); yield wait_playback (c);
        assert (c.current_item.id == "aaaaaaaaaaa" && !c.backend.paused);
        if (mode == "video") window.show_browser ();
        else window.lookup_action ("queue").activate (null);
    }
    window.lookup_action ("section").activate (new Variant.string ("music"));
    window.music.search.text = "Fixture"; yield window.music.find ();
    yield wait_for_navigation_page (window.music);
    var card = find_card (window.music.navigation.visible_page, "song");
    assert (card != null && card.get_mapped () && card.get_width () > 0);
    string chosen_song = card.item.id;
    provider.slow = true;
    provider.response_delay_ms = 450;
    bool earlier_done = false;
    c.add.begin (new MediaItem ("ccccccccccc", "song", "Earlier selection"), "music", true, null, () => { earlier_done = true; });
    while (!provider.resolving) yield delay (1);
    click_card_background (card);
    for (int i = 0; i < 200 && (!earlier_done || c.busy || c.current_item.id != chosen_song); i++) yield delay (10);
    assert (earlier_done && provider.cancelled && c.loaded && c.current_item.id == chosen_song);
    yield window.prepare_close (); window.destroy (); yield c.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private Gtk.Widget? home_heading (Gtk.Widget widget, string title) {
    if (widget is Gtk.Label && ((Gtk.Label) widget).label == title)
        return widget.get_parent ().has_css_class ("home-section-heading") ? widget.get_parent () : widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = home_heading (child, title);
        if (found != null) return found;
    }
    return null;
}

private void click_card_background (MediaCard card) {
    var controllers = card.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var click = controllers.get_item (i) as Gtk.GestureClick;
        if (click != null && click.button == Gdk.BUTTON_PRIMARY) {
            click.released (1, 1, 1); return;
        }
    }
    assert_not_reached ();
}

private async void exercise_video_home (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-home-ui-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        var partial = r.catalog.save_media ("aaaaaaaaaaa", "video", "Unfinished video", 120);
        var complete = r.catalog.save_media ("bbbbbbbbbbb", "video", "Completed video", 120);
        r.catalog.like (partial.id, "video"); r.catalog.like (complete.id, "video");
        r.activity.save_position (partial.id, "video", 30, false, true);
        r.activity.save_position (complete.id, "video", 120, true, true);
    });
    var provider = new FakeProvider (); provider.empty = true;
    var service = new RecommendationService (library, provider);
    var home = new HomePane ("video", service);
    var window = new Adw.ApplicationWindow (app); window.set_default_size (1000, 850); window.resizable = false;
    window.content = home; window.present ();
    while (home.working) yield delay (10);
    yield delay ();
    var unfinished = home_heading (home, "Continue Watching");
    var replays = home_heading (home, "Watch Again");
    assert (unfinished != null && replays != null && home.count == 2);
    var partial_collection = unfinished.get_next_sibling ();
    assert (unfinished.get_parent ().get_next_sibling () == replays.get_parent ());
    assert (find_card (partial_collection).item.id == "aaaaaaaaaaa");
    assert (find_card (replays.get_next_sibling ()).item.id == "bbbbbbbbbbb");
    assert (find_css_widget (replays.get_next_sibling (), "artwork", true).get_width () <= 320);
    Graphene.Rect partial_bounds, replay_bounds;
    assert (find_card (partial_collection).compute_bounds (home, out partial_bounds));
    assert (replays.compute_bounds (home, out replay_bounds));
    assert (replay_bounds.origin.y - partial_bounds.origin.y - partial_bounds.size.height < 70);
    home.focus_start ();
    assert (window.get_focus () == find_css_widget (home, "content-focus-anchor"));
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
        yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "video-home-history-light" : "video-home-history-dark");
    }
    // A metadata-only update must replace the stale card on the retained shelf.
    yield library.run ((r) => {
        r.catalog.save_media ("aaaaaaaaaaa", "video", "Unfinished video", 240, false, null, "200 views", "2 days ago");
    });
    yield home.reload ();
    var updated = find_card (home, "video", "aaaaaaaaaaa");
    assert (updated.item.duration == 240 && updated.item.view_count_text == "200 views");
    assert (updated.item.published_text == "2 days ago" && has_label (updated, "4:00"));
    yield library.run ((r) => { r.activity.edit_watch_state (r.catalog.find_media ("aaaaaaaaaaa").id, "video", "watched"); });
    yield home.reload ();
    assert (home_heading (home, "Continue Watching") == null && home.count == 2);
    yield library.run ((r) => { r.activity.clear_history (); });
    yield home.reload ();
    assert (home_heading (home, "Watch Again") == null && home_heading (home, "Continue Watching") == null);
    home.stop (); window.destroy (); yield service.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void dismiss_fixture_notifications (Gtk.Widget window) {
    for (int attempt = 0; attempt < 64; attempt++) {
        var dismiss = find_icon_button (window, "Dismiss", true);
        if (dismiss == null) {
            // A queued toast can map on the frame after its predecessor leaves.
            yield delay (250);
            dismiss = find_icon_button (window, "Dismiss", true);
            if (dismiss == null) return;
        }
        dismiss.clicked (); yield delay (350);
    }
    assert (find_icon_button (window, "Dismiss", true) == null);
}

private async void wait_for_stack_page (Gtk.Stack stack, string page, Gtk.Revealer? closing_revealer = null) {
    // A mapped page can still be sliding, and crossfading keeps the old page
    // mapped until the last frame. Wait for the compositor-driven transition.
    for (int attempt = 0; attempt < 250; attempt++) {
        if (stack.visible_child_name == page && stack.visible_child.get_mapped () && !stack.transition_running &&
            (closing_revealer == null || (!closing_revealer.reveal_child && !closing_revealer.child_revealed))) {
            yield paint_frame (stack);
            return;
        }
        yield delay (20);
    }
    stderr.printf ("Stack page did not settle: wanted=%s visible=%s transition running=%s mini-player revealed=%s\n",
        page, stack.visible_child_name ?? "(none)", stack.transition_running.to_string (),
        closing_revealer == null ? "(none)" : closing_revealer.child_revealed.to_string ());
    assert_not_reached ();
}

private async void wait_for_navigation_page (BrowsePane pane) {
    yield delay ();
    for (int attempt = 0; attempt < 100; attempt++) {
        var page = pane.navigation.visible_page;
        Graphene.Rect bounds = Graphene.Rect ();
        if (page != null && page.get_mapped () && page.get_width () > 0 &&
            page.compute_bounds (pane.navigation, out bounds) && Math.fabs (bounds.origin.x) <= 1) return;
        yield delay (20);
    }
    assert_not_reached ();
}

private async void wait_for_expanded_music_player (Anthology.Window window) {
    var stack = find_css_widget (window, "player-pane")?.get_parent () as Gtk.Stack;
    var mini = find_css_widget (window, "compact-player")?.get_parent () as Gtk.Revealer;
    assert (stack != null && mini != null);
    yield wait_for_stack_page (stack, "player", mini);
}

private async void exercise_music_player_layout (Adw.Application app) throws Error {
    seed_artwork ();
    string directory = DirUtils.make_tmp ("anthology-music-layout-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); var backend = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, backend);
    yield c.restore (); yield c.configure_music_preload (0);
    var service = new LibraryService (library, provider);
    var window = new Anthology.Window (app, c, provider, new Gtk.DrawingArea (), service);
    window.resizable = false; window.set_default_size (1600, 900);
    window.present ();
    window.lookup_action ("section").activate (new Variant.string ("music"));
    var song = new MediaItem ("aaaaaaaaaaa", "song", "First queue song");
    song.byline = "Anthology Sessions";
    song.view_count_text = "2,300,000 views";
    song.like_count_text = "15000";
    song.artwork_uri = "https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg";
    yield c.add (song, "music", true);
    var next_song = new MediaItem ("bbbbbbbbbbb", "song", "Next queue song");
    next_song.duration = 145;
    next_song.artwork_uri = "https://i.ytimg.com/vi/fixture-art-1/hqdefault.jpg";
    yield c.add (next_song, "music");
    window.show_player (); yield wait_for_expanded_music_player (window);
    var backdrop = find_css_widget (window, "music-backdrop", true) as MusicBackdrop;
    assert (backdrop != null);
    for (int attempt = 0; !backdrop.has_accent && attempt < 100; attempt++) yield delay (10);
    assert (backdrop.has_accent);
    var queue_action = window.lookup_action ("queue");
    queue_action.activate (null); yield delay ();
    var short_queue = find_css_widget (window, "queue-pane", true);
    var short_scroll = mapped_scroll (short_queue);
    assert (short_scroll != null);
    assert_inside_window (short_queue, window);
    yield capture (window, "music-short-queue");
    queue_action.activate (null); yield delay ();
    for (int i = 2; i < 20; i++) yield c.add (new MediaItem ("%011d".printf (i), "song", "Queue song %d".printf (i)), "music");
    window.show_player (); yield delay ();
    assert (!window.has_css_class ("album-colors"));
    window.lookup_action ("preferences").activate (null); yield delay ();
    var prefs = find_preferences (window); yield wait_preferences (prefs);
    assert (find_action_row (prefs, "Use album colors") == null);
    assert (find_action_row (prefs, "Navigation rail") == null);
    assert (((Adw.PreferencesPage) find_action_row (prefs, "Cache Music While Playing").get_ancestor (typeof (Adw.PreferencesPage))).name == "storage");
    assert (((Adw.PreferencesPage) find_action_row (prefs, "Clear Image Cache…").get_ancestor (typeof (Adw.PreferencesPage))).name == "storage");
    assert (((Adw.PreferencesPage) find_action_row (prefs, "SponsorBlock").get_ancestor (typeof (Adw.PreferencesPage))).name == "privacy");
    yield capture ((Gtk.Widget) prefs.get_root (), "player-preferences");
    prefs.close (); yield delay ();
    backend.seconds = 17;
    window.show_browser (); yield delay (); assert (!window.has_css_class ("album-colors"));
    yield assert_collapsed_player (window, c);
    var mini = find_css_widget (window, "compact-player", true);
    assert (((Gtk.Label) find_css_widget (mini, "elapsed-time", true)).label == "0:17");
    assert (((Gtk.Label) find_css_widget (mini, "duration-time", true)).label == "2:00");
    yield capture (window, "collapsed-player-timing");
    window.show_player (); yield wait_for_expanded_music_player (window); assert (!window.has_css_class ("album-colors"));
    var music = find_css_widget (window, "now-playing", true);
    var queue = find_css_widget (window, "queue-pane");
    assert (music != null && queue == short_queue);
    var queue_scroll = short_scroll;
    assert (queue_scroll == find_css_widget (queue, "queue-list").get_ancestor (typeof (Gtk.ScrolledWindow)));
    var actions = find_css_widget (music, "music-player-actions", true);
    var pane = find_css_widget (window, "player-pane") as PlayerPane;
    var volume = find_volume (pane);
    var settings = find_menu (music, "Song Options", true);
    assert (settings != null);
    yield open_playback_popover (settings);
    var collapse = find_button (settings.popover, "Collapse Player", true);
    var radio = find_icon_button (settings.popover, "Start Radio", true);
    var info = find_icon_button (settings.popover, "View Media Details", true);
    var share = find_icon_button (settings.popover, "Copy Song Link", true);
    assert (actions != null && radio != null && info != null && volume != null && settings != null && share != null && collapse != null);
    assert (info.label == "Song Details" && radio.label == "Start Radio" && share.label == "Copy Song Link");
    assert (find_button (settings.popover, "Share…", true) != null);
    assert (find_button (settings.popover, "Add to Playlist…", true) != null);
    assert (find_button (settings.popover, "Retry Playback", true) == null);
    assert_inside_window (collapse, settings.popover);
    assert (collapse.grab_focus ()); collapse.clicked (); yield delay ();
    assert (window.visible_page == "browse" && !backend.paused);
    window.show_player (); yield wait_for_expanded_music_player (window);
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.visible_page == "browse" && !backend.paused);
    window.show_player (); yield wait_for_expanded_music_player (window);
    var music_title = find_css_widget (music, "title-1", true);
    assert (music_title is Gtk.Label && music_title.get_parent () == music);
    assert (settings.icon_name == "view-more-symbolic" && !settings.has_frame);
    settings.popdown (); yield delay ();
    backend.failure_reason = PlaybackFailure.AUDIO_OUTPUT;
    backend.failed (); yield delay ();
    assert (c.playback_error != "");
    yield open_playback_popover (settings);
    var retry = find_button (settings.popover, "Retry Playback", true);
    assert (retry != null && retry.sensitive && retry.grab_focus ());
    retry.clicked (); yield wait_playback (c); yield delay ();
    assert (c.loaded && c.playback_error == "" && !retry.visible);
    var like = find_type (actions, typeof (MediaLikeButton)) as MediaLikeButton;
    var save = find_icon_button (actions, "Add to Playlist…", true);
    assert (like != null && save != null && like.sensitive);
    assert (save.icon_name == "anthology-playlist-add-symbolic" && save.has_css_class ("flat"));
    assert (like.child is Gtk.Image && like.has_css_class ("flat") && like.has_css_class ("circular"));
    assert (like.icon_name == "anthology-thumbs-up-outline-symbolic" && like.tooltip_text == "Like");
    like.clicked (); while (like.working) yield delay (10);
    assert (like.active && (yield service.media_is_liked (song, "music")));
    assert (like.icon_name == "thumbs-up-symbolic" && like.tooltip_text == "Unlike");
    save.clicked (); yield delay ();
    var chooser = find_message_dialog ("Add to Playlist"); assert (chooser != null && chooser.transient_for == window);
    chooser.response ("close"); chooser.close (); yield delay ();
    yield dismiss_fixture_notifications (window);
    yield open_playback_popover (settings);
    share.clicked ();
    var clipboard_content = window.get_clipboard ().get_content ();
    var copied = Value (typeof (string));
    assert (clipboard_content != null && clipboard_content.get_value (ref copied));
    assert (copied.get_string () == "https://music.youtube.com/watch?v=aaaaaaaaaaa");
    yield capture (window, "music-share-link");
    yield dismiss_fixture_notifications (window);
    foreach (int width in new int[] {1600, 1240, 1024, 720, 360}) {
        window.set_default_size (width, width < 1100 ? 700 : 900); yield delay ();
        foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
            for (int attempt = 0; !music.get_mapped () && attempt < 100; attempt++) yield delay (20);
            assert (!queue.get_mapped () && !window.music.search.get_mapped ());
            var player_title = find_visible_label (window, "Now Playing");
            assert (player_title != null && !player_title.get_layout ().is_ellipsized ());
            var up_next = find_icon_button (window, "Up Next (Ctrl+J)", true);
            assert (up_next != null);
            assert_inside_window (up_next, window);
            assert_inside_window (music, window);
            assert_inside_window (actions, window);
            foreach (var action in new Gtk.Widget[] {like, save, settings}) {
                assert_inside_window (action, window);
                Graphene.Rect action_bounds;
                assert (action.compute_bounds (window, out action_bounds));
                assert (action_bounds.size.width >= 44 && action_bounds.size.height >= 44);
            }
            var transport = find_css_widget (music, "transport-buttons", true);
            foreach (string caption in new string[] {"Shuffle", "Previous (Ctrl+Alt+Left)", "Next (Ctrl+Alt+Right)", "Repeat Off"}) {
                var button = find_icon_button (transport, caption, true); assert (button != null && button.has_css_class ("flat"));
                assert_inside_window (button, window); assert (button.grab_focus ());
            }
            yield capture (window, "music-layout-%d-%s".printf (width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
            if (width == 360) {
                var liked_color = like.child.get_color ();
                assert (liked_color.equal (save.child.get_color ()));
                like.clicked (); while (like.working) yield delay (10);
                assert (!like.active && like.icon_name == "anthology-thumbs-up-outline-symbolic" && like.tooltip_text == "Like");
                yield dismiss_fixture_notifications (window);
                assert (like.child.get_color ().equal (liked_color));
                yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "music-layout-360-unliked-light" : "music-layout-360-unliked");
                like.clicked (); while (like.working) yield delay (10);
                assert (like.active && like.icon_name == "thumbs-up-symbolic");
                yield dismiss_fixture_notifications (window);
                for (int attempt = 0; (!settings.get_mapped () || settings.get_width () == 0) && attempt < 100; attempt++)
                    yield delay (20);
                assert (settings.get_mapped () && settings.get_width () > 0);
                yield open_playback_popover (settings);
                share = find_icon_button (settings.popover, "Copy Song Link", true);
                radio = find_icon_button (settings.popover, "Start Radio", true);
                assert (share != null && radio != null);
                if (!share.get_mapped () || !radio.get_mapped ()) {
                    stderr.printf ("Song options: active=%s popup=%s share=%s radio=%s\n", settings.active.to_string (),
                        settings.popover.get_mapped ().to_string (), share.get_mapped ().to_string (), radio.get_mapped ().to_string ());
                    yield capture (window, "music-options-parent-failure");
                }
                // Native popovers can extend beyond the parent window while
                // staying on the monitor. Check their own usable content area.
                assert (settings.popover.get_width () <= window.get_width ());
                assert (find_button (settings.popover, "Add to Playlist…", true) != null);
                assert_inside_window (share, settings.popover); assert_inside_window (radio, settings.popover);
                yield capture (settings.popover, "music-options-360-%s".printf (theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
                settings.popdown (); yield delay ();
            }
            up_next.clicked (); yield delay ();
            assert (queue.get_mapped () && music.get_mapped () == (width >= 1024));
            assert_inside_window (queue_scroll, window);
            assert (queue_scroll.vadjustment.upper > queue_scroll.vadjustment.page_size);
            assert (window.visible_page == (width >= 1024 ? "player" : "queue"));
            if (width >= 1024) {
                Graphene.Rect music_bounds, queue_bounds;
                assert (music.compute_bounds (window, out music_bounds));
                assert (queue.compute_bounds (window, out queue_bounds));
                assert (queue_bounds.origin.x >= music_bounds.origin.x + music_bounds.size.width);
            }
            yield capture (window, "music-up-next-%d-%s".printf (width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
            if (width >= 1024) queue_action.activate (null);
            else window.lookup_action ("back").activate (null);
            yield delay ();
            assert (window.visible_page == "player" && !queue.get_mapped ());
        }
    }
    window.set_default_size (360, 480); yield delay ();
    assert (music.has_css_class ("phone-player"));
    assert_inside_window (actions, window);
    assert_inside_window (find_css_widget (music, "transport-buttons", true), window);
    yield capture (window, "music-layout-360-short");
    yield open_playback_popover (settings);
    assert (settings.popover.get_height () <= window.get_height ());
    assert (collapse.grab_focus ()); yield delay ();
    assert_inside_window (collapse, settings.popover);
    settings.popdown ();
    window.set_default_size (360, 700); yield delay ();
    queue_action.activate (null); yield delay ();
    var queue_position = queue_scroll.vadjustment;
    queue_position.value = 250;
    double previous_position = queue_position.value;
    assert (previous_position > 0);
    window.set_default_size (1600, 900);
    for (int attempt = 0; attempt < 100; attempt++) {
        var focus = window.get_focus ();
        if (window.get_width () == 1600 && window.visible_page == "player" && queue.get_mapped () &&
            Math.fabs (queue_position.value - previous_position) <= 6 &&
            (focus == queue || (focus != null && focus.is_ancestor (queue)))) break;
        yield delay (20);
    }
    assert (window.get_width () == 1600);
    assert (window.visible_page == "player" && queue.get_mapped ());
    if (Math.fabs (queue_position.value - previous_position) > 6)
        stderr.printf ("Queue scroll after resize: before=%.1f after=%.1f\n", previous_position, queue_position.value);
    assert (Math.fabs (queue_position.value - previous_position) <= 6);
    assert (window.get_focus () == queue || (window.get_focus () != null && window.get_focus ().is_ancestor (queue)));
    var upcoming = find_css_widget (queue, "queue-list", true) as Gtk.ListView;
    assert (upcoming != null && upcoming.model.get_n_items () > 0);
    upcoming.activate (0); yield wait_playback (c); yield delay ();
    assert (c.current_item.id == "bbbbbbbbbbb" && !backend.paused);
    assert (find_action_row (queue, "Previously played") == null);
    queue_action.activate (null); yield delay ();
    assert (!queue.get_mapped ());
    volume.value = 0.35;
    assert (Math.fabs (backend.volume - 0.35) < 0.001);
    yield open_playback_popover (settings);
    var speed = find_speed (settings.popover); assert (speed != null);
    speed.selected = 2; assert (backend.playback_rate == 1.25);
    settings.popdown ();
    provider.fixture_radio = true; provider.fixture_radio_id = "ppppppppppp";
    yield c.select ("music", 0); yield delay ();
    radio.clicked (); yield wait_playback (c); yield delay ();
    assert (c.radio_seed != null);
    assert (radio.tooltip_text == "Stop Radio");
    assert (radio.label == "Stop Radio");
    radio.clicked (); yield wait_playback (c); yield delay ();
    assert (c.radio_seed == null && radio.tooltip_text == "Start Radio" && radio.label == "Start Radio");
    var album_song = new MediaItem ("nnnnnnnnnnn", "song", "Song with album context");
    album_song.artwork_uri = song.artwork_uri;
    album_song.album = new MediaItem ("MPREfixture", "album", "Fixture album");
    album_song.creators = {new MediaItem ("UCfixture", "artist", "Fixture artist")};
    album_song.byline = "Fixture artist";
    yield c.add (album_song, "music", true); yield delay ();
    var album_link = find_css_widget (pane, "music-album-link", true) as Gtk.Button;
    assert (album_link != null && album_link.visible && album_link.grab_focus ());
    assert (album_link.tooltip_text == "View Album: Fixture album");
    MediaItem? opened_album = null;
    ulong album_navigation = pane.media_details_requested.connect ((mode, item) => { if (mode == "music") opened_album = item; });
    album_link.clicked (); assert (opened_album == album_song.album); pane.disconnect (album_navigation);
    window.show_player (); yield delay ();
    yield capture (window, "music-album-navigation");
    yield c.add (new MediaItem ("mmmmmmmmmmm", "song", "Cover unavailable"), "music", true); yield delay ();
    assert (!backdrop.has_accent && !album_link.visible);
    assert (!window.has_css_class ("album-colors"));
    yield c.select ("music", 0); yield delay ();
    assert (!window.has_css_class ("album-colors"));
    yield c.add (new MediaItem ("vvvvvvvvvvv", "video", "Fixture video"), "video", true); yield delay ();
    assert (!window.has_css_class ("album-colors"));
    // Normal watch columns use the available page after music and in a fresh window.
    window.set_default_size (1600, 900); window.show_player (); yield delay ();
    var video_pane = find_css_widget (window, "player-pane") as PlayerPane;
    var surface = find_video_surface (video_pane);
    assert (!video_pane.music_expanded && !window.fullscreened);
    if (surface.get_width () <= video_pane.get_width () * 0.60)
        stderr.printf ("Normal video width diagnostic: video=%d pane=%d\n", surface.get_width (), video_pane.get_width ());
    assert (surface.get_width () > video_pane.get_width () * 0.60);
    assert ((surface.get_height () - surface.get_width () * 9 / 16).abs () <= 1);
    yield capture (window, "video-after-expanded-music");
    var fresh = new Anthology.Window (app, c, provider, new Gtk.DrawingArea ());
    fresh.resizable = false; fresh.set_default_size (1600, 900); fresh.present (); fresh.show_player (); yield delay ();
    var fresh_surface = find_video_surface (find_css_widget (fresh, "player-pane"));
    assert (fresh_surface.get_width () > fresh.get_width () * 0.55);
    assert ((fresh_surface.get_height () - fresh_surface.get_width () * 9 / 16).abs () <= 1);
    int watch_width = fresh_surface.get_width ();
    yield capture (fresh, "video-fresh-window");
    fresh.lookup_action ("fullscreen").activate (null); yield delay ();
    assert (fresh_surface.get_width () > watch_width);
    fresh.lookup_action ("leave-fullscreen").activate (null); yield delay ();
    assert (fresh_surface.get_width () == watch_width);
    yield fresh.prepare_close (); fresh.destroy ();
    // The music queue closes when leaving Now Playing. Video has its own queue.
    var queue_split = video_pane.get_ancestor (typeof (Adw.OverlaySplitView)) as Adw.OverlaySplitView;
    queue_action.activate (null);
    assert (!queue_action.get_enabled () && !queue_split.show_sidebar);
    yield c.select ("music", 0); yield delay ();
    assert (video_pane.music_expanded && !queue_split.show_sidebar);
    queue_action.activate (null); yield delay ();
    assert (queue_split.show_sidebar && queue_split.sidebar.get_mapped ());
    window.show_browser (); yield delay ();
    assert (!queue_split.show_sidebar && !queue_split.sidebar.get_mapped ());
    yield c.select ("video", 0); yield delay ();
    assert (!window.lookup_action ("queue").get_enabled () && !queue_split.show_sidebar && !queue_split.sidebar.get_mapped ());
    window.show_player (); yield delay ();
    assert (!queue_split.show_sidebar && !queue_split.sidebar.get_mapped ());
    window.lookup_action ("queue").activate (null); yield delay ();
    assert (!queue_split.show_sidebar && !queue_split.enable_show_gesture);
    window.lookup_action ("fullscreen").activate (null); yield delay ();
    yield c.select ("music", 0); yield delay ();
    window.lookup_action ("leave-fullscreen").activate (null); yield delay ();
    assert (video_pane.music_expanded && !queue_split.show_sidebar && !queue_split.sidebar.get_mapped ());
    yield capture (window, "music-queue-exclusive");
    yield window.prepare_close (); window.destroy (); yield c.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void exercise_sidebar_selection (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-sidebar-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); var backend = new FakePlayer ();
    var coordinator = new PlaybackCoordinator (library, provider, backend); yield coordinator.restore ();
    coordinator.recommendations = new RecommendationService (library, provider);
    var service = new LibraryService (library, provider);
    service.downloads = new DownloadManager (library);
    var window = new Anthology.Window (app, coordinator, provider, new Gtk.DrawingArea (), service);
    window.resizable = false; window.present (); yield delay ();
    var sidebar = find_css_widget (window, "navigation-pane", true);
    var rows = find_css_widget (sidebar, "navigation-destinations") as Gtk.ListBox;
    string[] destinations = {"home", "following", "likes", "history", "library", "offline"};
    int requests = 0;
    ((NavigationPane) sidebar).destination_requested.connect (() => { requests++; });
    foreach (bool dark in new bool[] {false, true}) {
        Adw.StyleManager.get_default ().color_scheme = dark ? Adw.ColorScheme.FORCE_DARK : Adw.ColorScheme.FORCE_LIGHT;
        yield delay ();
        var heading = rows.get_row_at_index (1).get_header ();
        assert (heading != null && heading.get_mapped ());
        foreach (string mode in new string[] {"video", "music"}) {
            int before_mode_change = requests;
            var previous_pane = window.section == "music" ? window.music : window.video;
            if (window.section != mode) previous_pane.library_pane.local_search.text = "Filter from the other section";
            find_icon_button (sidebar, mode == "music" ? "Music" : "Video", true).clicked ();
            assert (window.section == mode && requests == before_mode_change);
            assert (previous_pane.library_pane.local_search.text == "");
            var pane = mode == "music" ? window.music : window.video;
            int[] order = {3, 0, 2, 4, 5, 0, 1, 3, 0};
            order += 0;
            foreach (int index in order) {
                int previous_requests = requests;
                bool leaving_following = pane.destination == "following" && (index == 1 || index == 2);
                if (leaving_following) pane.library_pane.local_search.text = "Creator filter";
                // GTK's rapid-click path can select without activating.
                rows.select_row (rows.get_row_at_index (index));
                assert ((index == 5 ? window.visible_page : pane.destination) == destinations[index]);
                if (leaving_following) assert (pane.library_pane.local_search.text == "");
                // A normal click also activates; it must not load twice.
                rows.row_activated (rows.get_row_at_index (index));
                assert (rows.get_selected_row () == rows.get_row_at_index (index));
                assert (requests == previous_requests + 1);
                if (index == 5) {
                    yield delay ();
                    var switcher = find_css_widget (window, "offline-switcher", true) as Gtk.StackSwitcher;
                    assert (switcher != null && switcher.stack.visible_child_name == "downloads");
                    var cached = find_button (switcher, "Cached Songs", true);
                    assert (cached != null && cached.grab_focus ());
                    cached.clicked ();
                    yield delay ();
                    assert (window.section == mode && switcher.stack.visible_child_name == "cached");
                    var saved = find_button (switcher, "Downloads", true);
                    assert (saved != null && saved.grab_focus ());
                    saved.clicked ();
                    yield delay ();
                    assert (window.downloads.get_mapped ());
                    yield capture (window, "offline-%s-%s".printf (mode, dark ? "dark" : "light"));
                }
                yield delay (10);
            }
            yield wait_pane (pane); yield delay ();
            assert (pane.destination == "home" && rows.get_selected_row () == rows.get_row_at_index (0));
            rows.get_row_at_index (0).grab_focus ();
            rows.move_cursor (Gtk.MovementStep.DISPLAY_LINES, 1, false, false);
            assert (rows.get_selected_row () == rows.get_row_at_index (1));
            assert (pane.destination == "following");
            yield delay (10);
            window.show_player (); yield delay (10);
            int previous_requests = requests;
            rows.activate_cursor_row ();
            assert (window.visible_page == "browse" && pane.destination == "following");
            assert (requests == previous_requests + 1);
        }
    }
    string playlist_id = "";
    yield library.run ((r) => {
        playlist_id = r.playlists.create ("Fixture pin playlist", "music").id;
        var channel = r.catalog.save_creator ("UCpin", "channel", "Fixture pin channel");
        r.catalog.follow (channel.id);
    });
    window.lookup_action ("section").activate (new Variant.string ("music"));
    rows.select_row (rows.get_row_at_index (4)); yield wait_pane (window.music); yield delay ();
    var card = find_card (window.music, "playlist", playlist_id);
    assert (card != null);
    card.options.popup (); yield delay ();
    assert (find_visible_label (card.options.popover, "Pin to Sidebar") != null);
    card.options.popdown ();
    assert (card.activate_action_variant ("sidebar.pin", new Variant.boolean (true)));
    yield wait_pane (window.music);
    for (int i = 0; i < 100 && find_icon_button (sidebar, "Fixture pin playlist", true) == null; i++) yield delay (10);
    card.options.popup (); yield delay ();
    assert (find_visible_label (card.options.popover, "Unpin from Sidebar") != null);
    card.options.popdown ();
    var pin = find_icon_button (sidebar, "Fixture pin playlist", true);
    assert (pin != null && pin.grab_focus ());
    pin.clicked (); yield wait_pane (window.music); yield delay ();
    assert (window.music.navigation.visible_page.title == "Fixture pin playlist");
    var playlist_actions = find_menu (window.music.navigation.visible_page, "Playlist Actions", true);
    assert (playlist_actions != null);
    playlist_actions.popup (); yield delay ();
    var unpin_playlist = find_button (playlist_actions.popover, "Unpin from Sidebar", true);
    assert (unpin_playlist != null && unpin_playlist.grab_focus ());
    unpin_playlist.clicked (); yield wait_pane (window.music);
    assert (find_icon_button (sidebar, "Fixture pin playlist", true) == null);
    playlist_actions.popup (); yield delay ();
    var repin = find_button (playlist_actions.popover, "Pin to Sidebar", true);
    assert (repin != null);
    repin.clicked (); yield wait_pane (window.music);
    window.lookup_action ("section").activate (new Variant.string ("video"));
    assert (find_icon_button (sidebar, "Fixture pin playlist", true) == null);
    window.video.show_following (); yield wait_pane (window.video); yield delay ();
    var channel_card = find_card (window.video, "channel", "UCpin");
    assert (channel_card != null && channel_card.activate_action_variant ("sidebar.pin", new Variant.boolean (true)));
    for (int i = 0; i < 100 && find_icon_button (sidebar, "Fixture pin channel", true) == null; i++) yield delay (10);
    assert (find_icon_button (sidebar, "Fixture pin channel", true) != null);
    var unpin = find_icon_button (sidebar, "Unpin Fixture pin channel", true);
    assert (unpin != null && unpin.grab_focus ());
    unpin.clicked (); yield wait_pane (window.video);
    for (int i = 0; i < 100 && unpin.get_mapped (); i++) yield delay (10);
    assert (!unpin.get_mapped ());

    string long_title = "A long fixture playlist name for checking the sidebar with a narrow window and many pinned shortcuts";
    yield library.run ((r) => {
        for (int i = 0; i < 8; i++) {
            var extra = r.playlists.create (i == 7 ? long_title : "Pinned playlist %d".printf (i), "music");
            r.state.set_sidebar_pin ("music", "playlist", extra.id, true);
        }
    });
    service.changed ();
    window.set_default_size (460, 560);
    window.lookup_action ("section").activate (new Variant.string ("music"));
    var split = find_type (window, typeof (Adw.NavigationSplitView)) as Adw.NavigationSplitView;
    for (int i = 0; i < 100 && !split.collapsed; i++) yield delay (10);
    assert (split.collapsed);
    if (split.show_content) window.lookup_action ("navigation").activate (null);
    for (int i = 0; i < 100 && find_icon_button (sidebar, long_title, true) == null; i++) yield delay (10);
    yield delay ();
    var long_pin = find_icon_button (sidebar, long_title, true);
    assert (long_pin != null && long_pin.grab_focus ());
    yield delay ();
    assert (window.get_focus () == long_pin);
    var long_label = find_visible_label (long_pin, long_title);
    assert (long_label != null && long_label.get_layout ().is_ellipsized ());
    assert_inside_window (long_pin, window);
    var unpin_long = find_icon_button (sidebar, "Unpin " + long_title, true);
    assert (unpin_long != null && unpin_long.grab_focus ());
    assert_inside_window (unpin_long, window);
    long_pin.clicked (); yield wait_pane (window.music); yield delay ();
    assert (split.show_content && window.music.navigation.visible_page.title == long_title);
    yield window.prepare_close (); window.destroy (); yield service.downloads.close (); yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void exercise_navigation_and_music_layout (Adw.Application app) throws Error {
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    seed_artwork ();
    string directory = DirUtils.make_tmp ("anthology-navigation-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); var backend = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, backend); yield c.restore (); yield c.configure_music_preload (0);
    var service = new LibraryService (library, provider);
    var window = new Anthology.Window (app, c, provider, new Gtk.DrawingArea (), service);
    window.set_default_size (1240, 820); window.resizable = false;
    window.present (); yield delay ();
    yield capture (window, "navigation-initial");
    var navigation = find_css_widget (window, "navigation-pane", true);
    assert (navigation != null);
    assert (!window.sidebar_hidden && navigation.get_width () >= 200);
    assert (find_icon_button (window, "Hide Sidebar", true) != null);
    var video_mode = find_icon_button (navigation, "Video", true) as Gtk.ToggleButton;
    var music_mode = find_icon_button (navigation, "Music", true) as Gtk.ToggleButton;
    assert (video_mode != null && music_mode != null && video_mode.active && !music_mode.active);
    var mode_switch = video_mode.get_parent () as Gtk.Box;
    assert (mode_switch == music_mode.get_parent () && mode_switch.orientation == Gtk.Orientation.HORIZONTAL);

    window.show_player (); yield delay ();
    assert (window.visible_page == "player" && !navigation.get_mapped ());
    var watch = find_type (window, typeof (PlayerPane));
    assert (watch.get_width () >= window.get_width () - 2);
    var show_sidebar = find_icon_button (window, "Show Sidebar", true);
    assert (show_sidebar != null); show_sidebar.clicked (); yield delay ();
    assert (window.visible_page == "player" && navigation.get_mapped () && navigation.get_width () >= 200);
    var hide_sidebar = find_icon_button (window, "Hide Sidebar", true);
    assert (hide_sidebar != null); hide_sidebar.clicked (); yield delay ();
    assert (!navigation.get_mapped ());
    yield capture (window, "watch-sidebar-hidden");
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.visible_page == "browse" && navigation.get_mapped () && !window.sidebar_hidden);

    assert (video_mode.grab_focus ());
    window.lookup_action ("navigation").activate (null); yield delay ();
    assert (!navigation.get_mapped () && window.sidebar_hidden);
    assert (window.video.get_width () >= window.get_width () - 2);
    assert (window.get_focus () == find_icon_button (window, "Show Sidebar", true));
    assert (find_main_menu (window) != null);
    window.show_player (); yield delay ();
    assert (!navigation.get_mapped () && window.sidebar_hidden);
    find_icon_button (window, "Show Sidebar", true).clicked (); yield delay ();
    assert (navigation.get_mapped () && window.sidebar_hidden);
    window.show_browser (); yield delay ();
    assert (!navigation.get_mapped () && window.sidebar_hidden);
    window.set_default_size (360, 700); yield delay ();
    window.show_player (); yield delay ();
    assert (!navigation.get_mapped ());
    var show_navigation = find_icon_button (window, "Show Navigation", true);
    assert (show_navigation != null); show_navigation.clicked (); yield delay ();
    assert (window.visible_page == "player" && navigation.get_mapped ());
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.visible_page == "player" && !navigation.get_mapped ());
    window.show_browser ();
    window.set_default_size (1240, 820); yield delay ();
    assert (!navigation.get_mapped () && window.sidebar_hidden);
    find_icon_button (window, "Show Sidebar", true).clicked (); yield delay ();
    assert (navigation.get_mapped () && navigation.get_width () >= 200);
    assert (mode_switch.orientation == Gtk.Orientation.HORIZONTAL);
    yield capture (window, "navigation-expanded-light");
    var first_song = new MediaItem ("aaaaaaaaaaa", "song", "First queue song");
    first_song.artwork_uri = "https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg"; first_song.byline = "Anthology Sessions";
    first_song.creators = {new MediaItem ("UCfixture0", "artist", "Anthology Sessions")};
    var next_song = new MediaItem ("bbbbbbbbbbb", "song", "Next queue song");
    next_song.artwork_uri = "https://i.ytimg.com/vi/fixture-art-1/hqdefault.jpg"; next_song.byline = "Anthology Sessions";
    next_song.creators = first_song.creators;
    yield c.add (first_song, "music", true); yield c.add (next_song, "music");
    find_icon_button (navigation, "Music", true).clicked (); yield delay ();
    window.music.show_library_category (2); yield wait_pane (window.music);
    var music_page = window.music.navigation.visible_page;
    int loads = backend.loads;
    find_icon_button (navigation, "Video", true).clicked (); yield delay ();
    assert (window.section == "video" && c.mode == "music" && backend.loads == loads && !backend.paused);
    find_icon_button (navigation, "Music", true).clicked (); yield delay ();
    assert (window.music.navigation.visible_page == music_page && backend.loads == loads);
    find_icon_button (window, "Hide Sidebar", true).clicked (); yield delay ();
    assert (window.sidebar_hidden && !navigation.get_mapped ());
    var mini_options = find_menu (window, "More Song Options", true);
    assert (mini_options != null);
    yield open_playback_popover (mini_options);
    var like = find_type (mini_options.popover, typeof (MediaLikeButton)) as MediaLikeButton;
    assert (like != null);
    for (int attempt = 0; like.working && attempt < 100; attempt++) yield delay (20);
    assert (like.label == "Like" && !like.active && like.sensitive);
    like.clicked (); while (like.working) yield delay (10);
    assert (like.label == "Unlike" && like.active && (yield service.media_is_liked (first_song, "music")));
    yield capture (mini_options.popover, "playback-menu-text-only");
    mini_options.popdown (); yield delay ();
    yield capture (window, "navigation-hidden-light");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_DARK;
    yield delay (); yield capture (window, "navigation-hidden-dark");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    window.lookup_action ("preferences").activate (null); yield delay ();
    var prefs = find_preferences (window); yield wait_preferences (prefs);
    assert (find_action_row (prefs, "Navigation rail") == null);
    yield capture ((Gtk.Widget) prefs.get_root (), "navigation-preferences");
    prefs.close (); yield delay ();
    find_icon_button (window, "Show Sidebar", true).clicked (); yield delay ();
    assert (!window.sidebar_hidden);
    yield library.run ((r) => { assert (r.state.setting ("navigation_rail") == "false"); });
    find_icon_button (window, "Hide Sidebar", true).clicked (); yield delay ();
    assert (window.sidebar_hidden && !navigation.get_mapped ());
    window.show_player (); yield delay ();
    find_icon_button (window, "Up Next (Ctrl+J)", true).clicked (); yield delay ();
    var queue = find_css_widget (window, "queue-pane", true);
    assert (queue != null);
    var upcoming = find_css_widget (queue, "queue-list", true) as Gtk.ListView;
    assert (upcoming != null && upcoming.model.get_n_items () > 0);
    yield capture (window, "expanded-music-queue-light");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_DARK;
    yield delay (); yield capture (window, "expanded-music-queue-dark");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    upcoming.activate (0); yield wait_playback (c); yield delay ();
    assert (c.current_item.id == "bbbbbbbbbbb" && !backend.paused);
    assert (find_action_row (queue, "Previously played") == null);
    var options = find_menu (window, "Song Options", true); assert (options != null);
    yield open_playback_popover (options);
    var title = find_icon_button (options.popover, "View Media Details", true); assert (title != null);
    title.clicked (); yield wait_pane (window.music); yield delay ();
    assert (window.visible_page == "browse" && window.music.destination == "detail");
    window.resizable = false; window.set_default_size (360, 700); yield delay ();
    window.lookup_action ("navigation").activate (null); yield delay ();
    assert (navigation.get_mapped () && navigation.get_width () >= window.get_width () - 18);
    yield capture (window, "navigation-full-page-360");
    window.lookup_action ("back").activate (null); yield delay ();
    assert (!navigation.get_mapped ());
    window.lookup_action ("navigation").activate (null); yield delay ();
    var destination_rows = find_css_widget (navigation, "navigation-destinations") as Gtk.ListBox;
    destination_rows.row_activated (destination_rows.get_row_at_index (1)); yield wait_pane (window.music); yield delay ();
    assert (!navigation.get_mapped () && window.music.destination == "following");
    assert (!window.music.search.get_mapped ());
    window.lookup_action ("navigation").activate (null); yield delay ();
    var video_button = find_icon_button (navigation, "Video", true);
    assert (video_button != null); video_button.clicked (); yield delay ();
    assert (window.section == "video" && backend.loads == loads + 1 && !backend.paused);
    window.show_player (); yield delay ();
    var up_next = find_icon_button (window, "Up Next (Ctrl+J)", true);
    assert (up_next != null); up_next.clicked (); yield delay ();
    assert (window.visible_page == "queue");
    assert_inside_window (queue, window);
    yield capture (window, "expanded-music-queue-360");
    window.lookup_action ("back").activate (null); yield delay ();
    foreach (int width in new int[] {1240, 360}) {
        window.set_default_size (width, 700); yield wait_fullscreen (window, false, width);
        window.lookup_action ("fullscreen").activate (null); yield wait_fullscreen (window, true);
        var split = find_type (window, typeof (Adw.NavigationSplitView)) as Adw.NavigationSplitView;
        var queue_split = find_type (window, typeof (Adw.OverlaySplitView)) as Adw.OverlaySplitView;
        assert (split != null && !split.sidebar.visible && !split.content.can_pop);
        assert (!queue_split.enable_show_gesture && !queue_split.enable_hide_gesture);
        window.lookup_action ("leave-fullscreen").activate (null); yield wait_fullscreen (window, false, width);
        assert (split.sidebar.visible == (width == 360) && split.content.can_pop);
        assert (queue_split.collapsed == (width == 360));
    }
    yield window.prepare_close (); window.destroy (); yield c.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private Adw.MessageDialog? find_message_dialog (string heading) {
    var windows = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        var dialog = windows.get_item (i) as Adw.MessageDialog;
        if (dialog != null && dialog.visible && dialog.heading == heading) return dialog;
    }
    return null;
}

private async void exercise_user_flows (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-user-flows-XXXXXX");
    var library = yield Storage.Library.open (Path.build_filename (directory, "library.sqlite3"));
    var provider = new UserFlowProvider ();
    var backend = new FakePlayer ();
    var service = new LibraryService (library, provider);
    var downloads = new DownloadManager (library, new FakeDownloader ());
    yield downloads.start (); service.downloads = downloads;
    var coordinator = new PlaybackCoordinator (library, provider, backend);
    yield coordinator.restore ();
    coordinator.recommendations = new RecommendationService (library, provider);
    var window = new Anthology.Window (app, coordinator, provider, new Gtk.DrawingArea (), service);
    window.resizable = false; window.present (); yield delay ();

    // Saving from the very first search must work before Library is ever opened.
    window.video.search.text = "Fixture"; yield window.video.find (); yield delay ();
    var search_page = window.video.navigation.visible_page;
    var categories = find_css_widget (window.video, "search-categories", true) as Gtk.DropDown;
    assert (categories != null && categories.grab_focus ());
    assert (categories.model.get_n_items () == 4 && categories.selected == 0);
    assert (((Gtk.StringList) categories.model).get_string (3) == "Playlists");
    assert (window.video.library_pane.get_root () == null);
    var card = find_card (search_page, "song");
    assert (card != null && card.activate_action ("library.save", null));
    yield wait_pane (window.video); yield delay ();
    var chooser = find_message_dialog ("Add to Playlist");
    assert (chooser != null && chooser.transient_for == window);
    find_button (chooser, "New Playlist…").clicked (); yield delay ();
    var name_dialog = find_message_dialog ("New Playlist");
    assert (name_dialog != null && name_dialog.transient_for == window);
    var input = name_dialog.extra_child as Gtk.Entry;
    input.text = "   "; assert (!name_dialog.get_response_enabled ("save"));
    input.text = "First playlist";
    yield capture (name_dialog, "first-playlist-dialog");
    name_dialog.response ("save"); name_dialog.close (); yield wait_pane (window.video); yield delay ();
    Storage.Playlist? playlist = null;
    yield library.run ((r) => {
        playlist = r.playlists.list ("video")[0];
        assert (playlist.title == "First playlist" && r.playlists.entries (playlist.id).length == 1);
    });
    assert (window.video.navigation.visible_page == search_page && has_toast (window, "Added to playlist"));
    yield capture (window, "first-playlist-saved");

    assert (card.activate_action ("library.save", null)); yield wait_pane (window.video); yield delay ();
    chooser = find_message_dialog ("Add to Playlist");
    assert (chooser != null && chooser.transient_for == window);
    find_button (chooser, "First playlist").clicked (); yield wait_pane (window.video); yield delay ();
    yield library.run ((r) => { assert (r.playlists.entries (playlist.id).length == 2); });
    assert (has_toast (window, "Added to playlist"));
    yield dismiss_fixture_notifications (window);

    // An error after choosing a now-missing playlist must be visible at the origin.
    assert (card.activate_action ("library.save", null)); yield wait_pane (window.video); yield delay ();
    chooser = find_message_dialog ("Add to Playlist"); assert (chooser != null);
    yield library.run ((r) => { r.playlists.delete_playlist (playlist.id); });
    find_button (chooser, "First playlist").clicked (); yield wait_pane (window.video); yield delay ();
    yield wait_toast (window, "Could not update the library. Try again.");
    assert (window.video.navigation.visible_page == search_page);
    yield dismiss_fixture_notifications (window);
    window.video.show_item (new MediaItem ("PLfixture", "playlist", "Fixture mirror"));
    yield wait_pane (window.video); yield delay ();
    var public_page = window.video.navigation.visible_page;
    find_button (public_page, "Save Playlist").clicked ();
    yield wait_pane (window.video); yield delay ();
    yield wait_toast (window, "Playlist saved. Refreshing…");
    var open_saved = find_button (public_page, "Open Saved Playlist");
    assert (open_saved != null && window.video.navigation.visible_page == public_page);
    open_saved.clicked (); yield wait_pane (window.video); yield delay ();
    var saved_page = window.video.navigation.visible_page;
    assert (saved_page != public_page && find_css_widget (saved_page, "playlist-header", true) != null);
    window.lookup_action ("back").activate (null); yield wait_pane (window.video); yield delay ();
    assert (window.video.navigation.visible_page == public_page && find_button (public_page, "Open Saved Playlist") != null);
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.video.navigation.visible_page == search_page);

    // Choosing a section leaves Downloads, including when it was the player's origin.
    window.lookup_action ("downloads").activate (null);
    assert (window.visible_page == "offline");
    window.lookup_action ("section").activate (new Variant.string ("music")); yield delay ();
    assert (window.visible_page == "browse" && window.section == "music");
    yield coordinator.add (new MediaItem ("bbbbbbbbbbb", "song", "Background song"), "music", true);
    int loads = backend.loads;
    window.lookup_action ("downloads").activate (null); window.show_player (); yield delay ();
    window.lookup_action ("section").activate (new Variant.string ("video")); yield delay ();
    assert (window.visible_page == "browse" && window.section == "video");
    assert (window.video.navigation.visible_page == search_page);
    assert (coordinator.mode == "music" && backend.loads == loads && !backend.paused);
    window.lookup_action ("downloads").activate (null);
    var navigation = find_css_widget (window, "navigation-pane", true);
    assert (navigation != null); find_button (navigation, "Video").clicked (); yield delay ();
    assert (window.visible_page == "browse" && window.section == "video");
    window.set_default_size (360, 700); yield delay ();
    window.lookup_action ("downloads").activate (null);
    window.lookup_action ("section").activate (new Variant.string ("music")); yield delay ();
    assert (window.visible_page == "browse" && window.section == "music");
    assert_inside_window (window.music.navigation, window);
    window.lookup_action ("downloads").activate (null);
    window.lookup_action ("navigation").activate (null); yield delay ();
    var music_mode = find_icon_button (navigation, "Music", true);
    assert (music_mode != null); music_mode.clicked (); yield delay ();
    assert (window.visible_page == "browse" && window.section == "music");
    yield capture (window, "section-from-downloads-360");

    // Header searches and section shortcuts return from narrow navigation.
    var split = find_type (window, typeof (Adw.NavigationSplitView)) as Adw.NavigationSplitView;
    window.lookup_action ("navigation").activate (null); yield delay ();
    assert (!split.show_content);
    window.lookup_action ("section").activate (new Variant.string ("video")); yield delay ();
    assert (split.show_content && window.video.get_mapped ());
    window.lookup_action ("navigation").activate (null); yield delay ();
    window.video.search.text = "Header search"; yield window.video.find (); yield delay ();
    assert (split.show_content && window.video.state_name == "results" && window.video.get_mapped ());

    // Leaving a fullscreen player restores browsing controls and keeps audio playing.
    foreach (int width in new int[] {1240, 360}) {
        window.set_default_size (width, 700); yield delay ();
        window.lookup_action ("fullscreen").activate (null); yield delay ();
        assert (window.fullscreened);
        window.lookup_action ("section").activate (new Variant.string ("music")); yield delay ();
        assert (!window.fullscreened && window.visible_page == "browse" && window.music.get_mapped ());
        assert (find_main_menu (window).get_mapped ());
        window.lookup_action ("fullscreen").activate (null); yield delay ();
        window.lookup_action ("downloads").activate (null); yield delay ();
        assert (!window.fullscreened && window.visible_page == "offline" && window.downloads.get_mapped ());
        assert (find_main_menu (window).get_mapped () && backend.loads == loads && !backend.paused);
    }

    // A cancelled replacement search cannot expose the previous query's cards or cursor.
    window.focus_search ();
    provider.paginated = true;
    window.music.search.text = "First query"; yield window.music.find (); yield delay ();
    provider.hold_search = true;
    window.music.search.text = "Replacement query"; window.music.find.begin ();
    while (!provider.waiting_search) yield delay (10);
    window.focus_search (); yield delay ();
    assert (window.music.state_name == "loading");
    var canceled_search = window.music.navigation.visible_page;
    window.music.show_home ();
    provider.hold_search = false; yield wait_pane (window.music); yield delay ();
    window.focus_search (); yield delay ();
    assert (window.music.state_name == "home" && window.music.search.get_mapped () && !canceled_search.get_mapped ());
    window.music.navigation.push (canceled_search); yield delay ();
    var stale_card = find_card (canceled_search);
    assert (window.music.state_name == "status" && (stale_card == null || !stale_card.get_mapped ()));
    assert (has_label (window.music, "Search Canceled"));
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = scheme;
        foreach (int width in new int[] {1240, 360}) {
            window.set_default_size (width, 700); yield delay ();
            var retry_search = find_button (window.music, "Try Again", true);
            assert (retry_search != null && retry_search.grab_focus ()); assert_inside_window (retry_search, window);
            assert_inside_window (window.music.search, window);
            yield capture (window, "search-cancelled-%d-%s".printf (width, scheme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
        }
    }
    provider.paginated = false;
    find_button (window.music, "Try Again", true).clicked (); yield wait_pane (window.music); yield delay ();
    assert (window.music.state_name == "results" && provider.last_search == "Replacement query");
    assert (provider.last_cursor == null);
    yield capture (window, "search-recovered-360");

    // Repeating a completed search from Home immediately reveals the retained cards.
    window.music.show_home (); yield wait_pane (window.music);
    provider.hold_search = true; window.music.find.begin ();
    while (!provider.waiting_search) yield delay (10);
    assert (window.music.state_name == "results");
    provider.hold_search = false; yield wait_pane (window.music);

    yield window.prepare_close (); window.destroy ();
    yield service.close (); yield downloads.close (); yield coordinator.close (); yield library.close ();
    foreach (string name in new string[] {"library.sqlite3", "library.sqlite3-wal", "library.sqlite3-shm"})
        FileUtils.unlink (Path.build_filename (directory, name));
    DirUtils.remove (directory);
}

private uint count_media (Gtk.Widget widget, string id) {
    uint count = widget is MediaCard && ((MediaCard) widget).item.id == id ? 1 : 0;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) count += count_media (child, id);
    return count;
}

private PageHeading? find_page_heading (Gtk.Widget widget) {
    if (widget is PageHeading) return widget as PageHeading;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_page_heading (child); if (found != null) return found;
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

private void assert_detail_actions (Gtk.Widget page, Gtk.Widget window, bool wide) {
    var heading = find_page_heading (page);
    assert (heading != null && heading.get_mapped ());
    assert_inside_window (heading, window);
    Graphene.Rect title; assert (heading.heading.compute_bounds (window, out title));
    var header = find_css_widget (page, "detail-header");
    var info = find_css_widget (header, "detail-info");
    if (info != null) {
        var artwork = find_css_widget (header, "detail-artwork");
        Graphene.Rect cover; assert (artwork.compute_bounds (window, out cover));
        if (wide) {
            assert ((title.origin.x - cover.origin.x - cover.size.width - 24).abs () <= 2);
            assert ((title.origin.y - cover.origin.y).abs () <= 2);
        } else {
            assert (title.origin.y >= cover.origin.y + cover.size.height);
            assert ((title.origin.x - cover.origin.x).abs () <= 2);
        }
    }
    foreach (string name in new string[] {"Play", "Shuffle", "Add to Queue", "Start Radio"}) {
        var button = find_button (info ?? heading, name);
        if (button == null) continue;
        assert_inside_window (button, window);
        Graphene.Rect bounds; assert (button.compute_bounds (window, out bounds));
        if (info != null) {
            assert (bounds.origin.y >= title.origin.y + title.size.height && bounds.origin.x >= title.origin.x - 1);
        } else if (wide) {
            assert (bounds.origin.x > window.get_width () / 2);
            assert (bounds.origin.y < title.origin.y + title.size.height && bounds.origin.y + bounds.size.height > title.origin.y);
        }
        if (button.sensitive) assert (button.grab_focus ());
    }
}

private async void exercise_music_details (Adw.Application app) throws Error {
    seed_artwork ();
    string directory = DirUtils.make_tmp ("anthology-music-details-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new MusicDetailsProvider (); var backend = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, backend); yield c.restore (); yield c.configure_music_preload (0);
    var service = new LibraryService (library, provider);
    var window = new Anthology.Window (app, c, provider, new Gtk.DrawingArea (), service);
    window.resizable = false; window.set_default_size (1600, 900); window.present ();
    window.lookup_action ("section").activate (new Variant.string ("music"));
    var artist = new MediaItem ("UCfixture", "artist", "Anthology Sessions");
    window.music.show_item (artist); yield wait_pane (window.music); yield delay ();
    var page = window.music.navigation.visible_page;
    assert (has_label (page, "125K monthly listeners") && has_label (page, "Popular Songs"));
    assert (has_label (page, "Albums") && has_label (page, "Singles & EPs") && has_label (page, "Similar Artists"));
    assert (find_css_widget (page, "creator-carousel") != null && has_label (page, "2026"));
    assert_detail_actions (page, window, true);
    var expand = find_button (page, "Show More"); assert (expand != null && expand.visible);
    var biography = find_css_widget (page, "detail-description") as Gtk.Label;
    assert (biography != null && !biography.has_css_class ("dim-label"));
    assert (find_visible_label (page, "125K monthly listeners").has_css_class ("dim-label"));
    assert (biography.get_text ().contains ("<public>") && biography.label.contains ("href=\"https://example.com/artist?a=1&amp;b=2\""));
    assert (!biography.label.contains ("https://example.com/license"));
    expand.clicked ();
    assert (expand.label == "Show Less" && biography.label.contains ("href=\"https://example.com/license\""));
    expand.clicked ();
    find_button (page, "Play").clicked (); yield wait_playback (c);
    assert (c.music.tracks.length == 3 && c.current_item.id == "00000000000");
    find_button (page, "Shuffle").clicked (); yield wait_playback (c);
    assert (c.music.tracks.length == 3 && c.music.shuffle);
    find_button (page, "Start Radio").clicked (); yield wait_playback (c);
    assert (c.radio_seed != null && c.radio_seed.id == "00000000000"); c.stop_radio ();
    find_button (page, "Play").clicked (); yield wait_playback (c);
    window.show_browser (); yield delay ();
    yield capture (window, "artist-details-wide-light");
    find_icon_button (page, "Show More Songs").clicked (); yield wait_pane (window.music); yield delay ();
    assert (provider.last_operation == "music_playlist" && window.music.navigation.visible_page != page);
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.music.navigation.visible_page == page);
    var album = new MediaItem ("MPREfixture", "album", "Fixture album");
    window.music.show_item (album); yield wait_pane (window.music); yield delay ();
    page = window.music.navigation.visible_page;
    assert (has_label (page, "2026 · 3 tracks · 6:18"));
    assert (has_label (page, "Anthology Sessions, Guest without link"));
    assert_detail_actions (page, window, true);
    int before = c.music.tracks.length;
    find_button (page, "Add to Queue").clicked (); yield wait_playback (c);
    assert (c.music.tracks.length == before + 3);
    yield capture (window, "album-details-wide-light");
    foreach (bool loop in new bool[] {false, true}) {
        provider.incomplete_album = !loop; provider.looping_album = loop;
        window.music.show_item (album); yield wait_pane (window.music); yield delay ();
        var unsafe_page = window.music.navigation.visible_page;
        int saved_queue = c.music.tracks.length, saved_loads = backend.loads;
        find_button (unsafe_page, "Add to Queue").clicked (); yield wait_pane (window.music); yield delay ();
        assert (c.music.tracks.length == saved_queue && backend.loads == saved_loads);
        find_button (unsafe_page, "Play").clicked (); yield wait_pane (window.music); yield delay ();
        assert (c.music.tracks.length == saved_queue && backend.loads == saved_loads);
    }
    provider.incomplete_album = provider.looping_album = false;
    provider.delayed_album = true;
    window.music.show_item (album); yield wait_pane (window.music);
    page = window.music.navigation.visible_page;
    int retained_count = c.music.tracks.length, retained_loads = backend.loads;
    find_button (page, "Play").clicked ();
    assert (provider.waiting_album);
    window.lookup_action ("back").activate (null); yield wait_pane (window.music);
    assert (provider.cancelled_album && c.music.tracks.length == retained_count && backend.loads == retained_loads);
    provider.delayed_album = false;
    var song = new MediaItem ("sssssssssss", "song", "Fixture detail song");
    window.music.show_item (song); yield wait_pane (window.music); yield delay ();
    page = window.music.navigation.visible_page;
    assert (count_media (page, song.id) == 0);
    assert (has_label (page, "2026 · 2:06") && find_button (page, "Fixture album") != null);
    assert (find_button (page, "Anthology Sessions") == null);
    assert_detail_actions (page, window, true);
    yield capture (window, "song-details-wide-light");
    find_button (page, "Fixture album").clicked (); yield wait_pane (window.music); yield delay ();
    assert (provider.last_operation == "album");
    var single = new MediaItem ("MPREsingle", "album", "Fixture single");
    var ep = new MediaItem ("MPREep", "album", "Fixture EP");
    var playlist = new MediaItem ("PLcommunity", "playlist", "Fixture community playlist");
    foreach (var item in new MediaItem[] {artist, album, single, ep, playlist, song}) {
        foreach (int width in new int[] {1600, 360}) {
            window.set_default_size (width, 900); yield delay ();
            window.music.show_item (item); yield wait_pane (window.music); yield delay ();
            page = window.music.navigation.visible_page;
            assert_detail_actions (page, window, width > 1000);
            if (item == single) assert (has_label (page, "Single · 2026 · 1 track · 2:06"));
            if (item == ep) assert (has_label (page, "EP · 2026 · 3 tracks · 6:18"));
            if (item == playlist) {
                var credits = find_visible_label (page, "Fixture curator · 3 tracks");
                assert (credits != null && credits.wrap);
                assert (has_label (page, "A short community playlist description."));
                var save = find_button (page, "Save Playlist");
                assert (save != null && save.get_mapped ());
                assert_inside_window (save, window);
                Graphene.Rect action_bounds, save_bounds;
                var paired_action = find_button (page, width > 1000 ? "Play" : "Add to Queue");
                assert (paired_action.compute_bounds (window, out action_bounds));
                assert (save.compute_bounds (window, out save_bounds));
                assert ((action_bounds.origin.y - save_bounds.origin.y).abs () <= 1);
            }
            foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
                Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
                string kind = item == single ? "single" : item == ep ? "ep" : item.kind;
                yield capture (window, "%s-details-%d-%s".printf (kind, width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
            }
        }
    }
    window.set_default_size (1600, 900); yield delay ();
    window.lookup_action ("section").activate (new Variant.string ("video"));
    window.video.show_item (new MediaItem ("UCfixture", "channel", "Anthology Studio"));
    yield wait_pane (window.video); yield delay ();
    page = window.video.navigation.visible_page;
    assert (has_label (page, "@anthology-fixture · 125K subscribers · 42 videos"));
    var channel_controls = find_type (page, typeof (ChannelControls)); assert (channel_controls != null);
    var subscription = find_button (find_page_heading (page), "Subscribe"); assert (subscription != null);
    Graphene.Rect subscription_bounds; assert (subscription.compute_bounds (window, out subscription_bounds));
    assert (subscription_bounds.origin.x > window.get_width () / 2);
    find_button (channel_controls, "Live").clicked (); yield wait_pane (window.video); yield delay ();
    assert (provider.channel_tab == "live" && provider.channel_sort == "newest");
    var sorting = find_type (channel_controls, typeof (Gtk.DropDown)) as Gtk.DropDown; assert (sorting != null);
    sorting.selected = 1; yield wait_pane (window.video); yield delay ();
    assert (provider.channel_tab == "live" && provider.channel_sort == "popular");
    find_button (channel_controls, "Playlists").clicked (); yield wait_pane (window.video); yield delay ();
    assert (provider.channel_tab == "playlists" && find_card (page, "playlist") != null);
    find_button (channel_controls, "Videos").clicked (); yield wait_pane (window.video); yield delay ();
    foreach (int width in new int[] {1600, 360}) {
        window.set_default_size (width, 900); yield delay ();
        assert_inside_window (channel_controls, window);
        assert_inside_window (find_button (channel_controls, "Playlists"), window);
        assert_inside_window (sorting, window);
        foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
            yield capture (window, "channel-details-%d-%s".printf (width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
        }
    }
    window.lookup_action ("section").activate (new Variant.string ("music"));
    window.music.show_library_category (4); yield wait_pane (window.music); yield delay ();
    foreach (int width in new int[] {1600, 360}) {
        window.set_default_size (width, 900); yield delay ();
        var cached_page = window.music.navigation.visible_page;
        assert (!find_button (cached_page, "Play").get_mapped () && !find_button (cached_page, "Shuffle").get_mapped ());
        assert_inside_window (find_button (cached_page, "Find Music"), window);
        assert (has_label (window.music.navigation.visible_page, "Cached Songs"));
        yield capture (window, "cached-header-%d".printf (width));
    }
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    yield window.prepare_close (); window.destroy (); yield service.close (); yield c.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}



private class WatchLayoutProvider : FakeProvider {
    public int related_calls;
    public bool fail_more;

    public override async Json.Object request_page (string mode, string operation, string value,
                                                   Json.Object? options = null, Cancellable? cancel = null) throws Error {
        if (mode != "video" || operation != "related") return yield base.request_page (mode, operation, value, options, cancel);
        related_calls++;
        bool more = options != null && options.has_member ("continuation");
        if (more && fail_more) throw new HelperError.NETWORK ("Fixture suggestions unavailable");
        var result = new Json.Object ();
        var items = new Json.Array ();
        for (int i = more ? 16 : 0; i < (more ? 20 : 16); i++) {
            var item = new Json.Object ();
            item.set_string_member ("id", "%011d".printf (i));
            item.set_string_member ("kind", "video");
            item.set_string_member ("title", "A suggested fixture video with a title that wraps %d".printf (i + 1));
            item.set_string_member ("artwork_uri", "https://i.ytimg.com/vi/fixture-art-%d/hqdefault.jpg".printf (i % 3));
            item.set_string_member ("byline", "Anthology Studio");
            item.set_string_member ("view_count_text", "125K views");
            item.set_string_member ("published_text", "2 days ago");
            item.set_boolean_member ("is_live", false);
            item.set_string_member ("shorts_status", "unknown");
            item.set_int_member ("duration_seconds", 125);
            var creators = new Json.Array ();
            var creator = new Json.Object ();
            creator.set_string_member ("id", "UCfixture"); creator.set_string_member ("name", "Anthology Studio");
            creator.set_string_member ("artwork_uri", "https://i.ytimg.com/vi/fixture-art-1/hqdefault.jpg");
            creators.add_object_element (creator); item.set_array_member ("creators", creators);
            items.add_object_element (item);
        }
        result.set_array_member ("items", items);
        if (more) result.set_null_member ("continuation");
        else result.set_string_member ("continuation", "fixture-more");
        result.set_boolean_member ("complete", more);
        return result;
    }
}

private async void exercise_video_layout (Adw.Application app) throws Error {
    seed_artwork ();
    string directory = DirUtils.make_tmp ("anthology-watch-layout-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new WatchLayoutProvider ();
    var backend = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, backend);
    yield c.restore ();
    var surface = new Gtk.DrawingArea ();
    var service = new LibraryService (library, provider);
    var window = new Anthology.Window (app, c, provider, surface, service);
    window.resizable = false; window.set_default_size (1600, 900); window.present ();
    var item = new MediaItem ("aaaaaaaaaaa", "video", "A fixture video for the adaptive watch page");
    item.byline = "Anthology Studio";
    item.artwork_uri = "https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg";
    item.duration = 125;
    item.description = "A short public fixture description. Suggestions move beside the player when there is room.";
    yield c.add (item, "video", true);
    MediaItem[] queued_videos = {};
    for (int i = 1; i <= 20; i++) {
        var queued_item = new MediaItem ("%011d".printf (i), "video", "Queued fixture video %d".printf (i));
        queued_item.artwork_uri = "https://i.ytimg.com/vi/fixture-art-%d/hqdefault.jpg".printf (i % 3);
        queued_item.byline = "Anthology Studio"; queued_item.duration = 125;
        queued_videos += queued_item;
    }
    yield c.add_collection (queued_videos, "video");
    window.show_player (); yield delay ();
    var pane = find_css_widget (window, "player-pane") as PlayerPane;
    var layout = find_css_widget (pane, "watch-layout") as Gtk.Box;
    var related = find_css_widget (pane, "watch-suggestions", true);
    var collection = find_type (related, typeof (VirtualRelatedView)) as VirtualRelatedView;
    assert (collection != null && collection.count == 16 && provider.related_calls == 1);
    assert (layout.orientation == Gtk.Orientation.HORIZONTAL);
    Graphene.Rect video_bounds, related_bounds;
    assert (surface.compute_bounds (pane, out video_bounds));
    assert (related.compute_bounds (pane, out related_bounds));
    assert (related_bounds.origin.x >= video_bounds.origin.x + video_bounds.size.width);
    var watch_description = find_css_widget (pane, "video-description", true);
    var watch_menu = find_menu (pane, "More Media Actions", true);
    Graphene.Rect description_bounds, menu_bounds;
    assert (watch_description != null && watch_menu != null);
    assert (watch_description.compute_bounds (pane, out description_bounds));
    assert (watch_menu.compute_bounds (pane, out menu_bounds));
    assert ((description_bounds.origin.x - video_bounds.origin.x).abs () <= 1);
    assert ((menu_bounds.origin.x + menu_bounds.size.width - video_bounds.origin.x - video_bounds.size.width).abs () <= 1);
    var video_queue = find_css_widget (pane, "video-queue", true);
    var queue_scroll = find_css_widget (pane, "video-queue-scroll", true) as Gtk.ScrolledWindow;
    assert (video_queue != null && queue_scroll != null);
    var comments = find_css_widget (pane, "watch-comments", true);
    assert (comments != null && comments.get_prev_sibling () is WatchTimeline);
    assert (find_css_widget (pane, "video-up-next", true) == null);
    assert (find_visible_label (video_queue, "Autoplay") != null);
    assert (find_visible_label (pane, "Queued videos play first") == null);
    var queue_thumbnail = find_css_widget (video_queue, "artwork", true);
    assert (queue_thumbnail != null && queue_thumbnail.get_width () == 112);
    assert ((queue_thumbnail.get_height () - queue_thumbnail.get_width () * 9 / 16).abs () <= 1);
    Graphene.Rect queue_bounds;
    assert (video_queue.compute_bounds (pane, out queue_bounds));
    var suggestion_heading = find_visible_label (related, "Suggestions");
    Graphene.Rect heading_bounds;
    assert (suggestion_heading != null);
    assert (suggestion_heading.compute_bounds (pane, out heading_bounds));
    assert ((queue_bounds.origin.x - heading_bounds.origin.x).abs () <= 1);
    assert ((queue_bounds.origin.x + queue_bounds.size.width - heading_bounds.origin.x - heading_bounds.size.width).abs () <= 1);
    assert ((queue_bounds.origin.y - video_bounds.origin.y).abs () <= 1);
    assert (related_bounds.origin.y >= queue_bounds.origin.y + queue_bounds.size.height);
    assert (queue_scroll.get_height () <= 320 && queue_scroll.vadjustment.upper > queue_scroll.vadjustment.page_size);
    assert (queue_scroll.get_vscrollbar ().get_mapped ());
    assert (find_css_widget (related, "video-suggestion-row", true) != null);
    var thumbnail = find_css_widget (related, "artwork", true);
    assert (thumbnail.get_width () > 144 && (thumbnail.get_height () - thumbnail.get_width () * 9 / 16).abs () <= 1);
    int initial_thumbnail_width = thumbnail.get_width ();
    int initial_video_width = surface.get_width ();
    assert ((video_bounds.origin.x + heading_bounds.origin.x + heading_bounds.size.width - pane.get_width ()).abs () <= 1);
    int loads = backend.loads;
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
        yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "watch-wide-light" : "watch-wide-dark");
    }
    var show_sidebar = find_icon_button (window, "Show Sidebar", true);
    assert (show_sidebar != null && show_sidebar.grab_focus ());
    show_sidebar.clicked (); yield delay ();
    assert (layout.orientation == Gtk.Orientation.HORIZONTAL && layout.margin_start == layout.margin_end);
    var hide_sidebar = find_icon_button (window, "Hide Sidebar", true);
    assert (hide_sidebar != null && hide_sidebar.has_focus);
    hide_sidebar.clicked (); yield delay ();
    assert (surface.compute_bounds (pane, out video_bounds));
    assert (suggestion_heading.compute_bounds (pane, out heading_bounds));
    assert ((video_bounds.origin.x + heading_bounds.origin.x + heading_bounds.size.width - pane.get_width ()).abs () <= 1);
    foreach (int width in new int[] {1100, 360, 1600, 2560}) {
        window.set_default_size (width, width == 2560 ? 1200 : 900); yield delay ();
        assert (video_queue.compute_bounds (pane, out queue_bounds));
        assert (suggestion_heading.compute_bounds (pane, out heading_bounds));
        assert ((queue_bounds.origin.x - heading_bounds.origin.x).abs () <= 1);
        assert ((queue_bounds.origin.x + queue_bounds.size.width - heading_bounds.origin.x - heading_bounds.size.width).abs () <= 1);
        assert (layout.orientation == (width >= 1600 ? Gtk.Orientation.HORIZONTAL : Gtk.Orientation.VERTICAL));
        assert (collection.count == 16 && provider.related_calls == 1 && backend.loads == loads);
        if (width < 1600) {
            assert (surface.compute_bounds (pane, out video_bounds));
            assert (related.compute_bounds (pane, out related_bounds));
            assert (related_bounds.origin.y > video_bounds.origin.y + video_bounds.size.height);
            assert (find_css_widget (related, "video-suggestion-row", true) != null);
            Graphene.Rect comment_bounds;
            assert (comments.compute_bounds (pane, out comment_bounds));
            assert (comment_bounds.origin.y + comment_bounds.size.height <= queue_bounds.origin.y + 1);
            if (width == 1100) {
                var video_group = collection.get_first_child ();
                int visible_rows = 0;
                for (var row = video_group.get_first_child (); row != null; row = row.get_next_sibling ()) {
                    var art = find_css_widget (row, "artwork", true);
                    if (art == null) continue;
                    assert (row.get_height () <= art.get_height () + 20);
                    visible_rows++;
                }
                assert (visible_rows >= 2);
            }
        }
        if (width == 2560) {
            assert (surface.compute_bounds (pane, out video_bounds));
            assert (related.compute_bounds (pane, out related_bounds));
            thumbnail = find_css_widget (related, "artwork", true);
            assert (surface.get_width () > initial_video_width + 300);
            assert (thumbnail.get_width () > initial_thumbnail_width + 40);
            assert ((video_bounds.origin.x + heading_bounds.origin.x + heading_bounds.size.width - pane.get_width ()).abs () <= 1);
            foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
                Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
                yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "watch-full-width-light" : "watch-full-width-dark");
            }
        }
        var viewport = mapped_scroll (pane);
        if (width == 2560 && surface.get_height () + 18 > viewport.vadjustment.page_size)
            viewport.vadjustment.value = surface.get_height () + 18 - viewport.vadjustment.page_size;
        yield delay ();
        assert_video_control_row (window);
        yield capture (window, "watch-responsive-%d".printf (width));
        viewport.vadjustment.value = 0;
    }
    var theater = find_icon_button (pane, "Theater Mode (T)", true) as Gtk.ToggleButton;
    assert (theater != null && theater.grab_focus ());
    theater.active = true; yield delay ();
    assert (pane.theater_mode && layout.orientation == Gtk.Orientation.VERTICAL && !window.fullscreened);
    assert_window_headers (window);
    var scroll = mapped_scroll (pane);
    assert (surface.get_width () == pane.get_width ());
    assert (surface.get_height () <= scroll.vadjustment.page_size - 48);
    assert (surface.get_height () > 360 && backend.loads == loads);
    assert (related.get_width () >= pane.get_width () - 1);
    var details = find_css_widget (pane, "watch-details", true);
    assert (details != null && details.get_width () >= pane.get_width () - 1);
    assert (surface.compute_bounds (pane, out video_bounds));
    assert (watch_description.compute_bounds (pane, out description_bounds));
    assert (watch_menu.compute_bounds (pane, out menu_bounds));
    assert (description_bounds.origin.x >= video_bounds.origin.x + 24);
    assert ((description_bounds.origin.x + menu_bounds.origin.x + menu_bounds.size.width - pane.get_width ()).abs () <= 1);
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
        yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "watch-theater-light" : "watch-theater-dark");
        scroll.vadjustment.value = int.max (0, surface.get_height () - 80); yield delay ();
        yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "watch-theater-content-light" : "watch-theater-content-dark");
        scroll.vadjustment.value = 0; yield delay ();
    }
    window.video.search.grab_focus ();
    assert (!pane.handle_video_key (Gdk.Key.t, 0) && pane.theater_mode);
    assert (surface.grab_focus ());
    assert (!pane.handle_video_key (Gdk.Key.t, Gdk.ModifierType.CONTROL_MASK));
    assert (pane.handle_video_key (Gdk.Key.t, 0)); yield delay ();
    assert (!pane.theater_mode && !theater.active && layout.orientation == Gtk.Orientation.HORIZONTAL);
    assert (pane.handle_video_key (Gdk.Key.T, 0)); yield delay ();
    assert (pane.theater_mode && theater.active);
    window.lookup_action ("fullscreen").activate (null); yield delay ();
    assert (window.fullscreened && pane.theater_mode && !related.get_mapped () && !theater.get_mapped ());
    assert (!video_queue.get_mapped () && !comments.get_mapped ());
    assert (!pane.handle_video_key (Gdk.Key.t, 0));
    window.lookup_action ("leave-fullscreen").activate (null); yield delay ();
    assert (!window.fullscreened && pane.theater_mode && related.get_mapped ());
    assert (collection.count == 16 && provider.related_calls == 1);
    theater.active = false; theater.active = true; theater.active = false; theater.active = true;
    while (pane.working) yield delay (10);
    bool saved_theater = false;
    yield library.run ((r) => { saved_theater = r.state.setting ("theater_mode") == "true"; });
    assert (saved_theater && backend.loads == loads);
    // A failed next page remains retryable after changing the presentation.
    provider.fail_more = true;
    scroll.vadjustment.value = scroll.vadjustment.upper; yield delay ();
    assert (has_label (related, "Check your connection and try again"));
    theater.active = false; yield delay ();
    var retry = find_button (related, "Try Again");
    assert (retry != null && retry.visible);
    provider.fail_more = false; retry.clicked (); yield delay ();
    assert (collection.count == 20);
    var card = find_card (related, "video");
    assert (card != null && card.has_css_class ("video-suggestion-row"));
    int queued = c.video.tracks.length;
    assert (card.activate_action ("mediacard.enqueue", null)); yield wait_playback (c);
    assert (c.video.tracks.length == queued + 1 && backend.loads == loads);
    assert (card.activate_action ("library.like", null)); yield wait_pane (window.video);
    yield library.run ((r) => { assert (r.catalog.likes ("video").length == 1); });
    scroll.vadjustment.value = 0; yield delay ();
    var queue_list = find_css_widget (video_queue, "queue-list", true) as Gtk.ListView;
    assert (queue_list != null && queue_list.grab_focus ());
    queue_list.activate (5); yield wait_playback (c); yield delay ();
    assert (c.current_item.id == "00000000005" && backend.loads == loads + 1);
    assert (queue_scroll.get_height () <= 320 && queue_scroll.get_vscrollbar ().get_mapped ());
    // Ordinary navigation hides the explicit queue; recommendations and the
    // end-of-video prompt remain independently accessible.
    c.recommendations = new RecommendationService (library, provider);
    yield c.add (item, "video", true);
    for (int i = 0; i < 500 && (c.loading_suggestions || c.busy); i++) yield delay (10);
    yield delay ();
    assert (!video_queue.get_mapped () && c.video.tracks.length == 1 && c.video_suggestion != null);
    assert (collection.visible_count == collection.count - 1);
    var watch_details = find_css_widget (pane, "watch-details", true) as WatchDetails;
    assert (watch_details != null);
    int related_calls = provider.related_calls;
    watch_details.playback = null; assert (collection.visible_count == collection.count);
    watch_details.playback = c; assert (collection.visible_count == collection.count - 1);
    assert (provider.related_calls == related_calls);
    var next_panel = find_css_widget (pane, "video-next-panel", true);
    assert (next_panel != null);
    var suggestion_card = find_card (find_css_widget (next_panel, "video-up-next", true), "video");
    assert (suggestion_card != null && suggestion_card.get_mapped ());
    string suggestion_id = suggestion_card.item.id;
    foreach (string action in new string[] {"watched", "unwatched"}) {
        assert (suggestion_card.activate_action_variant ("mediacard.watch-state", new Variant.string (action)));
        yield wait_playback (c); yield delay ();
        bool watched = action == "watched";
        yield library.run ((r) => { assert (r.activity.watch_state (suggestion_id, "video").completed == watched); });
        assert ((find_visible_label (suggestion_card, "Watched") != null) == watched);
    }
    var next_heading = find_visible_label (next_panel, "Up Next");
    assert (next_heading != null && next_heading.has_css_class ("title-2"));
    // The new preview must receive an allocation before comparing headings.
    yield paint_frame (window);
    assert (next_heading.get_height () == suggestion_heading.get_height ());
    // Both recommendation sections resize in place, including a preview that
    // was created after the initial watch-page allocation.
    foreach (int width in new int[] {1600, 360, 1100, 2560}) {
        window.set_default_size (width, width == 2560 ? 1200 : 900); yield delay ();
        var preview_thumbnail = find_css_widget (next_panel, "artwork", true);
        thumbnail = find_css_widget (related, "artwork", true);
        assert (preview_thumbnail != null && thumbnail != null);
        assert (preview_thumbnail.get_width () == thumbnail.get_width ());
        assert (preview_thumbnail.get_height () == thumbnail.get_height ());
        assert (preview_thumbnail.compute_bounds (pane, out queue_bounds));
        assert (thumbnail.compute_bounds (pane, out related_bounds));
        assert ((queue_bounds.origin.x - related_bounds.origin.x).abs () <= 1);
        var next_card = find_card (next_panel, "video");
        assert (next_card != null && next_card.options.grab_focus ());
        foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
            var viewport = mapped_scroll (pane);
            assert (next_heading.compute_bounds (pane, out heading_bounds));
            viewport.vadjustment.value += heading_bounds.origin.y - 80; yield delay ();
            yield capture (window, "watch-next-%d-%s".printf (width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
        }
    }
    window.set_default_size (1600, 900); yield delay ();
    yield c.set_autoplay ("video", true);
    for (int i = 0; i < 500 && c.loading_suggestions; i++) yield delay (10);
    yield c.advance (true); yield delay ();
    var prompt = find_css_widget (pane, "autoplay-prompt", true);
    assert (prompt != null && c.autoplay_countdown > 0);
    assert (find_button (prompt, "Cancel").grab_focus ());
    assert (find_button (prompt, "Play Now") != null);
    yield capture (window, "watch-autoplay-countdown");
    assert (pane.handle_video_key (Gdk.Key.Escape, 0)); yield delay ();
    assert (!prompt.get_mapped () && !c.loaded && c.autoplay_countdown == 0);
    next_panel = find_css_widget (pane, "video-next-panel", true);
    assert (next_panel != null && has_label (next_panel, "Up Next"));
    yield capture (window, "watch-single-video-up-next");
    theater.active = true;
    yield window.prepare_close (); window.destroy ();
    yield library.run ((r) => { saved_theater = r.state.setting ("theater_mode") == "true"; });
    assert (saved_theater);
    var restored = new Anthology.Window (app, c, provider, new Gtk.DrawingArea (), null, true, saved_theater);
    restored.resizable = false; restored.set_default_size (1600, 900); restored.present (); restored.show_player (); yield delay ();
    var restored_pane = find_css_widget (restored, "player-pane") as PlayerPane;
    assert (restored_pane.theater_mode);
    assert (((Gtk.ToggleButton) find_icon_button (restored_pane, "Theater Mode (T)", true)).active);
    restored.set_default_size (360, 640); yield delay ();
    assert_video_control_row (restored); assert_window_headers (restored);
    yield capture (restored, "watch-theater-360");
    yield restored.prepare_close (); restored.destroy (); yield service.close (); yield c.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void exercise_collaborator_links () throws Error {
    seed_artwork ();
    var parser = new Json.Parser ();
    parser.load_from_data ("""{"id":"aaaaaaaaaaa","kind":"video","title":"A video with a collaborator",
      "is_live":false,"shorts_status":"unknown","duration_seconds":120,
      "artwork_uri":"https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg",
      "byline":"Uploader & Co and Guest <Artist> with Unlinked guest",
      "creators":[{"id":"UCguest","name":"Guest <Artist>"},{"id":"UCuploader","name":"Uploader & Co"}]}""");
    var item = new MediaItem.from_json (parser.get_root ().get_object ());
    var card = new MediaCard (item);
    var host = new Gtk.Window (); host.resizable = false; host.set_default_size (390, 420); host.child = card;
    host.present (); yield delay ();
    var label = find_css_widget (card, "creator-links") as Gtk.Label;
    assert (label != null && label.get_text () == "Uploader & Co");
    assert (label.label.contains (">Uploader &amp; Co</a>"));
    string selected = ""; int plays = 0;
    card.creator_requested.connect ((creator) => { selected = creator.id; assert (creator.kind == "channel"); });
    card.activated.connect (() => { plays++; });
    assert (label.grab_focus ());
    label.activate_link ("creator:0"); assert (selected == "UCuploader" && plays == 0);
    label.activate_link ("creator:1"); assert (selected == "UCuploader" && plays == 0);
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
        yield capture (host, theme == Adw.ColorScheme.FORCE_LIGHT ? "collaborator-links-light" : "collaborator-links-dark");
    }
    foreach (var creator in item.creators) creator.artwork_uri = item.artwork_uri;
    foreach (string section in new string[] {"video", "music"}) {
        var provider = new FakeProvider ();
        var source = new BrowsePane (section, provider);
        var details = new WatchDetails (source, provider, null);
        host.child = details;
        foreach (string kind in new string[] {"video", "live", "song"}) {
            var playing = new MediaItem (item.id, kind, item.title);
            playing.byline = item.byline; playing.creators = item.creators;
            details.set_item (playing);
            for (int attempt = 0; details.working && attempt < 400; attempt++) yield delay (10);
            assert (!details.working); yield delay (100);
            var uploader = find_button (details, "Uploader & Co");
            assert (uploader != null && uploader.get_mapped () && uploader.grab_focus ());
            var guest = find_button (details, "Guest <Artist>");
            assert ((guest != null) == (section == "music" && kind == "song"));
            if (section == "music" && kind == "video") {
                foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
                    Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
                    yield capture (host, theme == Adw.ColorScheme.FORCE_LIGHT ? "watch-primary-channel-light" : "watch-primary-channel-dark");
                }
            }
        }
        details.stop (); source.cancel (); host.child = null;
        details.dispose (); source.dispose ();
    }
    host.destroy ();
}

private class PortraitProvider : MusicDetailsProvider {
    public int requests;
    public int active;
    public int peak;
    public bool fail;
    public bool cancelled;
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        requests++; active++; peak = int.max (peak, active);
        try {
            Timeout.add (40, () => { request.callback (); return Source.REMOVE; }); yield;
            if (cancel != null && cancel.is_cancelled ()) { cancelled = true; cancel.set_error_if_cancelled (); }
            if (fail) throw new HelperError.NETWORK ("Fixture offline");
            return yield base.request (mode, operation, value, cancel);
        } finally { active--; }
    }
}

private async void exercise_creator_portraits () throws Error {
    seed_artwork ();
    string directory = DirUtils.make_tmp ("anthology-portraits-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new PortraitProvider ();
    var service = new RecommendationService (library, provider);
    var carousel = new CreatorCarousel ();
    MediaCard[] cards = {};
    string[] stored = {};
    yield library.run ((r) => {
        for (int i = 0; i < 3; i++) stored += r.catalog.save_creator ("UCportrait%d".printf (i), "artist", "Artist %d".printf (i)).id;
    });
    for (int i = 0; i < 4; i++) {
        var artist = new MediaItem ("UCportrait%d".printf (i % 3), "artist", "Artist %d".printf (i % 3));
        var card = carousel.add_item (artist); cards += card;
        card.load_creator_artwork.begin (service);
    }
    var host = new Gtk.Window (); host.resizable = false; host.set_default_size (900, 240); host.child = carousel;
    host.present ();
    bool complete = false;
    while (!complete) {
        complete = true;
        foreach (var card in cards) if (card.item.artwork_uri == null) complete = false;
        if (!complete) yield delay (10);
    }
    assert (provider.requests == 3 && provider.peak == 2);
    foreach (var card in cards) assert (card.item.artwork_uri != null);
    yield library.run ((r) => {
        foreach (string id in stored) assert (r.catalog.get_creator (id).artwork_uri != null);
    });
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
        foreach (var card in cards) assert (((Artwork) find_css_widget (card, "artwork")).loaded);
        yield capture (host, theme == Adw.ColorScheme.FORCE_LIGHT ? "artist-portraits-light" : "artist-portraits-dark");
    }
    assert ((yield service.creator_artwork (cards[0].item)) == cards[0].item.artwork_uri);
    assert (provider.requests == 3);
    provider.fail = true;
    var missing = new MediaItem ("UCmissing", "artist", "Unavailable portrait");
    try { yield service.creator_artwork (missing); assert_not_reached (); } catch (HelperError.NETWORK expected) {}
    assert ((yield service.creator_artwork (missing)) == null && provider.requests == 4);
    var pending = carousel.add_item (new MediaItem ("UCcancelled", "artist", "Cancelled portrait"));
    pending.load_creator_artwork.begin (service);
    yield service.close ();
    assert (provider.cancelled);
    host.destroy (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private class QuickPickProvider : FakeProvider {
    public bool identify_artist = true;
    public bool searched_artist;

    public override async Json.Object request_page (string mode, string operation, string value,
                                                   Json.Object? options = null, Cancellable? cancel = null) throws Error {
        var result = yield base.request_page (mode, operation, value, options, cancel);
        if (operation == "related" && value == "sparse00001" && identify_artist) {
            var parser = new Json.Parser ();
            parser.load_from_data ("""{
                "id":"sparse00001","kind":"song","title":"Community playlist track","is_live":false,"shorts_status":"unknown",
                "creators":[{"id":"UCfixture","name":"Name-only artist"}]
            }""");
            result.set_object_member ("metadata", parser.get_root ().get_object ());
        }
        if (operation == "music_search" && value == "Name-only artist")
            searched_artist = options.get_string_member ("filter") == "artists";
        return result;
    }
}

private async void exercise_music_home (Adw.Application app) throws Error {
    seed_artwork ();
    string directory = DirUtils.make_tmp ("anthology-music-home-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    string playlist_id = "";
    yield library.run ((r) => {
        var playlist = r.playlists.create ("Evening favorites", "music"); playlist_id = playlist.id;
        for (int i = 0; i < 24; i++) {
            var song = new MediaItem ("%011d".printf (i), "song", "Fixture song %d".printf (i + 1));
            song.duration = 180; song.byline = "Artist %d".printf (i % 4 + 1);
            song.artwork_uri = "https://i.ytimg.com/vi/fixture-art-%d/hqdefault.jpg".printf (i % 3);
            var artist = new MediaItem ("UCfixture%d".printf (i % 4), "artist", song.byline);
            artist.artwork_uri = song.artwork_uri; song.creators = {artist};
            var media = LibraryService.save_item (r, song, "music");
            if (i < 10) r.catalog.like (media.id, "music");
            if (i < 8) r.activity.record_play (media.id, "music");
            if (i < 3) r.playlists.append (playlist.id, media.id);
            if (i == 12) r.activity.dismiss_media (media.id, "music");
            r.state.cache ("home.music." + song.id, media.id, get_real_time () + RecommendationService.CACHE_AGE);
            if (i < 2) r.catalog.follow (r.catalog.save_creator (artist.id, "artist", artist.title, artist.artwork_uri).id);
            if (i == 3) r.activity.hide_creator (r.catalog.save_creator (artist.id, "artist", artist.title).id, "music");
        }
        r.activity.record_collection ("MPREfixture", "album", "An album for the evening", "music", "Artist 1",
            "https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg");
        r.activity.record_collection (playlist.id, "playlist", playlist.title, "music", "",
            "https://i.ytimg.com/vi/fixture-art-1/hqdefault.jpg", true);
    });
    var provider = new QuickPickProvider (); provider.empty = true;
    var backend = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, backend); yield c.restore ();
    c.recommendations = new RecommendationService (library, provider);
    var service = new LibraryService (library, provider);
    var window = new Anthology.Window (app, c, provider, new Gtk.DrawingArea (), service);
    window.resizable = false; window.set_default_size (1240, 900); window.present ();
    window.lookup_action ("section").activate (new Variant.string ("music"));
    window.music.show_home (); yield wait_pane (window.music); yield delay ();
    var home = window.music.home;
    assert (home_heading (home, "Quick Picks") != null && home_heading (home, "Start a Mix") != null);
    assert (home_heading (home, "Recently Played Collections") != null && home_heading (home, "Artists") != null);
    assert (home_heading (home, "Discover Something New") != null);
    var collection_shelf = home_heading (home, "Recently Played Collections").get_next_sibling ();
    assert (find_card (collection_shelf, "album").get_width () == find_card (collection_shelf, "playlist").get_width ());
    int cover_width = find_css_widget (find_card (collection_shelf, "album"), "artwork", true).get_width ();
    assert (cover_width >= 160 && cover_width <= 180);
    assert_carousel_content (collection_shelf, mapped_scroll (collection_shelf));
    var quick = find_css_widget (home, "quick-picks", true);
    assert (quick != null);
    var rows = quick as Gtk.FlowBox;
    assert (rows.get_child_at_index (7) != null);
    Graphene.Rect first_bounds, second_bounds, last_bounds;
    assert (rows.get_child_at_index (0).compute_bounds (home, out first_bounds));
    assert (rows.get_child_at_index (1).compute_bounds (home, out second_bounds));
    assert (first_bounds.origin.y == second_bounds.origin.y && second_bounds.origin.x > first_bounds.origin.x);
    var first = find_card (quick, "song");
    assert (first != null && !first.item.byline.contains ("Artist 4"));
    var pick_title = ((Gtk.Button) find_css_widget (first, "media-title")).child as Gtk.Label;
    assert (pick_title != null && pick_title.lines == 1);
    assert (find_button (home, "Favorites Mix") != null && find_button (home, "Discovery Mix") != null);
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
        yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "music-home-light" : "music-home-dark");
        var scroll = mapped_scroll (home); scroll.vadjustment.value = 700; yield delay ();
        yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "music-home-shelves-light" : "music-home-shelves-dark");
        scroll.vadjustment.value = 0;
    }
    window.set_default_size (360, 800); yield delay ();
    assert_carousel_content (collection_shelf, mapped_scroll (collection_shelf));
    assert (rows.get_child_at_index (0).compute_bounds (home, out first_bounds));
    assert (rows.get_child_at_index (1).compute_bounds (home, out second_bounds));
    assert (second_bounds.origin.x == first_bounds.origin.x);
    assert (rows.max_children_per_line == 1 && pick_title.lines == 2);
    assert (rows.get_child_at_index (3).get_mapped () && !rows.get_child_at_index (4).get_mapped ());
    var show_all = find_button (home, "Show All"); assert (show_all != null && show_all.get_mapped ());
    show_all.clicked (); yield delay ();
    assert (rows.get_child_at_index (7).get_mapped ());
    find_button (home, "Show Less").clicked (); yield delay ();
    assert (!rows.get_child_at_index (4).get_mapped ());
    assert_inside_window (first, window);
    assert (find_css_widget (home, "home-mixes").get_width () <= 360);
    yield capture (window, "music-home-360");
    window.set_default_size (1240, 900); yield delay ();
    assert (rows.max_children_per_line == 4 && pick_title.lines == 1);
    first = find_card (find_css_widget (home, "quick-picks"), "song");
    string clicked = first.item.id;
    // A new history entry changes Quick Picks while the old card is pressed.
    var sections = first.get_ancestor (typeof (Gtk.Stack)) as Gtk.Stack;
    var controllers = sections.visible_child.observe_controllers ();
    Gtk.GestureClick? press = null;
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        press = controllers.get_item (i) as Gtk.GestureClick;
        if (press != null && press.button == Gdk.BUTTON_PRIMARY) break;
    }
    assert (press != null);
    press.pressed (1, 1, 1);
    yield library.run ((r) => { r.activity.record_play (r.catalog.find_media ("00000000009").id, "music"); });
    home.reload.begin ();
    yield delay ();
    assert (home.working && first.get_mapped ());
    press.released (1, 1, 1);
    click_card_background (first); yield wait_playback (c); yield wait_pane (window.music);
    assert (c.loaded && c.current_item.id == clicked);
    find_button (home, "Favorites Mix").clicked (); yield wait_playback (c); yield wait_pane (window.music);
    assert (c.mode == "music" && c.music.shuffle && c.music.tracks.length == 8);
    foreach (var track in c.music.tracks) assert (int.parse (track.item.id) < 10 && int.parse (track.item.id) % 4 != 3);
    find_button (home, "Discovery Mix").clicked (); yield wait_playback (c); yield wait_pane (window.music);
    assert (c.music.shuffle && c.music.tracks.length > 0);
    foreach (var track in c.music.tracks) assert (int.parse (track.item.id) >= 10 && int.parse (track.item.id) != 12 && int.parse (track.item.id) % 4 != 3);
    first = find_card (find_css_widget (home, "quick-picks"), "song");
    string previous = c.current_item.id; int queued = c.music.tracks.length;
    assert (first.activate_action ("mediacard.enqueue", null)); yield wait_playback (c);
    assert (c.music.tracks.length == queued + 1 && c.current_item.id == previous);
    provider.empty = false;
    find_button (home, "Song Radio").clicked (); yield wait_playback (c); yield wait_pane (window.music);
    assert (c.radio_seed != null && c.mode == "music");
    var recent_heading = home_heading (home, "Recently Played Collections");
    var local = find_card (recent_heading.get_next_sibling (), "playlist");
    assert (local != null && local.item.local_playlist && local.item.id == playlist_id);
    ((Gtk.Button) find_css_widget (local, "media-primary")).clicked (); yield wait_pane (window.music); yield delay ();
    assert (has_label (window.music.navigation.visible_page, "Evening favorites"));
    var playlist_page = window.music.navigation.visible_page;
    var track_card = find_card (playlist_page, "song");
    int before_details = backend.loads;
    assert (track_card != null && track_card.activate_action ("mediacard.details", null));
    yield wait_pane (window.music); yield delay ();
    assert (window.music.navigation.visible_page != playlist_page && backend.loads == before_details);
    window.lookup_action ("back").activate (null); yield wait_pane (window.music); yield delay ();
    assert (window.music.navigation.visible_page == playlist_page);
    // Adding the same song again creates a distinct entry in the open playlist.
    yield window.music.library_pane.choose_playlist (track_card.item); yield delay ();
    var chooser = find_message_dialog ("Add to Playlist");
    find_button (chooser, "Evening favorites").clicked (); yield wait_pane (window.music); yield delay ();
    assert (count_cards (playlist_page) == 4 && has_label (playlist_page, "4 tracks"));
    find_button (playlist_page, "Play").clicked (); yield wait_playback (c);
    assert (c.music.tracks.length == 4 && c.music.tracks[3].item.id == track_card.item.id && c.radio_seed == null);
    yield library.run ((r) => { assert (r.activity.recent_collections ("music")[0].identity == playlist_id); });
    window.music.show_home (); yield wait_pane (window.music);
    yield c.clear_history (); yield wait_pane (window.music); yield delay ();
    assert (home_heading (home, "Recently Played Collections") == null);
    assert (home_heading (home, "Playlists") != null);
    // Return with Back so an explicit Home refresh cannot mask stale cards.
    var sidebar = find_css_widget (window, "navigation-pane", true);
    window.music.show_library (); yield wait_pane (window.music); yield delay ();
    var saved = find_card (window.music.library_pane, "playlist", playlist_id);
    assert (saved.activate_action_variant ("sidebar.pin", new Variant.boolean (true)));
    yield wait_pane (window.music); yield delay ();
    assert (find_icon_button (sidebar, "Evening favorites", true) != null);
    assert (saved.activate_action ("saved-playlist.rename", null)); yield delay ();
    var rename = find_message_dialog ("Rename Playlist");
    ((Gtk.Entry) rename.extra_child).text = "Renamed list"; rename.response ("save"); rename.close ();
    yield wait_pane (window.music); yield delay ();
    assert (find_icon_button (sidebar, "Evening favorites", true) == null);
    assert (find_icon_button (sidebar, "Renamed list", true) != null);
    saved = find_card (window.music.library_pane, "playlist", playlist_id);
    assert (saved.activate_action ("saved-playlist.delete", null)); yield wait_pane (window.music); yield delay ();
    var confirm = find_message_dialog ("Delete “Renamed list”?");
    confirm.response ("delete"); confirm.close (); yield wait_pane (window.music); yield delay ();
    assert (find_icon_button (sidebar, "Renamed list", true) == null);
    window.lookup_action ("back").activate (null); yield wait_pane (window.music); yield delay ();
    assert (window.music.destination == "home" && find_card (home, "playlist", playlist_id) == null);
    provider.empty = true;
    yield library.run ((r) => {
        foreach (var media in r.catalog.likes ("music")) r.catalog.like (media.id, "music", false);
        foreach (var artist in r.catalog.follows ("artist")) r.catalog.follow (artist.id, false);
        r.state.clear_cache ();
    });
    yield c.recommendations.reset (); yield wait_pane (window.music); yield delay ();
    assert (home.count == 0 && has_label (home, "Find Your Next Favorite"));
    var find_music = find_button (home, "Find Music"); assert (find_music != null);
    yield capture (window, "music-home-empty");
    find_music.clicked ();
    assert (window.get_focus () != null && window.get_focus ().is_ancestor (window.music.search));
    window.lookup_action ("back").activate (null);

    yield library.run ((r) => {
        var song = new MediaItem ("sparse00001", "song", "Community playlist track");
        song.byline = "Name-only artist";
        r.activity.record_play (LibraryService.save_item (r, song, "music").id, "music");
    });
    window.music.show_home (); yield wait_pane (window.music); yield delay ();
    int loads = backend.loads;
    foreach (bool identified in new bool[] {true, false}) {
        provider.identify_artist = identified;
        var sparse = find_card (find_css_widget (home, "quick-picks", true), "song");
        assert (sparse.item.id == "sparse00001" && sparse.item.creators.length == 0);
        var credit = find_css_widget (sparse, "creator-links") as Gtk.Label;
        assert (credit != null && credit.label.contains ("href=\"artist-search:\""));
        credit.activate_link ("artist-search:"); yield wait_pane (window.music); yield delay ();
        assert (backend.loads == loads);
        if (identified) assert (window.music.destination == "detail" && provider.last_operation == "artist");
        else assert (window.music.destination == "search" && provider.searched_artist);
        window.lookup_action ("back").activate (null); yield delay ();
        assert (window.music.destination == "home");
    }
    yield window.prepare_close (); window.destroy (); yield service.close (); yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void wait_loading_provider (LoadingProvider provider) {
    for (int attempt = 0; attempt < 200 && !provider.waiting; attempt++) yield delay (10);
    assert (provider.waiting);
}

private async void capture_loading_layouts (Gtk.Window host, string name) {
    foreach (int width in new int[] {720, 360}) {
        host.set_default_size (width, 640); yield delay ();
        foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
            assert (host.get_width () == width);
            assert_inside_window (find_page_heading (host), host);
            yield capture (host, "%s-%d-%s".printf (name, width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
        }
    }
    host.set_default_size (720, 640); yield delay ();
}

private async void exercise_loading () throws Error {
    seed_artwork ();
    var indicator = new LoadingIndicator ("Fixture loading");
    indicator.loading = true; yield delay (30); assert (!indicator.visible);
    indicator.loading = false; yield delay (200); assert (!indicator.visible);
    indicator.loading = true; yield delay (220); assert (indicator.visible);
    indicator.loading = false; assert (!indicator.visible);

    string directory = DirUtils.make_tmp ("anthology-loading-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        var creator = r.catalog.save_creator ("UCfixture", "channel", "Anthology Studio"); r.catalog.follow (creator.id, true);
    });
    var provider = new LoadingProvider (); provider.hold = true;
    var recommendations = new RecommendationService (library, provider);
    var home = new HomePane ("video", recommendations);
    var host = new Gtk.Window (); host.resizable = false; host.set_default_size (720, 640);
    host.child = home; host.present ();
    yield wait_loading_provider (provider); yield delay (220);
    var skeletons = find_css_widget (home, "media-skeletons", true);
    assert (skeletons != null && !skeletons.can_focus && !skeletons.can_target);
    var cards = skeletons.get_first_child ();
    var settings = host.get_settings ();
    bool animations = settings.gtk_enable_animations;
    settings.gtk_enable_animations = true;
    for (int i = 0; i < 60 && cards.opacity > 0.97; i++) yield delay (20);
    assert (cards.opacity < 0.98 && cards.opacity >= 0.57);
    settings.gtk_enable_animations = false;
    yield delay (100);
    assert (cards.opacity == 1.0);
    settings.gtk_enable_animations = animations;
    assert (find_css_widget (home, "loading-indicator", true) != null);
    yield capture_loading_layouts (host, "home-loading");
    provider.fail_requests = true; provider.hold = false;
    while (home.working) yield delay (10);
    yield delay ();
    assert (has_label (home, "Could Not Load Home") && find_button (home, "Try Again").get_mapped ());
    assert (find_css_widget (home, "media-skeletons", true) == null);
    provider.fail_requests = false; find_button (home, "Try Again").clicked ();
    while (home.working) yield delay (10);
    yield delay ();
    var card = find_card (home); assert (card != null && home.count > 0);
    host.set_default_size (720, 240); yield delay ();
    card.options.grab_focus (); var focus = host.get_focus ();
    var scroll = mapped_scroll (home); assert (scroll.vadjustment.upper > scroll.vadjustment.page_size);
    scroll.vadjustment.value = 200; yield delay ();
    double position = scroll.vadjustment.value;
    provider.hold = true; home.reload.begin (true);
    yield wait_loading_provider (provider); yield delay (220);
    assert (find_card (home) == card && card.get_mapped () && host.get_focus () == focus);
    assert (find_css_widget (home, "media-skeletons", true) == null);
    yield capture (host, "home-refresh-light");
    provider.hold = false; while (home.working) yield delay (10);
    assert (find_card (home) == card);
    assert (host.get_focus () == focus);
    yield delay (); assert (Math.fabs (scroll.vadjustment.value - position) <= 1);
    provider.fail_requests = true; yield home.reload (true); yield delay ();
    assert (find_card (home) == card && card.get_mapped ());
    assert (has_label (home, "Could not refresh; showing local recommendations"));
    assert (find_css_widget (home, "loading-indicator", true) == null);
    home.stop (); yield recommendations.close ();

    provider.fail_requests = false; provider.hold = true;
    var pane = new BrowsePane ("video", provider); host.set_default_size (720, 640); host.child = pane;
    pane.show_item (new MediaItem ("UCfixture", "channel", "Anthology Studio"));
    yield wait_loading_provider (provider); yield delay (220);
    var page = pane.navigation.visible_page;
    assert (find_css_widget (page, "media-skeletons", true) != null);
    yield capture_loading_layouts (host, "detail-loading");
    provider.hold = false; yield wait_pane (pane); yield delay ();
    card = find_card (page); assert (card != null);
    var controls = find_type (page, typeof (ChannelControls));
    provider.hold = true; find_button (controls, "Live").clicked ();
    yield wait_loading_provider (provider); yield delay (220);
    assert (find_card (page) == card && card.get_mapped ());
    assert (has_label (page, "A public fixture channel for responsive native browsing."));
    provider.fail_requests = true; provider.hold = false; yield wait_pane (pane); yield delay ();
    assert (find_card (page) == card && card.get_mapped ());
    assert (has_label (page, "Check your connection and try again"));
    assert (find_button (page, "Try Again").get_mapped ());
    provider.fail_requests = false; provider.hold = true;
    find_button (page, "Try Again").clicked (); yield wait_loading_provider (provider);
    pane.navigation.pop (); yield wait_pane (pane); yield delay ();
    assert (find_css_widget (page, "loading-indicator", true) == null);

    provider.hold = false; pane.search.text = "fixture"; yield pane.find (); yield delay ();
    card = find_card (pane); assert (card != null && pane.state_name == "results");
    provider.hold = true; pane.find.begin (); yield wait_loading_provider (provider); yield delay (220);
    assert (pane.state_name == "results" && find_card (pane) == card);
    provider.fail_requests = true; provider.hold = false; yield wait_pane (pane); yield delay ();
    assert (pane.state_name == "results" && find_card (pane) == card && card.get_mapped ());
    assert (has_label (pane, "Check your connection and try again"));
    pane.cancel (); host.destroy (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void exercise_shelf_motion () {
    bool animations = Gtk.Settings.get_default ().gtk_enable_animations;
    Gtk.Settings.get_default ().gtk_enable_animations = true;
    var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 16);
    for (int i = 0; i < 30; i++) {
        var button = new Gtk.Button.with_label ("Shelf item %d".printf (i));
        button.width_request = 120; row.append (button);
    }
    var scroll = new Gtk.ScrolledWindow (); scroll.child = row;
    scroll.hscrollbar_policy = Gtk.PolicyType.EXTERNAL; scroll.vscrollbar_policy = Gtk.PolicyType.NEVER;
    var paging = new PageScroller (scroll);
    var host = new Gtk.Window (); host.resizable = false; host.set_default_size (600, 160); host.child = scroll;
    host.present (); yield delay ();
    var adjustment = scroll.hadjustment;
    assert (adjustment.upper > adjustment.page_size * 3);
    adjustment.value = 0;

    // Rapid clicks accumulate destinations. Turning off motion mid-flight
    // must reach that destination synchronously, without another frame.
    paging.page (1); paging.page (1);
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    assert ((adjustment.value - adjustment.page_size * 1.6).abs () < 1);
    paging.page (-1);
    assert ((adjustment.value - adjustment.page_size * 0.8).abs () < 1);
    Gtk.Settings.get_default ().gtk_enable_animations = true;
    paging.page (1); paging.page (-1);
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    assert ((adjustment.value - adjustment.page_size * 0.8).abs () < 1);

    // Leaving a shelf cancels its movement; mapping again reconnects the
    // live setting and starts from the current position.
    Gtk.Settings.get_default ().gtk_enable_animations = true;
    paging.page (1);
    scroll.visible = false;
    double stopped = adjustment.value;
    yield delay ();
    assert ((adjustment.value - stopped).abs () < 1);
    scroll.visible = true; yield delay ();
    paging.page (1);
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    assert ((adjustment.value - stopped - adjustment.page_size * 0.8).abs () < 1);
    paging.page (-100); assert (adjustment.value == adjustment.lower);
    paging.page (100); assert (adjustment.value == adjustment.upper - adjustment.page_size);
    host.destroy ();
    Gtk.Settings.get_default ().gtk_enable_animations = animations;
}

private class GesturePlayer : FakePlayer {
    public bool defer_seek;
    public double requested_position;
    public double buffering_progress;
    public override bool buffering { get { return buffering_progress > 0; } }
    public override double buffer_percent { get { return buffering_progress; } }

    public override void seek (double value) {
        requested_position = value;
        if (!defer_seek) base.seek (value);
    }
}

private async void exercise_player_gestures (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-motion-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); var backend = new GesturePlayer ();
    var coordinator = new PlaybackCoordinator (library, provider, backend);
    yield coordinator.restore ();
    var surface = new Gtk.DrawingArea ();
    var window = new Anthology.Window (app, coordinator, provider, surface);
    window.resizable = false; window.set_default_size (960, 720); window.present ();
    yield coordinator.add (new MediaItem ("aaaaaaaaaaa", "video", "Gesture fixture"), "video", true);
    window.show_player (); yield delay ();
    var pane = find_css_widget (window, "player-pane") as PlayerPane;
    int fullscreen_requests = 0;
    pane.fullscreen_requested.connect (() => { fullscreen_requests++; });
    backend.seconds = 30; backend.defer_seek = true;
    pane.video_clicked (2, true, 0.9);
    pane.video_clicked (2, true, 0.9);
    assert (backend.seconds == 30 && backend.requested_position == 50);
    backend.defer_seek = false;
    coordinator.seek (30);
    backend.buffering_progress = 12; backend.buffer_changed ();
    assert (find_visible_label (pane, "Buffering… 12%") != null);
    backend.buffering_progress = 48;
    for (int i = 0; i < 75 && find_visible_label (pane, "Buffering… 48%") == null; i++) yield delay (20);
    assert (find_visible_label (pane, "Buffering… 48%") != null);
    backend.buffering_progress = 0; backend.buffer_changed ();
    bool animations = Gtk.Settings.get_default ().gtk_enable_animations;
    foreach (bool motion in new bool[] {true, false}) {
        Gtk.Settings.get_default ().gtk_enable_animations = motion;
        foreach (int width in new int[] {960, 360}) {
            window.set_default_size (width, 720); yield delay ();
            foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
                Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
                backend.seconds = 30;
                pane.video_clicked (1, true, 0.9);
                assert (backend.seconds == 30 && !backend.paused);
                pane.video_clicked (2, true, 0.9);
                assert (backend.seconds == 40 && !backend.paused && fullscreen_requests == 0);
                var feedback = find_css_widget (pane, "video-feedback") as Gtk.Label;
                assert (feedback != null && feedback.label == "+10 s · 0:40");
                assert (((Gtk.Revealer) feedback.get_parent ()).reveal_child);
                yield delay (220);
                assert_inside_window (feedback, window);
                yield capture (window, "seek-feedback-%d-%s-%s".printf (width,
                    theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark", motion ? "motion" : "still"));
                pane.video_clicked (2, true, 0.1); assert (backend.seconds == 30);
                backend.seconds = 3;
                pane.video_clicked (2, true, 0.1); assert (backend.seconds == 0);
                backend.seconds = 118;
                pane.video_clicked (2, true, 0.9); assert (backend.seconds == 120);
                assert (surface.grab_focus ());
                assert (pane.handle_video_key (Gdk.Key.Left, 0) && backend.seconds == 115);
                assert (pane.handle_video_key (Gdk.Key.m, 0) && feedback.label == "Muted");
                assert (pane.handle_video_key (Gdk.Key.m, 0) && feedback.label == "Sound On");
                yield delay (1150);
                assert (!((Gtk.Revealer) feedback.get_parent ()).reveal_child);
            }
        }
    }
    // A new occurrence of the same media cancels delayed clicks and feedback.
    var controls_revealer = find_css_widget (pane, "video-controls-revealer", true) as Gtk.Revealer;
    assert (controls_revealer != null);
    var controllers = controls_revealer.child.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var pointer = controllers.get_item (i) as Gtk.EventControllerMotion;
        if (pointer != null) pointer.leave ();
    }
    assert (surface.grab_focus ()); pane.handle_video_key (Gdk.Key.Tab, 0);
    yield delay (4100);
    assert (!controls_revealer.reveal_child && surface.get_cursor () != null && surface.get_cursor ().get_name () == "none");
    pane.handle_video_key (Gdk.Key.Right, 0);
    assert (controls_revealer.reveal_child && surface.get_cursor () == null);
    coordinator.set_paused (true); pane.refresh (); yield delay (4100);
    assert (controls_revealer.reveal_child && surface.get_cursor () == null);
    coordinator.set_paused (false); pane.refresh ();
    pane.video_clicked (1);
    yield coordinator.add (new MediaItem ("aaaaaaaaaaa", "video", "Repeated fixture"), "video", true);
    yield delay (Gtk.Settings.get_default ().gtk_double_click_time + 50);
    assert (!backend.paused);
    pane.video_clicked (2, true, 0.9);
    var feedback = find_css_widget (pane, "video-feedback");
    yield coordinator.add (new MediaItem ("aaaaaaaaaaa", "video", "Another occurrence"), "video", true);
    assert (!((Gtk.Revealer) feedback.get_parent ()).reveal_child);
    pane.video_clicked (2, true, 0.9);
    window.show_browser (); yield delay ();
    assert (!((Gtk.Revealer) feedback.get_parent ()).reveal_child);
    window.show_player (); yield delay ();
    pane.video_clicked (2, true, 0.5); yield delay (500);
    assert (fullscreen_requests == 1 && window.fullscreened);
    window.lookup_action ("leave-fullscreen").activate (null); yield delay ();
    // The gesture reference must also load with the minimum GTK shortcut types.
    var builder = new Gtk.Builder.from_resource ("/com/vysp3r/Anthology/shortcuts.ui");
    var shortcuts = builder.get_object ("shortcuts") as Gtk.ShortcutsWindow;
    assert (shortcuts != null); shortcuts.destroy ();
    Gtk.Settings.get_default ().gtk_enable_animations = animations;
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    yield window.prepare_close (); window.destroy ();
    yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private class CommunityUiService : CommunityService {
    public int branding_calls;
    public bool hold_branding;
    public int waiting_branding;
    public bool fail_branding;
    public CommunityUiService (Storage.Library library) { base (library); }
    public override async Json.Node get_json (string url, Cancellable cancel) throws Error {
        cancel.set_error_if_cancelled ();
        var parser = new Json.Parser ();
        if (url.contains ("/branding/")) {
            branding_calls++;
            waiting_branding++;
            try {
                while (hold_branding) {
                    cancel.set_error_if_cancelled ();
                    yield delay (10);
                }
                cancel.set_error_if_cancelled ();
                if (fail_branding) throw new IOError.FAILED ("Community fixture unavailable");
            } finally { waiting_branding--; }
            parser.load_from_data ("""{
                "aaaaaaaaaaa":{"titles":[{"title":"Community playback title","original":false,"votes":3}],"thumbnails":[{"timestamp":42,"original":false,"votes":1}]},
                "bbbbbbbbbbb":{"titles":[{"title":"Community browsing title","original":false,"votes":3}],"thumbnails":[{"timestamp":42,"original":false,"votes":1}]}
            }""");
        } else parser.load_from_data ("""[{"videoID":"aaaaaaaaaaa","segments":[
            {"segment":[0,5],"category":"intro","actionType":"skip","videoDuration":120},
            {"segment":[42,42],"category":"poi_highlight","actionType":"poi","videoDuration":120}
        ]}]""");
        return parser.get_root ().copy ();
    }
}

private async void exercise_community_title_loading (Storage.Library library) throws Error {
    var service = new CommunityUiService (library);
    yield service.configure (false, false, null, false, true, false);
    service.hold_branding = true;
    var item = new MediaItem ("bbbbbbbbbbb", "video", "Original browsing title");
    var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
    content.margin_top = content.margin_start = content.margin_end = 24;
    var title = new Gtk.Label (item.title); title.add_css_class ("title-1"); title.wrap = true;
    content.append (title);
    var presentation = new CommunityPresentation (content, title, null, item, service);
    assert (title.opacity == 0);
    var host = new Gtk.Window (); host.set_default_size (480, 180); host.child = content; host.present ();
    for (int i = 0; i < 100 && service.waiting_branding == 0; i++) yield delay (10);
    assert (service.waiting_branding == 1 && title.opacity == 0);
    assert (title.get_width () > 0 && title.get_height () > 0);
    yield delay (500);
    assert (title.opacity == 1 && title.label == item.title);
    service.hold_branding = false;
    for (int i = 0; i < 100 && title.label == item.title; i++) yield delay (10);
    assert (title.opacity == 1 && title.label == "Community browsing title");
    assert (item.title == "Original browsing title" && title.tooltip_text.contains (item.title));
    int calls = service.branding_calls;
    var cached = service.cached_branding (item.id);
    assert (cached != null);
    // Expiry must not reset a title already being presented by this view.
    cached.checked_at -= 301000000;
    host.child = null; host.child = content;
    assert (title.opacity == 1 && title.label == "Community browsing title" && service.branding_calls == calls);
    cached.checked_at = get_monotonic_time ();
    // Opening another view uses the shared cache before mapping or yielding.
    var opened = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
    var opened_title = new Gtk.Label (item.title); opened.append (opened_title);
    var opened_presentation = new CommunityPresentation (opened, opened_title, null, item, service);
    assert (opened_title.label == "Community browsing title" && opened_title.opacity == 1);
    host.child = opened; yield delay (50);
    assert (service.branding_calls == calls);
    opened_presentation.set_item (new MediaItem ("ccccccccccc", "video", "No community title"));
    for (int i = 0; i < 100 && opened_title.opacity == 0; i++) yield delay (10);
    assert (opened_title.label == "No community title" && opened_title.opacity == 1);
    service.fail_branding = true;
    opened_presentation.set_item (new MediaItem ("ddddddddddd", "video", "Unavailable community service"));
    for (int i = 0; i < 100 && opened_title.opacity == 0; i++) yield delay (10);
    assert (opened_title.label == "Unavailable community service" && opened_title.opacity == 1);
    service.fail_branding = false; service.hold_branding = true;
    opened_presentation.set_item (new MediaItem ("eeeeeeeeeee", "video", "Cancelled title"));
    for (int i = 0; i < 100 && service.waiting_branding == 0; i++) yield delay (10);
    assert (opened_title.opacity == 0 && service.waiting_branding == 1);
    opened_presentation.set_item (item);
    service.hold_branding = false; yield delay (50);
    assert (opened_title.label == "Community browsing title" && opened_title.opacity == 1);
    yield service.configure (false, true);
    assert (opened_title.label == "Community browsing title" && opened_title.opacity == 1);
    yield service.configure (false, false, null, false, false, false);
    assert (opened_title.label == item.title && opened_title.opacity == 1 && opened_title.tooltip_text == null);
    // Labels return to ordinary provider titles for non-video items too.
    presentation.set_item (new MediaItem (item.id, "song", "Music title"));
    assert (title.label == "Music title" && title.opacity == 1);
    host.destroy (); yield service.close ();
}

private class CommunityUiArtwork : ArtworkTransport {
    public int community_calls;
    public bool fail_community;
    public Bytes bytes;
    public CommunityUiArtwork () throws Error {
        var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 160, 90);
        pixbuf.fill (0x3584e4ff);
        uint8[] data; pixbuf.save_to_buffer (out data, "png"); bytes = new Bytes (data);
    }
    public override async ArtworkResponse fetch (string uri, string? etag, string? modified, Cancellable cancel) throws Error {
        cancel.set_error_if_cancelled ();
        if (uri.has_prefix ("https://dearrow-thumb.ajay.app/")) {
            community_calls++;
            if (fail_community) throw new IOError.NOT_FOUND ("No community thumbnail");
        }
        var result = new ArtworkResponse (); result.bytes = bytes; return result;
    }
}

private class WatchableUiProvider : FakeProvider {
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        var result = yield base.request (mode, operation, value, cancel);
        if (mode != "video" || operation.has_prefix ("resolve_")) return result;
        var parser = new Json.Parser ();
        parser.load_from_data ("""[{"id":"bbbbbbbbbbb","kind":"video","title":"Original browsing title","creators":[],"is_live":false,"shorts_status":"regular"},
            {"id":"ccccccccccc","kind":"video","title":"Members-only fixture","creators":[],"is_live":false,"shorts_status":"regular","unavailable":true}]""");
        result.set_array_member ("items", parser.get_root ().get_array ());
        if (operation == "related") {
            var playlist = new Json.Object ();
            playlist.set_string_member ("id", "PLsuggested"); playlist.set_string_member ("kind", "playlist");
            playlist.set_string_member ("title", "Suggested fixture playlist"); playlist.set_array_member ("creators", new Json.Array ());
            playlist.set_boolean_member ("is_live", false); playlist.set_string_member ("shorts_status", "unknown");
            result.get_array_member ("items").add_object_element (playlist);
        }
        result.set_boolean_member ("complete", true);
        return result;
    }
}

private Adw.ExpanderRow? find_sponsor_options (Gtk.Widget widget) {
    if (widget is Adw.ExpanderRow && ((Adw.ExpanderRow) widget).title == "SponsorBlock Categories") return widget as Adw.ExpanderRow;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_sponsor_options (child); if (found != null) return found;
    }
    return null;
}

private async void exercise_community (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-community-ui-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield exercise_community_title_loading (library);
    var community = new CommunityUiService (library);
    var provider = new WatchableUiProvider ();
    var backend = new FakePlayer ();
    var coordinator = new PlaybackCoordinator (library, provider, backend, null, community);
    yield coordinator.restore ();
    var service = new LibraryService (library, provider);
    var transport = new CommunityUiArtwork ();
    ArtworkCache.transport = transport; ArtworkCache.network_enabled = true;
    var window = new Anthology.Window (app, coordinator, provider, new Gtk.DrawingArea (), service);
    window.set_default_size (900, 800); window.present (); yield delay ();
    window.video.search.text = "Fixture"; yield window.video.find (); yield delay ();
    assert (window.video.result_count == 1 && !has_label (window.video, "Members-only fixture"));
    assert (community.branding_calls == 0 && has_label (window.video, "Original browsing title"));
    yield community.configure (true, false, {"sponsor", "intro"}, true, true, true);
    for (int i = 0; i < 20 && !has_label (window.video, "Community browsing title"); i++) yield delay ();
    assert (has_label (window.video, "Community browsing title"));
    assert (find_card (window.video).item.title == "Original browsing title");
    assert (find_card (window.video).activate_action_variant ("dearrow.original", null));
    assert (has_label (window.video, "Original browsing title"));
    assert (find_card (window.video).activate_action_variant ("dearrow.original", null));
    for (int i = 0; i < 20 && transport.community_calls == 0; i++) yield delay ();
    assert (transport.community_calls > 0);
    foreach (string kind in new string[] {"channel", "playlist"}) {
        window.video.show_item (new MediaItem (kind == "channel" ? "UCfixture" : "PLfixture", kind, "Fixture collection"));
        yield wait_pane (window.video); yield delay ();
        var page = window.video.navigation.visible_page;
        var scroll = mapped_scroll (page);
        assert (scroll != null);
        scroll.vadjustment.value = scroll.vadjustment.upper - scroll.vadjustment.page_size;
        yield delay ();
        assert (!has_label (page, "Members-only fixture"));
        assert (find_card (page, "video", "bbbbbbbbbbb") != null);
        window.video.navigation.pop (); yield delay ();
    }
    var item = new MediaItem ("aaaaaaaaaaa", "video", "Original playback title");
    item.artwork_uri = "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg";
    backend.defer_load = true;
    yield coordinator.add (item, "video", true); window.show_player ();
    var poster = find_css_widget (window, "video-loading-artwork") as Artwork;
    for (int i = 0; i < 100 && (poster == null || !poster.loaded); i++) yield delay (10);
    assert (poster != null && poster.get_mapped () && poster.loaded && !coordinator.loaded);
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = scheme; yield delay ();
        yield capture (window, scheme == Adw.ColorScheme.FORCE_LIGHT ? "video-loading-light" : "video-loading-dark");
    }
    backend.loaded (); yield delay (50);
    assert (coordinator.loaded && poster.visible);
    // Only playback restart removes the poster; loaded metadata is too early.
    backend.restarted (); yield delay (50);
    assert (!poster.visible);
    backend.buffer_changed (); yield delay (50);
    assert (!poster.visible);
    backend.defer_load = false;
    for (int i = 0; i < 20 && coordinator.highlight_position < 0; i++) yield delay ();
    var jump = find_button (window, "Jump to Highlight");
    assert (jump != null && jump.get_mapped () && coordinator.highlight_position == 42);
    assert (has_label (window, "Community playback title") && coordinator.current_item.title == "Original playback title");
    assert (has_label (window, "Suggested fixture playlist") && !has_label (window, "Members-only fixture"));
    for (int i = 0; i < 20 && backend.position < 5; i++) yield delay ();
    assert (backend.position == 5);
    var strip = find_css_widget (window, "sponsor-markers", true);
    var range = find_css_widget (window, "playback-timeline", true);
    assert (strip != null && !strip.can_target && range != null && range.tooltip_text.contains ("Intros"));
    assert (range.tooltip_text.contains ("Highlight"));
    yield delay (300);
    yield capture (window, "sponsor-markers");
    jump.clicked (); assert (backend.position == 42);
    var prefs = new PreferencesDialog (app, coordinator, null);
    prefs.present (window); yield wait_preferences (prefs); prefs.visible_page_name = "privacy"; yield delay ();
    var categories = find_sponsor_options (prefs);
    assert (categories != null); categories.expanded = true; yield delay ();
    var intro = find_action_row (prefs, "Intros") as Adw.ComboRow;
    assert (intro != null && intro.selected == 1 && intro.grab_focus ());
    intro.selected = 2; yield wait_preferences (prefs);
    assert ("intro" in community.manual_categories);
    assert (((Adw.ComboRow) find_action_row (prefs, "Filler and Tangents")).selected == 0);
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = scheme; yield delay ();
        yield capture ((Gtk.Widget) prefs.get_root (), scheme == Adw.ColorScheme.FORCE_LIGHT ? "community-light" : "community-dark");
    }
    categories.expanded = false; yield delay ();
    var title_row = find_action_row (prefs, "DeArrow Titles");
    assert (title_row != null && title_row.grab_focus ());
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = scheme; yield delay ();
        yield capture ((Gtk.Widget) prefs.get_root (), scheme == Adw.ColorScheme.FORCE_LIGHT ? "dearrow-light" : "dearrow-dark");
    }
    ((Adw.SwitchRow) find_action_row (prefs, "DeArrow Titles")).active = false; yield wait_preferences (prefs);
    ((Adw.SwitchRow) find_action_row (prefs, "DeArrow Thumbnails")).active = false; yield wait_preferences (prefs);
    ((Adw.SwitchRow) find_action_row (prefs, "Show Highlight Button")).active = false; yield wait_preferences (prefs);
    assert (!community.dearrow_titles && !community.dearrow_thumbnails && !jump.visible);
    prefs.close (); yield delay ();
    assert (has_label (window, "Original playback title"));
    // A missing replacement image must still show the original artwork.
    transport.fail_community = true; yield ArtworkCache.clear ();
    yield community.configure (false, false, null, false, true, true);
    window.show_browser (); window.video.show_item (item); yield wait_pane (window.video); yield delay ();
    var artwork = find_css_widget (window.video.navigation.visible_page, "artwork") as Artwork;
    for (int i = 0; i < 20 && !artwork.loaded; i++) yield delay ();
    assert (artwork.loaded && item.title == "Original playback title");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    yield window.prepare_close (); window.destroy (); yield service.close (); yield coordinator.close (); yield library.close ();
    ArtworkCache.network_enabled = false; ArtworkCache.transport = null;
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void exercise_history_preferences (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-history-preferences-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => { r.state.set_setting ("history_paused", "true"); });
    var coordinator = new PlaybackCoordinator (library, new FakeProvider (), new FakePlayer ());
    yield coordinator.restore ();
    var window = new Adw.ApplicationWindow (app); window.resizable = false;
    window.set_default_size (800, 850); window.present (); yield delay ();
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme;
        var dialog = new PreferencesDialog (app, coordinator, null);
        dialog.content_width = theme == Adw.ColorScheme.FORCE_DARK ? 390 : 720;
        dialog.search_enabled = false;
        dialog.visible_page_name = "privacy"; dialog.present (window);
        yield wait_preferences (dialog); yield delay ();
        var plays = find_action_row (dialog, "Pause Playback History") as Adw.SwitchRow;
        var searches = find_action_row (dialog, "Pause Search History") as Adw.SwitchRow;
        var live = find_action_row (dialog, "Live YouTube Suggestions") as Adw.SwitchRow;
        assert (plays != null && searches != null && live != null);
        assert (((Adw.PreferencesGroup) plays.get_ancestor (typeof (Adw.PreferencesGroup))).title == "Plays");
        assert (((Adw.PreferencesGroup) searches.get_ancestor (typeof (Adw.PreferencesGroup))).title == "Search");
        assert (plays.active && searches.active && !live.active);
        var previews = find_action_row (dialog, "Video Previews") as Adw.SwitchRow;
        assert (previews != null && previews.is_sensitive ());
        assert (plays.grab_focus ()); plays.active = false;
        assert (!previews.is_sensitive ());
        yield wait_preferences (dialog);
        assert (previews.is_sensitive ());
        bool enabled = !previews.active;
        previews.active = enabled;
        yield wait_preferences (dialog);
        assert (HoverPreviews.get_default ().enabled == enabled);
        yield library.run ((r) => { assert (r.state.setting ("video_previews") == (enabled ? "true" : "false")); });
        assert (searches.active);
        yield library.run ((r) => { assert (!r.activity.history_paused () && r.search.history_paused ()); });
        assert (searches.grab_focus ()); searches.active = false;
        for (int i = 0; i < 500 && !searches.sensitive; i++) yield delay (10);
        assert (searches.sensitive && !live.active && !plays.active);
        yield library.run ((r) => { assert (!r.activity.history_paused () && !r.search.history_paused ()); });
        plays.active = true; yield wait_preferences (dialog);
        searches.active = true;
        for (int i = 0; i < 500 && !searches.sensitive; i++) yield delay (10);
        assert (searches.sensitive);
        yield library.run ((r) => { assert (r.activity.history_paused () && r.search.history_paused ()); });
        searches.grab_focus (); yield delay ();
        var plays_group = plays.get_ancestor (typeof (Adw.PreferencesGroup));
        var privacy_scroll = plays_group.get_ancestor (typeof (Gtk.ScrolledWindow)) as Gtk.ScrolledWindow;
        Graphene.Rect bounds;
        assert (privacy_scroll != null);
        assert (plays_group.compute_bounds (privacy_scroll, out bounds));
        privacy_scroll.vadjustment.value += bounds.origin.y - 12; yield delay ();
        assert (plays.get_mapped () && searches.get_mapped () && dialog.visible_page_name == "privacy");
        if (theme == Adw.ColorScheme.FORCE_DARK) assert (((Gtk.Widget) dialog.get_native ()).get_width () <= 390);
        yield capture ((Gtk.Widget) dialog.get_native (), theme == Adw.ColorScheme.FORCE_LIGHT ?
            "history-preferences-light" : "history-preferences-dark-narrow");
        assert (dialog.close ()); yield delay ();
        window.set_default_size (390, 850); yield delay ();
    }
    window.destroy (); yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void exercise_mcp_preferences (Adw.Application app) throws Error {
    string path = Path.build_filename (fixture_cache_directory, "mcp.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var coordinator = new PlaybackCoordinator (library, provider, new FakePlayer ());
    var saved = new LibraryService (library, provider);
    var downloads = new DownloadManager (library, new FakeDownloader ());
    var server = new McpServer (coordinator, provider, saved, downloads);
    yield coordinator.restore ();
    yield server.restore ();
    var window = new Anthology.Window (app, coordinator, provider, new Gtk.Box (Gtk.Orientation.VERTICAL, 0));
    window.mcp_server = server;
    window.present ();
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme;
        window.lookup_action ("preferences").activate (null);
        yield delay ();
        var dialog = find_preferences (window);
        assert (dialog != null);
        dialog.visible_page_name = "privacy";
        yield delay ();
        var toggle = find_action_row (dialog, "Enable MCP Server") as Adw.SwitchRow;
        assert (toggle != null && toggle.get_mapped () && toggle.grab_focus ());
        assert (!toggle.active && !server.enabled);
        toggle.activate ();
        for (int attempt = 0; !server.enabled && attempt < 100; attempt++) yield delay (10);
        assert (server.enabled && toggle.active);
        var access = find_action_row (dialog, "Client Access") as Adw.ComboRow;
        assert (access != null && access.selected == 0 && access.grab_focus ());
        access.selected = 1;
        while (server.changing) yield delay (10);
        assert (server.permissions == McpServer.PLAYBACK);
        access.selected = 3;
        yield delay ();
        foreach (string name in new string[] {"Control Playback", "Edit Library", "Manage Downloads", "Access History"}) {
            var permission = find_action_row (dialog, name) as Adw.SwitchRow;
            assert (permission != null && permission.get_mapped () && permission.grab_focus ());
            assert (permission.active == (name == "Control Playback"));
            assert (permission.subtitle != null && permission.subtitle != "");
        }
        var history = find_action_row (dialog, "Access History") as Adw.SwitchRow;
        history.activate ();
        for (int attempt = 0; attempt < 100 && (!history.active || server.changing); attempt++) yield delay (10);
        assert (server.permissions == (McpServer.PLAYBACK | McpServer.HISTORY));
        access.selected = 0;
        while (server.changing) yield delay (10);
        assert (server.permissions == 0);
        var group = toggle.get_ancestor (typeof (Adw.PreferencesGroup));
        var scroll = group.get_ancestor (typeof (Gtk.ScrolledWindow)) as Gtk.ScrolledWindow;
        Graphene.Rect bounds;
        assert (scroll != null);
        assert (group.compute_bounds (scroll, out bounds));
        scroll.vadjustment.value += bounds.origin.y - 12;
        yield delay ();
        yield capture ((Gtk.Widget) dialog.get_native (), theme == Adw.ColorScheme.FORCE_LIGHT ?
            "mcp-preferences-light" : "mcp-preferences-dark");
        var copy = find_icon_button (dialog, "Copy Connection Command", true);
        assert (copy != null && copy.grab_focus ());
        var command = copy.get_ancestor (typeof (Adw.EntryRow)) as Adw.EntryRow;
        assert (command != null && !command.editable && command.text.has_suffix (" --mcp"));
        copy.clicked ();
        assert ((yield dialog.get_clipboard ().read_text_async (null)) == command.text);
        var help = find_button (dialog, "Help", true);
        assert (help != null && help.grab_focus ());
        help.clicked ();
        yield delay ();
        var guide = window.get_visible_dialog () as Adw.AlertDialog;
        assert (guide != null && guide.heading == "Connect an MCP Client");
        var close = find_button (guide, "Close", true);
        assert (close != null && close.grab_focus ());
        close.clicked ();
        yield delay ();
        assert (window.get_visible_dialog () == dialog);
        toggle.activate ();
        for (int attempt = 0; (server.enabled || server.changing) && attempt < 100; attempt++) yield delay (10);
        assert (!server.enabled && !toggle.active);
        yield library.run ((r) => { assert (r.state.setting ("mcp_enabled") == "false"); });
        assert (dialog.close ());
        yield delay ();
    }
    yield window.prepare_close ();
    window.destroy ();
    yield server.close ();
    yield coordinator.close ();
    yield saved.close ();
    yield downloads.close ();
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (fixture_cache_directory);
}

private async void exercise_search_toggle (Adw.Application app) throws Error {
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    string path = Path.build_filename (fixture_cache_directory, "search-toggle.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new UserFlowProvider ();
    var coordinator = new PlaybackCoordinator (library, provider, new FakePlayer ());
    yield coordinator.restore ();
    coordinator.recommendations = new RecommendationService (library, provider);
    var service = new LibraryService (library, provider);
    var downloads = new DownloadManager (library, new FakeDownloader ());
    service.downloads = downloads;
    string job_id = "";
    yield library.run ((r) => {
        r.state.set_setting ("live_search_suggestions", "true");
        var item = new MediaItem ("private0001", "video", "Private fixture video");
        var stored = LibraryService.save_item (r, item, "video");
        r.catalog.like (stored.id, "video", true);
        r.activity.record_play (stored.id, "video");
        var playlist = r.playlists.create ("Private fixture playlist", "video");
        r.playlists.append (playlist.id, stored.id);
        job_id = r.downloads.request (stored.id, "video", 720, fixture_cache_directory, null, true).id;
        r.downloads.transition (job_id, "cancelled");
    });
    yield downloads.start ();
    var window = new Anthology.Window (app, coordinator, provider, new Gtk.Box (Gtk.Orientation.VERTICAL, 0), service);
    window.resizable = false;
    window.set_default_size (1240, 660);
    window.present (); yield delay (250);
    foreach (int width in new int[] {1240, 390}) {
        window.set_default_size (width, 660);
        window.present (); yield delay (250);
        assert ((window.get_width () > 900) == (width > 900));
        var toggle = find_icon_button (window, "Search (Ctrl+F)", true) as Gtk.ToggleButton;
        assert (toggle != null && !toggle.active && !window.video.search.get_mapped ());
        string origin = window.video.destination;
        toggle.clicked (); yield delay (250);
        assert (toggle.active && window.video.search.get_mapped () && window.video.destination == origin);
        toggle.clicked (); yield delay (250);
        assert (!toggle.active && !window.video.search.get_mapped ());
        window.lookup_action ("search").activate (null); yield delay (250);
        assert (toggle.active && window.video.search.get_mapped ());
        window.lookup_action ("leave-fullscreen").activate (null); yield delay (250);
        assert (!toggle.active && !window.video.search.get_mapped () && window.video.destination == origin);
    }
    window.lookup_action ("search").activate (null); yield delay (250);
    window.video.search.text = "Fixture"; yield window.video.find (); yield delay (250);
    assert (window.video.destination == "search" && window.video.search.get_mapped ());
    assert (window.video.search.text == "Fixture");
    var result_page = window.video.navigation.visible_page;
    var field = window.video.search;
    var category = find_css_widget (result_page, "search-categories", true) as Gtk.DropDown;
    assert (category != null);
    field.text = "";
    category.selected = 2;
    yield wait_pane (window.video);
    assert (provider.last_search == "Fixture" && provider.last_category == "channel" && field.text == "");
    field.text = "Unsubmitted edit";
    category.selected = 3;
    yield wait_pane (window.video);
    assert (provider.last_search == "Fixture" && provider.last_category == "playlist" && field.text == "Unsubmitted edit");
    field.text = "Fixture";
    var scope = find_type (window.video.search_controls, typeof (Gtk.DropDown)) as Gtk.DropDown;
    assert (scope != null && scope.grab_focus ());
    assert (((Gtk.StringList) scope.model).get_string (1) == "Your Library");
    scope.selected = 1;
    yield wait_pane (window.video); yield delay ();
    int remote_calls = provider.calls;
    assert (field.grab_focus ());
    field.text = "Private fixture";
    yield delay (550);
    field.activate ();
    yield wait_pane (window.video); yield delay (250);
    assert (provider.calls == remote_calls && field.get_mapped () && field.text == "Private fixture");
    assert (window.video.navigation.visible_page == result_page && window.video.result_count == 2);
    var video_card = find_card (result_page, "video");
    assert (video_card != null);
    foreach (string source in new string[] {"Likes", "History", "Playlist Entry", "Downloads"})
        assert (video_card.subtitle.contains (source));
    yield library.run_read ((r) => {
        foreach (var suggestion in r.search.suggestions ("video", "Private fixture"))
            assert (suggestion.source != "history");
    });
    foreach (int width in new int[] {1240, 360}) {
        window.set_default_size (width, 660); yield delay (250);
        foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
            assert_inside_window (field, window);
            assert_inside_window (scope, window);
            yield capture (window, "library-search-%d-%s".printf (width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
        }
    }
    var playlist_card = find_card (result_page, "playlist");
    assert (playlist_card != null);
    playlist_card.activated ();
    yield wait_pane (window.video); yield delay ();
    assert (window.video.navigation.visible_page != result_page);
    assert (has_label (window.video.navigation.visible_page, "Private fixture playlist"));
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.video.navigation.visible_page == result_page);
    playlist_card.activated (); yield wait_pane (window.video); yield delay ();
    find_button (window.video.navigation.visible_page, "Delete Playlist…").clicked ();
    yield wait_pane (window.video); yield delay ();
    var deletion = find_message_dialog ("Delete “Private fixture playlist”?");
    assert (deletion != null);
    deletion.response ("delete"); deletion.close (); yield wait_pane (window.video); yield delay ();
    assert (window.video.navigation.visible_page == result_page && window.video.result_count == 1);
    assert (find_card (result_page, "playlist") == null);
    video_card = find_card (result_page, "video");
    assert (!video_card.subtitle.contains ("Playlist Entry"));
    field.text = "Unsubmitted draft";
    assert (video_card.activate_action ("library.like", null));
    yield delay (); yield wait_pane (window.video); yield delay ();
    assert (field.text == "Unsubmitted draft" && provider.calls == remote_calls);
    assert (!find_card (result_page, "video").subtitle.contains ("Likes"));
    yield downloads.release (job_id);
    while (downloads.working) yield delay (10);
    yield wait_pane (window.video); yield delay ();
    assert (find_card (result_page, "video").subtitle == "History");
    scope.selected = 0;
    yield delay (550);
    assert (provider.calls == remote_calls && field.text == "");

    category.selected = 0;
    yield wait_pane (window.video);
    assert (provider.calls == remote_calls && field.text == "");

    // An empty scope must stay empty when Downloads refreshes in the background.
    scope.selected = 1;
    downloads.refresh ();
    while (downloads.working) yield delay (10);
    yield wait_pane (window.video); yield delay ();
    assert (field.get_mapped () && field.text == "" && window.video.state_name == "status");
    assert (window.video.result_count == 0 && provider.calls == remote_calls);
    assert (find_visible_label (result_page, "Search Your Library") != null);
    scope.selected = 0;

    window.lookup_action ("back").activate (null); yield delay ();
    var origin_page = window.video.navigation.visible_page;
    var header = find_icon_button (window, "Search (Ctrl+F)", true);
    assert (header != null && header.grab_focus ());
    window.focus_search (); yield delay ();
    provider.slow = true;
    provider.response_delay_ms = 350;
    field.text = "Obsolete fixture";
    field.activate ();
    yield delay (35);
    assert (window.video.working && window.video.destination == "search");
    field.stop_search ();
    yield wait_pane (window.video); yield delay ();
    assert (provider.cancelled && window.video.navigation.visible_page == origin_page);
    assert (!field.get_mapped ());
    assert (window.get_focus () == header || window.get_focus ()?.is_ancestor (header) == true);
    provider.slow = false;
    window.lookup_action ("section").activate (new Variant.string ("music"));
    window.focus_search ();
    window.music.search.text = "Song fixture";
    window.music.search.activate ();
    yield wait_pane (window.music); yield delay ();
    var music_page = window.music.navigation.visible_page;
    var categories = find_css_widget (music_page, "search-categories", true) as Gtk.DropDown;
    assert (categories != null && categories.grab_focus ());
    assert (categories.model.get_n_items () == 5 && ((Gtk.StringList) categories.model).get_string (4) == "Videos");
    foreach (int width in new int[] {360, 1240}) {
        window.set_default_size (width, 660);
        yield delay (350);
        yield capture (window, "song-search-%d".printf (width));
        var song = find_card (music_page, "song");
        if (song == null || !song.has_css_class (width == 360 ? "media-row" : "media-card"))
            error ("Song search layout at %d px (actual %d, content %d, %u results, classes %s)",
                width, window.get_width (), music_page.get_width (), window.music.result_count,
                song == null ? "no song" : string.joinv (",", song.get_css_classes ()));
        assert_inside_window (categories, window);
        foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = theme; yield delay ();
            yield capture (window, "song-search-%d-%s".printf (width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
        }
    }
    yield window.prepare_close (); window.destroy ();

    var scratch = new Gtk.Window ();
    VirtualMediaView? view = new VirtualMediaView (library, "music", true);
    view.append (new LibraryResult (new MediaItem ("aaaaaaaaaaa", "song", "Teardown fixture")));
    scratch.child = view.widget;
    scratch.present (); yield delay (250);
    assert (view.bound_count > 0);
    var reference = WeakRef (view);
    view = null;
    assert (reference.get () == null);
    scratch.destroy ();
    yield service.close (); yield coordinator.close (); yield downloads.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (fixture_cache_directory);
}

private async void exercise_ui (Adw.Application app) throws Error {
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "search-toggle") { yield exercise_search_toggle (app); return; }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "mcp-preferences") { yield exercise_mcp_preferences (app); return; }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "history-preferences") { yield exercise_history_preferences (app); return; }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "card-sizing") { yield exercise_card_sizing (); return; }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "community") { yield exercise_community (app); return; }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "motion") {
        yield exercise_shelf_motion ();
        yield exercise_hover_previews ();
        yield exercise_player_gestures (app);
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "loading") {
        yield exercise_loading ();
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "artwork") {
        seed_artwork ();
        yield exercise_viewport_artwork ();
        yield exercise_scrollable_artwork ();
        yield exercise_creator_carousel ();
        yield exercise_collection_carousel ();
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "collection-carousel") {
        seed_artwork ();
        yield exercise_collection_carousel ();
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "library-search") {
        yield exercise_history_paging ();
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "music-home") {
        yield exercise_music_home (app);
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "collaborators") {
        yield exercise_collaborator_links ();
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "portraits") {
        yield exercise_creator_portraits ();
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "video-layout") {
        yield exercise_video_layout (app);
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "navigation") {
        yield exercise_sidebar_selection (app);
        yield exercise_navigation_and_music_layout (app);
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "sidebar") {
        yield exercise_sidebar_selection (app);
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "music-details") {
        yield exercise_music_details (app);
        yield exercise_navigation_and_music_layout (app);
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "home-history") {
        yield exercise_video_home (app);
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "user-flows") {
        yield exercise_user_flows (app);
        return;
    }
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "music-layout") {
        Gtk.Settings.get_default ().gtk_enable_animations = false;
        yield exercise_music_player_layout (app);
        return;
    }
    yield exercise_video_home (app);
    yield exercise_hover_previews ();
    yield exercise_queue_clicks (app);
    yield exercise_navigation_and_music_layout (app);
    string directory = DirUtils.make_tmp ("anthology-ui-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var provider = new FakeProvider ();
    provider.fixture_artwork = true; provider.fixture_video = true;
    seed_artwork ();
    yield exercise_viewport_artwork ();
    yield exercise_mixed_grids ();
    yield exercise_video_cards ();
    yield exercise_song_cards ();
    yield exercise_creator_carousel ();
    yield exercise_history_paging ();
    yield exercise_scroll_pager_lifecycle ();
    var saved = new LibraryService (library, provider);
    yield exercise_empty_library (saved);
    var downloads = new DownloadManager (library, new FakeDownloader ());
    yield downloads.start ();
    yield downloads.preferences (720);
    saved.downloads = downloads;
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    c.recommendations = new RecommendationService (library, provider);
    var window = new Anthology.Window (app, c, provider, new Gtk.DrawingArea (), saved);
    window.resizable = false;
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    window.present ();
    yield delay ();
    assert_window_headers (window);
    window.lookup_action ("search").activate (null);
    assert (window.get_focus () != null && window.get_focus ().is_ancestor (window.video.search));
    window.video.search.text = "Fixture";
    yield window.video.find ();
    assert (window.video.result_count == 3 && window.video.state_name == "results");
    yield delay ();
    assert_window_headers (window);
    assert (loaded_artwork (window.video) >= 1);
    assert_uniform_grid (window.video.navigation.visible_page);
    yield capture (window, "video-grid-light");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_DARK;
    yield delay (); yield capture (window, "video-grid-dark");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    var video_card = find_card (window.video.navigation.visible_page, "video");
    assert (video_card != null);
    assert (video_card.activate_action_variant ("mediacard.watch-state", new Variant.string ("watched")));
    yield wait_playback (c);
    yield library.run ((r) => { assert (r.activity.watch_state (video_card.item.id, "video").completed); });
    assert (video_card.activate_action_variant ("mediacard.watch-state", new Variant.string ("unwatched")));
    yield wait_playback (c);
    yield library.run ((r) => { assert (!r.activity.watch_state (video_card.item.id, "video").watched); });
    var search_page = window.video.navigation.visible_page;
    int queued = c.video.tracks.length;
    assert (video_card.activate_action ("mediacard.enqueue", null));
    yield wait_playback (c);
    assert (c.video.tracks.length == queued + 1 && window.visible_page == "browse");
    assert (window.video.navigation.visible_page == search_page && player.loads == 0);
    provider.slow = true; provider.response_delay_ms = 500;
    ((Gtk.Button) find_css_widget (video_card, "media-primary")).clicked ();
    yield delay (50);
    assert (find_css_widget (window, "player-loading", true) != null);
    assert (!has_toast (window, "Opening media…"));
    yield capture (window, "video-loading");
    yield wait_playback (c); yield delay ();
    provider.slow = false;
    assert (window.visible_page == "player" && c.mode == "video" && player.loads == 1);
    assert_window_headers (window);
    assert_video_control_row (window);
    var pane = find_css_widget (window, "player-pane") as PlayerPane;
    assert (pane != null);
    window.focus_search (); yield delay ();
    assert (window.video.search.get_mapped ());
    assert (!pane.handle_video_key (Gdk.Key.space, 0));
    assert (!pane.handle_video_key (Gdk.Key.f, 0));
    window.lookup_action ("leave-fullscreen").activate (null); yield delay ();
    var surface = find_video_surface (pane);
    assert (surface != null && surface.grab_focus ());
    string original_query = window.video.search.text;
    window.focus_search (); yield delay ();
    window.video.search.text = "Search from the player";
    yield window.video.find (); yield delay ();
    assert (window.visible_page == "browse" && window.video.navigation.visible_page != search_page);
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.visible_page == "player" && window.video.navigation.visible_page == search_page);
    assert (window.video.search.text == original_query && window.get_focus () == surface && player.loads == 1);
    player.seconds = 30;
    assert (pane.handle_video_key (Gdk.Key.Right, 0) && player.seconds == 35);
    assert (pane.handle_video_key (Gdk.Key.Left, 0) && player.seconds == 30);
    assert (!pane.handle_video_key (Gdk.Key.Right, Gdk.ModifierType.ALT_MASK));
    double saved_volume = player.volume;
    assert (pane.handle_video_key (Gdk.Key.m, 0) && player.volume == 0);
    assert (pane.handle_video_key (Gdk.Key.m, 0) && player.volume == saved_volume);
    assert (pane.handle_video_key (Gdk.Key.space, 0) && player.paused);
    yield wait_playback (c);
    pane.video_clicked (1);
    yield delay (Gtk.Settings.get_default ().gtk_double_click_time + 30);
    assert (!player.paused);
    pane.video_clicked (1, true);
    yield delay (Gtk.Settings.get_default ().gtk_double_click_time + 30);
    assert (!player.paused);
    // Leaving the player must cancel a pending single-click action.
    pane.video_clicked (1); window.show_browser (); yield delay ();
    yield delay (Gtk.Settings.get_default ().gtk_double_click_time + 30);
    assert (!player.paused);
    window.show_player (); yield delay ();
    assert (!has_label (window, "Playing"));
    var watch = find_css_widget (pane, "watch-details");
    var watch_actions = find_menu (watch, "More Media Actions", true);
    assert (watch_actions != null && watch_actions.menu_model != null);
    assert (find_button (watch, "Add to Playlist…", true) == null && find_button (watch, "View Details", true) == null);
    watch_actions.popup (); yield delay ();
    assert (has_label (watch_actions.popover, "Add to Playlist…") && has_label (watch_actions.popover, "Download…"));
    watch_actions.popdown (); yield delay ();
    assert (WatchDetails.description_markup ("<b>Plain</b> https://example.com/?a=1&b=2.") ==
        "&lt;b&gt;Plain&lt;/b&gt; <a href=\"https://example.com/?a=1&amp;b=2\">https://example.com/?a=1&amp;b=2</a>.");
    assert (WatchDetails.description_markup ("(https://example.com/path) and javascript:bad") ==
        "(<a href=\"https://example.com/path\">https://example.com/path</a>) and javascript:bad");
    var description = find_css_widget (watch, "video-description") as Gtk.Label;
    assert (description != null && description.label != "" && description.lines == 4);
    var expand_description = find_button (watch, "Show More");
    assert (expand_description != null && expand_description.visible);
    expand_description.clicked ();
    assert (description.lines < 0 && expand_description.label == "Show Less");
    expand_description.clicked ();
    assert (description.lines == 4 && expand_description.label == "Show More");
    var watch_scroll = mapped_scroll (pane);
    assert (watch_scroll != null && watch_scroll.vadjustment.upper > watch_scroll.vadjustment.page_size);
    watch_scroll.vadjustment.value = 100;
    double watch_offset = watch_scroll.vadjustment.value;
    c.current_item.description = "Public description with https://example.com/watch?a=1&b=2.\n" + c.current_item.description;
    c.changed (); yield delay ();
    assert (description.use_markup && description.label.contains ("<a href="));
    assert ((watch_scroll.vadjustment.value - watch_offset).abs () < 1);
    watch_scroll.vadjustment.value = 0;
    yield capture (window, "video-player-light");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_DARK;
    yield delay (); yield capture (window, "video-player-dark");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    var video_settings = find_menu (window, "Playback Settings", true);
    assert (video_settings != null);
    yield open_playback_popover (video_settings);
    foreach (string label in new string[] {"View Details", "Share…", "Copy Link", "Copy link at current time", "Like", "Add to Playlist…", "Download…"})
        assert (find_button (video_settings.popover, label, true) == null);
    var playback_quality = find_dropdown (video_settings.popover, "Video quality");
    assert (playback_quality != null && playback_quality.selected == 6);
    player.seconds = 30; c.set_paused (true);
    playback_quality.selected = 5; yield wait_playback (c);
    assert (c.video_height == 720 && player.seconds == 30 && player.paused);
    yield library.run ((r) => { assert (r.state.setting ("playback_height") == "720"); });
    playback_quality.selected = 6; yield wait_playback (c);
    assert (c.video_height == 1080 && player.seconds == 30 && player.paused);
    c.set_paused (false);
    var video_speed = find_speed (video_settings.popover);
    assert (video_speed != null); video_speed.selected = 3;
    assert (player.playback_rate == 1.5);
    yield capture (video_settings.popover, "playback-settings-light");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_DARK;
    yield delay (); yield capture (video_settings.popover, "playback-settings-dark");
    video_speed.selected = 1; assert (player.playback_rate == 1);
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    video_settings.popdown ();
    var video_volume = find_volume (window);
    assert (video_volume != null); video_volume.value = 0.35;
    assert (Math.fabs (player.volume - 0.35) < 0.001);
    var overlay_play = find_icon_button (window, "Play or Pause (Ctrl+Space)", true);
    assert (overlay_play != null && overlay_play.grab_focus ());
    yield delay (4300);
    var overlay_controls = find_css_widget (window, "video-controls", true);
    assert (overlay_controls != null);
    assert (((Gtk.Revealer) overlay_controls.get_parent ()).reveal_child);
    bool was_paused = player.paused;
    pane.video_clicked (1); pane.video_clicked (2);
    yield delay (Gtk.Settings.get_default ().gtk_double_click_time + 100);
    for (int attempt = 0; !window.fullscreened && attempt < 200; attempt++) yield delay (10);
    assert (window.fullscreened && mapped_headers (window) == 0 && player.paused == was_paused);
    assert ("Escape" in app.get_accels_for_action ("win.leave-fullscreen"));
    yield capture (window, "video-fullscreen");
    assert (surface.grab_focus ());
    assert (pane.handle_video_key (Gdk.Key.f, 0)); yield delay (500);
    assert (!window.fullscreened && window.visible_page == "player");
    assert_window_headers (window);
    assert (find_icon_button (window, "Collapse Player", true) == null);
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.visible_page == "browse" && window.video.navigation.visible_page == search_page);
    yield assert_collapsed_player (window, c);
    assert (window.video.search.text == "Fixture");
    provider.paginated = true;
    yield window.video.find ();
    provider.page_fail = true;
    yield window.video.find (true);
    assert (window.video.result_count == 3 && window.video.state_name == "results");
    provider.page_fail = false;
    yield window.video.find (true);
    assert (window.video.result_count == 6);
    provider.paginated = false;
    // Scroll-triggered pagination appends one provider page without a button.
    provider.fixture_repetitions = 12; provider.paginated = true;
    yield window.video.find (); yield delay ();
    var paging_scroll = mapped_scroll (window.video.navigation.visible_page);
    assert (paging_scroll != null && window.video.result_count == 36);
    int paging_calls = provider.calls;
    paging_scroll.vadjustment.value = paging_scroll.vadjustment.upper - paging_scroll.vadjustment.page_size;
    yield delay (500); yield wait_pane (window.video);
    assert (window.video.result_count == 72 && provider.calls == paging_calls + 1);
    assert (find_button (window.video.navigation.visible_page, "Load More") == null);
    provider.paginated = false;
    // Leaving and returning to the player or a creator preserves the exact results page and scroll.
    provider.fixture_repetitions = 12;
    yield window.video.find (); yield delay ();
    var results_scroll = mapped_scroll (window.video.navigation.visible_page);
    assert (results_scroll != null && results_scroll.vadjustment.upper > results_scroll.vadjustment.page_size);
    // GtkListView converts the requested value to an item anchor during
    // allocation. Navigate from the painted position a user actually saw.
    double requested_scroll = double.min (160, results_scroll.vadjustment.upper - results_scroll.vadjustment.page_size);
    results_scroll.vadjustment.value = requested_scroll;
    assert (results_scroll.vadjustment.value == requested_scroll);
    yield paint_frame (results_scroll);
    double saved_scroll = results_scroll.vadjustment.value;
    assert (saved_scroll > 0);
    stdout.printf ("Search scroll before navigation: requested %.2f, painted %.2f, page %.2f, upper %.2f\n",
        requested_scroll, saved_scroll, results_scroll.vadjustment.page_size, results_scroll.vadjustment.upper);
    var player_stack = pane.get_parent () as Gtk.Stack;
    assert (player_stack != null);
    window.show_player ();
    yield wait_for_stack_page (player_stack, "player");
    window.lookup_action ("back").activate (null);
    // The stack helper waits for the first paint after the transition.
    // BrowsePane restores the saved adjustment on its second layout tick.
    yield wait_for_stack_page (player_stack, "browse");
    yield paint_frame (results_scroll);
    assert (window.visible_page == "browse" && window.video.search.text == "Fixture");
    if (Math.fabs (results_scroll.vadjustment.value - saved_scroll) >= 1)
        stderr.printf ("Watch Back scroll offset: expected %.2f, actual %.2f\n", saved_scroll, results_scroll.vadjustment.value);
    assert (Math.fabs (results_scroll.vadjustment.value - saved_scroll) < 1);
    window.video.show_item (new MediaItem ("UCfixture", "channel", "Fixture channel"));
    yield wait_pane (window.video); yield delay ();
    assert_window_headers (window);
    var channel_header = find_css_widget (window.video.navigation.visible_page, "detail-header");
    var channel_art = find_css_widget (channel_header, "artwork");
    var channel_name = find_css_widget (channel_header, "title-1");
    Graphene.Rect channel_art_bounds, channel_name_bounds;
    assert (channel_art.compute_bounds (channel_header, out channel_art_bounds));
    assert (channel_name.compute_bounds (channel_header, out channel_name_bounds));
    assert (channel_name_bounds.origin.x - channel_art_bounds.origin.x - channel_art_bounds.size.width <= 80);
    yield capture (window, "channel-header-light");
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.video.navigation.visible_page == search_page);
    assert (Math.fabs (results_scroll.vadjustment.value - saved_scroll) < 1);
    provider.fixture_repetitions = 1;
    window.video.show_item (new MediaItem ("aaaaaaaaaaa", "video", "Fixture video"));
    yield delay ();
    assert (provider.last_operation == "related" || provider.last_operation == "comments");
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "Fixture video"), "video", true);
    int loads = player.loads;
    window.lookup_action ("section").activate (new Variant.string ("music"));
    assert (window.section == "music" && window.video.search.text == "Fixture");
    window.music.search.text = "Fixture";
    yield window.music.find (); yield delay ();
    var music_card = find_card (window.music.navigation.visible_page, "song");
    assert (music_card != null);
    var music_search_page = window.music.navigation.visible_page;
    ((Gtk.Button) find_css_widget (music_card, "media-primary")).clicked ();
    yield wait_playback (c); yield delay ();
    assert (c.mode == "music" && window.visible_page == "browse");
    assert (window.music.navigation.visible_page == music_search_page);
    assert (player.loads == loads + 1); loads = player.loads;
    yield capture (window, "music-search-light");
    window.show_player (); yield delay ();
    assert_window_headers (window); yield capture (window, "music-player-light");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_DARK;
    yield delay (); yield capture (window, "music-player-dark");
    Adw.StyleManager.get_default ().color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    var second_song = new MediaItem ("bbbbbbbbbbb", "song", "Second fixture song");
    second_song.artwork_uri = "https://i.ytimg.com/vi/fixture-art-2/hqdefault.jpg";
    yield c.add (second_song, "music");
    var music_shuffle = find_icon_button (window, "Shuffle", true) as Gtk.ToggleButton;
    assert (music_shuffle != null); music_shuffle.active = true; yield wait_playback (c);
    assert (c.music.shuffle);
    var music_next = find_icon_button (window, "Next (Ctrl+Alt+Right)", true);
    assert (music_next != null); music_next.clicked (); yield wait_playback (c);
    assert (c.current_item.id == "bbbbbbbbbbb");
    var music_repeat = find_icon_button (window, "Repeat Off", true);
    assert (music_repeat != null); music_repeat.clicked (); yield wait_playback (c);
    assert (c.music.repeat_mode == "all");
    music_repeat.clicked (); yield wait_playback (c);
    assert (c.music.repeat_mode == "one");
    int before_repeat = player.loads;
    yield c.advance (true);
    assert (c.current_item.id == "bbbbbbbbbbb" && player.loads == before_repeat + 1);
    music_repeat.clicked (); yield wait_playback (c);
    assert (c.music.repeat_mode == "off");
    music_shuffle.active = false; yield wait_playback (c); assert (!c.music.shuffle);
    loads = player.loads;
    var music_settings = find_menu (window, "Song Options", true);
    assert (music_settings != null);
    yield open_playback_popover (music_settings);
    var music_speed = find_speed (music_settings.popover);
    assert (music_speed != null); music_speed.selected = 2; assert (player.playback_rate == 1.25);
    music_speed.selected = 1;
    var collapse_music = find_button (music_settings.popover, "Collapse Player", true);
    assert (collapse_music != null); collapse_music.clicked (); yield delay ();
    assert (window.visible_page == "browse" && window.music.navigation.visible_page == music_search_page);
    yield assert_collapsed_player (window, c);
    window.music.show_item (new MediaItem ("UCfixture", "artist", "Fixture artist"));
    yield delay ();
    assert (provider.last_operation == "artist");
    window.music.show_item (new MediaItem ("MPREfixture", "album", "Fixture album"));
    yield delay ();
    assert (provider.last_operation == "album" && player.loads == loads);
    // Persist subscriptions/follows/likes using the actual detail controls.
    yield wait_pane (window.music);
    window.music.show_item (new MediaItem ("UCfixture", "artist", "Fixture artist"));
    yield wait_pane (window.music);
    var follow = find_button (window.music.navigation.visible_page, "Follow");
    assert (follow != null && follow.sensitive); follow.clicked ();
    yield wait_pane (window.music);
    // Follow state loads when a real visible control maps. Select Video before
    // exercising its subscription button, as a user would.
    window.lookup_action ("section").activate (new Variant.string ("video"));
    window.video.show_item (new MediaItem ("UCfixture", "channel", "Fixture channel"));
    yield wait_pane (window.video);
    CreatorFollowButton? subscribe = null;
    for (int attempt = 0; attempt < 150; attempt++) {
        subscribe = find_type (window.video.navigation.visible_page, typeof (CreatorFollowButton)) as CreatorFollowButton;
        if (subscribe != null && subscribe.get_mapped () && !subscribe.working && subscribe.sensitive) break;
        yield delay (10);
    }
    yield library.run ((r) => { assert (!r.catalog.is_followed ("UCfixture", "channel")); });
    assert (subscribe != null && subscribe.get_mapped () && subscribe.sensitive && !subscribe.followed);
    assert (has_label (subscribe, "Subscribe")); subscribe.clicked ();
    yield wait_pane (window.video);
    assert (subscribe.followed && has_label (subscribe, "Unsubscribe"));
    window.lookup_action ("section").activate (new Variant.string ("music"));
    window.music.show_item (new MediaItem ("aaaaaaaaaaa", "song", "Fixture song"));
    yield wait_pane (window.music);
    var download = find_button (window.music.navigation.visible_page, "Download…");
    assert (download != null); download.clicked ();
    yield delay ();
    DownloadDialog? download_dialog = null;
    var download_tops = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < download_tops.get_n_items (); i++) {
        var candidate = download_tops.get_item (i) as DownloadDialog;
        if (candidate != null) download_dialog = candidate;
    }
    assert (download_dialog != null);
    var format_row = find_action_row (download_dialog, "Format");
    var quality_row = find_action_row (download_dialog, "Video Quality");
    var download_format = find_type (format_row, typeof (Gtk.DropDown)) as Gtk.DropDown;
    assert (download_format != null && download_format.selected == 1 && !quality_row.visible);
    download_format.selected = 0;
    assert (quality_row.visible);
    download_format.selected = 1;
    assert (!quality_row.visible);
    yield capture (download_dialog, "download-options");
    download_dialog.response ("save");
    yield delay ();
    while (downloads.working) yield delay (10);
    assert (downloads.rows.length == 1 && downloads.rows[0].job.state == "completed");
    assert (downloads.rows[0].job.variant == "audio");
    window.lookup_action ("downloads").activate (null);
    yield delay ();
    yield capture (window, "downloads-light");
    var download_style = Adw.StyleManager.get_default ();
    download_style.color_scheme = Adw.ColorScheme.FORCE_DARK;
    yield delay ();
    yield capture (window, "downloads-dark");
    download_style.color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    assert (find_button (window.downloads, "Download Preferences") == null);
    assert (find_button (window.downloads, "Verify Downloaded Files") == null);
    window.lookup_action ("preferences").activate (null);
    yield delay ();
    var download_preferences = find_preferences (window);
    assert (download_preferences != null);
    yield wait_preferences (download_preferences);
    assert (find_action_row (download_preferences, "Music download folder") != null);
    assert (find_action_row (download_preferences, "Video download folder") != null);
    var verify_downloads = find_action_row (download_preferences, "Verify Downloaded Files");
    assert (verify_downloads != null);
    verify_downloads.activated ();
    yield wait_preferences (download_preferences);
    assert (downloads.rows.length == 1 && downloads.rows[0].job.state == "completed");
    download_preferences.close (); yield delay ();
    window.show_browser ();
    yield wait_pane (window.music);
    Gtk.Button? like = null;
    for (int attempt = 0; attempt < 150; attempt++) {
        like = find_button (window.music.navigation.visible_page, "Like");
        if (like != null && like.get_mapped () && like.sensitive) break;
        yield delay (10);
    }
    assert (like != null && like.get_mapped () && like.sensitive); like.clicked ();
    yield wait_pane (window.music);
    yield library.run ((r) => {
        assert (r.catalog.follows ("artist").length == 1 && r.catalog.follows ("channel").length == 1);
        assert (r.catalog.likes ("music").length == 1);
    });
    window.music.show_library ();
    window.music.library_pane.show_category (3);
    yield wait_pane (window.music); yield delay ();
    assert_window_headers (window);
    var playlist_menu = find_menu (window.music.library_pane, "Add Playlist");
    assert (playlist_menu != null && playlist_menu.get_mapped ());
    playlist_menu.popup (); yield delay ();
    var create = find_button (playlist_menu.popover, "New Playlist…");
    assert (create != null); create.clicked ();
    yield delay ();
    Adw.MessageDialog? dialog = null;
    var top_levels = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < top_levels.get_n_items (); i++) {
        var candidate = top_levels.get_item (i) as Adw.MessageDialog;
        if (candidate != null) dialog = candidate;
    }
    assert (dialog != null);
    ((Gtk.Entry) dialog.extra_child).text = "Fixture local playlist";
    dialog.response ("save");
    yield wait_pane (window.music);
    Storage.Playlist? playlist = null;
    yield library.run ((r) => { playlist = r.playlists.list ("music")[0]; assert (!playlist.is_mirror); });
    window.music.show_item (new MediaItem ("aaaaaaaaaaa", "song", "Fixture song"));
    yield wait_pane (window.music);
    var add_to_playlist = find_button (window.music.navigation.visible_page, "Add to Playlist…");
    assert (add_to_playlist != null); add_to_playlist.clicked ();
    yield wait_pane (window.music);
    dialog = null;
    for (uint i = 0; i < top_levels.get_n_items (); i++) {
        var candidate = top_levels.get_item (i) as Adw.MessageDialog;
        if (candidate != null && candidate.visible) dialog = candidate;
    }
    assert (dialog != null);
    var choose = find_button (dialog, "Fixture local playlist"); assert (choose != null); choose.clicked ();
    yield wait_pane (window.music);
    yield library.run ((r) => { assert (r.playlists.entries (playlist.id).length == 1); });
    window.music.show_library ();
    window.music.library_pane.show_playlist (playlist);
    yield wait_pane (window.music);
    assert_window_headers (window);
    var playlist_play = find_button (window.music.navigation.visible_page, "Play");
    assert (playlist_play != null && playlist_play.sensitive);
    var opened_playlist_page = window.music.navigation.visible_page;
    playlist_play.clicked (); yield wait_playback (c);
    assert (c.music.tracks.length == 1 && c.current_item.id == "aaaaaaaaaaa");
    assert (window.visible_page == "browse" && window.music.navigation.visible_page == opened_playlist_page);
    var download_playlist = find_button (window.music.navigation.visible_page, "Download Playlist…");
    assert (download_playlist != null); download_playlist.clicked ();
    yield delay ();
    for (uint i = 0; i < download_tops.get_n_items (); i++) {
        var candidate = download_tops.get_item (i) as DownloadDialog;
        if (candidate != null && candidate.visible) candidate.response ("save");
    }
    yield delay ();
    while (downloads.working) yield delay (10);
    yield library.run ((r) => { assert (r.downloads.plans ().length == 1); });
    yield delay ();
    yield capture (window, "playlist");
    string original_entry = "";
    yield library.run ((r) => {
        original_entry = r.playlists.entries (playlist.id)[0].id;
        var second = r.catalog.save_media ("bbbbbbbbbbb", "song", "Second fixture song");
        r.playlists.append (playlist.id, second.id);
    });
    window.music.navigation.pop ();
    window.music.library_pane.show_playlist (playlist);
    yield wait_pane (window.music);
    // Icon buttons expose accessible labels via tooltips rather than button text.
    var rows_page = window.music.navigation.visible_page;
    var editable_track = find_card (rows_page, "song");
    assert (editable_track != null && count_menu_buttons (editable_track) == 1);
    assert (editable_track.activate_action ("playlist.move-down", null));
    yield wait_pane (window.music);
    yield library.run ((r) => { assert (r.playlists.entries (playlist.id)[1].id == original_entry); });
    var rename = find_button (rows_page, "Rename…"); rename.clicked ();
    yield delay ();
    dialog = null;
    for (uint i = 0; i < top_levels.get_n_items (); i++) {
        var candidate = top_levels.get_item (i) as Adw.MessageDialog;
        if (candidate != null && candidate.visible) dialog = candidate;
    }
    assert (dialog != null); ((Gtk.Entry) dialog.extra_child).text = "Renamed fixture playlist"; dialog.response ("save");
    yield wait_pane (window.music);
    yield library.run ((r) => { assert (r.playlists.get_playlist (playlist.id).title == "Renamed fixture playlist"); });
    editable_track = find_card (rows_page, "song");
    assert (editable_track != null && editable_track.activate_action ("playlist.remove", null));
    yield wait_pane (window.music);
    assert (has_label (rows_page, "Removed “Second fixture song” from playlist"));
    yield library.run ((r) => { assert (r.playlists.entries (playlist.id).length == 1); });
    Storage.Playlist? mirror = null;
    yield library.run ((r) => {
        mirror = r.playlists.create ("Fixture service mirror", "music", "PLfixture");
        r.playlists.apply_snapshot (mirror.id, new Storage.MirrorSnapshot ("Fixture service mirror",
            {new Storage.Entry (null, "unavailable-fixture", true, "Unavailable fixture item")}, true));
    });
    window.music.navigation.pop ();
    window.music.library_pane.show_playlist (mirror);
    yield wait_pane (window.music);
    assert (find_button (window.music.navigation.visible_page, "Rename…") == null);
    assert (find_card (window.music.navigation.visible_page) == null);
    yield delay ();
    yield capture (window, "mirror");
    window.music.navigation.pop ();
    yield delay ();
    yield capture (window, "library");
    // Keyboard actions operate without resetting browse state or playback.
    window.lookup_action ("back").activate (null);
    var search_origin = window.music.navigation.visible_page;
    window.lookup_action ("search").activate (null);
    yield delay ();
    assert (window.music.navigation.visible_page == search_origin && window.music.search.get_mapped ());
    assert (window.get_focus ().is_ancestor (window.music.search));
    yield c.add (new MediaItem ("bbbbbbbbbbb", "song", "Fixture & song"), "music");
    window.lookup_action ("queue").activate (null); yield delay ();
    assert (window.visible_page == "player");
    window.show_browser (); yield delay ();
    var repeat = find_icon_button (window, "Repeat Off", true);
    assert (repeat != null);
    repeat.clicked ();
    yield delay ();
    assert (c.music.repeat_mode == "all");
    repeat.clicked ();
    yield delay ();
    assert (c.music.repeat_mode == "one");
    repeat.clicked ();
    yield delay ();
    assert (c.music.repeat_mode == "off");
    var style = Adw.StyleManager.get_default ();
    style.color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    window.music.show_library ();
    window.music.library_pane.show_category (0);
    yield wait_pane (window.music);
    yield delay ();
    yield capture (window, "light");
    style.color_scheme = Adw.ColorScheme.FORCE_DARK;
    assert (style.dark);
    yield delay ();
    yield capture (window, "dark");
    window.music.show_home ();
    yield wait_pane (window.music);
    assert (window.music.state_name == "home" && window.music.home.count >= 1);
    var home_refresh = find_icon_button (window.music.home, "Refresh Home");
    assert (home_refresh != null); home_refresh.clicked ();
    yield wait_pane (window.music);
    style.color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    yield delay (); yield capture (window, "home-light");
    style.color_scheme = Adw.ColorScheme.FORCE_DARK;
    yield delay (); yield capture (window, "home-dark");
    var main_menu = find_main_menu (window);
    assert (main_menu != null);
    main_menu.popup ();
    yield delay (); yield capture (main_menu.popover, "desktop-menu-dark");
    style.color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    yield delay (); yield capture (main_menu.popover, "desktop-menu-light");
    main_menu.popdown ();
    var autoplay_row = find_autoplay (window);
    assert (autoplay_row != null && !autoplay_row.active);
    autoplay_row.active = true;
    while (c.busy) yield delay (10);
    assert (c.autoplay_music && !c.autoplay_video);
    window.lookup_action ("section").activate (new Variant.string ("video"));
    assert (autoplay_row.active && window.queue_section == "music");
    assert (window.section == "video" && c.mode == "music");
    repeat.clicked (); yield wait_playback (c);
    assert (c.music.repeat_mode == "all" && c.video.repeat_mode == "off");
    repeat.clicked (); yield wait_playback (c);
    window.lookup_action ("section").activate (new Variant.string ("music"));
    assert (autoplay_row.active && window.queue_section == "music");
    var home_card = find_card (window.music.home);
    assert (home_card != null && home_card.activate_action ("feedback.dismiss", null));
    yield wait_pane (window.music);
    assert (!window.music.home.activate_action ("home.reset", null));
    assert (find_menu (window.music.home, "Home options") == null);
    var menu_model = find_main_menu (window).menu_model;
    string[] expected_menu = {"Playback Statistics", "Preferences", "Help", "Keyboard Shortcuts", "About Anthology", "Quit"};
    assert (menu_model.get_n_items () == expected_menu.length);
    for (int index = 0; index < expected_menu.length; index++)
        assert (menu_model.get_item_attribute_value (index, Menu.ATTRIBUTE_LABEL, VariantType.STRING).get_string () == expected_menu[index]);
    window.lookup_action ("about").activate (null); yield delay ();
    var about = find_about (window);
    assert (about != null && about.version == Config.VERSION && about.application_name == "Anthology");
    assert (about.license_type == Gtk.License.GPL_3_0_ONLY && about.developer_name == "");
    assert (about.comments == "A private YouTube and YouTube Music client");
    assert (about.developers.length == 2 && about.developers[0] == "Vysp3r https://github.com/Vysp3r" &&
        about.developers[1] == "OpenAI Codex https://openai.com/codex/");
    yield capture ((Gtk.Widget) about.get_root (), "about-light");
    about.close (); yield delay ();
    window.lookup_action ("preferences").activate (null);
    yield delay ();
    var app_preferences = find_preferences (window);
    assert (app_preferences != null && app_preferences.get_mapped ());
    yield wait_preferences (app_preferences);
    assert (app_preferences.visible_page_name == "general");
    foreach (string name in new string[] {"general", "playback", "storage", "privacy"}) {
        app_preferences.visible_page_name = name; yield delay ();
        assert (app_preferences.visible_page_name == name);
        yield capture ((Gtk.Widget) app_preferences.get_root (), "preferences-" + name);
    }
    var reset_row = find_action_row (app_preferences, "Reset Recommendations…");
    assert (reset_row != null && find_action_row (app_preferences, "Clear Image Cache…") != null);
    var artwork_size = find_action_row (app_preferences, "Maximum cached images") as Adw.SpinRow;
    var song_limit = find_action_row (app_preferences, "Maximum cached songs") as Adw.SpinRow;
    assert (song_limit != null && song_limit.value == 250);
    song_limit.value = 100; yield wait_preferences (app_preferences);
    assert (c.music_cache.limit_songs == 100);
    yield library.run ((r) => { assert (r.state.setting ("music_cache_songs") == "100"); });
    song_limit.value = 250; yield wait_preferences (app_preferences);
    var metadata_size = find_action_row (app_preferences, "Maximum cached browsing items") as Adw.SpinRow;
    var metadata_clear = find_action_row (app_preferences, "Clear Browsing Cache…");
    assert (artwork_size != null && artwork_size.value == 256 && metadata_size != null && metadata_size.value == 512);
    assert (metadata_clear != null && find_action_row (app_preferences, "Image storage").subtitle.contains ("used"));
    artwork_size.value = 32; yield wait_preferences (app_preferences);
    assert (ArtworkCache.disk_limit_images == 32);
    metadata_size.value = 256; yield wait_preferences (app_preferences);
    yield library.run ((r) => {
        assert (r.state.setting ("artwork_cache_images") == "32" && r.state.cache_limit () == 256);
    });
    artwork_size.value = 256; yield wait_preferences (app_preferences);
    metadata_size.value = 512; yield wait_preferences (app_preferences);
    metadata_clear.activated (); yield delay ();
    var metadata_confirmation = find_confirmation ();
    assert (metadata_confirmation != null && metadata_confirmation.heading == "Clear Browsing Cache?");
    metadata_confirmation.response ("cancel"); metadata_confirmation.close ();
    yield wait_preferences (app_preferences);
    var tray_row = find_action_row (app_preferences, "Close to Tray") as Adw.SwitchRow;
    assert (tray_row != null && tray_row.active);
    assert (reset_row.grab_focus ());
    var pause_history = find_action_row (app_preferences, "Pause Playback History") as Adw.SwitchRow;
    var video_quality = find_action_row (app_preferences, "Maximum video quality") as Adw.ComboRow;
    assert (pause_history != null && !pause_history.active && video_quality != null);
    var preload_preference = find_action_row (app_preferences, "Songs to preload") as Adw.SpinRow;
    assert (preload_preference != null && preload_preference.value == 1);
    preload_preference.value = 3; yield wait_preferences (app_preferences);
    assert (c.music_preload == 3);
    preload_preference.value = 0; yield wait_preferences (app_preferences);
    assert (c.music_preload == 0);
    assert (find_action_row (app_preferences, "SponsorBlock") is Adw.SwitchRow);
    assert (find_action_row (app_preferences, "Return YouTube Dislike") is Adw.SwitchRow);
    pause_history.active = true;
    yield wait_preferences (app_preferences);
    yield library.run ((r) => { assert (r.activity.history_paused ()); });
    pause_history.active = false;
    yield wait_preferences (app_preferences);
    video_quality.selected = 5;
    yield wait_preferences (app_preferences);
    assert (downloads.height == 1080);
    yield library.run ((r) => { assert (r.state.setting ("download_height") == "1080"); });
    yield capture ((Gtk.Widget) app_preferences.get_root (), "preferences-light");
    style.color_scheme = Adw.ColorScheme.FORCE_DARK;
    yield delay (); yield capture ((Gtk.Widget) app_preferences.get_root (), "preferences-dark");
    style.color_scheme = Adw.ColorScheme.FORCE_LIGHT;
    reset_row.activated (); yield delay ();
    var reset_confirmation = find_confirmation ();
    assert (reset_confirmation != null && reset_confirmation.heading == "Reset Recommendations?");
    reset_confirmation.response ("cancel"); reset_confirmation.close ();
    yield wait_preferences (app_preferences);
    reset_row.activated (); yield delay ();
    reset_confirmation = find_confirmation ();
    assert (reset_confirmation != null); reset_confirmation.response ("clear"); reset_confirmation.close ();
    yield wait_preferences (app_preferences);
    yield wait_pane (window.music);
    app_preferences.close ();
    yield delay ();
    assert (window.music.home.count >= 1);
    yield window.prepare_close ();
    window.destroy ();
    // Give the narrow Home feed enough real local entries to require scrolling.
    yield library.run ((r) => {
        int index = 0;
        foreach (string id in new string[] {"ccccccccccc", "ddddddddddd", "eeeeeeeeeee"}) {
            var media = r.catalog.save_media (id, "video", "Anthology session %d".printf (++index), 180, false,
                "https://i.ytimg.com/vi/fixture-art-%d/hqdefault.jpg".printf (index - 1));
            r.catalog.like (media.id, "video");
        }
    });
    c.recommendations = new RecommendationService (library, provider);
    window = new Anthology.Window (app, c, provider, new Gtk.DrawingArea (), saved);
    window.set_default_size (390, 700);
    window.resizable = false;
    window.present ();
    yield delay ();
    assert (window.get_width () <= 500);
    assert_window_headers (window);
    yield assert_collapsed_player (window, c);
    assert_inside_window (window.video.navigation, window);
    assert_inside_window (find_main_menu (window), window);
    yield wait_pane (window.video); yield delay ();
    var narrow_home_scroll = mapped_scroll (window.video.home);
    assert (narrow_home_scroll != null);
    assert_scroll_fits_window (window, window.video.home);
    assert (Math.fabs (narrow_home_scroll.vadjustment.value - narrow_home_scroll.vadjustment.lower) < 1);
    assert (window.get_focus () == find_css_widget (window.video.home, "content-focus-anchor"));
    yield capture (window, "narrow");
    assert (narrow_home_scroll.vadjustment.upper > narrow_home_scroll.vadjustment.page_size);
    narrow_home_scroll.vadjustment.value = 120; yield delay ();
    assert (narrow_home_scroll.vadjustment.value > 0);
    window.video.show_library (); yield wait_pane (window.video); yield delay ();
    window.video.show_home (); yield wait_pane (window.video);
    yield delay ();
    assert (Math.fabs (narrow_home_scroll.vadjustment.value - narrow_home_scroll.vadjustment.lower) < 1);
    yield capture (window, "home-narrow");
    assert (Math.fabs (narrow_home_scroll.vadjustment.value - narrow_home_scroll.vadjustment.lower) < 1);
    assert (window.get_focus () == find_css_widget (window.video.home, "content-focus-anchor"));
    var home_heading = find_css_widget (window.video.home, "title-1");
    Graphene.Rect home_heading_bounds;
    assert (home_heading != null);
    assert (home_heading.compute_bounds (narrow_home_scroll, out home_heading_bounds));
    assert (home_heading_bounds.origin.y >= 0 && home_heading_bounds.origin.y < 100);
    assert_inside_window (home_heading, window);
    assert_scroll_fits_window (window, window.video.home);
    window.video.search.text = "Fixture"; yield window.video.find (); yield delay ();
    assert_uniform_grid (window.video.navigation.visible_page);
    window.video.show_home (); yield wait_pane (window.video); yield delay ();
    window.lookup_action ("downloads").activate (null);
    yield delay ();
    yield capture (window, "downloads-narrow");
    window.show_browser ();
    var narrow_detail_item = new MediaItem ("aaaaaaaaaaa", "video", "Fixture video");
    narrow_detail_item.artwork_uri = "https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg";
    narrow_detail_item.byline = "Anthology Studio";
    window.video.show_item (narrow_detail_item);
    yield wait_pane (window.video);
    yield wait_for_navigation_page (window.video);
    var narrow_play = find_button (window.video.navigation.visible_page, "Play");
    var narrow_save = find_button (window.video.navigation.visible_page, "Add to Playlist…");
    assert (narrow_play.get_mapped () && narrow_play.get_width () > 0 && narrow_play.get_height () > 0);
    assert (narrow_save.get_width () > 0 && narrow_save.get_height () > 0);
    assert_window_headers (window);
    assert_inside_window (window.video.navigation.visible_page, window);
    assert_inside_window (narrow_play, window);
    assert_inside_window (narrow_save, window);
    var first_detail_page = window.video.navigation.visible_page;
    var first_detail_scroll = mapped_scroll (first_detail_page);
    var detail_header = find_css_widget (first_detail_page, "detail-header");
    assert (first_detail_scroll != null && detail_header != null);
    assert_scroll_fits_window (window, first_detail_page);
    assert_inside_window (detail_header, window);
    assert (window.get_focus () == find_css_widget (first_detail_page, "content-focus-anchor"));
    assert (Math.fabs (first_detail_scroll.vadjustment.value - first_detail_scroll.vadjustment.lower) < 1);
    Graphene.Rect header_bounds;
    assert (detail_header.compute_bounds (first_detail_scroll, out header_bounds));
    assert (header_bounds.origin.y >= 0 && header_bounds.origin.y < 80);
    var detail_art = find_css_widget (detail_header, "artwork") as Artwork;
    assert (detail_art != null && detail_art.loaded);
    assert_inside_window (detail_art, window);
    Graphene.Rect detail_art_bounds;
    assert (detail_art.compute_bounds (first_detail_scroll, out detail_art_bounds));
    assert (detail_art_bounds.origin.y >= 0 && detail_art_bounds.origin.y + detail_art_bounds.size.height <= first_detail_scroll.get_height ());
    yield capture (window, "narrow-detail");
    assert (Math.fabs (first_detail_scroll.vadjustment.value - first_detail_scroll.vadjustment.lower) < 1);
    assert (window.get_focus () == find_css_widget (first_detail_page, "content-focus-anchor"));
    assert (detail_header.compute_bounds (first_detail_scroll, out header_bounds));
    assert (header_bounds.origin.y >= 0 && header_bounds.origin.y < 80);
    assert (first_detail_scroll.vadjustment.upper > first_detail_scroll.vadjustment.page_size);
    first_detail_scroll.vadjustment.value = double.min (180, first_detail_scroll.vadjustment.upper - first_detail_scroll.vadjustment.page_size);
    double detail_offset = first_detail_scroll.vadjustment.value;
    assert (detail_offset > 0);
    window.video.show_item (new MediaItem ("UCfixture", "channel", "Fixture channel"));
    yield wait_pane (window.video); yield delay ();
    var second_detail_scroll = mapped_scroll (window.video.navigation.visible_page);
    assert (second_detail_scroll != null && Math.fabs (second_detail_scroll.vadjustment.value - second_detail_scroll.vadjustment.lower) < 1);
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.video.navigation.visible_page == first_detail_page);
    assert (Math.fabs (first_detail_scroll.vadjustment.value - detail_offset) < 1);
    var detail_search = find_icon_button (window, "Search (Ctrl+F)", true);
    assert (detail_search != null && !window.video.search.get_mapped ());
    assert (narrow_play.grab_focus ());
    window.lookup_action ("search").activate (null); yield delay ();
    assert (window.video.navigation.visible_page == first_detail_page && window.video.search.get_mapped ());
    assert (((Gtk.ToggleButton) detail_search).active);
    detail_search.clicked (); yield delay ();
    assert (window.video.navigation.visible_page == first_detail_page && !window.video.search.get_mapped ());
    assert (window.get_focus () == narrow_play);
    window.lookup_action ("search").activate (null); yield delay ();
    window.video.search.text = "Fixture"; yield window.video.find (); yield delay ();
    assert (window.video.destination == "search");
    window.lookup_action ("back").activate (null); yield delay ();
    assert (window.video.navigation.visible_page == first_detail_page && window.get_focus () == narrow_play);
    window.video.show_library ();
    window.video.library_pane.show_category (3);
    yield wait_pane (window.video);
    yield delay ();
    assert_window_headers (window);
    assert_inside_window (window.video.navigation.visible_page, window);
    yield capture (window, "narrow-library");
    var narrow_video = new MediaItem ("aaaaaaaaaaa", "video", "Fixture video");
    narrow_video.artwork_uri = "https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg";
    yield c.add (narrow_video, "video", true);
    window.lookup_action ("player").activate (null);
    yield delay ();
    assert_window_headers (window);
    yield capture (window, "video-player-narrow");
    window.lookup_action ("section").activate (new Variant.string ("music"));
    var narrow_song = new MediaItem ("aaaaaaaaaaa", "song", "Fixture song");
    narrow_song.artwork_uri = "https://i.ytimg.com/vi/fixture-art-0/hqdefault.jpg";
    yield c.add (narrow_song, "music", true);
    window.show_player (); yield delay ();
    assert_window_headers (window); yield capture (window, "music-player-narrow");
    // Validate shortcuts resource and presentation.
    var builder = new Gtk.Builder.from_resource ("/com/vysp3r/Anthology/shortcuts.ui");
    var shortcuts = builder.get_object ("shortcuts") as Gtk.ShortcutsWindow;
    assert (shortcuts != null);
    shortcuts.transient_for = window;
    shortcuts.present ();
    yield delay ();
    shortcuts.destroy ();
    window.show_browser (); yield delay ();
    window.music.search.text = "Fixture";
    provider.fail = true;
    yield window.music.find ();
    assert (window.music.state_name == "status");
    provider.fail = false;
    provider.empty = true;
    yield window.music.find ();
    assert (window.music.result_count == 0 && window.music.state_name == "status");
    // Let the search page finish sliding in before measuring its loading view.
    yield wait_for_navigation_page (window.music);
    // A superseded response cannot replace newer search results.
    provider.slow = true; provider.response_delay_ms = 300;
    bool old_finished = false;
    window.music.find.begin (false, () => { old_finished = true; });
    assert (window.music.state_name == "loading");
    yield delay (50);
    assert (window.music.state_name == "loading");
    assert_scroll_fits_window (window, window.music.navigation.visible_page);
    provider.slow = false;
    provider.empty = false;
    yield window.music.find ();
    while (!old_finished) yield delay ();
    provider.response_delay_ms = 100;
    assert (window.music.result_count == 3 && window.music.state_name == "results");
    // Exercise the actual Enter signal so link routing cannot be undone by a
    // second search handler switching the window back to browsing.
    window.lookup_action ("section").activate (new Variant.string ("video"));
    window.focus_search ();
    provider.fixture_resolution_metadata = true;
    window.video.search.text = "https://youtu.be/aaaaaaaaaaa?t=32";
    window.video.search.activate ();
    yield wait_playback (c); yield wait_pane (window.video); yield delay ();
    assert (provider.last_resolution == "resolve_video");
    assert (window.visible_page == "player" && c.mode == "video" && c.current_item.id == "aaaaaaaaaaa");
    assert (Math.fabs (player.position - 32) < 0.001);
    assert (c.current_item.title == "Resolved fixture video" && c.current_item.byline == "Resolved fixture creator");
    var pasted_watch = find_css_widget (window, "watch-details", true);
    assert (pasted_watch != null);
    var pasted_heading = find_css_widget (pasted_watch, "title-2") as Gtk.Label;
    assert (pasted_heading != null && pasted_heading.label == "Resolved fixture video");
    assert (find_button (pasted_watch, "Resolved fixture creator") != null);
    window.lookup_action ("queue").activate (null); yield delay ();
    var pasted_queue = find_css_widget (window, "queue-pane", true);
    assert (pasted_queue == null && !window.lookup_action ("queue").get_enabled ());
    window.focus_search ();
    window.video.search.text = "https://music.youtube.com/watch?v=bbbbbbbbbbb&t=9";
    window.video.search.activate ();
    yield wait_playback (c); yield wait_pane (window.music); yield delay ();
    assert (provider.last_resolution == "resolve_music");
    assert (window.visible_page == "browse" && window.section == "music" && c.mode == "music");
    assert (Math.fabs (player.position - 9) < 0.001);
    window.music.search.text = "https://www.youtube.com/playlist?list=PLfixture";
    window.music.search.activate ();
    yield wait_pane (window.video); yield delay ();
    assert (window.visible_page == "browse" && window.section == "video");
    assert (provider.last_operation == "video_playlist" && window.video.destination == "detail");
    foreach (string invalid in new string[] {"https://example.invalid/recording", "file:///tmp/fixture.webm", "https://www.youtube.com/shorts/aaaaaaaaaaa"}) {
        int calls_before = provider.calls;
        window.video.search.text = invalid; window.video.search.activate ();
        yield wait_pane (window.video);
        assert (provider.calls == calls_before && window.video.state_name == "status");
        var link_status = find_status (window.video.navigation.visible_page);
        assert (link_status != null && link_status.title == "Could Not Open Link");
        assert (!link_status.description.contains (invalid));
    }
    provider.fixture_resolution_metadata = false;
    window.lookup_action ("section").activate (new Variant.string ("music"));
    window.music.search.text = "Fixture";
    provider.slow = true;
    bool finished = false;
    window.music.find.begin (false, () => { finished = true; });
    yield window.prepare_close ();
    assert (finished && provider.cancelled);
    window.destroy ();
    // Exercise the supported minimum width with the same content and controls.
    provider.slow = false;
    c.recommendations = new RecommendationService (library, provider);
    window = new Anthology.Window (app, c, provider, new Gtk.DrawingArea (), saved);
    window.set_default_size (360, 700); window.resizable = false; window.present (); yield delay ();
    assert (window.get_width () <= 360); assert_window_headers (window);
    yield assert_collapsed_player (window, c);
    assert_inside_window (window.video.navigation, window);
    assert_inside_window (find_main_menu (window), window);
    window.video.show_home (); yield wait_pane (window.video); yield delay ();
    assert_scroll_fits_window (window, window.video.home);
    assert_inside_window (find_css_widget (window.video.home, "title-1"), window);
    yield capture (window, "home-360");
    window.video.show_following (); yield wait_pane (window.video);
    assert (window.video.library_pane.active_category == 0 && window.video.destination == "following");
    window.video.show_library (); yield wait_pane (window.video);
    assert (window.video.library_pane.active_category == 3 && window.video.destination == "library");
    assert (find_visible_label (window, "Subscriptions") != null && find_visible_label (window, "Liked Videos") != null);
    window.video.show_library_category (1); yield wait_pane (window.video);
    assert (window.video.destination == "likes" && window.video.library_pane.active_category == 1);
    window.video.show_library_category (2); yield wait_pane (window.video);
    assert (window.video.destination == "history");
    window.video.library_pane.show_category (1); yield wait_pane (window.video);
    window.video.show_following (); yield wait_pane (window.video);
    window.video.show_library (); yield wait_pane (window.video);
    assert (window.video.library_pane.active_category == 3 && window.video.destination == "library");
    yield delay ();
    assert_inside_window (window.video.navigation.visible_page, window);
    yield c.add (narrow_video, "video", true); window.show_player ();
    yield wait_pane (window.video); yield delay ();
    assert_inside_window (find_css_widget (window, "video-controls", true), window);
    assert_video_control_row (window);
    yield capture (window, "video-player-360");
    yield c.add (narrow_song, "music", true); window.show_player (); yield delay ();
    assert_window_headers (window); yield capture (window, "music-player-360");
    window.lookup_action ("preferences").activate (null);
    yield delay ();
    var narrow_preferences = find_preferences (window);
    assert (narrow_preferences != null && narrow_preferences.get_mapped ());
    yield wait_preferences (narrow_preferences);
    narrow_preferences.visible_page_name = "privacy"; yield delay ();
    yield capture ((Gtk.Widget) narrow_preferences.get_root (), "preferences-narrow");
    var clear_history = find_action_row (narrow_preferences, "Clear Playback History…");
    assert (clear_history != null);
    clear_history.activated (); yield delay ();
    var confirmation = find_confirmation ();
    assert (confirmation != null); confirmation.response ("cancel"); confirmation.close ();
    yield wait_preferences (narrow_preferences);
    clear_history.activated (); yield delay ();
    confirmation = find_confirmation ();
    assert (confirmation != null); confirmation.response ("clear"); confirmation.close ();
    yield wait_preferences (narrow_preferences);
    yield library.run ((r) => { assert (r.activity.history ("video").length == 0 && r.activity.history ("music").length == 0); });
    narrow_preferences.visible_page_name = "storage"; yield delay ();
    var clear_cache = find_action_row (narrow_preferences, "Clear Image Cache…");
    assert (clear_cache != null && clear_cache.grab_focus ());
    clear_cache.activated (); yield delay ();
    confirmation = find_confirmation ();
    assert (confirmation != null && confirmation.heading == "Clear Image Cache?");
    confirmation.response ("cancel"); confirmation.close ();
    yield wait_preferences (narrow_preferences);
    clear_cache.activated (); yield delay ();
    confirmation = find_confirmation ();
    assert (confirmation != null); confirmation.response ("clear"); confirmation.close ();
    yield wait_preferences (narrow_preferences);
    clear_history.activated (); yield delay (50);
    assert (find_confirmation () != null);
    yield window.prepare_close ();
    assert (!narrow_preferences.working);
    narrow_preferences.close ();
    yield saved.close ();
    yield downloads.close ();
    yield c.close ();
    window.destroy ();
    // Exercise native renderer initialization and shutdown independently of the fake.
    yield exercise_radio_ui (app);
    var native = new MpvBackend ();
    bool ready = false;
    native.ready.connect (() => { ready = true; });
    var host = new Gtk.Window ();
    host.set_default_size (400, 300); host.resizable = false;
    host.child = native.view;
    host.present ();
    yield delay (300);
    assert (ready);
    yield native.close ();
    host.destroy ();
    yield library.run ((r) => { foreach (var file in r.downloads.files ()) FileUtils.unlink (file.path); });
    yield library.close ();
    FileUtils.unlink (path);
    FileUtils.unlink (path + "-wal");
    FileUtils.unlink (path + "-shm");
    DirUtils.remove (directory);
    yield ArtworkCache.clear ();
    DirUtils.remove (ArtworkCache.directory ());
    DirUtils.remove (Path.build_filename (fixture_cache_directory, "anthology"));
    DirUtils.remove (fixture_cache_directory);
}

private void guard_fixture_input () {
    // Tests drive focus and actions directly. Physical input on a shared
    // desktop must not edit fixture search text or activate fixture buttons.
    var windows = Gtk.Window.get_toplevels ();
    windows.items_changed.connect ((position, removed, added) => {
        for (uint i = position; i < position + added; i++) {
            var window = windows.get_item (i) as Gtk.Window;
            var input = new Gtk.EventControllerLegacy ();
            input.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            input.event.connect ((event) => {
                return event.get_event_type () in new Gdk.EventType[] {
                    Gdk.EventType.KEY_PRESS, Gdk.EventType.KEY_RELEASE,
                    Gdk.EventType.MOTION_NOTIFY, Gdk.EventType.ENTER_NOTIFY, Gdk.EventType.LEAVE_NOTIFY,
                    Gdk.EventType.BUTTON_PRESS, Gdk.EventType.BUTTON_RELEASE,
                    Gdk.EventType.SCROLL, Gdk.EventType.TOUCH_BEGIN,
                    Gdk.EventType.TOUCH_UPDATE, Gdk.EventType.TOUCH_END};
            });
            ((Gtk.Widget) window).add_controller (input);
        }
    });
}

private static int invalid_layout;

int main (string[] args) {
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") in new string[] {"motion", "music-details"}) {
        // Keep GTK diagnostics visible and fail on the allocation regression.
        Log.set_writer_func ((level, fields) => {
            if ((level & (LogLevelFlags.LEVEL_WARNING | LogLevelFlags.LEVEL_CRITICAL)) != 0) {
                string message = Log.writer_format_fields (level, fields, false);
                if ((message.contains ("Trying to snapshot GtkBox") && message.contains ("without a current allocation")) ||
                    (message.contains ("reports a minimum height") && message.contains ("Expect overlapping widgets")))
                    AtomicInt.set (ref invalid_layout, 1);
            }
            return Log.writer_default (level, fields);
        });
    }
    try { fixture_cache_directory = DirUtils.make_tmp ("anthology-ui-cache-XXXXXX"); }
    catch (Error e) { stderr.printf ("Could not create fixture cache.\n"); return 1; }
    Environment.set_variable ("XDG_CACHE_HOME", fixture_cache_directory, true);
    Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (fixture_cache_directory, "data"), true);
    Environment.set_variable ("XDG_CONFIG_HOME", Path.build_filename (fixture_cache_directory, "config"), true);
    if (Environment.get_variable ("ANTHOLOGY_UI_CHECK") == "mcp-preferences") {
        // Keep the fixture's local MCP address separate from the real app,
        // while continuing to use the same Wayland display.
        string? runtime = Environment.get_variable ("XDG_RUNTIME_DIR");
        string display = Environment.get_variable ("WAYLAND_DISPLAY") ?? "wayland-0";
        if (runtime != null && !Path.is_absolute (display))
            Environment.set_variable ("WAYLAND_DISPLAY", Path.build_filename (runtime, display), true);
        Environment.set_variable ("XDG_RUNTIME_DIR", fixture_cache_directory, true);
    }
    ArtworkCache.network_enabled = false;
    HoverPreviews.get_default ().network_enabled = false;
    Adw.init ();
    configure_icons ();
    guard_fixture_input ();
    var css = new Gtk.CssProvider ();
    css.load_from_resource ("/com/vysp3r/Anthology/style.css");
    Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
    var app = new Adw.Application ("com.vysp3r.Anthology.UICheck", ApplicationFlags.NON_UNIQUE);
    int result = 1;
    var tray_setting = new SimpleAction.stateful ("close-to-tray", null, new Variant.boolean (true));
    app.add_action (tray_setting);
    var quit_action = new SimpleAction ("quit", null);
    quit_action.activate.connect (() => { app.quit (); });
    app.add_action (quit_action);
    app.activate.connect (() => {
        app.hold ();
        exercise_ui.begin (app, (obj, res) => {
            try { exercise_ui.end (res); result = 0; stdout.printf ("Application UI checks passed.\n"); }
            catch (Error e) { stderr.printf ("UI check failed (code %d).\n", e.code); }
            app.release ();
            app.quit ();
        });
    });
    app.run (args);
    return AtomicInt.get (ref invalid_layout) != 0 ? 1 : result;
}
