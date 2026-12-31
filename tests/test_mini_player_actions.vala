using Anthology;

private string fixture_directory;

private class MiniProvider : FakeProvider {
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        if (operation == "related") {
            if (cancel != null) cancel.set_error_if_cancelled ();
            var parser = new Json.Parser ();
            parser.load_from_data ("""{"items":[{"id":"rrrrrrrrrrr","kind":"song","title":"Unheard radio fixture","creators":[],"is_live":false,"shorts_status":"unknown","duration_seconds":180}],"continuation":null,"complete":true}""");
            return parser.get_root ().get_object ();
        }
        var result = yield base.request (mode, operation, value, cancel);
        if (operation == "resolve_music" && value == "sssssssssss") {
            var parser = new Json.Parser ();
            parser.load_from_data ("""{"id":"sssssssssss","kind":"song","title":"Fixture","creators":[],"is_live":false,"shorts_status":"unknown","view_count_text":"2,300,000,000 views","like_count_text":"15000000"}""");
            result.set_object_member ("item", parser.get_root ().get_object ());
        }
        return result;
    }
}

private class MiniPlayer : FakePlayer {
    public int height;
    public int width;
    public override int video_pixel_height { get { return height; } }
    public override int video_pixel_width { get { return width; } }
}

private async void delay (uint milliseconds = 10) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private Gtk.Widget? find_type (Gtk.Widget widget, Type type) {
    if (widget.get_type ().is_a (type)) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_type (child, type); if (found != null) return found;
    }
    return null;
}

private Gtk.Widget? find_css (Gtk.Widget widget, string css) {
    if (widget.has_css_class (css)) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_css (child, css); if (found != null) return found;
    }
    return null;
}

private Gtk.Button? button (Gtk.Widget widget, string label) {
    if (widget is Gtk.Button && ((Gtk.Button) widget).label == label) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = button (child, label); if (found != null) return found;
    }
    return null;
}

private Gtk.Widget? tooltip (Gtk.Widget widget, string text) {
    if (widget.tooltip_text == text && widget.get_mapped ()) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = tooltip (child, text); if (found != null) return found;
    }
    return null;
}

private Gtk.Label? text_label (Gtk.Widget widget, string text) {
    var label = widget as Gtk.Label;
    if (label != null && label.label == text && label.get_mapped ()) return label;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = text_label (child, text); if (found != null) return found;
    }
    return null;
}

private Gtk.MenuButton? options (Gtk.Widget widget, string tooltip) {
    if (widget is Gtk.MenuButton && widget.tooltip_text == tooltip && widget.get_mapped ()) return widget as Gtk.MenuButton;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = options (child, tooltip); if (found != null) return found;
    }
    return null;
}

private Adw.MessageDialog? dialog (string heading) {
    var windows = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        var candidate = windows.get_item (i) as Adw.MessageDialog;
        if (candidate != null && candidate.heading == heading && candidate.visible) return candidate;
    }
    return null;
}

private ShareDialog? share_dialog (Anthology.Window window) {
    var embedded = window.visible_dialog as ShareDialog;
    if (embedded != null) return embedded;
    // Fixed-size hosts use libadwaita's separate native dialog presentation.
    var windows = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        var root = windows.get_item (i) as Gtk.Widget;
        if (root == null || !root.get_visible ()) continue;
        var candidate = find_type (root, typeof (ShareDialog)) as ShareDialog;
        if (candidate != null && candidate.get_mapped ()) return candidate;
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

private void click_bar (Gtk.Widget bar, Gtk.Widget target) {
    Graphene.Rect bounds;
    assert (target.compute_bounds (bar, out bounds));
    var controllers = bar.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var click = controllers.get_item (i) as Gtk.GestureClick;
        if (click != null && click.button == Gdk.BUTTON_PRIMARY) {
            click.released (1, bounds.origin.x + bounds.size.width / 2, bounds.origin.y + bounds.size.height / 2);
            return;
        }
    }
    assert_not_reached ();
}

