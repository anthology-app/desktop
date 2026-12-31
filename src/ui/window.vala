namespace Anthology {
    public delegate void UiAction ();

    public class Window : Adw.ApplicationWindow {
        public BrowsePane video { get; private set; }
        public BrowsePane music { get; private set; }
        public DownloadPane? downloads { get; private set; }
        public string section { get; private set; default = "video"; }
        public string visible_page { get { return content_stack.visible_child_name ?? "browse"; } }
        public string queue_section { get { return coordinator.current_item == null ? section : coordinator.mode; } }
        public signal void close_requested ();
        private PlaybackCoordinator coordinator;
        private Provider provider;
        private Cancellable link_cancel = new Cancellable ();
        private int link_requests;
        private uint next_link_ticket;
        private uint serving_link_ticket;
        private bool closing;
        private Gtk.Stack content_stack;
        private Gtk.Stack? offline_views;
        private LibraryPane? cached_songs;
        private bool cached_songs_opened;
        private Adw.ViewStack sections;
        private Adw.NavigationSplitView navigation_split;
        private Adw.OverlaySplitView queue_split;
        private Adw.HeaderBar header;
        private Gtk.Stack searches;
        private Gtk.Button back;
        private Gtk.GestureClick back_click;
        public bool sidebar_hidden { get; private set; default = false; }
        private bool saving_navigation;
        private bool watch_layout;
        private bool watch_sidebar_open;
        private NavigationPane navigation;
        private PhoneNavigation? phone_navigation;
        private ulong pins_changed_handler;
        private Gtk.Button navigation_button;
        private Adw.WindowTitle page_title;
        private Adw.HeaderBar sidebar_header;
        private Gtk.MenuButton main_menu;
        private Gtk.Revealer search_bar;
        private Gtk.ToggleButton search_button;
        private bool search_open;
        private string? search_return_page;
        private WeakRef search_browse_origin = WeakRef (null);
        private WeakRef search_return_focus = WeakRef (null);
        private HashTable<Adw.NavigationPage, Gtk.Widget> browse_search_focus =
            new HashTable<Adw.NavigationPage, Gtk.Widget> (direct_hash, direct_equal);
        private WeakRef search_focus = WeakRef (null);
        private WeakRef player_focus = WeakRef (null);
        private WeakRef player_search_page = WeakRef (null);
        private double? player_search_scroll;
        private bool restoring_player_search;
        private ulong cache_changed_handler;
        private MusicQueue music_queue;
        private Gtk.Box queue_dock;
        private Gtk.Box queue_page;
        private Gtk.Button queue_button;
        private bool queue_open;
        private bool moving_queue;
        private Gtk.Box mini_player;
        private Gtk.Revealer mini_revealer;
        private Gtk.Revealer floating_revealer;
        private Gtk.Box floating_player;
        private bool floating_dismissed;
        private bool stopping_floating;
        private string floating_occurrence = "";
        private Gtk.Box mini_metadata;
        private Gtk.Box mini_actions;
        private MediaLikeButton? mini_like;
        private WeakRef mini_focus = WeakRef (null);
        private Gtk.MenuButton mini_options;
        internal bool mini_compact {
            get { return mini_controls != null && !mini_controls.show_queue_options; }
            set {
                var focus = get_focus ();
                if (value && focus != null) {
                    foreach (var control in new Gtk.Widget[] {byline_label, volume}) {
                        if (focus == control || focus.is_ancestor (control)) {
                            mini_options.grab_focus ();
                            break;
                        }
                    }
                }
                if (mini_like != null) {
                    if (value && mini_like.has_focus) mini_options.grab_focus ();
                    mini_like.visible = !value;
                }
                byline_label.visible = volume.visible = !value;
                var time = mini_controls.mini_time;
                var labels = (Gtk.Box) title_label.get_parent ();
                var target = value ? labels : mini_actions;
                if (time.get_parent () != target) {
                    ((Gtk.Box) time.get_parent ()).remove (time);
                    if (value) labels.append (time);
                    else mini_actions.prepend (time);
                }
                if (value) mini_player.add_css_class ("compact");
                else mini_player.remove_css_class ("compact");
                mini_controls.show_queue_options = !value;
                if (value) add_css_class ("phone");
                else remove_css_class ("phone");
                update_phone_navigation ();
            }
        }
        private PlayerItemMenu? mini_item_menu;
        private string mini_menu_identity = "";
        private string announced_occurrence = "";
        private bool announced_paused;
        private Artwork mini_art;
        private Gtk.Label title_label;
        private CreatorLinks byline_label;
        private Gtk.VolumeButton volume;
        private PlaybackControls mini_controls;
        private PlayerPane player;
        private Adw.ToastOverlay toasts;
        private string artwork_identity = "";
        private string player_origin = "browse";
        private bool updating;
        private bool fullscreen_layout;
        private bool queue_collapsed_before_fullscreen;
        private uint timer;
        private ulong changed_handler;
        private ulong transport_handler;
        private ulong seek_handler;
        private ulong message_handler;
        private ulong sponsor_handler;
        private Adw.Toast? sponsor_toast;
        private ulong diagnostics_handler;
        private bool maximized_before_fullscreen;
        private PreferencesDialog? preferences;
        private HelpDialog? help;
        public SyncHost? sync_host { get; set; }
        public McpServer? mcp_server { get; set; }
        private DownloadManager? download_manager;
        private LibraryService? feedback_service;
        private ulong action_completed_handler;
        private ulong action_failed_handler;
        private int undo_requests;
        private Adw.Toast? library_action_toast;
        private uint64 feedback_generation;

        public Window (Adw.Application app, PlaybackCoordinator coordinator, Provider provider,
                       Gtk.Widget player_view, LibraryService? service = null, bool sidebar_hidden = false, bool theater_mode = false) {
            Object (application: app, title: _("Anthology"), default_width: 1240, default_height: 820);
            this.coordinator = coordinator;
            this.provider = provider;
            this.sidebar_hidden = sidebar_hidden;
            set_size_request (360, 420);
            video = new BrowsePane ("video", provider, service, coordinator.recommendations);
            music = new BrowsePane ("music", provider, service, coordinator.recommendations);
            if (music.library_pane != null) {
                music.library_pane.music_cache = coordinator.music_cache;
                cache_changed_handler = coordinator.music_cache.changed.connect (() => {
                    if (closing) return;
                    if (music.library_pane.active_category == 4) music.library_pane.invalidate ();
                    if (cached_songs_opened) cached_songs.invalidate ();
                });
            }
            video.community = music.community = coordinator.community;
            sections = new Adw.ViewStack ();
            sections.vhomogeneous = false;
            sections.add_titled (video, "video", _("Video"));
            sections.add_titled (music, "music", _("Music"));
            foreach (var pane in new BrowsePane[] {video, music}) {
                var source = pane;
                coordinator.bind_property ("busy", source, "playback-busy", BindingFlags.SYNC_CREATE);
                source.message.connect (show_message);
                if (source.library_pane != null) source.library_pane.message.connect (show_message);
                source.play_requested.connect ((item, enqueue) => { request_play (item, source.section, enqueue); });
                source.play_next_requested.connect ((item) => { coordinator.enqueue_next.begin (item, source.section); });
                source.radio_requested.connect ((item) => { coordinator.start_radio.begin (item); });
                source.play_collection_requested.connect ((items, shuffled, origin) => { play_collection.begin (items, source.section, shuffled, origin); });
                source.enqueue_collection_requested.connect ((items) => { coordinator.add_collection.begin (items, source.section); });
                source.navigation_changed.connect (update_navigation);
                source.navigation.popped.connect ((page) => {
                    var focus = browse_search_focus[page];
                    if (focus != null && source == active_pane () && visible_page == "browse" &&
                        (focus.is_ancestor (source.navigation.visible_page) || !focus.is_ancestor (source.navigation)))
                        restore_widget_focus (focus, search_button);
                    browse_search_focus.remove (page);
                });
                source.watch_state_requested.connect ((item, action) => { coordinator.edit_watch_state.begin (item, source.section, action); });
                source.link_requested.connect ((target) => { open_link.begin (target); });
                source.search_requested.connect (() => { show_search_results (source); });
                source.library_download_requested.connect ((id) => { if (downloads != null) downloads.open_search_result.begin (id); });
                source.search_focus_requested.connect (() => { if (source == active_pane ()) focus_search (); });
                source.search.stop_search.connect (() => {
                    if (source != active_pane ()) return;
                    if (search_open) close_search ();
                    else if (can_close_search_results ()) go_back ();
                });
            }
            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            var toolbar = new Adw.ToolbarView ();
            header = new Adw.HeaderBar ();
            header.show_back_button = false;
            back = BrowsePane.icon_button ("go-previous-symbolic", _("Back (Alt+Left)"));
            back.clicked.connect (go_back); header.pack_start (back);
            navigation_button = BrowsePane.icon_button ("sidebar-show-symbolic", _("Toggle Navigation"));
            navigation_button.clicked.connect (toggle_navigation);
            header.pack_start (navigation_button);
            page_title = new Adw.WindowTitle (_("Home"), "");
            header.title_widget = page_title;

            search_button = new Gtk.ToggleButton ();
            search_button.icon_name = "edit-find-symbolic";
            search_button.tooltip_text = _("Search (Ctrl+F)");
            search_button.update_property (Gtk.AccessibleProperty.LABEL, search_button.tooltip_text, -1);
            search_button.clicked.connect (() => { if (search_open) close_search (); else focus_search (); });
            header.pack_end (search_button);
            queue_button = BrowsePane.icon_button ("view-list-symbolic", _("Up Next (Ctrl+J)"));
            queue_button.action_name = "win.queue";
            header.pack_end (queue_button);
            var menu = new Menu ();
            menu.append (_("Playback Statistics"), "win.statistics");
            menu.append (_("Preferences"), "win.preferences");
            menu.append (_("Help"), "win.help");
            menu.append (_("Keyboard Shortcuts"), "win.shortcuts");
            menu.append (_("About Anthology"), "win.about"); menu.append (_("Quit"), "app.quit");
            main_menu = build_main_menu (menu); header.pack_end (main_menu);
            toolbar.add_top_bar (header);

            searches = new Gtk.Stack (); searches.hexpand = true; searches.hhomogeneous = false;
            searches.add_css_class ("search-controls");
            searches.add_named (video.search_controls, "video"); searches.add_named (music.search_controls, "music");
            var search_clamp = new Adw.Clamp (); search_clamp.maximum_size = 700;
            search_clamp.tightening_threshold = 500;
            search_clamp.margin_start = search_clamp.margin_end = 12;
            search_clamp.margin_bottom = 8;
            search_clamp.child = searches;
            search_bar = UiMotion.revealer (Gtk.RevealerTransitionType.SLIDE_DOWN);
            search_bar.child = search_clamp;
            toolbar.add_top_bar (search_bar);
            content_stack = UiMotion.crossfade_stack (); content_stack.vexpand = true;
            content_stack.hhomogeneous = content_stack.vhomogeneous = false;
            content_stack.add_named (sections, "browse");
            if (service != null && service.downloads != null) {
                downloads = new DownloadPane (service.downloads);
                downloads.play_requested.connect ((item, mode, job) => { request_play (item, mode, false, job); });
                downloads.troubleshooting_requested.connect (show_troubleshooting);
                downloads.show_requested.connect (show_downloads);
                downloads.message.connect (show_download_feedback);
                download_manager = service.downloads;
                content_stack.add_named (build_offline (service), "offline");
            }
            var video_details = video.create_watch_details ();
            var music_details = music.create_watch_details ();
            video_details.playback = music_details.playback = coordinator;
            video_details.browse_requested.connect (() => { show_browser (); select_section ("video"); content_stack.visible_child_name = "browse"; });
            music_details.browse_requested.connect (() => { show_browser (); select_section ("music"); content_stack.visible_child_name = "browse"; });
            player = new PlayerPane (coordinator, player_view, video_details, music_details, theater_mode, service);
            player.save_requested.connect ((item) => {
                var pane = coordinator.mode == "music" ? music : video;
                if (pane.library_pane != null) pane.library_pane.choose_playlist.begin (item);
            });
            player.collapse_requested.connect (show_browser);
            player.expand_requested.connect (show_player);
            player.close_floating_requested.connect (() => { close_floating_player.begin (); });
            player.fullscreen_requested.connect (toggle_fullscreen);
            player.creator_requested.connect (show_creator);
            player.media_details_requested.connect (show_media_details);
            player.options_requested.connect (() => {
                var item = coordinator.current_item;
                if (item == null) return;
                show_browser ();
                select_section (coordinator.mode);
                content_stack.visible_child_name = "browse";
                active_pane ().show_item (item);
            });
            content_stack.add_named (player, "player");
            queue_page = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            content_stack.add_named (queue_page, "queue");
            queue_dock = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            queue_dock.visible = false;
            music_queue = build_queue (service);
            music_queue.visible = false;
            queue_dock.append (music_queue);
            queue_split = new Adw.OverlaySplitView (); queue_split.sidebar_position = Gtk.PackType.END;
            queue_split.min_sidebar_width = 280; queue_split.max_sidebar_width = 340;
            queue_split.show_sidebar = false; queue_split.content = content_stack; queue_split.sidebar = queue_dock;
            queue_split.enable_show_gesture = queue_split.enable_hide_gesture = false;
            toolbar.content = queue_split;
            navigation_split = new Adw.NavigationSplitView ();
            navigation_split.content = new Adw.NavigationPage (toolbar, _("Content"));
            sidebar_header = new Adw.HeaderBar ();
            sidebar_header.show_back_button = false;
            sidebar_header.show_end_title_buttons = false;
            sidebar_header.title_widget = new Adw.WindowTitle (_("Anthology"), "");
            var close_navigation = BrowsePane.icon_button ("go-previous-symbolic", _("Return to Content"));
            close_navigation.clicked.connect (() => { navigation_split.show_content = true; });
            sidebar_header.pack_start (close_navigation);
            navigation_split.bind_property ("collapsed", close_navigation, "visible", BindingFlags.SYNC_CREATE);
            sidebar_header.pack_end (build_main_menu (menu));
            var sidebar = new Adw.ToolbarView ();
            sidebar.add_css_class ("anthology-sidebar");
            sidebar.add_top_bar (sidebar_header);
            sidebar.content = build_navigation (service != null && service.downloads != null);
            navigation_split.sidebar = new Adw.NavigationPage (sidebar, _("Navigation"));
            navigation_split.show_content = true;
            // The inner split must fit before the outer split reparents its content.
            queue_split.notify["collapsed"].connect (() => {
                update_queue_layout ();
                update_navigation_split ();
            });
            // The Like button becomes insensitive during unmap. Remember the
            // last focused control before the breakpoint rebuilds navigation.
            notify["focus-widget"].connect (() => {
                var focus = get_focus ();
                if (focus != null && mini_player != null)
                    mini_focus.set (focus.is_ancestor (mini_player) ? focus : null);
            });
            root.map.connect (() => {
                update_navigation_split ();
                var focus = mini_focus.get () as Gtk.Widget;
                if (focus != null) {
                    Idle.add (() => {
                        if (!closing && mini_player.get_mapped () && focus.is_ancestor (mini_player))
                            restore_widget_focus (focus, mini_options);
                        return Source.REMOVE;
                    });
                }
            });
            navigation_split.notify["collapsed"].connect (update_navigation_layout);
            navigation_split.notify["show-content"].connect (() => { update_navigation_button (); update_navigation (); });
            navigation_split.vexpand = true;
            var playback_overlay = new Gtk.Overlay (); playback_overlay.child = navigation_split;
            floating_player = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            floating_player.add_css_class ("floating-video-player");
            floating_player.overflow = Gtk.Overflow.HIDDEN;
            floating_revealer = UiMotion.revealer (Gtk.RevealerTransitionType.SLIDE_UP);
            floating_revealer.halign = floating_revealer.valign = Gtk.Align.END;
            floating_revealer.margin_start = floating_revealer.margin_end = 16;
            floating_revealer.margin_bottom = 16;
            floating_revealer.child = floating_player;
            playback_overlay.add_overlay (floating_revealer);
            toasts = new Adw.ToastOverlay (); toasts.vexpand = true; toasts.child = playback_overlay;
            if (service != null) {
                feedback_service = service;
                action_completed_handler = service.action_completed.connect (show_library_action);
                action_failed_handler = service.action_failed.connect (show_message);
                pins_changed_handler = service.sidebar_pins_changed.connect (update_sidebar_pins);
            }
            root.append (toasts);
            mini_player = build_mini_player ();
            mini_revealer = UiMotion.revealer (Gtk.RevealerTransitionType.SLIDE_UP);
            mini_revealer.child = mini_player; root.append (mini_revealer);
            if (service != null) {
                phone_navigation = new PhoneNavigation (downloads != null);
                phone_navigation.selected.connect (select_destination);
                root.append (phone_navigation);
                floating_revealer.notify["reveal-child"].connect (update_phone_navigation);
                search_bar.notify["reveal-child"].connect (update_phone_navigation);
            }
            content = root;
            var narrow = new Adw.Breakpoint (Adw.BreakpointCondition.parse ("max-width: 900sp"));
            narrow.add_setter (queue_split, "collapsed", true);
            // A collapsed sidebar's scaled minimum still contributes to the
            // split view's width and can push the mini-player outside the window.
            narrow.add_setter (queue_split, "sidebar-width-unit", Adw.LengthUnit.PX);
            add_breakpoint ((owned) narrow);
            var compact = new Adw.Breakpoint (Adw.BreakpointCondition.parse ("max-width: 550sp"));
            // Libadwaita applies one matching breakpoint, so include the sidebar
            // rules here as well as the additional mini-player simplification.
            compact.add_setter (queue_split, "collapsed", true);
            compact.add_setter (queue_split, "sidebar-width-unit", Adw.LengthUnit.PX);
            compact.add_setter (this, "mini-compact", true);
            compact.add_setter (title_label, "wrap", true);
            compact.add_setter (title_label, "lines", 2);
            compact.add_setter (title_label, "width-chars", 8);
            compact.add_setter (mini_metadata, "margin-end", 0);
            compact.add_setter (mini_actions, "hexpand", false);
            compact.add_setter (video.search, "width-chars", 4);
            compact.add_setter (music.search, "width-chars", 4);
            foreach (var pane in new BrowsePane[] {video, music})
                if (pane.library_pane != null) compact.add_setter (pane.library_pane.local_search, "width-chars", 4);
            if (downloads != null) compact.add_setter (downloads, "compact", true);
            compact.add_setter (mini_metadata, "spacing", 6);
            compact.add_setter (mini_art, "display-size", 40);
            if (music.home != null) compact.add_setter (music.home, "compact", true);
            add_breakpoint ((owned) compact);
            changed_handler = coordinator.changed.connect (() => { refresh_queue (); update_player (); });
            transport_handler = coordinator.backend.transport_changed.connect (update_player);
            seek_handler = coordinator.seeked.connect (refresh_timelines);
            message_handler = coordinator.message.connect (show_message);
            sponsor_handler = coordinator.sponsor_action.connect (show_sponsor_action);
            diagnostics_handler = coordinator.helper_diagnostics_requested.connect (show_troubleshooting);
            content_stack.notify["visible-child-name"].connect (() => {
                if (content_stack.visible_child_name != "player") player.cancel_interaction ();
                update_navigation (); update_player ();
            });
            content_stack.notify["transition-running"].connect (restore_player_search_scroll);
            notify["fullscreened"].connect (() => { apply_fullscreen (fullscreened); });
            close_request.connect (() => { close_requested (); return true; });
            add_shortcut_action ("search", focus_search);
            add_shortcut_action ("navigation", toggle_navigation);
            add_shortcut_action ("queue", toggle_queue);
            add_shortcut_action ("player", show_player);
            add_shortcut_action ("pause", play_pause);
            add_shortcut_action ("next", () => { coordinator.advance.begin (false); });
            add_shortcut_action ("previous", () => { coordinator.advance.begin (false, true); });
            add_shortcut_action ("back", go_back);
            back_click = new Gtk.GestureClick ();
            back_click.button = 8;
            back_click.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            back_click.pressed.connect (() => { back_click.set_state (Gtk.EventSequenceState.CLAIMED); go_back (); });
            ((Gtk.Widget) this).add_controller (back_click);
            add_shortcut_action ("fullscreen", toggle_fullscreen);
            add_shortcut_action ("leave-fullscreen", escape);
            add_shortcut_action ("shortcuts", show_shortcuts);
            add_shortcut_action ("downloads", show_downloads);
            add_shortcut_action ("preferences", show_preferences);
            add_shortcut_action ("statistics", () => {
                new PlaybackStatistics (coordinator.backend).present (this);
            });
            add_shortcut_action ("help", show_help);
            add_shortcut_action ("about", show_about);
            var section_action = new SimpleAction ("section", VariantType.STRING);
            section_action.activate.connect ((value) => { select_section (value.get_string ()); }); add_action (section_action);
            app.set_accels_for_action ("win.section::video", {"<Control>1"});
            app.set_accels_for_action ("win.section::music", {"<Control>2"});
            app.set_accels_for_action ("win.search", {"<Control>f"}); app.set_accels_for_action ("win.queue", {"<Control>j"});
            app.set_accels_for_action ("win.navigation", {"F9"});
            app.set_accels_for_action ("win.help", {"F1"});
            app.set_accels_for_action ("win.player", {"<Control>p"}); app.set_accels_for_action ("win.pause", {"<Control>space"});
            app.set_accels_for_action ("win.next", {"<Control><Alt>Right"}); app.set_accels_for_action ("win.previous", {"<Control><Alt>Left"});
            app.set_accels_for_action ("win.back", {"<Alt>Left"}); app.set_accels_for_action ("win.fullscreen", {"F11"});
            app.set_accels_for_action ("win.leave-fullscreen", {"Escape"}); app.set_accels_for_action ("win.shortcuts", {"<Control>question"});
            player.timeline_visibility_changed.connect (update_timeline_timer);
            mini_controls.map.connect (update_timeline_timer);
            mini_controls.unmap.connect (update_timeline_timer);
            map.connect (update_timeline_timer);
            unmap.connect (stop_timeline_timer);
            update_navigation_layout (); refresh_queue (); update_player (); update_navigation ();
        }

        public async void restore_window_state () throws Error {
            int width = 1240, height = 820; bool was_maximized = false;
            string saved_section = "video";
            yield coordinator.library.run ((r) => {
                saved_section = r.state.setting ("window_section");
                width = int.parse (r.state.setting ("window_width"));
                height = int.parse (r.state.setting ("window_height"));
                was_maximized = r.state.setting ("window_maximized") == "true";
            });
            if (closing) return;
            if (saved_section != section) select_section (saved_section);
            // A saved size can outlive the display that supplied it. Leave room
            // for desktop panels and decorations on the current monitor.
            var monitors = get_display ().get_monitors ();
            var monitor = monitors.get_n_items () > 0 ? monitors.get_item (0) as Gdk.Monitor : null;
            if (monitor != null) {
                var bounds = monitor.get_geometry ();
                width = width.clamp (360, int.max (360, bounds.width));
                height = height.clamp (420, int.max (420, bounds.height - 48));
            }
            set_default_size (width, height);
            if (was_maximized) maximize ();
        }

        private async void save_window_state () throws Error {
            int width, height;
            // GTK retains the normal default size while maximized/fullscreen.
            // Allocated dimensions here would incorrectly save fullscreen size.
            get_default_size (out width, out height);
            width = width.clamp (360, 8192); height = height.clamp (420, 8192);
            string saved_section = section;
            bool was_maximized = fullscreened ? maximized_before_fullscreen : maximized;
            yield coordinator.library.run ((r) => {
                r.state.set_setting ("window_section", saved_section);
                r.state.set_setting ("window_width", width.to_string ());
                r.state.set_setting ("window_height", height.to_string ());
                r.state.set_setting ("window_maximized", was_maximized ? "true" : "false");
            });
        }

        private Gtk.Widget build_navigation (bool has_downloads) {
            navigation = new NavigationPane (has_downloads);
            navigation.mode_requested.connect (select_section);
            navigation.pin_requested.connect ((pin) => {
                var item = new MediaItem (pin.target, pin.kind, pin.title);
                item.local_playlist = pin.kind == "playlist";
                show_content_page ("browse");
                var pane = active_pane ();
                pane.show_item (item);
            });
            navigation.unpin_requested.connect ((pin) => {
                var pane = active_pane ().library_pane;
                if (pane != null) pane.change_sidebar_pin.begin (pin.kind, pin.target, false);
            });
            navigation.destination_requested.connect (select_destination);
            return navigation;
        }

        private void select_destination (string destination) {
            show_content_page (destination == "offline" ? "offline" : "browse");
            if (destination == "home") active_pane ().show_home ();
            else if (destination != "offline") {
                string[] names = {"following", "likes", "history", "library"};
                for (uint i = 0; i < names.length; i++) if (destination == names[i]) active_pane ().show_library_category (i);
            }
            update_navigation ();
        }

        private void update_sidebar_pins () {
            if (!closing && feedback_service != null) navigation.set_pins (feedback_service.sidebar_pins (section));
        }

        private Gtk.Widget build_offline (LibraryService service) {
            var pane = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            offline_views = UiMotion.crossfade_stack ();
            offline_views.vexpand = true;
            offline_views.hhomogeneous = offline_views.vhomogeneous = false;
            var switcher = new Gtk.StackSwitcher ();
            switcher.add_css_class ("offline-switcher");
            switcher.stack = offline_views;
            switcher.halign = Gtk.Align.CENTER;
            switcher.margin_top = 12;
            pane.append (switcher);
            pane.append (offline_views);
            offline_views.add_titled (downloads, "downloads", _("Downloads"));
            offline_views.notify["visible-child-name"].connect (update_download_feedback);

            var cached_navigation = new Adw.NavigationView ();
            cached_songs = new LibraryPane ("music", service, cached_navigation);
            cached_songs.music_cache = coordinator.music_cache;
            coordinator.bind_property ("busy", cached_songs, "playback-busy", BindingFlags.SYNC_CREATE);
            cached_songs.open_item.connect ((item) => { show_media_details ("music", item); });
            cached_songs.play_requested.connect ((item, enqueue) => { request_play (item, "music", enqueue); });
            cached_songs.play_next_requested.connect ((item) => { coordinator.enqueue_next.begin (item, "music"); });
            cached_songs.radio_requested.connect ((item) => { coordinator.start_radio.begin (item); });
            cached_songs.play_collection_requested.connect ((items, shuffled, origin) => { play_collection.begin (items, "music", shuffled, origin); });
            cached_songs.search_requested.connect (() => { select_section ("music"); focus_search (); });
            cached_songs.message.connect (show_message);
            cached_navigation.add (new Adw.NavigationPage (cached_songs, _("Cached Songs")));
            offline_views.add_titled (cached_navigation, "cached", _("Cached Songs"));
            cached_songs.map.connect (() => {
                if (cached_songs_opened) return;
                cached_songs_opened = true;
                cached_songs.show_category (4);
            });
            return pane;
        }

        private void show_downloads () {
            if (offline_views == null || closing) return;
            offline_views.visible_child_name = "downloads";
            show_content_page ("offline");
        }

        private void toggle_navigation () {
            if (fullscreen_layout || saving_navigation) return;
            if (watch_layout && !queue_split.collapsed) {
                bool restore_focus = navigation_button.has_focus;
                watch_sidebar_open = !watch_sidebar_open;
                update_navigation_split ();
                if (restore_focus) restore_widget_focus (navigation_button);
            } else if (navigation_split.collapsed) {
                if (navigation_split.show_content) {
                    close_search (false);
                    if (visible_page == "queue") set_queue_open (false);
                }
                navigation_split.show_content = !navigation_split.show_content;
            } else toggle_desktop_sidebar.begin ();
        }

        private async void toggle_desktop_sidebar () {
            saving_navigation = true;
            var focus = get_focus ();
            bool focus_in_sidebar = focus != null && focus.is_ancestor (navigation_split.sidebar);
            try {
                bool hidden = !sidebar_hidden;
                // Honor the saved compact-sidebar preference from earlier versions.
                yield coordinator.library.run ((r) => { r.state.set_setting ("navigation_rail", hidden ? "true" : "false"); });
                if (!closing) {
                    sidebar_hidden = hidden;
                    update_navigation_layout ();
                }
            } catch (Error e) {
                show_message (_("Could not save navigation preference"));
            } finally {
                saving_navigation = false;
                if (!closing && sidebar_hidden && focus_in_sidebar)
                    restore_widget_focus (navigation_button);
            }
        }

        private void update_navigation_button () {
            navigation_button.visible = !fullscreen_layout &&
                (watch_layout || !(navigation_split.collapsed && visible_page in new string[] {"player", "queue"}));
            if (navigation_split.collapsed)
                navigation_button.tooltip_text = navigation_split.show_content ? _("Show Navigation") : _("Return to Content");
            else
                navigation_button.tooltip_text = desktop_sidebar_hidden () ? _("Show Sidebar") : _("Hide Sidebar");
            navigation_button.update_property (Gtk.AccessibleProperty.LABEL, navigation_button.tooltip_text, -1);
        }

        private void update_navigation_split () {
            bool narrow = queue_split.collapsed;
            navigation_split.content.can_pop = !fullscreen_layout;
            // Libadwaita keeps the old breakpoint snapshot until it maps our
            // content again. Reparenting earlier releases its video texture.
            if (content == null || !content.get_mapped ()) return;
            if (watch_layout && !narrow) navigation_split.show_content = true;
            bool collapsed = fullscreen_layout || narrow;
            if (navigation_split.collapsed != collapsed) navigation_split.collapsed = collapsed;
            else update_navigation_layout ();
        }

        private void update_watch_layout () {
            bool watch = visible_page == "player" && !player.music_expanded;
            if (watch == watch_layout) return;
            watch_layout = watch;
            watch_sidebar_open = false;
            update_navigation_split ();
            update_navigation_button ();
        }

        private bool desktop_sidebar_hidden () {
            return watch_layout ? !watch_sidebar_open : sidebar_hidden;
        }

        private void update_navigation_layout () {
            bool collapsed = navigation_split.collapsed;
            bool hidden = !collapsed && desktop_sidebar_hidden ();
            // Hide the desktop sidebar without reparenting the content.
            navigation_split.sidebar.visible = !fullscreen_layout && !hidden;
            sidebar_header.show_end_title_buttons = collapsed;
            header.show_start_title_buttons = collapsed || hidden;
            navigation_split.min_sidebar_width = navigation_split.max_sidebar_width = hidden ? 0 : 220;
            player.set_navigation_sidebar_hidden (hidden);
            update_navigation_button ();
            update_navigation ();
        }

        private static Gtk.MenuButton build_main_menu (Menu model) {
            var button = BrowsePane.menu_button ("open-menu-symbolic", _("Main Menu"));
            button.primary = true;
            button.menu_model = model;
            return button;
        }

        private MusicQueue build_queue (LibraryService? service) {
            var queue = new MusicQueue (coordinator, service);
            queue.vexpand = true;
            queue.creator_requested.connect (show_creator);
            queue.details_requested.connect ((item) => { show_media_details ("music", item); });
            queue.save_requested.connect ((item) => {
                if (music.library_pane != null) music.library_pane.choose_playlist.begin (item);
            });
            queue.selected.connect ((item) => { if (item.kind == "video") show_player (); });
            return queue;
        }

        private Gtk.Box build_mini_player () {
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); box.add_css_class ("compact-player");
            var layout = new Gtk.CenterBox ();
            layout.add_css_class ("mini-layout");
            layout.hexpand = true;
            box.append (layout);
            box.vexpand = false; box.valign = Gtk.Align.END;
            var metadata = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            mini_art = new Artwork (null, true, 48);
            mini_art.vexpand = false; mini_art.hexpand = false;
            mini_art.valign = Gtk.Align.CENTER; mini_art.halign = Gtk.Align.START;
            var artwork_button = new Gtk.Button ();
            artwork_button.add_css_class ("flat"); artwork_button.add_css_class ("mini-artwork-button");
            artwork_button.tooltip_text = _("Show Player (Ctrl+P)");
            artwork_button.update_property (Gtk.AccessibleProperty.LABEL, artwork_button.tooltip_text, -1);
            artwork_button.child = mini_art;
            artwork_button.clicked.connect (show_player);
            metadata.append (artwork_button);
            var labels = new Gtk.Box (Gtk.Orientation.VERTICAL, 2); labels.valign = Gtk.Align.CENTER; labels.hexpand = true;
            title_label = new Gtk.Label (_("Nothing Playing")); title_label.xalign = 0;
            // Let the labels fill their side of the bar without long titles or
            // artist credits pushing the transport away from the center.
            title_label.ellipsize = Pango.EllipsizeMode.END; title_label.width_chars = 6; title_label.max_width_chars = 8;
            title_label.add_css_class ("heading"); title_label.add_css_class ("mini-title"); labels.append (title_label);
            byline_label = new CreatorLinks ();
            byline_label.text.max_width_chars = 8;
            byline_label.creator_requested.connect (show_creator); labels.append (byline_label);
            metadata.append (labels);
            mini_metadata = metadata; mini_metadata.hexpand = true;
            mini_metadata.margin_end = 16;
            layout.start_widget = mini_metadata;
            mini_controls = new PlaybackControls (coordinator, true);
            mini_controls.valign = Gtk.Align.CENTER;
            mini_controls.hexpand = false;
            layout.center_widget = mini_controls;
            var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            mini_actions = actions;
            actions.halign = Gtk.Align.END;
            actions.hexpand = true;
            layout.end_widget = actions;
            actions.append (mini_controls.mini_time);
            volume = PlaybackControls.volume_button (false); volume.valign = Gtk.Align.CENTER; volume.value = coordinator.backend.volume;
            volume.tooltip_text = _("Volume"); volume.value_changed.connect ((value) => { if (!updating) coordinator.backend.volume = value; }); actions.append (volume);
            mini_options = BrowsePane.menu_button ("view-more-symbolic", _("More Song Options")); mini_options.valign = Gtk.Align.CENTER;
            mini_options.has_frame = false;
            mini_options.sensitive = false;
            mini_options.add_css_class ("mini-player-options"); actions.append (mini_options);
            mini_controls.notify["show-queue-options"].connect (() => {
                if (mini_item_menu != null) mini_item_menu.show_transport_options (!mini_controls.show_queue_options);
            });
            ContextMenu.bind (mini_metadata, mini_options);
            ContextMenu.bind (mini_options, mini_options);
            mini_controls.progress_row.add_css_class ("compact-progress");
            box.prepend (mini_controls.progress_row);
            layout.set_cursor_from_name ("pointer");
            var click = new Gtk.GestureClick ();
            click.button = Gdk.BUTTON_PRIMARY;
            click.released.connect (activate_mini_bar);
            box.add_controller (click);
            return box;
        }

        private void activate_mini_bar (int presses, double x, double y) {
            if (presses != 1) return;
            var target = mini_player.pick (x, y, Gtk.PickFlags.INSENSITIVE);
            if (target == null) return;
            for (; target != mini_player; target = target.get_parent ()) {
                if (target is Gtk.Button || target is Gtk.MenuButton || target is Gtk.ScaleButton ||
                    target is Gtk.Range || target is Gtk.Popover ||
                    (target is Gtk.Label && ((Gtk.Label) target).get_current_uri () != null)) return;
            }
            show_player ();
        }

        private void request_play (MediaItem item, string source, bool enqueue, string? download_job = null) {
            if (!enqueue && (source == "video" || item.kind == "video")) show_player ();
            if (download_job != null) coordinator.play_download.begin (item, source, download_job);
            else coordinator.add.begin (item, source, !enqueue);
        }

        private async void play_collection (MediaItem[] items, string source, bool shuffled, MediaItem? origin = null) {
            if (items.length == 0) return;
            if (source == "video" || (items[0].playable && items[0].kind == "video")) show_player ();
            yield coordinator.play_collection (items, source, shuffled, origin);
        }

        private BrowsePane active_pane () { return section == "music" ? music : video; }
        private void show_media_details (string mode, MediaItem item) {
            show_browser (); select_section (mode); content_stack.visible_child_name = "browse";
            active_pane ().show_item (item);
        }

        private void show_creator (MediaItem creator) {
            show_browser ();
            select_section (creator.kind == "artist" ? "music" : "video");
            content_stack.visible_child_name = "browse";
            active_pane ().show_item (creator);
        }
        public async void open_link (LinkTarget target) {
            if (closing) return;
            if (link_requests >= 32) { show_link_error (_("Too many links are opening. Try again shortly.")); return; }
            uint ticket = next_link_ticket++;
            link_requests++;
            try {
                while ((ticket != serving_link_ticket || coordinator.busy) && !closing) {
                    Timeout.add (20, () => { open_link.callback (); return Source.REMOVE; }); yield;
                }
                if (closing) return;
                MediaItem item;
                if (target.needs_resolution) {
                    var response = yield provider.request ("video", "channel_link", target.id, link_cancel);
                    if (closing) return;
                    var items = response.get_array_member ("items");
                    if (items.get_length () == 0) throw new HelperError.UNAVAILABLE ("Channel link is unavailable");
                    item = new MediaItem.from_json (items.get_object_element (0));
                    if (item.kind != "channel" || !item.id.has_prefix ("UC"))
                        throw new HelperError.PROTOCOL ("Invalid channel link response");
                    if (target.mode == "music") item.kind = "artist";
                } else {
                    item = new MediaItem (target.id, target.kind, target.kind == "video" ? _("YouTube video") :
                        target.kind == "song" ? _("YouTube Music track") : target.kind == "playlist" ? _("YouTube playlist") :
                        target.kind == "album" ? _("Album") : target.kind == "artist" ? _("Artist") : _("Channel"));
                    if (item.playable) item.artwork_uri = "https://i.ytimg.com/vi/" + item.id + "/hqdefault.jpg";
                }
                select_section (target.mode);
                content_stack.visible_child_name = "browse";
                if (item.playable) {
                    if (target.mode == "video" || item.kind == "video") show_player ();
                    // Playback owns extraction and its shutdown cancellation;
                    // Window only owns the optional channel lookup above.
                    coordinator.add.begin (item, target.mode, true, target.start_seconds);
                } else active_pane ().show_item (item);
                present ();
            } catch (Error e) {
                if (!closing) { PlaybackCoordinator.diagnostic (e); show_link_error ((e is LinkError) ? e.message : PlaybackCoordinator.error_message (e)); }
            } finally { serving_link_ticket++; link_requests--; }
        }

        public void show_link_error (string message) { if (!closing) show_message (message); }

        private void select_section (string name) {
            if (!(name in new string[] {"video", "music"})) return;
            close_search (false);
            if (name != section) active_pane ().library_pane?.clear_filter ();
            section = name; sections.visible_child_name = name; searches.visible_child_name = name;
            show_content_page ("browse");
            refresh_queue ();
        }
        private void show_content_page (string name) {
            if (fullscreened || fullscreen_layout) toggle_fullscreen ();
            close_search (false);
            if (visible_page == "queue") set_queue_open (false);
            search_return_page = null;
            search_return_focus.set (null);
            search_browse_origin.set (null);
            navigation_split.show_content = true;
            content_stack.visible_child_name = name;
            update_navigation ();
        }
        public void focus_search () {
            if (fullscreened || fullscreen_layout) toggle_fullscreen ();
            navigation_split.show_content = true;
            if (showing_search_results ()) {
                update_search_bar ();
                active_pane ().search.grab_focus ();
                return;
            }
            if (!search_open) {
                search_focus.set (get_focus ());
                search_browse_origin.set (active_pane ().navigation.visible_page);
                active_pane ().set_contextual_search (visible_page != "browse");
            }
            search_open = true;
            update_search_bar ();
            active_pane ().search.grab_focus ();
        }

        private void update_search_bar () {
            bool visible = search_open || showing_search_results ();
            search_bar.reveal_child = !fullscreen_layout && visible;
            search_button.active = visible;
        }

        private void close_search (bool restore_focus = true) {
            if (!search_open) return;
            search_open = false;
            active_pane ().dismiss_search_entry ();
            active_pane ().set_contextual_search (false);
            update_search_bar ();
            if (restore_focus) restore_widget_focus (search_focus.get () as Gtk.Widget, search_button);
            search_focus.set (null);
            search_browse_origin.set (null);
        }

        private void show_search_results (BrowsePane source) {
            if (source != active_pane ()) return;
            if (fullscreened || fullscreen_layout) toggle_fullscreen ();
            if (content_stack.visible_child_name != "browse") {
                search_return_page = visible_page == "queue" ? "player" : visible_page;
                search_return_focus.set (search_focus.get ());
            } else if (search_open) {
                var focus = search_focus.get () as Gtk.Widget;
                if (focus != null) browse_search_focus[source.navigation.visible_page] = focus;
            }
            search_open = false;
            search_focus.set (null);
            navigation_split.show_content = true;
            content_stack.visible_child_name = "browse";
            update_navigation ();
        }

        private static void restore_widget_focus (Gtk.Widget? widget, Gtk.Widget? fallback = null) {
            if (widget != null && widget.get_mapped () && widget.grab_focus ()) return;
            if (fallback != null && fallback.get_mapped ()) fallback.grab_focus ();
        }

        private void restore_player_search_scroll () {
            if (!restoring_player_search || content_stack.transition_running) return;
            var pane = active_pane ();
            if (visible_page == "browse" && player_search_scroll != null && player_search_page.get () == pane.navigation.visible_page)
                pane.restore_search_scroll_after_player (player_search_scroll);
            restoring_player_search = false;
            player_search_scroll = null;
            player_search_page.set (null);
        }

        public void show_player () {
            bool restore_focus = player.contains_video_focus ();
            floating_dismissed = false;
            close_search (false);
            navigation_split.show_content = true;
            if (content_stack.visible_child_name == "queue") set_queue_open (false);
            if (content_stack.visible_child_name != "player") {
                restoring_player_search = false;
                player_origin = content_stack.visible_child_name ?? "browse";
                player_focus.set (get_focus ());
                var pane = active_pane ();
                player_search_scroll = player_origin == "browse" ? pane.capture_search_scroll () : null;
                player_search_page.set (player_search_scroll == null ? null : pane.navigation.visible_page);
            }
            content_stack.set_visible_child_full ("player", Gtk.StackTransitionType.SLIDE_UP); update_player ();
            if (restore_focus) player.restore_video_focus ();
        }
        private async void close_floating_player () {
            if (stopping_floating) return;
            stopping_floating = true; floating_dismissed = true;
            update_player ();
            yield coordinator.stop ();
            stopping_floating = false;
            update_player ();
        }
        public void show_browser () {
            if (fullscreened) toggle_fullscreen ();
            close_search (false);
            if (visible_page == "queue") set_queue_open (false);
            bool from_player = content_stack.visible_child_name == "player";
            content_stack.set_visible_child_full (from_player ? player_origin : "browse",
                from_player ? Gtk.StackTransitionType.SLIDE_DOWN : Gtk.StackTransitionType.CROSSFADE);
            if (from_player) {
                restore_widget_focus (player_focus.get () as Gtk.Widget);
                player_focus.set (null);
                restoring_player_search = player_search_scroll != null;
                restore_player_search_scroll ();
            }
        }
        private void escape () {
            if (fullscreened) toggle_fullscreen ();
            else if (search_open) close_search ();
            else if (can_close_search_results ()) go_back ();
            else if (queue_open) set_queue_open (false);
        }

        private bool showing_search_results () {
            return visible_page == "browse" && active_pane ().destination == "search" && active_pane ().has_submitted_search;
        }

        private bool can_close_search_results () {
            return showing_search_results () &&
                (active_pane ().can_go_back || search_return_page != null);
        }

        private void go_back () {
            if (fullscreened) { toggle_fullscreen (); return; }
            if (search_open) { close_search (); return; }
            if (navigation_split.collapsed && !navigation_split.show_content) {
                navigation_split.show_content = true; return;
            }
            if (content_stack.visible_child_name == "queue") set_queue_open (false);
            else if (content_stack.visible_child_name == "player") show_browser ();
            else if (content_stack.visible_child_name == "offline") content_stack.visible_child_name = "browse";
            else if (search_return_page != null && active_pane ().destination == "search") {
                string return_page = search_return_page;
                search_return_page = null;
                var origin = search_browse_origin.get () as Adw.NavigationPage;
                if (origin != null && origin != active_pane ().navigation.visible_page) active_pane ().navigate_back ();
                search_browse_origin.set (null);
                content_stack.visible_child_name = return_page;
                restore_widget_focus (search_return_focus.get () as Gtk.Widget, search_button);
                search_return_focus.set (null);
            } else active_pane ().navigate_back ();
            update_navigation ();
        }

        private void toggle_queue () {
            if (queue_section != "music" || fullscreen_layout) return;
            close_search (false);
            if (!queue_open && visible_page != "player") show_player ();
            set_queue_open (!queue_open);
        }

        private void set_queue_open (bool open) {
            if (queue_open == open) return;
            queue_open = open;
            if (open) {
                navigation_split.show_content = true;
                music_queue.refresh ();
            }
            update_queue_layout ();
            if (open) music_queue.focus_queue ();
            else restore_widget_focus (queue_button);
        }

        private void update_queue_layout () {
            if (moving_queue) return;
            moving_queue = true;
            bool narrow = queue_split.collapsed;
            var target = narrow ? queue_page : queue_dock;
            var parent = (Gtk.Box) music_queue.get_parent ();
            if (parent != target) {
                music_queue.preserve_position (queue_open && !fullscreen_layout && (narrow || visible_page == "queue"));
                parent.remove (music_queue);
                target.append (music_queue);
            }

            queue_button.update_state (Gtk.AccessibleState.EXPANDED, queue_open, -1);
            music_queue.visible = queue_open && !fullscreen_layout;
            queue_dock.visible = !narrow && queue_open && !fullscreen_layout;
            queue_split.show_sidebar = queue_dock.visible;
            if (narrow && queue_open && !fullscreen_layout) {
                content_stack.visible_child_name = "queue";
            } else if (visible_page == "queue") content_stack.visible_child_name = "player";
            music_queue.set_dedicated (narrow);
            moving_queue = false;
        }
        private void toggle_fullscreen () {
            if (fullscreened || fullscreen_layout) {
                unfullscreen (); apply_fullscreen (false);
            } else {
                maximized_before_fullscreen = maximized;
                show_player (); fullscreen (); apply_fullscreen (true);
            }
            update_player ();
        }
        private void apply_fullscreen (bool enabled) {
            if (enabled == fullscreen_layout) return;
            if (enabled) {
                // The queue already tracks the breakpoint while navigation
                // waits for the previous layout's snapshot to finish.
                queue_collapsed_before_fullscreen = queue_split.collapsed;
            }
            fullscreen_layout = enabled;
            queue_split.collapsed = enabled || queue_collapsed_before_fullscreen;
            update_navigation_split ();
            navigation_split.show_content = true;
            header.visible = !enabled;
            if (enabled && content_stack.visible_child_name != "player") show_player ();
            update_queue_layout ();
            update_search_bar ();
            player.set_fullscreen (enabled);
            update_queue_visibility ();
        }
        private void play_pause () {
            if (coordinator.loaded || coordinator.decoder_recovering) coordinator.pause ();
            else {
                string target = coordinator.current_item == null ? section : coordinator.mode;
                coordinator.play_queue.begin (target);
            }
        }

        private void update_phone_navigation () {
            if (phone_navigation == null) return;
            bool show = mini_compact && navigation_split.show_content && !fullscreen_layout &&
                !search_bar.reveal_child && !floating_revealer.reveal_child &&
                (visible_page == "browse" || visible_page == "offline");
            if (!show && phone_navigation.get_focus_child () != null && navigation_button.get_mapped ())
                navigation_button.grab_focus ();
            phone_navigation.visible = show;
            if (show) phone_navigation.update (section, visible_page == "offline" ? "offline" : active_pane ().destination);
        }

        private void update_navigation () {
            if (navigation == null || content_stack == null) return;
            updating = true;
            string page = visible_page;
            var pane = active_pane ();
            navigation.update (section, page == "offline" ? "offline" : pane.destination);
            update_sidebar_pins ();
            update_download_feedback ();
            back.visible = page != "browse" || pane.can_go_back || search_return_page != null;
            main_menu.visible = navigation_split.collapsed
                ? page == "offline" || (page == "browse" && pane.destination != "detail")
                : sidebar_hidden && !watch_layout;
            update_navigation_button ();
            if (page == "queue") page_title.title = _("Up Next");
            else if (page == "player") page_title.title = player.music_expanded ? _("Now Playing") : _("Watch");
            else if (page == "offline") page_title.title = _("Offline");
            else page_title.title = pane.page_title;
            page_title.subtitle = page == "browse" ? (section == "music" ? _("Music") : _("Video")) : "";
            update_search_bar ();
            update_phone_navigation ();
            updating = false;
        }

        private void refresh_queue () {
            music_queue.refresh ();
            update_queue_visibility ();
        }

        private void update_mini_menu (MediaItem? item, string occurrence) {
            string identity = item == null ? "" : occurrence + item.display_signature () +
                (item.album == null ? "" : item.album.id + ":" + item.album.title);
            if (identity == mini_menu_identity) {
                if (mini_item_menu != null) mini_item_menu.show_transport_options (!mini_controls.show_queue_options);
                return;
            }
            mini_menu_identity = identity;
            if (mini_like != null) {
                if (mini_like.has_focus) mini_options.grab_focus ();
                mini_actions.remove (mini_like);
                mini_like = null;
            }
            mini_options.popdown ();
            if (mini_item_menu != null) mini_item_menu.stop ();
            mini_options.popover = null; mini_item_menu = null;
            mini_options.sensitive = item != null;
            if (item == null) return;
            string mode = coordinator.mode;
            mini_item_menu = new PlayerItemMenu (coordinator, feedback_service, item, mode, true);
            var owner = WeakRef (this);
            mini_item_menu.save_requested.connect ((media) => {
                var window = owner.get () as Window;
                if (window == null || window.closing) return;
                var pane = mode == "music" ? window.music : window.video;
                if (pane.library_pane != null) pane.library_pane.choose_playlist.begin (media);
            });
            mini_item_menu.browse_requested.connect (show_media_details);
            mini_item_menu.show_transport_options (!mini_controls.show_queue_options);
            mini_options.popover = mini_item_menu.create_popover ();
            if (feedback_service != null && mode == "music" && item.playable && item.kind != "video") {
                mini_like = new MediaLikeButton.icon_only (feedback_service, item, mode);
                mini_like.add_css_class ("flat");
                mini_like.add_css_class ("circular");
                mini_like.add_css_class ("mini-like");
                mini_like.valign = Gtk.Align.CENTER;
                mini_like.visible = !mini_compact;
                mini_like.message.connect (show_message);
                mini_actions.insert_child_after (mini_like, mini_compact ? null : mini_controls.mini_time);
            }
            ContextMenu.bind (mini_metadata, mini_options); ContextMenu.bind (mini_options, mini_options);
        }

        private void update_player () {
            updating = true;
            var item = coordinator.current_item;
            title_label.label = item == null ? _("Nothing Playing") : item.title;
            title_label.tooltip_text = item?.title;
            title_label.update_property (Gtk.AccessibleProperty.LABEL, title_label.label, -1);
            if (mini_art.get_parent () is Gtk.Button)
                mini_art.get_parent ().update_property (Gtk.AccessibleProperty.LABEL, _("Show Player"),
                    Gtk.AccessibleProperty.DESCRIPTION, item == null ? "" : item.title, -1);
            byline_label.set_item (item, coordinator.mode == "music", false, CreatorLinks.song_statistics (item));
            var download = coordinator.download_artwork;
            string identity = item == null ? "" : item.id + (item.artwork_uri ?? "") + (download?.identity ?? "");
            if (identity != artwork_identity) { artwork_identity = identity; mini_art.set_download_item (item, download); }
            string occurrence = coordinator.mode + (coordinator.queue (coordinator.mode).current ?? "");
            if (!stopping_floating && (floating_occurrence != occurrence || (!coordinator.busy && coordinator.loaded && !coordinator.backend.paused)))
                floating_dismissed = false;
            floating_occurrence = occurrence;
            update_mini_menu (item, occurrence);
            bool collapsed = visible_page != "player" && visible_page != "queue" && item != null;
            bool video_playback = item != null && (coordinator.mode == "video" || item.kind == "video");
            bool show_floating = collapsed && video_playback && !floating_dismissed && !stopping_floating;
            mini_revealer.reveal_child = collapsed && !video_playback;
            player.set_floating_player (show_floating ? floating_player : null);
            floating_revealer.reveal_child = show_floating;
            if (show_floating) toasts.add_css_class ("floating-video-active");
            else toasts.remove_css_class ("floating-video-active");
            volume.value = coordinator.backend.volume;
            mini_controls.refresh (); player.refresh (section);
            update_watch_layout ();
            if (visible_page == "player") page_title.title = player.music_expanded ? _("Now Playing") : _("Watch");
            announce_playback (item, occurrence);
            update_queue_visibility ();
            updating = false;
            update_timeline_timer ();
        }

        private void announce_playback (MediaItem? item, string occurrence) {
#if GTK_HAS_ACCESSIBLE_ANNOUNCE
            if (!coordinator.loaded && !coordinator.busy && coordinator.status_text == "")
                announced_occurrence = "";
            if (item == null || !coordinator.playback_ready || coordinator.busy || !get_mapped ()) return;
            bool paused = coordinator.backend.paused;
            bool new_track = announced_occurrence != occurrence;
            if (new_track || announced_paused != paused) {
                string announcement;
                if (new_track) announcement = (paused ? _("Loaded %s, paused") : _("Playing %s")).printf (item.title);
                else announcement = paused ? _("Playback paused") : _("Playback resumed");
                announce (announcement, Gtk.AccessibleAnnouncementPriority.MEDIUM);
                announced_occurrence = occurrence;
                announced_paused = paused;
            }
#endif
        }

        private bool timeline_running () {
            return !closing && get_mapped () &&
                (coordinator.backend.buffering || (coordinator.loaded && !coordinator.backend.paused)) &&
                (mini_controls.get_mapped () || player.timeline_visible);
        }

        private void refresh_timelines () {
            if (mini_controls.get_mapped ()) mini_controls.refresh_position ();
            player.refresh_position ();
        }

        private void update_timeline_timer () {
            if (!timeline_running ()) {
                stop_timeline_timer ();
                return;
            }
            if (timer != 0) return;
            refresh_timelines ();
            timer = Timeout.add (500, () => {
                if (timeline_running ()) {
                    refresh_timelines ();
                    return Source.CONTINUE;
                }
                timer = 0;
                return Source.REMOVE;
            });
        }

        private void stop_timeline_timer () {
            if (timer != 0) { Source.remove (timer); timer = 0; }
        }
        private void update_queue_visibility () {
            bool music_queue = queue_section == "music" && !fullscreen_layout;
            var queue_action = lookup_action ("queue") as SimpleAction;
            if (queue_action != null) queue_action.set_enabled (music_queue);
            queue_button.visible = music_queue && visible_page == "player" && player.music_expanded;
            if (queue_open && (queue_section != "music" || (visible_page != "player" && visible_page != "queue")))
                set_queue_open (false);
        }
        private void show_sponsor_action (uint64 serial, string? category, bool undo) {
            if (sponsor_toast != null) sponsor_toast.dismiss ();
            if (closing || category == null) return;
            string title = SponsorMarkers.category_title (category);
            var toast = new Adw.Toast (undo ? _("Skipped · %s").printf (title) : title);
            toast.use_markup = false;
            toast.timeout = undo ? 7 : 0;
            toast.priority = Adw.ToastPriority.HIGH;
            toast.button_label = undo ? _("Undo") : _("Skip");
            toast.button_clicked.connect (() => { coordinator.activate_sponsor_action (serial); });
            sponsor_toast = toast;
            toast.dismissed.connect ((dismissed) => { if (sponsor_toast == dismissed) sponsor_toast = null; });
            toasts.add_toast (toast);
        }

        private void show_message (string message) {
            if (toasts == null) return;
            var toast = new Adw.Toast (message); toast.timeout = 3; toast.use_markup = false;
            toasts.add_toast (toast);
        }
        private void update_download_feedback () {
            if (downloads != null)
                downloads.inline_feedback = visible_page == "offline" && offline_views.visible_child_name == "downloads" &&
                    (!navigation_split.collapsed || navigation_split.show_content);
        }

        private void show_download_feedback (string message, bool troubleshooting) {
            if (!troubleshooting) { show_message (message); return; }
            if (closing || toasts == null) return;
            var toast = new Adw.Toast (_("Download tools unavailable"));
            toast.button_label = _("Troubleshooting");
            toast.button_clicked.connect (show_troubleshooting);
            toasts.add_toast (toast);
        }

        private void show_troubleshooting () {
            show_preferences ();
            if (preferences != null) preferences.show_helper_diagnostics ();
        }

        private void show_library_action (LibraryActionReceipt receipt) {
            if (closing) return;
            if (library_action_toast != null) library_action_toast.dismiss ();
            var toast = new Adw.Toast (receipt.message);
            toast.use_markup = false; toast.timeout = 5; toast.button_label = _("Undo"); toast.priority = Adw.ToastPriority.HIGH;
            uint64 serial = ++feedback_generation; library_action_toast = toast;
            toast.dismissed.connect (() => { if (serial == feedback_generation) library_action_toast = null; });
            toast.button_clicked.connect (() => { undo_library_action.begin (receipt); });
            toasts.add_toast (toast);
        }
        private async void undo_library_action (LibraryActionReceipt receipt) {
            if (closing || feedback_service == null) return;
            undo_requests++;
            try {
                bool restored = yield feedback_service.undo_action (receipt);
                if (!closing) show_message (restored ? _("Action undone") : _("The item has changed; the latest choice was kept"));
            } catch (Error e) {
                if (!closing && !(e is IOError.CANCELLED)) show_message (_("Could not undo the action. Change the item again to update it."));
            } finally { undo_requests--; }
        }
        private void show_preferences () {
            if (closing) return;
            if (preferences == null) {
                preferences = new PreferencesDialog ((Adw.Application) application, coordinator, download_manager, this);
                preferences.closed.connect (() => { preferences = null; });
            }
            preferences.present (this);
        }
        private void show_help () {
            if (help == null) {
                help = new HelpDialog ();
                help.closed.connect (() => { help = null; });
                help.shortcuts_requested.connect (() => { help.close (); show_shortcuts (); });
            }
            help.present (this);
        }
        private void show_about () {
            var dialog = new Adw.AboutDialog ();
            dialog.application_name = _("Anthology");
            dialog.application_icon = "com.vysp3r.Anthology";
            dialog.version = Config.VERSION;
            dialog.comments = _("A private YouTube and YouTube Music client");
            dialog.website = "https://github.com/anthology-app/desktop";
            dialog.issue_url = "https://github.com/anthology-app/desktop/issues";
            dialog.developers = {"Vysp3r https://github.com/Vysp3r", "OpenAI Codex https://openai.com/codex/"};
            dialog.translator_credits = _("translator-credits");
            dialog.license_type = Gtk.License.GPL_3_0_ONLY;
            dialog.add_credit_section (_("Community Services"), {"SponsorBlock https://sponsor.ajay.app/",
                "DeArrow https://dearrow.ajay.app/",
                "Return YouTube Dislike https://returnyoutubedislike.com/"});
            dialog.add_credit_section (_("Built With"), {"GTK https://gtk.org", "libadwaita https://gnome.pages.gitlab.gnome.org/libadwaita/",
                "mpv https://mpv.io", "yt-dlp https://github.com/yt-dlp/yt-dlp", "YouTube.js https://github.com/LuanRT/YouTube.js",
                "ytmusicapi https://github.com/sigma67/ytmusicapi"});
            dialog.present (this);
        }
        private void add_shortcut_action (string name, owned UiAction callback) {
            var action = new SimpleAction (name, null); action.activate.connect (() => { callback (); }); add_action (action);
        }
        private void show_shortcuts () {
            var builder = new Gtk.Builder.from_resource ("/com/vysp3r/Anthology/shortcuts.ui");
            var dialog = builder.get_object ("shortcuts") as Gtk.ShortcutsWindow; dialog.transient_for = this; dialog.present ();
        }
        public async void prepare_close () {
            closing = true; link_cancel.cancel ();
            mini_options.popdown ();
            if (mini_item_menu != null) mini_item_menu.stop ();
            if (library_action_toast != null) { library_action_toast.dismiss (); library_action_toast = null; }
            if (feedback_service != null) {
                if (action_completed_handler != 0) feedback_service.disconnect (action_completed_handler);
                if (action_failed_handler != 0) feedback_service.disconnect (action_failed_handler);
                if (pins_changed_handler != 0) feedback_service.disconnect (pins_changed_handler);
                action_completed_handler = action_failed_handler = 0;
            }
            stop_timeline_timer ();
            coordinator.disconnect (changed_handler); coordinator.disconnect (message_handler);
            coordinator.disconnect (sponsor_handler);
            if (sponsor_toast != null) sponsor_toast.dismiss ();
            coordinator.backend.disconnect (transport_handler); coordinator.disconnect (seek_handler);
            coordinator.disconnect (diagnostics_handler); player.stop (); music_queue.stop ();
            if (downloads != null) downloads.disconnect_manager ();
            if (cached_songs != null) cached_songs.stop ();
            if (cache_changed_handler != 0) { coordinator.music_cache.disconnect (cache_changed_handler); cache_changed_handler = 0; }
            if (preferences != null) preferences.stop ();
            video.cancel (); music.cancel ();
            if (coordinator.recommendations != null) yield coordinator.recommendations.close ();
            while (video.working || music.working || (cached_songs != null && cached_songs.working) || player.working || (mini_item_menu != null && mini_item_menu.working) ||
                (mini_like != null && mini_like.working) || stopping_floating || saving_navigation || link_requests > 0 || undo_requests > 0 ||
                (preferences != null && preferences.working) || HelperHealth.get_default ().working) {
                Timeout.add (10, () => { prepare_close.callback (); return Source.REMOVE; }); yield;
            }
            try { yield save_window_state (); } catch (Error e) { PlaybackCoordinator.diagnostic (e); }
        }
    }
}
