using Anthology;

private string fixture_directory;
private async void delay (uint milliseconds = 10) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}
private bool menu_has (MenuModel menu, string text) {
    for (int i = 0; i < menu.get_n_items (); i++) {
        var label = menu.get_item_attribute_value (i, Menu.ATTRIBUTE_LABEL, VariantType.STRING);
        if (label != null && label.get_string () == text) return true;
        foreach (string link in new string[] {Menu.LINK_SECTION, Menu.LINK_SUBMENU}) {
            var child = menu.get_item_link (i, link);
            if (child != null && menu_has (child, text)) return true;
        }
    }
    return false;
}
private MediaCard? find_card (Gtk.Widget widget, string id) {
    if (widget is MediaCard && ((MediaCard) widget).item.id == id && widget.get_mapped ()) return widget as MediaCard;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_card (child, id); if (found != null) return found;
    }
    return null;
}
private Gtk.Button? button (Gtk.Widget widget, string text) {
    if (widget is Gtk.Button && ((Gtk.Button) widget).label == text) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = button (child, text); if (found != null) return found;
    }
    return null;
}
private Gtk.MenuButton? playlist_menu (Gtk.Widget widget) {
    if (widget is Gtk.MenuButton && widget.tooltip_text == "Playlist Actions" && widget.get_mapped ()) return widget as Gtk.MenuButton;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = playlist_menu (child); if (found != null) return found;
    }
    return null;
}
private async void wait_pane (BrowsePane pane) {
    for (int i = 0; i < 400 && pane.working; i++) yield delay ();
    assert (!pane.working); yield delay (80);
}
private async void assert_library_menu (MediaCard? card, string like) {
    assert (card != null);
    for (int i = 0; i < 300 && !menu_has (card.menu, like); i++) yield delay ();
    foreach (string label in new string[] {"Play", "Add to Queue", "View Details", "Share…", "Copy Link", "Add to Playlist…", like, "Download…"})
        assert (menu_has (card.menu, label));
}
private Adw.MessageDialog? confirmation (string heading = "Remove Playlist Downloads?") {
    var windows = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        var dialog = windows.get_item (i) as Adw.MessageDialog;
        if (dialog != null && dialog.heading == heading && dialog.get_visible ()) return dialog;
    }
    return null;
}

private async void capture (Gtk.Widget widget, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS"); if (directory == null) return;
    var paintable = new Gtk.WidgetPaintable (widget);
    var clock = widget.get_frame_clock ();
    bool painted = false;
    ulong handler = clock.after_paint.connect (() => { if (!painted) { painted = true; capture.callback (); } });
    widget.queue_draw (); clock.request_phase (Gdk.FrameClockPhase.PAINT); yield;
    clock.disconnect (handler);
    Idle.add (() => { capture.callback (); return Source.REMOVE; }); yield;
    var snapshot = new Gtk.Snapshot (); paintable.snapshot (snapshot, widget.get_width (), widget.get_height ());
    var node = snapshot.to_node (); assert (node != null);
    assert (widget.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (directory, name + ".png")));
}

private Gtk.MenuButton? watch_menu (Gtk.Widget widget) {
    if (widget is Gtk.MenuButton && widget.tooltip_text == "More Media Actions") return widget as Gtk.MenuButton;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = watch_menu (child); if (found != null) return found;
    }
    return null;
}

private Gtk.Widget? menu_label (Gtk.Widget widget, string label) {
    if (widget is Gtk.Label && ((Gtk.Label) widget).label == label) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = menu_label (child, label); if (found != null) return found;
    }
    return null;
}

private bool context_key (Gtk.Widget widget, uint key = Gdk.Key.Menu, Gdk.ModifierType modifiers = 0) {
    var controllers = widget.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var keys = controllers.get_item (i) as Gtk.EventControllerKey;
        if (keys != null && keys.key_pressed (key, 0, modifiers)) return true;
    }
    return false;
}