private async void open_options (Gtk.MenuButton menu) {
    ((Gtk.Window) menu.get_root ()).present (); menu.grab_focus (); menu.popup ();
    for (int i = 0; i < 200 && !menu.popover.get_mapped (); i++) yield delay ();
    assert (menu.popover.get_mapped ()); yield delay (30);
}

private async void wait_like (MediaLikeButton like, string label) {
    for (int i = 0; i < 400; i++) {
        if (!like.working && like.sensitive && (like.icon_name == null ? like.label : like.tooltip_text) == label) return;
        yield delay ();
    }
    assert_not_reached ();
}

private async void wait_playback (PlaybackCoordinator coordinator) {
    for (int i = 0; i < 400 && coordinator.busy; i++) yield delay ();
    assert (!coordinator.busy); yield delay (40);
}

private void assert_inside (Gtk.Widget child, Gtk.Widget parent) {
    Graphene.Rect bounds;
    assert (child.get_mapped ()); assert (child.compute_bounds (parent, out bounds));
    if (bounds.origin.x + bounds.size.width > parent.get_width () + 1)
        Test.message ("%s ends at x=%.1f outside %s width=%d at DPI=%d", child.get_type ().name (),
            bounds.origin.x + bounds.size.width, parent.get_type ().name (), parent.get_width (),
            parent.get_settings ().gtk_xft_dpi);
    assert (bounds.origin.x >= -1 && bounds.origin.y >= -1);
    assert (bounds.origin.x + bounds.size.width <= parent.get_width () + 1);
    assert (bounds.origin.y + bounds.size.height <= parent.get_height () + 1);
}

private async void capture (Gtk.Widget widget, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS"); if (directory == null) return;
    var paintable = new Gtk.WidgetPaintable (widget);
    var clock = widget.get_frame_clock (); bool painted = false;
    ulong handler = clock.after_paint.connect (() => { if (!painted) { painted = true; capture.callback (); } });
    widget.queue_draw (); clock.request_phase (Gdk.FrameClockPhase.PAINT); yield; clock.disconnect (handler);
    Idle.add (() => { capture.callback (); return Source.REMOVE; }); yield;
    var snapshot = new Gtk.Snapshot (); paintable.snapshot (snapshot, widget.get_width (), widget.get_height ());
    var node = snapshot.to_node (); assert (node != null);
    assert (widget.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (directory, name + ".png")));
}

private async void exercise (Adw.Application app) throws Error {
    string path = Path.build_filename (fixture_directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new MiniProvider (); provider.empty = true;
    var backend = new MiniPlayer ();
    var coordinator = new PlaybackCoordinator (library, provider, backend); yield coordinator.restore ();
    yield coordinator.configure_music_preload (0);
    coordinator.recommendations = new RecommendationService (library, provider);
    var service = new LibraryService (library, provider);
    var downloads = new DownloadManager (library); service.downloads = downloads;
    string playlist_id = "";
    yield library.run ((r) => {
        playlist_id = r.playlists.create ("Music mini fixture", "music").id;
        r.playlists.create ("Video mini fixture", "video");
    });
    var window = new Anthology.Window (app, coordinator, provider, new Gtk.DrawingArea (), service);
    window.resizable = false; window.set_default_size (1240, 820); window.present ();
    assert (!window.lookup_action ("queue").get_enabled ());
    window.lookup_action ("section").activate (new Variant.string ("music"));
    window.lookup_action ("queue").activate (null); yield delay (160);
    assert (window.visible_page == "player" && find_css (window, "now-playing").get_mapped ());
    assert (tooltip (window, "Up Next (Ctrl+J)") != null);
    window.show_browser ();
    var song = new MediaItem ("sssssssssss", "song", "Mini fixture song with a long title for testing large text"); song.duration = 180;
    song.creators = {new MediaItem ("UCmini", "artist", "Mini fixture artist")};
    song.byline = "Mini fixture artist";
    yield coordinator.add (song, "music", true); yield wait_playback (coordinator);
    window.show_browser (); window.lookup_action ("section").activate (new Variant.string ("video")); yield delay (100);
    assert (window.section == "video");
    assert (window.lookup_action ("queue").get_enabled ());
    var split = find_css (window, "player-pane").get_ancestor (typeof (Adw.OverlaySplitView)) as Adw.OverlaySplitView;
    assert (split != null);
    var menu = options (window, "More Song Options"); assert (menu != null);
    var mini = find_css (window, "compact-player");
    var credits = find_css (mini, "creator-links") as Gtk.Label;
    assert (credits.get_text () == "Mini fixture artist · 2.3B views · 15M likes");
    var sparse = new MediaItem ("aaaaaaaaaaa", "song", "Sparse");
    assert (CreatorLinks.song_statistics (sparse) == "");
    sparse.view_count_text = "1.2M";
    assert (CreatorLinks.song_statistics (sparse) == "1.2M views");
    sparse.view_count_text = null; sparse.like_count_text = "1";
    assert (CreatorLinks.song_statistics (sparse) == "1 like");
    var quick_like = tooltip (mini, "Like") as MediaLikeButton;
    assert (quick_like != null);
    yield wait_like (quick_like, "Like");
    assert (!quick_like.active && quick_like.icon_name == "anthology-thumbs-up-outline-symbolic");
    backend.seconds = 57; coordinator.seeked (57);
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme; yield delay (100);
        assert (quick_like.child.get_color ().equal (mini.get_color ()));
        yield capture (mini, theme == Adw.ColorScheme.FORCE_LIGHT ? "mini-unliked-light" : "mini-unliked-dark");
    }
    quick_like.clicked (); yield wait_like (quick_like, "Unlike");
    assert (quick_like.active && quick_like.icon_name == "thumbs-up-symbolic");
    if (Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS") != null) {
        quick_like.set_state_flags (Gtk.StateFlags.PRELIGHT, false);
        yield capture (mini, "mini-liked-hover");
        quick_like.unset_state_flags (Gtk.StateFlags.PRELIGHT);
    }
    assert (yield service.media_is_liked (song, "music"));
    assert (!(yield service.media_is_liked (song, "video")));
    assert (quick_like.grab_focus ());
    window.set_default_size (360, 700); yield delay (120);
    assert (!quick_like.get_mapped ());
    var fallback = window.get_focus ();
    for (int i = 0; i < 50 && (fallback == null || (fallback != menu && !fallback.is_ancestor (menu))); i++) {
        yield delay (); fallback = window.get_focus ();
    }
    assert (fallback == menu || (fallback != null && fallback.is_ancestor (menu)));
    window.set_default_size (1240, 820); yield delay (120);
    yield wait_like (quick_like, "Unlike");
    yield open_options (menu);
    foreach (string label in new string[] {"Share…", "Add to Playlist…", "Download…", "Start Radio", "Song Details", "View Artist"})
        assert (button (menu.popover, label) != null);
    assert (button (menu.popover, "View Album") == null);
    assert (button (menu.popover, "Up Next") == null);
    menu.popdown (); yield delay (50);
    assert (tooltip (window, "Up Next (Ctrl+J)") == null);
    click_bar (mini, quick_like); click_bar (mini, menu);
    click_bar (mini, find_type (mini, typeof (Gtk.VolumeButton)));
    click_bar (mini, find_css (mini, "playback-timeline"));
    assert (window.visible_page == "browse");
    click_bar (mini, find_css (mini, "mini-title")); yield delay (100);
    assert (window.visible_page == "player");
    var expanded_credits = find_css (find_css (window, "now-playing"), "creator-links") as Gtk.Label;
    assert (expanded_credits.get_text () == credits.get_text ());
    var queue_button = tooltip (window, "Up Next (Ctrl+J)") as Gtk.Button;
    assert (queue_button != null);
    queue_button.clicked (); yield delay (100);
    assert (split.show_sidebar && split.sidebar.get_mapped ());
    window.show_browser (); yield delay (100);
    assert (!split.show_sidebar && window.visible_page == "browse");
    yield open_options (menu);
    var like = find_type (menu.popover, typeof (MediaLikeButton)) as MediaLikeButton; assert (like != null);
    yield wait_like (like, "Unlike");
    like.clicked (); yield wait_like (like, "Like");
    assert (!quick_like.active && quick_like.tooltip_text == "Like");
    assert (quick_like.icon_name == "anthology-thumbs-up-outline-symbolic");
    like.clicked (); yield wait_like (like, "Unlike");
    assert (quick_like.active && quick_like.icon_name == "thumbs-up-symbolic");
    assert (yield service.media_is_liked (song, "music"));
    assert (!(yield service.media_is_liked (song, "video")));
    // Transport updates must preserve the visible menu and keyboard focus.
    var original_popover = menu.popover; assert (like.grab_focus ());
    coordinator.pause (); yield delay (80);
    assert (menu.popover == original_popover && original_popover.visible);
    assert (window.get_focus () == like || (window.get_focus () != null && window.get_focus ().is_ancestor (like)));
    coordinator.pause (); yield delay (30);
    button (menu.popover, "Add to Playlist…").clicked ();
    for (int i = 0; i < 300 && dialog ("Add to Playlist") == null; i++) yield delay ();
    var chooser = dialog ("Add to Playlist"); assert (chooser != null && chooser.transient_for == window);
    assert (button (chooser, "Music mini fixture") != null && button (chooser, "Video mini fixture") == null);
    button (chooser, "Music mini fixture").clicked (); yield delay (80);
    yield library.run ((r) => { assert (r.playlists.entries (playlist_id).length == 1); });
    assert (window.section == "video");
    yield open_options (menu); button (menu.popover, "Share…").clicked ();
    for (int i = 0; i < 300 && share_dialog (window) == null; i++) yield delay ();
    var share = share_dialog (window);
    assert (share != null && share.link == "https://music.youtube.com/watch?v=sssssssssss"); share.force_close (); yield delay (30);
    yield open_options (menu); button (menu.popover, "Download…").clicked ();
    var download = dialog ("Download"); assert (download != null);
    var format = find_type (download, typeof (Gtk.DropDown)) as Gtk.DropDown;
    assert (format != null && format.selected == 1); download.response ("cancel"); yield delay (30);
    yield open_options (menu); button (menu.popover, "View Artist").clicked (); yield delay (80);
    assert (window.section == "music");
    window.lookup_action ("section").activate (new Variant.string ("video")); yield delay (40);
    // Keyboard and secondary-click anchors open the very same options popover.
    menu.popdown (); yield delay (30); assert (menu.grab_focus ()); assert (context_key (menu)); yield delay (30);
    assert (menu.popover.visible); menu.popdown (); yield delay (30);
    assert (context_key (menu, Gdk.Key.F10, Gdk.ModifierType.SHIFT_MASK)); menu.popdown (); yield delay (30);
    var metadata = find_css (window, "mini-artwork-button").get_parent ();
    var context = metadata.get_data<ContextMenu> ("context-menu"); assert (context != null && context.popup (12, 20));
    yield delay (30); assert (menu.popover.visible); menu.popdown (); yield delay (30);
    // Album metadata can arrive without changing the item's display signature.
    original_popover = menu.popover; yield open_options (menu);
    coordinator.current_item.album = new MediaItem ("MPREmini", "album", "Mini fixture album"); coordinator.changed (); yield delay (50);
    assert (!original_popover.visible && menu.popover != original_popover);
    yield open_options (menu); assert (button (menu.popover, "View Album") != null);
    button (menu.popover, "View Album").clicked (); yield delay (50); assert (window.section == "music");
    window.lookup_action ("section").activate (new Variant.string ("video")); yield delay (40);
    var transport = find_css (mini, "transport-buttons");
    var title = find_css (mini, "mini-title") as Gtk.Label;
    var play = tooltip (transport, "Play or Pause (Ctrl+Space)");
    var shuffle = tooltip (transport, "Shuffle");
    var timeline = find_type (find_css (mini, "compact-progress"), typeof (Gtk.Scale)) as Gtk.Scale;
    assert (title != null && play != null && shuffle != null && timeline != null);
    var settings = Gtk.Settings.get_default ();
    int initial_dpi = settings.gtk_xft_dpi;
    assert (Adw.StyleManager.get_default ().high_contrast == (Environment.get_variable ("ADW_DEBUG_HIGH_CONTRAST") == "1") ||
            Environment.get_variable ("ADW_DEBUG_HIGH_CONTRAST") == null);
    backend.seconds = 57; coordinator.seeked (57); yield delay (50);
    assert (text_label (mini, "0:57") != null && text_label (mini, "2:00") != null);
    var tabs = find_css (window, "phone-navigation");
    assert (tabs != null);
    foreach (int width in new int[] {1240, 920, 880, 412, 360}) {
        assert ((width == 412 ? shuffle : play).grab_focus ());
        window.set_default_size (width, 700); yield delay (100);
        assert (window.get_width () == width);
        var focus = window.get_focus ();
        assert (focus == play || (focus != null && focus.is_ancestor (play)));
        foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = theme; yield delay (100);
            assert_inside (menu, window); assert_inside (transport, window);
            Graphene.Rect bounds; assert (transport.compute_bounds (window, out bounds));
            if (width > 550) assert (Math.fabs (bounds.origin.x + bounds.size.width / 2 - window.get_width () / 2.0) <= 2);
            assert_inside (title, window);
            assert (tabs.get_mapped () == (width <= 550));
            if (width <= 550) {
                assert_inside (tabs, window);
                assert (text_label (tabs, "Channels") != null);
                foreach (var target in new Gtk.Widget[] {tabs.get_first_child (), play, menu}) {
                    assert (target.compute_bounds (window, out bounds));
                    assert (bounds.size.width >= 44 && bounds.size.height >= 44);
                }
            }
            assert (title.label == song.title && title.get_width () >= 120);
            assert (shuffle.get_mapped () == (width > 550));
            var visible_like = tooltip (mini, "Unlike") as MediaLikeButton;
            assert ((visible_like != null) == (width > 550));
            if (visible_like != null) assert (visible_like.child.get_color ().equal (mini.get_color ()));
            assert (tooltip (mini, "Add to Playlist…") == null);
            assert (tooltip (mini, "Download…") == null);
            assert (tooltip (mini, "Up Next (Ctrl+J)") == null && menu.get_next_sibling () == null);
            assert (timeline.get_width () >= window.get_width () - 2);
            var elapsed = find_css (mini, "elapsed-time");
            var duration = find_css (mini, "duration-time");
            assert (elapsed.get_parent () == duration.get_parent ());
            assert_inside (elapsed, window); assert_inside (duration, window);
            if (width > 550) assert (elapsed.get_parent ().get_parent () == menu.get_parent ());
            assert (shuffle.has_css_class ("flat") && !play.has_css_class ("flat"));
            yield capture (mini, "mini-bar-%d-%s".printf (width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
            yield capture (window, "mini-player-%d-%s".printf (width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
            yield open_options (menu);
            assert (menu.popover.get_width () <= window.get_width ());
            assert_inside (button (menu.popover, "Add to Playlist…"), menu.popover);
            var shuffle_menu = button (menu.popover, "Shuffle") as Gtk.ToggleButton;
            var repeat_menu = button (menu.popover, "Repeat Off");
            assert ((shuffle_menu != null && shuffle_menu.get_mapped ()) == (width <= 550));
            yield capture (menu.popover, "mini-song-options-%d-%s".printf (width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
            if (width == 360) {
                assert (repeat_menu != null && repeat_menu.get_mapped ());
                shuffle_menu.active = true; yield wait_playback (coordinator);
                assert (coordinator.music.shuffle);
                repeat_menu.clicked (); yield wait_playback (coordinator);
                assert (coordinator.music.repeat_mode == "all" && repeat_menu.label == "Repeat All");
                yield coordinator.options ("music", false, "off");
            }
            menu.popdown (); yield delay (30);
        }
    }
    var offline = tooltip (tabs, "Offline") as Gtk.ToggleButton;
    var home = tooltip (tabs, "Home") as Gtk.ToggleButton;
    assert (offline != null && home != null);
    offline.clicked (); yield delay (120);
    assert (window.visible_page == "offline" && offline.active && !home.active);
    home.clicked (); yield delay (120);
    assert (window.visible_page == "browse" && home.active && !offline.active);
    window.focus_search (); yield delay (100);
    assert (!tabs.get_mapped ());
    window.lookup_action ("leave-fullscreen").activate (null); yield delay (100);
    assert (tabs.get_mapped ());
    string initial_decorations = settings.gtk_decoration_layout;
    settings.gtk_decoration_layout = ":minimize,maximize,close";
    settings.gtk_xft_dpi = 144 * 1024; yield delay (100);
    assert (window.get_width () == 360);
    assert_inside (title, window); assert_inside (play, window); assert_inside (menu, window);
    assert (title.get_width () >= 120);
    yield capture (window, "mini-player-360-large-text");
    settings.gtk_decoration_layout = initial_decorations;
    settings.gtk_xft_dpi = initial_dpi; yield delay (100);
    assert (timeline.grab_focus ());
    timeline.change_value (Gtk.ScrollType.STEP_FORWARD, 5);
    yield delay (160);
    assert (backend.position == 5);
    yield open_options (menu); button (menu.popover, "Start Radio").clicked (); yield wait_playback (coordinator);
    assert (coordinator.radio_seed != null && coordinator.radio_seed.id == song.id); coordinator.stop_radio ();
    // A retained stale menu cannot operate on a later queue occurrence.
    yield open_options (menu); var old_save = button (menu.popover, "Add to Playlist…"); original_popover = menu.popover;
    yield coordinator.add (new MediaItem ("ttttttttttt", "song", "Next occurrence"), "music", true); yield wait_playback (coordinator);
    assert (!original_popover.visible && menu.popover != original_popover);
    old_save.clicked (); yield delay (40); assert (dialog ("Add to Playlist") == null);
    assert (tooltip (mini, "Up Next (Ctrl+J)") == null);
    assert (!credits.get_text ().contains ("15M likes"));
    window.set_default_size (920, 700); yield delay (120);
    assert (tooltip (mini, "Like") != null);
    window.set_default_size (360, 700); yield delay (120);
    window.lookup_action ("queue").activate (null); yield delay (200);
    assert (!tabs.get_mapped ());
    assert (window.visible_page == "queue" && !split.show_sidebar && find_css (window, "queue-pane").get_mapped ());
    var video = new MediaItem ("vvvvvvvvvvv", "video", "Floating fixture video"); video.duration = 120;
    video.creators = {new MediaItem ("UCvideo", "channel", "Video fixture creator")};
    yield coordinator.add (video, "video", true); yield wait_playback (coordinator);
    window.show_browser (); window.lookup_action ("section").activate (new Variant.string ("music")); yield delay (100);
    assert (!window.lookup_action ("queue").get_enabled ());
    window.lookup_action ("queue").activate (null); yield delay (30);
    assert (!split.show_sidebar && !split.sidebar.get_mapped () && !split.enable_show_gesture);
    var video_menu = options (window, "More Video Options"); assert (video_menu != null);
    var surface = ((Gtk.Overlay) find_css (window, "video-surface")).child;
    assert (surface.grab_focus () && context_key (surface));
    assert (video_menu.popover.visible);
    video_menu.popdown (); yield delay (30);
    var video_context = surface.get_data<ContextMenu> ("context-menu");
    assert (video_context.popup (80, 60)); yield delay (30);
    assert (video_menu.popover.get_mapped ());
    assert (button (video_menu.popover, "Start Radio") == null && button (video_menu.popover, "View Channel") != null);
    assert (button (video_menu.popover, "Up Next") == null && button (video_menu.popover, "Video Details") != null);
    var video_like = find_type (video_menu.popover, typeof (MediaLikeButton)) as MediaLikeButton;
    assert (video_like != null);
    yield wait_like (video_like, "Like"); video_like.clicked (); yield wait_like (video_like, "Unlike");
    assert (yield service.media_is_liked (video, "video")); assert (!(yield service.media_is_liked (video, "music")));
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme; yield delay (100);
        yield capture (video_menu.popover, theme == Adw.ColorScheme.FORCE_LIGHT ? "mini-video-options-light" : "mini-video-options-dark");
    }
    video_menu.popdown ();
    backend.width = 854; backend.height = 480;
    coordinator.set_paused (true);
    window.show_player (); yield delay (120);
    var quality_menu = options (window, "Playback Settings");
    assert (quality_menu != null);
    assert (surface.grab_focus () && context_key (surface));
    assert (quality_menu.popover.get_mapped ());
    assert (text_label (quality_menu.popover, "Loaded resolution 854 × 480") != null);
    var selected_quality = tooltip (quality_menu.popover, "Video quality") as Gtk.DropDown;
    assert (selected_quality != null && PlaybackCoordinator.VIDEO_HEIGHTS[selected_quality.selected] == 1080);
    yield capture (quality_menu.popover, "video-loaded-resolution");
    quality_menu.popdown ();
    var live = new MediaItem ("lllllllllll", "live", "Live fixture");
    var live_menu = new PlayerItemMenu (coordinator, service, live, "video", true);
    assert (button (live_menu, "Download…") == null && button (live_menu, "Start Radio") == null && button (live_menu, "Up Next") == null);
    live_menu.stop ();
    var music_video_menu = new PlayerItemMenu (coordinator, service, video, "music", true);
    assert (button (music_video_menu, "Up Next") == null); music_video_menu.stop ();
    var unavailable_item = new MediaItem ("uuuuuuuuuuu", "video", "Unavailable fixture"); unavailable_item.unavailable = true;
    var unavailable = new PlayerItemMenu (coordinator, service, unavailable_item, "video", true);
    assert (find_type (unavailable, typeof (MediaLikeButton)) == null && button (unavailable, "Download…") == null);
    assert (!button (unavailable, "Share…").sensitive); unavailable.stop ();
    var without_service = new PlayerItemMenu (coordinator, null, song, "music", true);
    assert (find_type (without_service, typeof (MediaLikeButton)) == null && button (without_service, "Add to Playlist…") == null);
    assert (button (without_service, "Start Radio") != null && button (without_service, "Share…") != null); without_service.stop ();
    yield window.prepare_close (); window.destroy (); yield service.close (); yield downloads.close (); yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
}

int main (string[] args) {
    try { fixture_directory = DirUtils.make_tmp ("anthology-mini-actions-XXXXXX"); }
    catch (Error e) { stderr.printf ("Could not create mini player fixture.\n"); return 1; }
    Environment.set_variable ("XDG_CONFIG_HOME", Path.build_filename (fixture_directory, "config"), true);
    Environment.set_variable ("XDG_CACHE_HOME", Path.build_filename (fixture_directory, "cache"), true);
    Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (fixture_directory, "data"), true);
    Environment.set_variable ("GTK_A11Y", "none", true); Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    Adw.init (); Gtk.Settings.get_default ().gtk_enable_animations = false;
    ArtworkCache.network_enabled = false; HoverPreviews.get_default ().network_enabled = false;
    var app = new Adw.Application ("com.vysp3r.Anthology.MiniActionsFixture", ApplicationFlags.NON_UNIQUE); int result = 0;
    app.activate.connect (() => {
        configure_icons ();
        var css = new Gtk.CssProvider (); css.load_from_resource ("/com/vysp3r/Anthology/style.css");
        Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
        app.hold ();
        exercise.begin (app, (o, r) => {
            try { exercise.end (r); } catch (Error e) { stderr.printf ("Mini player fixture failed (code=%d).\n", e.code); result = 1; }
            app.release (); app.quit ();
        });
    });
    app.run (args); return result;
}