private async void exercise () throws Error {
    string path = Path.build_filename (fixture_directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var service = new LibraryService (library, provider);
    // No dispatch is started: the fixture tests menu ownership and confirmation
    // without launching an extractor or writing downloaded media.
    var downloads = new DownloadManager (library); service.downloads = downloads;
    var video = new MediaItem ("aaaaaaaaaaa", "video", "Liked video"); video.duration = 120;
    string local_id = "", mirror_id = "";
    yield library.run ((r) => {
        var first = LibraryService.save_item (r, video, "video");
        var second = r.catalog.save_media ("bbbbbbbbbbb", "video", "History video", 120);
        var creator = r.catalog.save_creator ("UCfixture", "channel", "Fixture channel");
        r.catalog.follow (creator.id); r.catalog.link_creator (first.id, creator.id);
        r.catalog.like (first.id, "video"); r.activity.record_play (second.id, "video");
        r.state.cache ("feed." + creator.id + "." + video.id, first.id, get_real_time () + 86400000000);
        var playlist = r.playlists.create ("Local fixture", "video"); local_id = playlist.id;
        r.playlists.append (playlist.id, first.id); r.playlists.append (playlist.id, second.id);
        var mirror = r.playlists.create ("Mirror fixture", "video", "PLfixture"); mirror_id = mirror.id;
        r.playlists.apply_snapshot (mirror.id, new Storage.MirrorSnapshot ("Mirror fixture", {new Storage.Entry (first.id)}, true));
    });
    var window = new Adw.Window (); window.resizable = false;
    window.set_default_size (900, 700);
    var card = new MediaCard (video);
    // As in a grid, measure and allocate the 16:9 thumbnail at one width.
    var card_host = new MediaCardTile (card, 320);
    card_host.halign = card_host.valign = Gtk.Align.CENTER;
    window.content = card_host; window.present ();
    for (int i = 0; i < 150 && (!window.is_active || card.options.get_width () == 0); i++) yield delay ();
    assert (card_host.get_width () == 320 && card.options.get_width () > 0 && card.options.grab_focus ());
    assert (menu_has (card.menu, "Mark Watched") && !menu_has (card.menu, "Mark Unwatched") && !menu_has (card.menu, "Reset Progress"));
    var state = new Storage.WatchState (); state.completed = true; state.seconds = state.duration = 120;
    card.set_watch_state (state);
    assert (menu_has (card.menu, "Mark Unwatched") && !menu_has (card.menu, "Mark Watched") && menu_has (card.menu, "Reset Progress"));
    // Menu and Shift+F10 open the same model; modifiers and native text
    // controls retain their normal handling. Pointer menus use their location.
    assert (context_key (card));
    for (int i = 0; i < 150 && !card.options.popover.get_mapped (); i++) yield delay ();
    assert (!context_key (card));
    assert (card.options.popover.get_visible ()); card.options.popdown (); yield delay (30);
    assert (context_key (card, Gdk.Key.F10, Gdk.ModifierType.SHIFT_MASK));
    card.options.popdown (); yield delay (30);
    assert (!context_key (card, Gdk.Key.F10, Gdk.ModifierType.CONTROL_MASK));
    var context = card.get_data<ContextMenu> ("context-menu");
    assert (context.popup (12, 20)); yield delay (30);
    Gdk.Rectangle anchor;
    assert (card.options.popover.get_pointing_to (out anchor) && !card.options.popover.has_arrow);
    card.options.popdown (); yield delay (30);
    assert (!card.options.popover.get_pointing_to (out anchor) && card.options.popover.has_arrow);
    int played = 0;
    card.activated.connect (() => { played++; });
    int enqueued = 0, watched = 0, next = 0;
    assert (menu_has (card.menu, "Play Next"));
    card.play_next_requested.connect (() => { next++; });
    card.enqueue_requested.connect (() => { enqueued++; }); card.watch_state_requested.connect (() => { watched++; });
    card.playback_busy = true;
    card.activate_action_variant ("mediacard.play", null);
    card.activate_action_variant ("mediacard.enqueue", null);
    card.activate_action_variant ("mediacard.play-next", null);
    card.activate_action_variant ("mediacard.watch-state", new Variant.string ("unwatched"));
    assert (played == 1 && enqueued == 0 && watched == 0 && next == 0 && menu_has (card.menu, "Share…"));
    assert (card.activate_action_variant ("mediacard.copy-link", null));
    assert ((yield card.get_clipboard ().read_text_async (null)) == "https://www.youtube.com/watch?v=aaaaaaaaaaa");
    card.playback_busy = false;
    card.activate_action_variant ("mediacard.play-next", null); assert (next == 1);
    card.activate_action_variant ("mediacard.play", null);
    card.activate_action_variant ("mediacard.enqueue", null);
    card.activate_action_variant ("mediacard.watch-state", new Variant.string ("unwatched"));
    assert (played == 2 && enqueued == 1 && watched == 1);
    card.set_watch_state (new Storage.WatchState ());
    assert (menu_has (card.menu, "Mark Watched") && !menu_has (card.menu, "Reset Progress"));
    var unavailable = new MediaCard (new MediaItem ("unavailable", "unavailable", "Unavailable fixture"));
    assert (unavailable.menu.get_n_items () == 0 && !unavailable.options.visible && !unavailable.open_context_menu ());
    var edits = new Menu (); edits.append ("Remove From Playlist", "playlist.remove");
    unavailable.menu.append_section ("Playlist Actions", edits);
    assert (unavailable.options.visible && menu_has (unavailable.menu, "Remove From Playlist") && !menu_has (unavailable.menu, "View Details"));
    var live_item = new MediaItem ("eeeeeeeeeee", "live", "Live fixture");
    var live = new MediaCard (live_item); live.bind_library_actions (service, "video", () => {});
    assert (!menu_has (live.menu, "Download…") && !menu_has (live.menu, "Mark Watched") && !menu_has (live.menu, "Reset Progress"));

    var native_owner = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
    var entry = new Gtk.Entry (); native_owner.append (entry);
    var native_options = BrowsePane.menu_button ("view-more-symbolic", "Fixture menu"); native_options.menu_model = card.menu;
    native_owner.append (native_options); ContextMenu.bind (native_owner, native_options);
    window.content = native_owner; yield delay (50); assert (entry.grab_focus ());
    assert (!context_key (native_owner) && !native_options.popover.visible);
    window.content = card_host; yield delay (50);

    var browse = new VirtualBrowseView (null, "video");
    browse.prepare_width (900);
    var results = browse.add_section ();
    results.append (video);
    results.append (new MediaItem ("bbbbbbbbbbb", "video", "Second fixture"));
    window.content = browse.scroll;
    MediaCard? first_card = null, second_card = null;
    for (int i = 0; i < 150 && (first_card == null || second_card == null); i++) {
        yield delay ();
        first_card = find_card (browse.scroll, video.id);
        second_card = find_card (browse.scroll, "bbbbbbbbbbb");
    }
    assert (first_card != null && second_card != null);
    var list = browse.scroll.child as Gtk.ListView;
    Gtk.Widget wrapper = first_card;
    while (wrapper.get_parent () != list) wrapper = wrapper.get_parent ();
    assert (second_card.is_ancestor (wrapper) && wrapper.grab_focus ());
    assert (!context_key (list) && !first_card.options.popover.visible && !second_card.options.popover.visible);
    assert (second_card.options.grab_focus () && context_key (second_card));
    assert (second_card.options.popover.visible && !first_card.options.popover.visible);
    second_card.options.popdown ();
    browse.stop ();

    var source = new BrowsePane ("video", provider, service); window.content = source;
    source.show_library_category (1); yield wait_pane (source);
    yield assert_library_menu (find_card (source, video.id), "Unlike");
    if (Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS") != null) {
        var preview = new MediaCard (video);
        preview.bind_library_actions (service, "video", () => {});
        window.content = preview; yield delay (100);
        foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_for_display (window.get_display ()).color_scheme = theme; yield delay (350);
            assert (preview.open_context_menu ()); yield delay (50);
            yield capture (preview.options.popover, theme == Adw.ColorScheme.FORCE_LIGHT ? "media-menu-light" : "media-menu-dark");
            preview.options.popdown ();
        }
        window.content = source; yield wait_pane (source);
    }
    source.show_library_category (2); yield wait_pane (source);
    yield assert_library_menu (find_card (source, "bbbbbbbbbbb"), "Like");
    source.show_following (); yield wait_pane (source);
    yield assert_library_menu (find_card (source, video.id), "Unlike");
    assert (find_card (source, "UCfixture") != null);
    source.show_library_category (3); yield wait_pane (source);
    var local_card = find_card (source, local_id); assert (local_card != null);
    foreach (string label in new string[] {"Play", "Shuffle", "Add to Queue", "Rename…", "Download Playlist…", "Delete Playlist…"})
        assert (menu_has (local_card.menu, label));
    assert (!menu_has (local_card.menu, "Share…") && !menu_has (local_card.menu, "Copy Link"));
    var saved_mirror = find_card (source, mirror_id); assert (saved_mirror != null);
    assert (menu_has (saved_mirror.menu, "Share…") && menu_has (saved_mirror.menu, "Copy Link") && menu_has (saved_mirror.menu, "Refresh Playlist") && menu_has (saved_mirror.menu, "Remove Saved Playlist…") && !menu_has (saved_mirror.menu, "Rename…"));
    int local_starts = 0;
    source.play_collection_requested.connect ((items, shuffle, origin) => {
        assert (items.length == 2 && !shuffle && origin.local_playlist && origin.id == local_id); local_starts++;
    });
    source.activate_card_collection (local_card.item, "play"); yield wait_pane (source); assert (local_starts == 1);
    assert (local_card.activate_action_variant ("saved-playlist.delete", null)); yield wait_pane (source);
    var card_deletion = confirmation ("Delete “Local fixture”?"); assert (card_deletion != null);
    card_deletion.response ("cancel"); yield delay (30);
    yield source.library_pane.open_playlist (local_id); yield wait_pane (source);
    var track = find_card (source, video.id); yield assert_library_menu (track, "Unlike");
    assert (menu_has (track.menu, "Move Up") && menu_has (track.menu, "Move Down") && menu_has (track.menu, "Remove From Playlist"));
    string occurrence = "";
    yield library.run ((r) => { occurrence = r.playlists.entries (local_id)[0].id; });
    assert (track.activate_action_variant ("playlist.remove", null)); yield wait_pane (source);
    assert (find_card (source, video.id) == null);
    var undo = button (source, "Undo"); assert (undo != null && undo.get_mapped ()); undo.clicked ();
    yield wait_pane (source);
    yield library.run ((r) => { assert (r.playlists.entries (local_id)[0].id != occurrence); });
    assert (find_card (source, video.id) != null);
    var menu = playlist_menu (source); assert (menu != null); menu.popup (); yield wait_pane (source);
    var delete = button (menu.popover, "Delete Playlist…"); assert (delete != null); delete.clicked ();
    for (int i = 0; i < 300 && confirmation ("Delete “Local fixture”?") == null; i++) yield delay ();
    var deletion = confirmation ("Delete “Local fixture”?");
    assert (deletion != null && deletion.body.contains ("Permanently delete") && deletion.extra_child == null);
    deletion.response ("cancel"); yield delay (50);
    yield library.run ((r) => { assert (r.playlists.entries (local_id).length == 2); });
    menu.popup (); yield wait_pane (source);
    assert (button (menu.popover, "Download Playlist…") != null);
    var remove = button (menu.popover, "Remove Playlist Downloads…"); assert (remove != null && !remove.visible);
    menu.popdown (); yield delay (30);
    yield library.run ((r) => { r.downloads.save_plan (new Storage.DownloadPlan (local_id, "video", 720, fixture_directory)); });
    menu.popup (); yield wait_pane (source);
    assert (remove.visible); remove.clicked ();
    for (int i = 0; i < 300 && confirmation () == null; i++) yield delay ();
    var dialog = confirmation (); assert (dialog != null && dialog.body.contains ("changed files are kept"));
    yield capture (dialog, "playlist-download-removal");
    dialog.response ("cancel"); yield delay (50);
    yield library.run ((r) => { assert (r.downloads.has_playlist_downloads (local_id)); r.downloads.release_playlist_downloads (local_id); });
    source.navigation.pop (); yield delay (30);
    yield source.library_pane.open_playlist (mirror_id); yield wait_pane (source);
    var mirror_track = find_card (source, video.id); yield assert_library_menu (mirror_track, "Unlike");
    assert (!menu_has (mirror_track.menu, "Move Up") && !menu_has (mirror_track.menu, "Remove From Playlist"));

    var music = new BrowsePane ("music", provider, service);
    var artist_item = new MediaItem ("UCfixture", "artist", "Fixture artist");
    var artist = new MediaCard (artist_item); artist.bind_library_actions (service, "music", () => {});
    window.content = artist; yield delay (80);
    foreach (string label in new string[] {"Play", "Shuffle", "Start Radio", "Add to Queue", "View Details", "Share…", "Copy Link", "Follow"})
        assert (menu_has (artist.menu, label));
    assert (!menu_has (artist.menu, "Like") && !menu_has (artist.menu, "Download…") && !menu_has (artist.menu, "Mark Watched"));
    int collections = 0;
    artist.collection_action_requested.connect (() => { collections++; });
    artist.playback_busy = true;
    foreach (string action in new string[] {"play", "shuffle", "radio", "enqueue"})
        artist.activate_action_variant ("mediacard." + action, null);
    assert (collections == 0);
    artist.playback_busy = false;
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_for_display (window.get_display ()).color_scheme = theme; yield delay (350);
        assert (artist.open_context_menu ()); yield delay (150);
        yield capture (artist.options.popover, theme == Adw.ColorScheme.FORCE_LIGHT ? "artist-menu-light" : "artist-menu-dark");
        artist.options.popdown (); yield delay (30);
    }
    artist.playback_busy = false;
    foreach (string action in new string[] {"play", "shuffle", "radio", "enqueue"})
        artist.activate_action_variant ("mediacard." + action, null);
    assert (collections == 4);
    assert (artist.activate_action_variant ("mediacard.copy-link", null));
    assert ((yield artist.get_clipboard ().read_text_async (null)) == "https://music.youtube.com/channel/UCfixture");
    window.resizable = true; yield delay (50);
    assert (artist.activate_action_variant ("mediacard.share", null)); yield delay (80);
    var artist_share = window.visible_dialog as ShareDialog;
    assert (artist_share != null && artist_share.link == "https://music.youtube.com/channel/UCfixture" && !artist_share.timestamp_available);
    artist_share.force_close ();
    assert (artist.activate_action_variant ("creator.follow", null));
    for (int i = 0; i < 300 && !menu_has (artist.menu, "Unfollow"); i++) yield delay ();
    assert (menu_has (artist.menu, "Unfollow"));
    // Collection menu requests use the same checked loader as detail buttons.
    window.content = music; yield delay (50);
    int starts = 0, queues = 0, artist_radios = 0;
    music.play_collection_requested.connect ((items, shuffled, origin) => {
        assert (items.length == 1 && items[0].id == video.id && origin.id == artist_item.id);
        assert (shuffled == (starts == 1)); starts++;
    });
    music.enqueue_collection_requested.connect ((items) => { assert (items.length == 1); queues++; });
    music.radio_requested.connect ((item) => { assert (item.kind == "song"); artist_radios++; });
    foreach (string action in new string[] {"play", "shuffle", "enqueue", "radio"}) {
        music.activate_card_collection (artist_item, action); yield wait_pane (music);
    }
    assert (starts == 2 && queues == 1 && artist_radios == 1);
    provider.fail = true;
    music.activate_card_collection (artist_item, "play"); yield wait_pane (music);
    assert (starts == 2); provider.fail = false;
    provider.slow = true;
    music.activate_card_collection (artist_item, "play"); music.navigation.pop (); yield wait_pane (music);
    assert (starts == 2);
    music.activate_card_collection (artist_item, "play"); window.content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
    yield wait_pane (music); assert (starts == 2);
    window.content = music; provider.slow = false;
    var details = new WatchDetails (music, provider, service);
    var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 6); content.append (details); content.append (details.suggestions);
    var watch_scroll = new Gtk.ScrolledWindow ();
    watch_scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
    watch_scroll.child = content; window.content = watch_scroll;
    details.set_item (new MediaItem ("zzzzzzzzzzz", "video", "Music video fixture"));
    for (int i = 0; i < 300 && details.working; i++) yield delay ();
    assert (!details.working); yield delay (80);
    var more = watch_menu (details); assert (more != null);
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme;
        assert (more.grab_focus ()); more.popup (); yield delay (50);
        foreach (string title in new string[] {"Add to Queue", "Share…", "Copy Link", "Mark Watched"}) {
            var label = menu_label (more.popover, title); assert (label != null);
            assert (label.is_sensitive ());
        }
        more.popdown (); yield delay (30);
    }
    music.playback_busy = true;
    more.popup (); yield delay (50);
    assert (!menu_label (more.popover, "Add to Queue").is_sensitive ());
    assert (!menu_label (more.popover, "Mark Watched").is_sensitive ());
    assert (menu_label (more.popover, "Share…").is_sensitive ());
    assert (menu_label (more.popover, "Copy Link").is_sensitive ());
    assert (more.activate_action_variant ("watch.copy-link", null));
    assert ((yield more.get_clipboard ().read_text_async (null)) == "https://music.youtube.com/watch?v=zzzzzzzzzzz");
    more.popdown ();
    music.playback_busy = false;
    watch_scroll.vadjustment.value = watch_scroll.vadjustment.upper - watch_scroll.vadjustment.page_size;
    yield delay (80);
    var suggestion = find_card (details.suggestions, video.id); assert (suggestion != null && suggestion.item.kind == "song");
    int radios = 0; music.radio_requested.connect ((item) => { assert (item.id == suggestion.item.id); radios++; });
    assert (suggestion.activate_action_variant ("mediacard.radio", null)); assert (radios == 1);
    music.playback_busy = true; suggestion.activate_action_variant ("mediacard.radio", null); assert (radios == 1);
    assert (suggestion.activate_action_variant ("mediacard.copy-link", null));
    assert ((yield suggestion.get_clipboard ().read_text_async (null)) == "https://music.youtube.com/watch?v=aaaaaaaaaaa");
    window.resizable = true; yield delay (30);
    assert (suggestion.activate_action_variant ("mediacard.share", null));
    ShareDialog? share = null;
    for (int i = 0; i < 300 && share == null; i++) { share = window.visible_dialog as ShareDialog; if (share == null) yield delay (); }
    assert (share != null && share.link == "https://music.youtube.com/watch?v=aaaaaaaaaaa"); share.force_close ();
    details.stop (); music.cancel (); source.cancel (); window.destroy ();
    yield service.close (); yield downloads.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
}

int main (string[] args) {
    try { fixture_directory = DirUtils.make_tmp ("anthology-menu-contexts-XXXXXX"); }
    catch (Error e) { stderr.printf ("Could not create menu fixture.\n"); return 1; }
    Environment.set_variable ("XDG_CONFIG_HOME", Path.build_filename (fixture_directory, "config"), true);
    Environment.set_variable ("XDG_CACHE_HOME", Path.build_filename (fixture_directory, "cache"), true);
    Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (fixture_directory, "data"), true);
    Adw.init (); Gtk.Settings.get_default ().gtk_enable_animations = false;
    ArtworkCache.network_enabled = false; HoverPreviews.get_default ().network_enabled = false;
    var app = new Adw.Application ("com.vysp3r.Anthology.MenuContextsTest", ApplicationFlags.NON_UNIQUE);
    int result = 0;
    app.activate.connect (() => {
        Gtk.IconTheme.get_for_display (Gdk.Display.get_default ()).add_resource_path ("/com/vysp3r/Anthology/icons");
        var css = new Gtk.CssProvider (); css.load_from_resource ("/com/vysp3r/Anthology/style.css");
        Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
        app.hold ();
        exercise.begin ((source, async_result) => {
            try { exercise.end (async_result); }
            catch (Error e) { stderr.printf ("Menu context fixture failed (code=%d).\n", e.code); result = 1; }
            app.release (); app.quit ();
        });
    });
    app.run (args); return result;
}
