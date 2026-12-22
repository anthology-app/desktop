namespace Anthology {
    private class LibraryScrollAnchor : Object {
        public string id;
        public float y;
        public LibraryScrollAnchor (string id, float y) { this.id = id; this.y = y; }
    }

    internal class PlaylistPositionControls : Object {
        private LibraryResult result;
        private ulong handler;
        public PlaylistPositionControls (LibraryResult result, SimpleAction up, SimpleAction down) {
            this.result = result;
            handler = result.position_changed.connect ((position, total) => {
                up.set_enabled (position > 0); down.set_enabled (position + 1 < total);
            });
        }
        public override void dispose () {
            if (handler != 0) { result.disconnect (handler); handler = 0; }
            base.dispose ();
        }
    }

    public class LibraryPane : Gtk.Box {
        public CommunityService? community { get; set; }
        internal RecommendationService? recommendations { get; set; }
        public signal void watch_state_requested (MediaItem item, string action);
        public signal void open_item (MediaItem item);
        public signal void play_requested (MediaItem item, bool enqueue);
        public signal void play_next_requested (MediaItem item);
        public signal void radio_requested (MediaItem item);
        public signal void collection_action_requested (MediaItem item, string action);
        public signal void enqueue_collection_requested (MediaItem[] items);
        public signal void play_collection_requested (MediaItem[] items, bool shuffle, MediaItem? origin);
        public signal void category_changed (uint index);
        public signal void message (string text);
        public signal void search_requested ();
        public uint active_category { get { return category; } }
        public bool working { get { return requests > 0 || older_requests > 0 || (subscriptions != null && subscriptions.working); } }
        public bool playback_busy { get; set; }
        public MusicCache? music_cache { get; set; }
        private LibraryService service;
        private string mode;
        private weak Adw.NavigationView navigation;
        private uint category;
        private Gtk.ScrolledWindow scroll;
        private const int PAGE_SIZE = 100;
        private int page_offset;
        private bool page_more;
        private SubscriptionPager? subscriptions;
        private Gtk.Box older_footer;
        private Gtk.Button older_button;
        private Gtk.Spinner older_spinner;
        private Gtk.Label older_status;
        private Cancellable older_cancel = new Cancellable ();
        private uint64 older_generation;
        private int older_requests;
        private bool older_busy;
        private bool older_failed;
        private bool older_scroll_armed;
        private bool has_subscriptions;
        private uint older_check;
        private uint anchor_tick;
        private uint64 scroll_input_generation;
        private class SavedView : Object {
            public VirtualMediaView rows;
            public VirtualMediaView? creators;
            public string query;
            public string sort;
            public int offset;
            public bool more;
            public double top;
            public double left;
        }

        private SavedView?[] saved_views = new SavedView?[4];
        private VirtualMediaView? results;
        private VirtualMediaView? creator_results;
        private Gtk.ScrolledWindow creator_scroll;
        private PageScroller creator_paging;
        private Gtk.Box creator_controls;
        private Gtk.Button previous_creator;
        private Gtk.Button next_creator;
        private ulong service_handler;
        private ulong refresh_handler;
        private ulong playlist_handler;
        private ulong navigation_handler;
        public Gtk.SearchEntry local_search { get; private set; }
        public Gtk.DropDown local_sort { get; private set; }
        private Gtk.Label heading;
        private Gtk.Label cache_description;
        private DetailHeader? playlist_header;
        private Gtk.Button? playlist_play;
        private Gtk.Button? playlist_shuffle;
        private int playlist_offset;
        private int64 playlist_revision;
        private bool playlist_more;
        private bool playlist_reading;
        private string playlist_filter = "";
        private Gtk.Label status;
        private LoadingIndicator query_indicator;
        private Gtk.Box playlist_actions;
        private Gtk.Button refresh;
        private Gtk.Box cached_actions;
        private Gtk.Button cached_play;
        private Gtk.Button cached_shuffle;
        private MediaItem[] cached_items = {};
        private Cancellable cancel = new Cancellable ();
        private Cancellable query_cancel = new Cancellable ();
        private bool query_loading;
        private bool dirty;
        private bool playlist_dirty;
        private string requested_query = "";
        private uint rendered_category;
        private string rendered_query = "";
        private string rendered_sort = "";
        private int requests;
        private ulong history_handler;
        private ulong availability_handler;
        private uint64 generation;
        private bool closing;
        private string? selected_playlist;
        private VirtualMediaView? entry_rows;
        private Gtk.SearchEntry? playlist_search;
        private uint64 playlist_generation;
        private Cancellable play_cancel = new Cancellable ();
        private Cancellable playlist_cancel = new Cancellable ();
        private bool changing_sort;
        public uint result_count { get { return results == null ? 0 : results.count; } }
        public uint bound_result_count { get { return results == null ? 0 : results.bound_count; } }
        private Gtk.Label? playlist_status;
        private LoadingIndicator? playlist_loading;
        private MediaSkeletons? playlist_placeholders;
        private Gtk.Button? playlist_retry;
        private Adw.NavigationPage? playlist_page;
        private Adw.Banner? undo_banner;
        private Storage.Entry? removed_entry;
        private int removed_position;
        private string? removed_playlist;

        public LibraryPane (string mode, LibraryService service, Adw.NavigationView navigation) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 8);
            this.mode = mode; this.service = service; this.navigation = navigation;
            if (mode == "video") subscriptions = service.create_subscription_pager ();
            add_css_class ("library-pane");
            var bar = new PageHeading (_("Library"));
            bar.add_css_class ("page-header");
            heading = bar.heading;
            cache_description = new Gtk.Label (_("Songs saved temporarily during playback. The cache may remove them to free space."));
            cache_description.xalign = 0;
            cache_description.wrap = true;
            cache_description.add_css_class ("dim-label");
            cache_description.margin_start = cache_description.margin_end = 24;
            cache_description.visible = false;
            creator_controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6); creator_controls.visible = false;
            previous_creator = BrowsePane.icon_button ("go-previous-symbolic", _("Previous Creators"));
            next_creator = BrowsePane.icon_button ("go-next-symbolic", _("Next Creators"));
            previous_creator.clicked.connect (() => { move_creators (-1); }); next_creator.clicked.connect (() => { move_creators (1); });
            creator_controls.append (previous_creator); creator_controls.append (next_creator); bar.add_action (creator_controls);
            query_indicator = new LoadingIndicator (_("Refreshing saved content…"));
            bar.add_action (query_indicator);
            refresh = BrowsePane.icon_button ("view-refresh-symbolic", _("Refresh Saved Content"));
            refresh.valign = Gtk.Align.CENTER;
            refresh.clicked.connect (() => { status.label = _("Refreshing saved content…"); service.refresh.begin (true); });
            append (bar); append (cache_description);
            playlist_actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            playlist_actions.visible = false;
            var add_playlist = BrowsePane.menu_button ("list-add-symbolic", _("Add Playlist"));
            add_playlist.valign = Gtk.Align.CENTER;
            var playlist_menu = new Gtk.Popover ();
            var playlist_choices = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            playlist_choices.margin_start = playlist_choices.margin_end = 6;
            playlist_choices.margin_top = playlist_choices.margin_bottom = 6;
            var create = new Gtk.Button.with_label (_("New Playlist…"));
            create.add_css_class ("flat");
            create.clicked.connect (() => { playlist_menu.popdown (); ask_text (_("New Playlist"), _("Playlist name"), "", (text) => { create_playlist.begin (text, false); }); });
            playlist_choices.append (create);
            var mirror = new Gtk.Button.with_label (_("Save Public Playlist…"));
            mirror.add_css_class ("flat");
            mirror.clicked.connect (() => { playlist_menu.popdown (); ask_text (_("Save Public Playlist"), _("YouTube playlist link or ID"), "", (text) => { create_playlist.begin (text, true); }); });
            playlist_choices.append (mirror);
            playlist_menu.child = playlist_choices; add_playlist.popover = playlist_menu;
            playlist_actions.append (add_playlist);
            bar.add_action (playlist_actions); bar.add_action (refresh);
            cached_actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            cached_actions.visible = false;
            cached_play = BrowsePane.labeled_button (_("Play"), "media-playback-start-symbolic"); cached_play.add_css_class ("suggested-action");
            cached_shuffle = BrowsePane.labeled_button (_("Shuffle"), "media-playlist-shuffle-symbolic");
            cached_play.clicked.connect (() => { play_collection_requested (cached_items, false, null); });
            cached_shuffle.clicked.connect (() => { play_collection_requested (cached_items, true, null); });
            cached_actions.append (cached_play); cached_actions.append (cached_shuffle); bar.add_action (cached_actions);
            var filters = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            filters.margin_start = filters.margin_end = 24;
            local_search = new Gtk.SearchEntry (); local_search.hexpand = true; local_search.width_chars = 10;
            local_search.placeholder_text = mode == "music" ? _("Filter followed artists") : _("Filter subscriptions");
            local_search.update_property (Gtk.AccessibleProperty.LABEL, local_search.placeholder_text, -1);
            local_search.search_changed.connect (apply_filter);
            local_search.stop_search.connect (() => { local_search.text = ""; });
            local_sort = new Gtk.DropDown.from_strings ({_("Recent first"), _("Title A–Z"), _("Creator A–Z")});
            local_sort.update_property (Gtk.AccessibleProperty.LABEL, _("Library sort order"), -1);
            local_sort.notify["selected"].connect (() => { if (!closing && !changing_sort) { cancel_older_load (); reload.begin (); } });
            filters.append (local_search); filters.append (local_sort); append (filters);
            status = BrowsePane.status_label ();
            append (status);
            creator_scroll = new Gtk.ScrolledWindow (); creator_scroll.height_request = 210;
            creator_scroll.hscrollbar_policy = Gtk.PolicyType.EXTERNAL; creator_scroll.vscrollbar_policy = Gtk.PolicyType.NEVER;
            creator_scroll.visible = false; creator_scroll.child = null; append (creator_scroll);
            creator_paging = new PageScroller (creator_scroll);
            creator_scroll.hadjustment.changed.connect (update_creator_controls);
            creator_scroll.hadjustment.value_changed.connect (update_creator_controls);
            scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.vexpand = true;

            append (scroll);
            older_footer = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            older_footer.halign = Gtk.Align.CENTER; older_footer.margin_bottom = 12;
            older_footer.margin_start = older_footer.margin_end = 24; older_footer.visible = false;
            var older_action = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8); older_action.halign = Gtk.Align.CENTER;
            older_spinner = new Gtk.Spinner (); older_spinner.visible = false;
            older_button = new Gtk.Button.with_label (_("Load Older Uploads"));
            older_button.clicked.connect (() => { load_older_uploads.begin (); });
            older_action.append (older_spinner); older_action.append (older_button); older_footer.append (older_action);
            older_status = new Gtk.Label (""); older_status.wrap = true; older_status.justify = Gtk.Justification.CENTER;
            older_status.add_css_class ("dim-label"); older_footer.append (older_status); append (older_footer);
            var scroll_input = new Gtk.EventControllerScroll (Gtk.EventControllerScrollFlags.VERTICAL);
            scroll_input.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            scroll_input.scroll.connect ((dx, dy) => {
                if (dy != 0) note_scroll_input ();
                if (dy > 0) arm_older_scroll ();
                return false;
            });
            scroll.add_controller (scroll_input);
            var scroll_keys = new Gtk.EventControllerKey ();
            scroll_keys.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            scroll_keys.key_pressed.connect ((keyval, keycode, state) => {
                if (keyval in new uint[] {Gdk.Key.Up, Gdk.Key.Page_Up, Gdk.Key.Home, Gdk.Key.Down, Gdk.Key.Page_Down, Gdk.Key.End}) note_scroll_input ();
                if (keyval in new uint[] {Gdk.Key.Down, Gdk.Key.Page_Down, Gdk.Key.End}) arm_older_scroll ();
                return false;
            });
            scroll.add_controller (scroll_keys);
            scroll.vadjustment.value_changed.connect (load_next_page);
            scroll.vadjustment.changed.connect (load_next_page);
            availability_handler = service.library.availability_changed.connect ((items) => {
                if (closing) return;
                for (uint i = 0; i < 3; i++)
                    if (saved_views[i] != null && affected_rows (saved_views[i].rows, items)) evict (i);
                if (category < 3 && (query_loading || affected_rows (results, items))) invalidate ();
                if (playlist_reading || affected_rows (entry_rows, items)) invalidate_playlist ();
            });
            history_handler = service.library.history_changed.connect (() => {
                evict (2);
                evict (3);
                if (category == 2) invalidate ();
                if (category == 3 && results != null) results.refresh_playlist_covers ();
            });
            navigation_handler = navigation.popped.connect ((page) => {
                if (page == playlist_page) {
                    if (entry_rows != null) entry_rows.stop ();
                    if (playlist_loading != null) playlist_loading.loading = false;
                    playlist_cancel.cancel (); play_cancel.cancel (); playlist_generation++;
                    playlist_search = null; selected_playlist = null; entry_rows = null;
                    playlist_status = null; playlist_loading = null; playlist_retry = null; playlist_placeholders = null;
                    playlist_page = null; playlist_header = null;
                    playlist_play = null; playlist_shuffle = null; playlist_more = playlist_reading = false;
                    undo_banner = null; removed_entry = null; removed_playlist = null;
                }
            });
            service_handler = service.changed.connect (() => {
                if (closing) return;
                if (service.change_mode != null && service.change_mode != mode) return;
                int affected = service.change_category;
                if (affected < 0) clear_saved_views ();
                else evict ((uint) affected);
                if (affected < 0 || (affected == 3 && selected_playlist == service.change_playlist)) invalidate_playlist ();
                if (affected < 0 || category == affected) invalidate ();
            });
            playlist_handler = service.playlist_changed.connect ((section, id) => {
                if (closing || mode != section) return;
                evict (3);
                if (selected_playlist == id) invalidate_playlist ();
                if (category == 3) invalidate ();
            });
            refresh_handler = service.playlist_refresh_started.connect ((id) => {
                if (closing || id != selected_playlist) return;
                invalidate_playlist ();
            });
        }

        private bool affected_rows (VirtualMediaView? view, HashTable<string, bool> items) {
            if (view == null) return false;
            for (uint i = 0; i < view.count; i++) {
                var row = (LibraryResult) view.model.get_item (i);
                if (items.contains (mode + ":" + row.item.id)) return true;
            }
            return false;
        }

        private void invalidate_playlist () {
            if (closing) return;
            playlist_dirty = true;
            if (playlist_page != null && playlist_page.get_mapped () && entry_rows != null)
                load_playlist.begin (selected_playlist, entry_rows, playlist_status);
        }

        public void invalidate () {
            if (closing) return;
            dirty = true;
            if (get_mapped () && !query_loading) reload.begin (false, true);
        }

        protected override void map () {
            base.map ();
            service.prioritize (mode);
            if (dirty) reload.begin (false, true);
        }

        protected override void unmap () {
            cancel_older_load ();
            base.unmap ();
        }

        private void apply_filter () {
            if (closing || local_search.text.strip () == requested_query) return;
            cancel_older_load ();
            reload.begin ();
        }

        internal void clear_filter () {
            local_search.text = "";
            apply_filter ();
        }

        private void evict (uint index) {
            if (index >= saved_views.length || saved_views[index] == null) return;
            var saved = saved_views[index];
            saved_views[index] = null;
            saved.rows.stop ();
            if (saved.creators != null) saved.creators.stop ();
        }

        private void clear_saved_views () {
            for (uint i = 0; i < saved_views.length; i++) evict (i);
        }

        private void save_view () {
            // Retain at most one bounded model per category. The audio cache
            // has its own inventory and must reflect evictions immediately.
            if (category >= saved_views.length || results == null || results.count == 0 ||
                results.count > 500 || dirty || category != rendered_category ||
                (creator_results != null && creator_results.count > 1000)) return;
            evict (category);
            var saved = new SavedView ();
            saved.rows = results;
            saved.creators = creator_results;
            saved.query = rendered_query;
            saved.sort = rendered_sort;
            saved.offset = page_offset;
            saved.more = page_more;
            saved.top = scroll.vadjustment.value;
            saved.left = creator_scroll.hadjustment.value;
            saved_views[category] = saved;
            results = creator_results = null;
            scroll.child = creator_scroll.child = null;
        }

        public void show_category (uint index = 0) {
            if (index > 4 || (index == 4 && mode != "music")) return;
            if (category != index || local_search.text != "") cancel_older_load ();
            bool switching = category != index;
            if (switching) save_view ();
            var saved = switching && index < saved_views.length ? saved_views[index] : null;
            bool retain = !switching && results != null;
            category = index;
            local_search.text = saved != null ? saved.query : "";
            cache_description.visible = category == 4;
            update_older_footer ();
            string[] placeholders = {
                mode == "music" ? _("Filter followed artists") : _("Filter subscriptions"),
                mode == "music" ? _("Filter liked songs") : _("Filter liked videos"),
                _("Filter history"), _("Filter playlists"), _("Filter cached songs")
            };
            local_search.placeholder_text = placeholders[index];
            local_search.update_property (Gtk.AccessibleProperty.LABEL, placeholders[index], -1);
            uint previous_sort = local_sort.selected;
            changing_sort = true;
            local_sort.model = new Gtk.StringList (index == 3 ? new string[] {_("Recent first"), _("Title A–Z")} :
                new string[] {_("Recent first"), _("Title A–Z"), _("Creator A–Z")});
            local_sort.selected = index == 3 && previous_sort > 1 ? 0 : previous_sort;
            if (saved != null) {
                if (results != null) results.stop ();
                if (creator_results != null) creator_results.stop ();
                saved_views[index] = null;
                results = saved.rows;
                creator_results = saved.creators;
                rendered_category = category;
                rendered_query = saved.query;
                rendered_sort = saved.sort;
                local_sort.selected = saved.sort == "creator" ? 2 : saved.sort == "title" ? 1 : 0;
                page_offset = saved.offset;
                page_more = saved.more;
                scroll.child = results.widget;
                creator_scroll.child = creator_results != null ? creator_results.widget : null;
                creator_scroll.visible = creator_results != null;
                update_creator_controls ();
                retain = true;
                var restored = results;
                uint64 input = scroll_input_generation;
                int frames = 0;
                add_tick_callback (() => {
                    if (!closing && results == restored && input == scroll_input_generation) {
                        if (++frames < 2) return Source.CONTINUE;
                        scroll.vadjustment.value = saved.top;
                        creator_scroll.hadjustment.value = saved.left;
                    }
                    return Source.REMOVE;
                });
            }
            changing_sort = false;
            category_changed (index);
            reload.begin (false, retain);
        }

        private void move_creators (int direction) {
            creator_paging.page (direction);
        }

        private void update_creator_controls () {
            var adjustment = creator_scroll.hadjustment;
            creator_controls.visible = category == 0 && creator_scroll.visible && adjustment.upper > adjustment.page_size;
            previous_creator.sensitive = adjustment.value > 1;
            next_creator.sensitive = adjustment.value + adjustment.page_size + 1 < adjustment.upper;
        }

        private void load_next_page () {
            if (closing || requests > 0 || older_busy || !get_mapped ()) return;
            var adjustment = scroll.vadjustment;
            if (adjustment.page_size <= 0 || adjustment.upper - adjustment.value - adjustment.page_size >= 320) return;
            if (page_more) reload.begin (true);
            else if (older_scroll_armed && can_load_older () && !older_failed && subscriptions.automatic &&
                local_search.text.strip () == "" && sort_name () == "recent") {
                older_scroll_armed = false;
                load_older_uploads.begin ();
            }
        }

        private bool can_load_older () {
            return !closing && get_mapped () && category == 0 && subscriptions != null && has_subscriptions &&
                subscriptions.has_more && !older_busy && older_requests == 0 && requests == 0;
        }

        private void arm_older_scroll () {
            if (older_busy || closing || category != 0 || subscriptions == null) return;
            older_scroll_armed = true;
            // Overscrolling at the bottom may not change the adjustment value.
            if (older_check == 0) older_check = Idle.add (() => {
                older_check = 0; load_next_page (); older_scroll_armed = false; return Source.REMOVE;
            });
        }

        private void cancel_older_load () {
            older_generation++; older_cancel.cancel (); older_cancel = new Cancellable ();
            older_busy = false; older_failed = false; older_scroll_armed = false;
            if (older_check != 0) { Source.remove (older_check); older_check = 0; }
            if (anchor_tick != 0) { scroll.remove_tick_callback (anchor_tick); anchor_tick = 0; }
            if (older_footer != null) update_older_footer ();
        }

        private void note_scroll_input () {
            scroll_input_generation++;
            if (anchor_tick != 0) { scroll.remove_tick_callback (anchor_tick); anchor_tick = 0; }
        }

        private MediaCard? anchor_card (Gtk.Widget widget, string? identity = null) {
            if (widget is MediaCard) {
                var card = (MediaCard) widget;
                Graphene.Rect bounds = Graphene.Rect ();
                if ((identity == null || card.item.id == identity) && card.get_mapped () && card.compute_bounds (scroll, out bounds) &&
                    (identity != null || bounds.origin.y + bounds.size.height > 0 && bounds.origin.y < scroll.get_height ())) return card;
            }
            MediaCard? first = null; float top = float.MAX, left = float.MAX;
            for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
                var card = anchor_card (child, identity);
                if (card == null) continue;
                if (identity != null) return card;
                Graphene.Rect bounds = Graphene.Rect (); if (!card.compute_bounds (scroll, out bounds)) continue;
                if (first == null || bounds.origin.y < top || bounds.origin.y == top && bounds.origin.x < left) {
                    first = card; top = bounds.origin.y; left = bounds.origin.x;
                }
            }
            return first;
        }

        private LibraryScrollAnchor? capture_scroll_anchor () {
            if (results == null || !get_mapped ()) return null;
            var card = anchor_card (results.widget);
            Graphene.Rect bounds = Graphene.Rect ();
            return card != null && card.compute_bounds (scroll, out bounds) ? new LibraryScrollAnchor (card.item.id, bounds.origin.y) : null;
        }

        private void restore_scroll_anchor (LibraryScrollAnchor? anchor, uint64 serial, uint64 input) {
            if (anchor == null || results == null) return;
            if (anchor_tick != 0) scroll.remove_tick_callback (anchor_tick);
            int frames = 0;
            anchor_tick = scroll.add_tick_callback ((widget, clock) => {
                if (closing || serial != generation || input != scroll_input_generation || !get_mapped ()) {
                    anchor_tick = 0; return Source.REMOVE;
                }
                var card = anchor_card (results.widget, anchor.id);
                if (card == null && frames == 0) {
                    // A large insertion can move the retained row outside the
                    // currently bound window. Bring it back without focus.
                    for (uint i = 0; i < results.count; i++) if (((LibraryResult) results.model.get_item (i)).item.id == anchor.id) {
                        if (results.widget is Gtk.GridView) ((Gtk.GridView) results.widget).scroll_to (i, Gtk.ListScrollFlags.NONE, null);
                        else if (results.widget is Gtk.ListView) ((Gtk.ListView) results.widget).scroll_to (i, Gtk.ListScrollFlags.NONE, null);
                        break;
                    }
                }
                if (frames++ == 0 || card == null && frames < 4) return Source.CONTINUE;
                if (card != null) {
                    Graphene.Rect bounds;
                    if (card.compute_bounds (scroll, out bounds)) {
                        var adjustment = scroll.vadjustment;
                        adjustment.value = (adjustment.value + bounds.origin.y - anchor.y).clamp (0,
                            double.max (0, adjustment.upper - adjustment.page_size));
                    }
                }
                anchor_tick = 0; return Source.REMOVE;
            });
        }

        private void update_older_footer () {
            bool current = !closing && category == 0 && subscriptions != null && has_subscriptions;
            older_footer.visible = current && (older_busy || (!page_more && subscriptions.has_more));
            older_spinner.visible = older_busy; older_spinner.spinning = older_busy;
            older_button.sensitive = !older_busy && older_requests == 0 && requests == 0;
            older_button.label = older_failed ? _("Try Again") : _("Load Older Uploads");
            older_status.label = older_busy ? _("Loading older uploads…") : older_failed ?
                _("Could not load older uploads; saved uploads are still available") : "";
            older_status.visible = older_status.label != "";
            older_footer.update_state (Gtk.AccessibleState.BUSY, older_busy, -1);
        }

        private async void load_older_uploads () {
            if (!can_load_older ()) return;
            var token = older_cancel;
            uint64 serial = ++older_generation;
            older_requests++; older_busy = true; older_failed = false; older_scroll_armed = false;
            update_older_footer ();
            try {
                yield subscriptions.load_more (token);
                if (closing || token.is_cancelled () || serial != older_generation || category != 0 || !get_mapped ()) return;
                yield reload (false, true, true);
            } catch (Error e) {
                if (!(e is IOError.CANCELLED) && !closing && !token.is_cancelled () && serial == older_generation) {
                    PlaybackCoordinator.diagnostic (e);
                    older_failed = true;
                }
            } finally {
                older_requests--;
                if (serial == older_generation) { older_busy = false; older_scroll_armed = false; }
                if (!closing) update_older_footer ();
            }
        }

        private string sort_name () {
            return local_sort.selected == 1 ? "title" : local_sort.selected == 2 ? "creator" : "recent";
        }

        private static bool matches (MediaItem item, string folded) {
            if (folded == "" || Storage.SearchRepository.fold (item.title).contains (folded) ||
                Storage.SearchRepository.fold (item.byline).contains (folded)) return true;
            foreach (var creator in item.creators) if (Storage.SearchRepository.fold (creator.title).contains (folded)) return true;
            return false;
        }

        private static MediaItem[] sort_cached (MediaItem[] items, string query, string sort) {
            var selected = new GenericArray<MediaItem> ();
            string folded = Storage.SearchRepository.fold (query);
            foreach (var item in items) if (matches (item, folded)) selected.add (item);
            if (sort != "recent") selected.sort_with_data ((a, b) => {
                string left = sort == "creator" ? a.byline : a.title;
                string right = sort == "creator" ? b.byline : b.title;
                int order = strcmp (Storage.SearchRepository.fold (left), Storage.SearchRepository.fold (right));
                if (order == 0) order = strcmp (Storage.SearchRepository.fold (a.title), Storage.SearchRepository.fold (b.title));
                return order == 0 ? strcmp (a.id, b.id) : order;
            });
            MediaItem[] result = {};
            foreach (var item in selected) result += item;
            return result;
        }

        public async void reload (bool more = false, bool retain = false, bool expand = false) {
            if (closing || (more && (requests > 0 || !page_more))) return;
            uint64 serial = ++generation;
            query_cancel.cancel (); query_cancel = new Cancellable ();
            var token = query_cancel;
            query_loading = true;
            dirty = false;
            requests++;
            scroll.update_state (Gtk.AccessibleState.BUSY, true, -1);
            uint selected = category;
            string query = local_search.text.strip ();
            requested_query = query;
            string sort = sort_name ();
            retain = retain && results != null && selected == rendered_category && query == rendered_query && sort == rendered_sort;
            query_indicator.text = more ? _("Loading more…") : _("Refreshing saved content…");
            query_indicator.loading = more || retain;
            if (retain || more) status.label = "";
            if (!more && !retain) {
                // A category owns its content from the moment it is selected.
                // Never leave Liked/History rows under a Subscriptions heading.
                if (results != null) results.stop ();
                results = null;
                if (creator_results != null) creator_results.stop ();
                creator_results = null; creator_scroll.child = null;
                creator_scroll.visible = creator_controls.visible = false;
                page_offset = 0; page_more = false;
                status.label = _("Loading library…");
                scroll.child = new MediaSkeletons (mode == "music", 6, mode == "music");
            }
            int limit = !more && retain ? int.max (PAGE_SIZE, page_offset + (expand ? PAGE_SIZE : 0)) : PAGE_SIZE;
            int offset = more ? page_offset : 0;
            double previous_scroll = scroll.vadjustment.value;
            uint64 previous_input = scroll_input_generation;
            bool subscription_view = selected == 0 && subscriptions != null;
            var anchor = retain && subscription_view ? capture_scroll_anchor () : null;
            double previous_creator_scroll = creator_scroll.hadjustment.value;
            playlist_actions.visible = selected == 3;
            refresh.visible = selected == 0;
            cached_actions.visible = selected == 4 && cached_items.length > 0;
            cached_play.sensitive = cached_shuffle.sensitive = false;
            heading.label = NavigationPane.destination_title (mode,
                new string[] {"following", "likes", "history", "library", "cached"}[selected]);
            LibraryResult[] page = {};
            LibraryResult[] followed = {};
            int page_length = 0;
            bool followed_any = false;
            try {
                MediaItem[] cached = {};
                MediaItem[] subscription_items = {};
                if (selected == 0 && !more) {
                    yield service.library.run_read ((r) => {
                        var creators = r.catalog.follows (mode == "music" ? "artist" : "channel");
                        followed_any = creators.length > 0;
                        string folded = Storage.SearchRepository.fold (query);
                        foreach (var creator in creators) {
                            if (folded != "" && !Storage.SearchRepository.fold (creator.name).contains (folded)) continue;
                            var item = new MediaItem (creator.service_id, creator.kind, creator.name); item.artwork_uri = creator.artwork_uri;
                            var result = new LibraryResult (item); result.creator = creator; followed += result;
                        }
                    }, token, "library-creators");
                    if (closing || serial != generation) return;
                    has_subscriptions = followed_any;
                    if (followed.length > 0) {
                        if (creator_results == null) {
                            creator_results = new VirtualMediaView (service.library, mode, false, true);
                            creator_results.card_bound.connect ((card, result) => { configure_card (card, result, selected); });
                        }
                        creator_results.reconcile (followed);
                        creator_scroll.child = creator_results.widget; creator_scroll.visible = true;
                        creator_scroll.hadjustment.value = retain ? previous_creator_scroll : 0; update_creator_controls ();
                    } else {
                        if (creator_results != null) creator_results.stop ();
                        creator_results = null; creator_scroll.child = null; creator_scroll.visible = false; creator_controls.visible = false;
                    }
                }
                if (selected == 4 && music_cache != null) cached = yield music_cache.songs (false);
                if (selected == 0 && subscriptions != null)
                    subscription_items = yield subscriptions.page (query, sort, limit, offset, token);
                yield service.library.run_read ((r) => {
                    if (selected == 4) {
                        cached = sort_cached (cached, query, sort);
                        for (int i = offset; i < int.min (cached.length, offset + limit); i++) {
                            cached[i] = LibraryService.restore_cached_artists (r, cached[i]);
                            page += new LibraryResult (cached[i]);
                        }
                        page_length = page.length;
                    } else if (selected == 3) {
                        for (int loaded = 0; loaded < limit; loaded += PAGE_SIZE) {
                            token.set_error_if_cancelled ();
                            var playlists = r.playlists.page (mode, query, sort, int.min (PAGE_SIZE, limit - loaded), offset + loaded);
                            page_length += playlists.length;
                            foreach (var playlist in playlists) {
                                var item = new MediaItem (playlist.id, "playlist", playlist.title);
                                item.local_playlist = true;
                                var result = new LibraryResult (item, playlist.is_mirror ?
                                    (playlist.refresh_state == "never" ? _("Loading playlist…") : _("Saved YouTube playlist · read-only")) : _("Local Playlist"));
                                result.playlist = playlist; page += result;
                            }
                            if (playlists.length < int.min (PAGE_SIZE, limit - loaded)) break;
                        }
                    } else {
                        int quality = int.parse (r.state.setting ("playback_height"));
                        if (selected == 0 && subscriptions != null) {
                            for (int start = 0; start < subscription_items.length; start += PAGE_SIZE) {
                                int end = int.min (start + PAGE_SIZE, subscription_items.length);
                                string[] ids = {};
                                for (int i = start; i < end; i++) ids += subscription_items[i].id;
                                var available = r.downloads.available_media (ids, "video", quality, true);
                                for (int i = start; i < end; i++) {
                                    var item = subscription_items[i];
                                    page += new LibraryResult (item, available.contains (item.id) ? _("Available offline") : "");
                                }
                            }
                            page_length = subscription_items.length;
                            return;
                        }
                        for (int loaded = 0; loaded < limit; loaded += PAGE_SIZE) {
                            token.set_error_if_cancelled ();
                            var media = r.catalog.library_page (mode, new string[] {"following", "likes", "history"}[selected], query, sort, int.min (PAGE_SIZE, limit - loaded), offset + loaded);
                            page_length += media.length;
                            string[] ids = {};
                            foreach (var item in media) ids += item.id;
                            var links = r.catalog.page_creators (ids);
                            var available = r.downloads.available_media (ids, mode == "music" ? "audio" : "video", mode == "music" ? 0 : quality);
                            foreach (var item in media) {
                                var loaded_item = LibraryService.from_creators (item, mode,
                                    links.contains (item.id) ? links[item.id].data : new Storage.Creator[0]);
                                page += new LibraryResult (loaded_item, available.contains (item.id) ? _("Available offline") : "");
                            }
                            if (media.length < int.min (PAGE_SIZE, limit - loaded)) break;
                        }
                    }
                }, token);
                if (closing || serial != generation) return;
                rendered_category = selected; rendered_query = query; rendered_sort = sort;
                cached_items = selected == 4 ? cached : new MediaItem[0];
                cached_actions.visible = selected == 4 && cached_items.length > 0;
                cached_play.sensitive = cached_shuffle.sensitive = cached_items.length > 0;
                page_offset = offset + page_length;
                page_more = page_length == limit && (selected != 4 || page_offset < cached_items.length);
                if (!more) {
                    if (!retain || results == null) {
                        if (results != null) results.stop ();
                        results = new VirtualMediaView (service.library, mode, mode == "music" && selected != 3);
                        results.card_bound.connect ((card, result) => { configure_card (card, result, selected); });
                    }
                    results.reconcile (page);
                    if (scroll.child != results.widget) scroll.child = results.widget;
                    if (!retain) scroll.vadjustment.value = 0;
                    else if (previous_input == scroll_input_generation) {
                        scroll.vadjustment.value = previous_scroll;
                        if (subscription_view) restore_scroll_anchor (anchor, serial, previous_input);
                    }
                }
                else foreach (var result in page) results.append (result);
                if (results.count == 0) {
                    var empty = new Adw.StatusPage (); empty.vexpand = true;
                    empty.icon_name = query != "" ? "edit-find-symbolic" : "view-list-symbolic";
                    empty.title = selected == 0 && followed.length > 0 ? _("No Saved Uploads") : query != "" ? _("No Matching Items") : selected == 0 ?
                        (mode == "music" ? _("No Followed Artists") : _("No Subscriptions")) : selected == 1 ?
                        (mode == "music" ? _("No Liked Songs") : _("No Liked Videos")) : selected == 2 ?
                        _("No History") : selected == 4 ? _("No Cached Songs") : _("No Playlists");
                    empty.description = selected == 0 && followed.length > 0 ? _("Refresh subscriptions to load available uploads") : query != "" ? _("Try another title or creator, or clear the filter") : selected == 0 ?
                        (mode == "music" ? _("Follow artists to see their music here") : _("Subscribe to channels to see new uploads here")) : selected == 1 ?
                        _("Like a video or song to save it here") : selected == 2 ? _("Played videos and songs appear here when history is enabled") : selected == 4 ?
                        _("Songs cached during playback are available here offline") : _("Create a playlist or save one from YouTube");
                    var actions = new Gtk.Box (Gtk.Orientation.VERTICAL, 12); actions.halign = Gtk.Align.CENTER;
                    if (query != "") {
                        var clear = BrowsePane.placeholder_button (_("Clear Filter"));
                        clear.clicked.connect (() => { local_search.text = ""; }); actions.append (clear);
                    } else if (selected == 3) {
                        var create = BrowsePane.placeholder_button (_("New Playlist…"), true);
                        create.clicked.connect (() => { ask_text (_("New Playlist"), _("Playlist name"), "", (text) => { create_playlist.begin (text, false); }); });
                        actions.append (create);
                        var save = BrowsePane.placeholder_button (_("Save Public Playlist…"));
                        save.clicked.connect (() => { ask_text (_("Save Public Playlist"), _("YouTube playlist link or ID"), "", (text) => { create_playlist.begin (text, true); }); });
                        actions.append (save);
                    } else if (selected == 0 && followed.length > 0) {
                        var refresh_feed = BrowsePane.placeholder_button (_("Refresh Subscriptions"));
                        refresh_feed.clicked.connect (() => { service.refresh.begin (true); }); actions.append (refresh_feed);
                    } else {
                        var find = BrowsePane.placeholder_button (selected == 0 ?
                            (mode == "music" ? _("Find Artists") : _("Find Channels")) :
                            (mode == "music" ? _("Find Music") : _("Find Videos")), true);
                        find.clicked.connect (() => { search_requested (); }); actions.append (find);
                    }
                    empty.child = actions;
                    scroll.child = empty;
                }
                status.label = "";
                // Missing blocks emit changed(), reconciling the visible list.
                if (selected == 4 && music_cache != null && !more && !retain)
                    verify_inventory.begin (music_cache);
            } catch (Error e) {
                if (serial == generation && !(e is IOError.CANCELLED)) {
                    if (results == null) scroll.child = null;
                    report (e);
                }
            }
            finally {
                requests--;
                if (serial == generation) {
                    query_loading = false;
                    query_indicator.loading = false;
                    scroll.update_state (Gtk.AccessibleState.BUSY, false, -1);
                    // Provider refreshes can finish one channel at a time.
                    // Finish the accepted read before reconciling newer data.
                    if (dirty && !closing && get_mapped ()) reload.begin (false, true);
                }
                if (!closing) update_older_footer ();
            }
        }

        private async void verify_inventory (MusicCache cache) {
            requests++;
            try { yield cache.songs (); }
            catch (Error e) { PlaybackCoordinator.diagnostic (e); }
            finally { requests--; }
        }

        private void configure_card (MediaCard card, LibraryResult result, uint selected) {
            if (mode == "video") card.bind_community (community);
            if (mode == "video" && selected == 2 && recommendations != null)
                card.bind_history_channel_artwork (recommendations);
            var item = result.item;
            bind_property ("playback-busy", card, "playback-busy", BindingFlags.SYNC_CREATE);
            card.activated.connect (() => { if (result.playlist != null) show_playlist (result.playlist); else if (item.playable) play_requested (item, false); else open_item (item); });
            card.details_requested.connect (() => { if (result.playlist != null) show_playlist (result.playlist); else open_item (item); });
            card.creator_requested.connect ((creator) => { open_item (creator); });
            card.enqueue_requested.connect (() => { play_requested (item, true); });
            card.play_next_requested.connect (() => { play_next_requested (item); });
            card.radio_requested.connect (() => { radio_requested (item); });
            card.collection_action_requested.connect ((collection, action) => { collection_action_requested (collection, action); });
            card.watch_state_requested.connect ((action) => { watch_state_requested (item, action); });
            card.message.connect ((text) => { message (text); });
            if (result.playlist != null) {
                card.bind_playlist_artwork (service.library);
                bind_saved_playlist_actions (card, result.playlist);
            }
            if (result.creator != null) card.bind_creator_follow (service);
            if (result.playlist != null || result.creator != null) {
                var group = new SimpleActionGroup ();
                var pin = new SimpleAction ("pin", VariantType.BOOLEAN);
                pin.activate.connect ((target) => { change_sidebar_pin.begin (item.kind, item.id, target.get_boolean ()); });
                group.add_action (pin);
                card.insert_action_group ("sidebar", group);
                var actions = new Menu ();
                update_pin_menu (actions, item);
                card.options.popover.map.connect (() => { update_pin_menu (actions, item); });
                card.menu.append_section (null, actions);
            }
            card.bind_library_actions (service, mode, () => { choose_playlist.begin (item); });
        }

        private void update_pin_menu (Menu menu, MediaItem item) {
            bool pinned = service.sidebar_has_pin (mode, item.kind, item.id);
            var target = new Variant.boolean (!pinned);
            var previous = menu.get_n_items () == 0 ? null : menu.get_item_attribute_value (0, Menu.ATTRIBUTE_TARGET, VariantType.BOOLEAN);
            if (previous != null && previous.equal (target)) return;
            var action = new MenuItem (pinned ? _("Unpin from Sidebar") : _("Pin to Sidebar"), null);
            action.set_action_and_target_value ("sidebar.pin", target);
            menu.remove_all ();
            menu.append_item (action);
        }

        public async void change_sidebar_pin (string kind, string target, bool pinned) {
            if (closing) return;
            requests++;
            try {
                yield service.set_sidebar_pin (mode, kind, target, pinned);
                if (!closing && pinned) message (_("Pinned to Sidebar"));
            } catch (Error e) {
                if (!closing && !(e is IOError.CANCELLED)) {
                    message (pinned ? _("Could not pin to sidebar") : _("Could not unpin from sidebar"));
                    PlaybackCoordinator.diagnostic (e);
                }
            } finally { requests--; }
        }

        private void bind_saved_playlist_actions (MediaCard card, Storage.Playlist playlist) {
            var group = new SimpleActionGroup (); var edits = new Menu ();
            if (playlist.is_mirror) {
                try {
                    string link = LinkTarget.public_url (playlist.service_id, "playlist", mode);
                    var copy = new SimpleAction ("copy", null);
                    copy.activate.connect (() => { get_clipboard ().set_text (link); message (_("Link copied")); }); group.add_action (copy);
                    var share = new SimpleAction ("share", null);
                    share.activate.connect (() => {
                        try { ShareDialog.create (new MediaItem (playlist.service_id, "playlist", playlist.title), null, mode).present (this); }
                        catch (LinkError e) { message (_("Could not share this item")); }
                    }); group.add_action (share);
                    edits.append (_("Share…"), "saved-playlist.share"); edits.append (_("Copy Link"), "saved-playlist.copy");
                } catch (LinkError ignored) {}
                var refresh = new SimpleAction ("refresh", null);
                refresh.activate.connect (() => { service.refresh_playlist.begin (playlist.id, true); }); group.add_action (refresh);
                edits.append (_("Refresh Playlist"), "saved-playlist.refresh");
            } else {
                var rename = new SimpleAction ("rename", null);
                rename.activate.connect (() => { ask_text (_("Rename Playlist"), _("Playlist name"), playlist.title,
                    (title) => { rename_playlist.begin (playlist.id, title); }); }); group.add_action (rename);
                edits.append (_("Rename…"), "saved-playlist.rename");
            }
            if (service.downloads != null) {
                var download = new SimpleAction ("download", null);
                download.activate.connect (() => { new DownloadDialog (get_root () as Gtk.Window, service.downloads, null, mode, playlist.id).present (); });
                group.add_action (download); edits.append (_("Download Playlist…"), "saved-playlist.download");
            }
            var remove = new SimpleAction ("delete", null);
            remove.activate.connect (() => { confirm_delete_playlist.begin (playlist.id); }); group.add_action (remove);
            edits.append (playlist.is_mirror ? _("Remove Saved Playlist…") : _("Delete Playlist…"), "saved-playlist.delete");
            card.insert_action_group ("saved-playlist", group); card.menu.append_section (_("Playlist Actions"), edits);
        }

        private async void create_playlist (string text, bool mirror) {
            requests++;
            try {
                string? identity = mirror ? LibraryService.playlist_id (text) : null;
                string id = "";
                yield service.library.run ((r) => { id = r.playlists.create (mirror ? _("Saved Playlist") : text, mode, identity).id; }, cancel);
                if (mirror) service.refresh_playlist.begin (id, true);
                service.playlist_changed (mode, id);
                if (category != 3) show_category (3);
            } catch (Error e) { report (e); }
            finally { requests--; }
        }

        public async void activate_saved_collection (MediaItem origin, string action) {
            if (closing || playback_busy) return;
            requests++;
            try {
                MediaItem[] items = {};
                yield service.library.run_read ((r) => {
                    foreach (var entry in r.playlists.entries (origin.id)) {
                        if (entry.media_id == null || entry.unavailable) continue;
                        var item = LibraryService.load_item (r, r.catalog.get_media (entry.media_id), mode);
                        if (item.playable) items += item;
                    }
                }, cancel);
                if (closing || playback_busy) return;
                if (items.length == 0 && origin.local_playlist) {
                    Storage.Playlist? saved = null;
                    yield service.library.run_read ((r) => { saved = r.playlists.get_playlist (origin.id); }, cancel);
                    if (closing) return;
                    if (saved.is_mirror && (saved.refresh_state == "never" || service.playlist_refreshing (saved.id))) {
                        show_playlist (saved);
                        return;
                    }
                }
                if (items.length == 0) { message (_("No playable items")); return; }
                if (action == "enqueue") enqueue_collection_requested (items);
                else play_collection_requested (items, action == "shuffle", origin);
            } catch (Error e) { report (e); }
            finally { requests--; }
        }

        public async void save_mirror (MediaItem item, bool open_existing = false) {
            if (closing) return;
            var origin = navigation.visible_page;
            requests++;
            try {
                Storage.Playlist? existing = null;
                Storage.Playlist? saved = null;
                yield service.library.run ((r) => {
                    if (open_existing) existing = r.playlists.find_mirror (mode, item.id);
                    saved = existing ?? r.playlists.create (item.title, mode, item.id);
                }, cancel);
                if (closing) return;
                if (existing != null) {
                    if (navigation.visible_page == origin && origin.get_mapped ()) show_playlist (existing);
                    return;
                }
                status.label = _("Playlist saved. Refreshing…");
                message (status.label);
                service.playlist_changed (mode, saved.id);
                service.refresh_playlist.begin (saved.id, true);
            } catch (Error e) { report (e); }
            finally { requests--; }
        }

        public async void open_playlist (string id) {
            if (closing) return;
            var origin = navigation.visible_page;
            requests++;
            try {
                Storage.Playlist? playlist = null;
                yield service.library.run_read ((r) => { playlist = r.playlists.get_playlist (id); }, cancel);
                if (!closing && navigation.visible_page == origin) show_playlist (playlist);
            } catch (Error e) { if (!closing) message (_("Could not open playlist")); PlaybackCoordinator.diagnostic (e); }
            finally { requests--; }
        }

        // A view page never limits Play or Shuffle. Materialize the whole
        // collection only on explicit activation, in cancellable read batches.
        private async void play_playlist (Storage.Playlist playlist, bool shuffle) {
            play_cancel.cancel (); play_cancel = new Cancellable ();
            var token = play_cancel;
            var items = new GenericArray<MediaItem> ();
            int64 revision = playlist_revision;
            requests++;
            playlist_play.sensitive = playlist_shuffle.sensitive = false;
            try {
                bool complete = !playlist_more && !playlist_reading && playlist_filter == "" && entry_rows != null;
                if (complete) {
                    for (uint i = 0; i < entry_rows.count; i++)
                        items.add (((LibraryResult) entry_rows.model.get_item (i)).item);
                }
                for (int offset = 0; !complete; offset += PAGE_SIZE) {
                    int count = 0;
                    yield service.library.run_read ((r) => {
                        if (r.playlists.get_playlist (playlist.id).revision != revision)
                            throw new IOError.CANCELLED ("Playlist changed");
                        var entries = r.playlists.entry_page (playlist.id, PAGE_SIZE, offset);
                        count = entries.length;
                        foreach (var entry in entries) {
                            if (entry.media_id == null || entry.unavailable) continue;
                            var item = LibraryService.load_item (r, r.catalog.get_media (entry.media_id), mode);
                            if (item.playable) items.add (item);
                        }
                    }, token, "playlist-play");
                    if (count < PAGE_SIZE) break;
                }
                if (closing || token.is_cancelled () || items.length == 0) return;
                var origin = new MediaItem (playlist.id, "playlist", playlist_header.title);
                origin.local_playlist = true;
                origin.artwork_uri = items[0].display_artwork_uri;
                play_collection_requested (items.data, shuffle, origin);
            } catch (Error e) {
                if (!(e is IOError.CANCELLED)) report (e);
            } finally {
                if (!closing && !token.is_cancelled () && playlist_play != null)
                    playlist_play.sensitive = playlist_shuffle.sensitive = true;
                requests--;
            }
        }

        public void show_playlist (Storage.Playlist playlist) {
            if (closing) return;
            if (playlist_loading != null) playlist_loading.loading = false;
            play_cancel.cancel ();
            playlist_offset = 0; playlist_filter = "";
            selected_playlist = playlist.id; playlist_more = false; removed_entry = null; removed_playlist = null;
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            box.margin_bottom = 18;
            var hero = new DetailHeader (true);
            playlist_header = hero;
            hero.title = playlist.title;
            hero.add_css_class ("playlist-header");
            hero.margin_bottom = 0;
            var progress = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            hero.child = progress;
            playlist_loading = new LoadingIndicator (_("Loading playlist…"));
            playlist_loading.halign = Gtk.Align.START; playlist_loading.loading = true;
            progress.append (playlist_loading);
            playlist_retry = new Gtk.Button.with_label (_("Try Again"));
            playlist_retry.halign = Gtk.Align.START; playlist_retry.visible = false;
            playlist_retry.clicked.connect (() => { service.refresh_playlist.begin (playlist.id, true); });
            progress.append (playlist_retry);
            playlist_play = BrowsePane.labeled_button (_("Play"), "media-playback-start-symbolic");
            playlist_play.add_css_class ("suggested-action");
            playlist_play.sensitive = false;
            playlist_play.clicked.connect (() => { play_playlist.begin (playlist, false); }); hero.add_action (playlist_play);
            playlist_shuffle = BrowsePane.labeled_button (_("Shuffle"), "media-playlist-shuffle-symbolic");
            playlist_shuffle.tooltip_text = _("Shuffle Playlist");
            playlist_shuffle.update_property (Gtk.AccessibleProperty.LABEL, _("Shuffle Playlist"), -1);
            playlist_shuffle.sensitive = false;
            playlist_shuffle.clicked.connect (() => { play_playlist.begin (playlist, true); }); hero.add_action (playlist_shuffle);
            var menu = BrowsePane.menu_button ("view-more-symbolic", _("Playlist Actions"));
            var popover = new Gtk.Popover ();
            var actions = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            actions.margin_start = actions.margin_end = actions.margin_top = actions.margin_bottom = 6;
            var pin = new Gtk.Button.with_label (_("Pin to Sidebar"));
            pin.add_css_class ("flat");
            bool pinned = false;
            popover.map.connect (() => {
                pinned = service.sidebar_has_pin (mode, "playlist", playlist.id);
                pin.label = pinned ? _("Unpin from Sidebar") : _("Pin to Sidebar");
            });
            pin.clicked.connect (() => { popover.popdown (); change_sidebar_pin.begin ("playlist", playlist.id, !pinned); });
            actions.append (pin);
            if (playlist.is_mirror) {
                var refresh_playlist = new Gtk.Button.with_label (_("Refresh Playlist")); refresh_playlist.add_css_class ("flat");
                refresh_playlist.clicked.connect (() => { popover.popdown (); service.refresh_playlist.begin (playlist.id, true); });
                actions.append (refresh_playlist);
            }
            if (!playlist.is_mirror) {
                var rename = new Gtk.Button.with_label (_("Rename…")); rename.add_css_class ("flat");
                rename.clicked.connect (() => { popover.popdown (); ask_text (_("Rename Playlist"), _("Playlist name"), navigation.visible_page.title,
                    (text) => { rename_playlist.begin (playlist.id, text); }); });
                actions.append (rename);
            }
            if (service.downloads != null) {
                var download = new Gtk.Button.with_label (_("Download Playlist…")); download.add_css_class ("flat");
                download.clicked.connect (() => { popover.popdown (); new DownloadDialog (get_root () as Gtk.Window, service.downloads, null, mode, playlist.id).present (); });
                actions.append (download);
                var remove_downloads = new Gtk.Button.with_label (_("Remove Playlist Downloads…"));
                remove_downloads.add_css_class ("flat"); remove_downloads.add_css_class ("destructive-action");
                remove_downloads.visible = false;
                remove_downloads.clicked.connect (() => { popover.popdown (); confirm_remove_downloads (playlist.id); });
                popover.map.connect (() => { update_download_removal.begin (playlist.id, remove_downloads); });
                actions.append (remove_downloads);
            }
            var remove = new Gtk.Button.with_label (playlist.is_mirror ? _("Remove Saved Playlist…") : _("Delete Playlist…"));
            remove.add_css_class ("flat"); remove.add_css_class ("destructive-action");
            remove.clicked.connect (() => { popover.popdown (); confirm_delete_playlist.begin (playlist.id); }); actions.append (remove);
            popover.child = actions; menu.popover = popover; hero.add_action (menu);
            ContextMenu.bind (hero, menu);
            box.append (hero);
            var description = BrowsePane.status_label ();
            description.margin_start = description.margin_end = 24;
            description.visible = false;
            var entries = new VirtualMediaView (service.library, mode, true);
            entries.widget.visible = false;
            entries.widget.add_css_class ("playlist-tracks");
            entries.card_bound.connect ((card, result) => { configure_playlist_card (card, result, playlist); });
            entry_rows = entries; playlist_status = description;
            var filter = new Gtk.SearchEntry (); filter.placeholder_text = _("Filter this playlist");
            filter.margin_start = filter.margin_end = 24;
            filter.update_property (Gtk.AccessibleProperty.LABEL, _("Filter this playlist"), -1);
            playlist_search = filter;
            filter.search_changed.connect (() => { if (!closing && selected_playlist == playlist.id) load_playlist.begin (playlist.id, entries, description); });
            filter.stop_search.connect (() => { filter.text = ""; });
            box.append (filter);
            undo_banner = new Adw.Banner (_("Removed from playlist")); undo_banner.button_label = _("Undo");
            undo_banner.revealed = false;
            undo_banner.button_clicked.connect (() => { undo_remove_entry.begin (); });
            box.append (undo_banner);
            box.append (description);
            var scroll = new Gtk.ScrolledWindow ();
            scroll.vexpand = true; scroll.hscrollbar_policy = Gtk.PolicyType.NEVER; scroll.child = entries.widget;
            scroll.vadjustment.value_changed.connect (() => {
                var adjustment = scroll.vadjustment;
                if (playlist_more && !playlist_reading && adjustment.upper - adjustment.value - adjustment.page_size < 320)
                    load_playlist.begin (playlist.id, entries, description, true);
            });
            var tracks = new Gtk.Overlay ();
            tracks.child = scroll;
            playlist_placeholders = new MediaSkeletons (true, 6, false, true);
            playlist_placeholders.visible = false;
            tracks.add_overlay (playlist_placeholders);
            tracks.set_clip_overlay (playlist_placeholders, true);
            playlist_loading.notify["visible"].connect (update_playlist_placeholders);
            box.append (tracks);
            playlist_page = new Adw.NavigationPage (box, playlist.title);
            playlist_page.map.connect (() => {
                if (playlist_dirty && !closing && selected_playlist == playlist.id) load_playlist.begin (playlist.id, entries, description);
            });
            navigation.push (playlist_page);
            load_playlist.begin (playlist.id, entries, description);
            if (playlist.is_mirror && playlist.refresh_state == "never") service.refresh_playlist.begin (playlist.id);
        }

        private void update_playlist_placeholders () {
            if (playlist_placeholders != null && playlist_loading != null && entry_rows != null)
                playlist_placeholders.visible = playlist_loading.visible && entry_rows.count == 0;
        }

        public async void load_playlist (string id, VirtualMediaView destination, Gtk.Label description, bool more = false) {
            if (closing || selected_playlist != id || entry_rows != destination || playlist_status != description) return;
            requests++;
            uint64 serial = ++playlist_generation;
            playlist_dirty = false;
            playlist_cancel.cancel (); playlist_cancel = new Cancellable ();
            var token = playlist_cancel;
            if (playlist_loading != null) playlist_loading.loading = true;
            string query = playlist_search == null ? "" : Storage.SearchRepository.fold (playlist_search.text.strip ());
            Storage.Playlist? playlist = null;
            playlist_reading = true;
            int offset = more ? playlist_offset : 0;
            int target = more || playlist_filter != query ? PAGE_SIZE : int.max (PAGE_SIZE, (int) destination.count);
            int total = 0;
            int playable = 0;
            string[] covers = {};
            LibraryResult[] desired = {};
            try {
                yield service.library.run_read ((r) => {
                    playlist = r.playlists.get_playlist (id);
                    total = r.playlists.entry_count (id, false);
                    playable = r.playlists.entry_count (id, true);
                    if (!more) covers = r.playlists.artwork_uris (id);
                    int quality = int.parse (r.state.setting ("playback_height"));
                    while (offset < total && desired.length < target) {
                        token.set_error_if_cancelled ();
                        var entries = r.playlists.entry_page (id, PAGE_SIZE, offset);
                        if (entries.length == 0) break;
                        string[] ids = {};
                        foreach (var entry in entries)
                            if (entry.media_id != null && !entry.unavailable) ids += entry.media_id;
                        var links = r.catalog.page_creators (ids);
                        var available = r.downloads.available_media (ids, mode == "music" ? "audio" : "video", mode == "music" ? 0 : quality);
                        foreach (var entry in entries) {
                            int position = offset++;
                            if (entry.media_id == null || entry.unavailable) continue;
                            var item = LibraryService.from_creators (r.catalog.get_media (entry.media_id), mode,
                                links.contains (entry.media_id) ? links[entry.media_id].data : new Storage.Creator[0]);
                            if (!item.playable || !matches (item, query)) continue;
                            var result = new LibraryResult (item, available.contains (entry.media_id) ? _("Available offline") : "");
                            result.entry = entry; result.position = position; result.total = total;
                            desired += result;
                            if (desired.length == target) break;
                        }
                    }
                }, token, "playlist-page");
                if (closing || selected_playlist != id || serial != playlist_generation ||
                    entry_rows != destination || playlist_status != description) return;
                if (more && playlist_revision != playlist.revision) {
                    load_playlist.begin (id, destination, description);
                    return;
                }
                playlist_revision = playlist.revision;
                playlist_offset = offset;
                playlist_more = offset < total;
                playlist_filter = query;
                if (!more && playlist_page != null && selected_playlist == id) {
                    playlist_page.title = playlist.title;
                    if (playlist_play != null) playlist_play.sensitive = playable > 0;
                    if (playlist_shuffle != null) playlist_shuffle.sensitive = playable > 0;
                    if (playlist_header != null) {
                        var cover = new MediaItem (playlist.id, "playlist", playlist.title);
                        cover.local_playlist = true; cover.artwork_uris = covers;
                        cover.artwork_uri = covers.length > 0 ? covers[0] : null;
                        playlist_header.set_item (cover);
                    }
                }
                bool refreshing = playlist.is_mirror && (playlist.refresh_state == "never" || service.playlist_refreshing (id));
                if (playlist_loading != null) {
                    playlist_loading.text = playlist.snapshot_at == 0 ? _("Loading playlist…") : _("Refreshing playlist…");
                    playlist_loading.loading = refreshing;
                }
                if (playlist_retry != null) playlist_retry.visible = playlist.is_mirror && !refreshing && playlist.refresh_state != "ok";
                uint track_count = playable;
                string summary = ngettext ("%u track", "%u tracks", track_count).printf (track_count);
                if (playlist.is_mirror) {
                    string status = refreshing ? _("Saved YouTube playlist") :
                        playlist.refresh_state == "ok" ? _("Saved YouTube playlist · up to date") :
                        playlist.snapshot_at == 0 ? _("Could not load playlist") : _("Refresh incomplete · saved items kept");
                    summary = track_count == 0 && playlist.snapshot_at == 0 ? status : summary + " · " + status;
                }
                if (playlist_header != null) playlist_header.metadata = summary;
                description.label = "";
                if (more) {
                    foreach (var result in desired) destination.append (result);
                } else destination.reconcile (desired);
                update_playlist_placeholders ();
                destination.widget.visible = destination.count > 0;
                if (query != "" && destination.count == 0 && !refreshing) description.label = _("No matching items");
                else if (track_count == 0 && !refreshing) {
                    if (!playlist.is_mirror) description.label = _("Add items using the Add to Playlist action");
                    else if (playlist.refresh_state == "ok") description.label = _("Playlist is empty");
                }
                description.visible = description.label != "";
            } catch (Error e) {
                if (!(e is IOError.CANCELLED)) {
                    if (!closing && serial == playlist_generation) {
                        if (playlist_loading != null) playlist_loading.loading = false;
                        description.visible = true; description.label = _("Could not load playlist");
                    }
                    PlaybackCoordinator.diagnostic (e);
                }
            }
            finally { if (serial == playlist_generation) playlist_reading = false; requests--; }
        }

        private void configure_playlist_card (MediaCard card, LibraryResult result, Storage.Playlist playlist) {
            configure_card (card, result, 3);
            if (playlist.is_mirror || result.entry == null) return;
            string entry_id = result.entry.id;
            var actions = new SimpleActionGroup ();
            var up = new SimpleAction ("move-up", null); up.set_enabled (result.position > 0);
            up.activate.connect (() => { move_entry.begin (playlist.id, entry_id, -1); }); actions.add_action (up);
            var down = new SimpleAction ("move-down", null); down.set_enabled (result.position + 1 < result.total);
            down.activate.connect (() => { move_entry.begin (playlist.id, entry_id, 1); }); actions.add_action (down);
            card.set_data<PlaylistPositionControls> ("playlist-position-controls", new PlaylistPositionControls (result, up, down));
            var remove = new SimpleAction ("remove", null);
            remove.activate.connect (() => { remove_entry.begin (playlist.id, entry_id); }); actions.add_action (remove);
            card.insert_action_group ("playlist", actions);
            var menu = new Menu ();
            menu.append (_("Move Up"), "playlist.move-up"); menu.append (_("Move Down"), "playlist.move-down");
            menu.append (_("Remove From Playlist"), "playlist.remove");
            card.menu.append_section (_("Playlist Actions"), menu);
        }

        private async void rename_playlist (string id, string title) {
            requests++;
            try {
                yield service.library.run ((r) => { r.playlists.rename (id, title); }, cancel);
                service.playlist_changed (mode, id);
            } catch (Error e) { report (e); }
            finally { requests--; }
        }

        private async void update_download_removal (string id, Gtk.Button button) {
            if (closing) return;
            button.visible = false;
            requests++;
            try {
                bool available = false;
                yield service.library.run_read ((r) => { available = r.downloads.has_playlist_downloads (id); }, cancel);
                if (!closing && selected_playlist == id) button.visible = available;
            } catch (Error e) { if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e); }
            finally { requests--; }
        }

        private void confirm_remove_downloads (string id) {
            if (closing) return;
            var dialog = new Adw.MessageDialog (navigation.get_root () as Gtk.Window, _("Remove Playlist Downloads?"),
                _("Cancel pending downloads and remove this playlist’s files. Shared, individually saved, and changed files are kept."));
            dialog.add_response ("cancel", _("Cancel")); dialog.add_response ("remove", _("Remove Downloads"));
            dialog.default_response = dialog.close_response = "cancel";
            dialog.set_response_appearance ("remove", Adw.ResponseAppearance.DESTRUCTIVE);
            dialog.response.connect ((response) => { if (!closing && response == "remove") remove_downloads.begin (id); });
            dialog.present ();
        }

        private async void remove_downloads (string id) {
            requests++;
            try {
                yield service.downloads.remove_playlist_downloads (id);
                status.label = _("Playlist downloads removed; shared and changed files were kept");
                message (status.label);
            }
            catch (Error e) { report (e); }
            finally { requests--; }
        }

        private async void confirm_delete_playlist (string id) {
            if (closing) return;
            requests++;
            try {
                Storage.Playlist? playlist = null;
                int count = 0;
                yield service.library.run_read ((r) => { playlist = r.playlists.get_playlist (id); count = r.downloads.playlist_file_count (id); }, cancel);
                if (closing) return;
                var dialog = new Adw.MessageDialog (navigation.get_root () as Gtk.Window,
                    (playlist.is_mirror ? _("Remove “%s”?") : _("Delete “%s”?")).printf (playlist.title),
                    playlist.is_mirror ? _("Remove the saved copy from Anthology.") :
                        _("Permanently delete the playlist and its entries."));
                var retain = new Gtk.CheckButton.with_label (_("Keep downloaded files")); retain.active = true;
                retain.visible = count > 0;
                var details = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
                if (count > 0) {
                    retain.label = ngettext ("Keep %d downloaded file", "Keep %d downloaded files", count).printf (count);
                    details.append (retain);
                    var note = new Gtk.Label (_("Shared, individually saved, and changed files are always kept."));
                    note.add_css_class ("dim-label");
                    note.wrap = true; note.xalign = 0;
                    details.append (note);
                    dialog.extra_child = details;
                }
                dialog.add_response ("cancel", _("Cancel"));
                dialog.add_response ("delete", playlist.is_mirror ? _("Remove Saved Playlist") : _("Delete Playlist"));
                dialog.default_response = dialog.close_response = "cancel";
                dialog.set_response_appearance ("delete", Adw.ResponseAppearance.DESTRUCTIVE);
                dialog.response.connect ((response) => { if (!closing && response == "delete") delete_playlist.begin (id, retain.active); });
                dialog.present ();
            } catch (Error e) { if (!(e is IOError.CANCELLED)) report (e); }
            finally { requests--; }
        }

        private async void delete_playlist (string id, bool keep_downloads) {
            requests++;
            try {
                if (service.downloads != null) yield service.downloads.delete_playlist (id, keep_downloads, cancel);
                else yield service.library.run ((r) => { r.playlists.delete_playlist (id); }, cancel);
                if (service.downloads != null) service.downloads.refresh ();
                if (selected_playlist == id) {
                    if (entry_rows != null) entry_rows.stop ();
                    selected_playlist = null; entry_rows = null; playlist_status = null;
                    navigation.pop ();
                }
                service.playlist_changed (mode, id);
            } catch (Error e) { report (e); }
            finally { requests--; }
        }

        private async void move_entry (string id, string entry_id, int delta) {
            requests++;
            try {
                yield service.library.run ((r) => { r.playlists.move_adjacent (id, entry_id, delta); }, cancel);
                service.playlist_changed (mode, id);
            } catch (Error e) { report (e); }
            finally { requests--; }
        }

        private async void remove_entry (string id, string entry_id) {
            requests++;
            try {
                Storage.Entry? removed = null; int position = 0; string title = "";
                yield service.library.run ((r) => {
                    var entries = r.playlists.entries (id);
                    for (int i = 0; i < entries.length; i++) if (entries[i].id == entry_id) { removed = entries[i]; position = i; break; }
                    if (removed != null) {
                        if (removed.media_id == null) title = removed.title;
                        else {
                            var media = r.catalog.get_media (removed.media_id);
                            title = media.title;
                        }
                    }
                    r.playlists.remove_entry (id, entry_id);
                }, cancel);
                removed_entry = removed; removed_position = position; removed_playlist = id;
                if (undo_banner != null && selected_playlist == id) { undo_banner.title = _("Removed “%s” from playlist").printf (title); undo_banner.revealed = true; }
                service.playlist_changed (mode, id);
            }
            catch (Error e) { report (e); }
            finally { requests--; }
        }

        private async void undo_remove_entry () {
            if (closing || removed_entry == null || removed_playlist == null) return;
            var entry = removed_entry; string id = removed_playlist; int position = removed_position;
            requests++;
            try {
                yield service.library.run ((r) => { r.playlists.restore_entry (id, entry, position); }, cancel);
                removed_entry = null; removed_playlist = null;
                if (undo_banner != null) undo_banner.revealed = false;
                service.playlist_changed (mode, id);
                if (service.downloads != null) service.downloads.refresh ();
            } catch (Error e) { report (e); }
            finally { requests--; }
        }

        public async void choose_playlist (MediaItem item) {
            if (closing) return;
            requests++;
            Storage.Playlist[] playlists = {};
            try {
                yield service.library.run_read ((r) => { playlists = r.playlists.list (mode); }, cancel);
                if (closing) return;
                // Library may not have been opened yet. Navigation is rooted
                // even when this pane has not been added to a page.
                var dialog = new Adw.MessageDialog (navigation.get_root () as Gtk.Window, _("Add to Playlist"), item.title);
                var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
                foreach (var playlist in playlists) {
                    if (playlist.is_mirror) continue;
                    var button = new Gtk.Button.with_label (playlist.title);
                    button.clicked.connect (() => { append_to_playlist.begin (playlist.id, item); dialog.close (); });
                    box.append (button);
                }
                var create = new Gtk.Button.with_label (_("New Playlist…"));
                create.clicked.connect (() => {
                    dialog.close ();
                    ask_text (_("New Playlist"), _("Playlist name"), "", (text) => { create_and_append.begin (text, item); });
                });
                box.append (create);
                var scroll = new Gtk.ScrolledWindow (); scroll.max_content_height = 360; scroll.propagate_natural_height = true; scroll.child = box;
                dialog.extra_child = scroll;
                dialog.add_response ("close", _("Cancel")); dialog.present ();
            } catch (Error e) { report (e); }
            finally { requests--; }
        }

        private async void append_to_playlist (string id, MediaItem item) {
            requests++;
            try {
                yield service.library.run ((r) => { r.playlists.append (id, LibraryService.save_item (r, item, mode).id); }, cancel);
                service.playlist_changed (mode, id);
                status.label = _("Added to playlist"); message (status.label);
            }
            catch (Error e) { report (e); }
            finally { requests--; }
        }

        private async void create_and_append (string title, MediaItem item) {
            requests++;
            try {
                string id = "";
                yield service.library.run ((r) => {
                    id = r.playlists.create (title, mode).id;
                    r.playlists.append (id, LibraryService.save_item (r, item, mode).id);
                }, cancel);
                service.playlist_changed (mode, id);
                status.label = _("Added to playlist"); message (status.label);
            }
            catch (Error e) { report (e); }
            finally { requests--; }
        }

        private delegate void TextResponse (string text);
        private void ask_text (string title, string hint, string initial, owned TextResponse callback) {
            var dialog = new Adw.MessageDialog (navigation.get_root () as Gtk.Window, title, null);
            var input = new Gtk.Entry (); input.text = initial; input.activates_default = true;
            input.placeholder_text = hint;
            input.update_property (Gtk.AccessibleProperty.LABEL, hint, -1);
            dialog.extra_child = input;
            dialog.add_response ("cancel", _("Cancel")); dialog.add_response ("save", _("Save"));
            dialog.default_response = "save";
            dialog.set_response_enabled ("save", input.text.strip () != "");
            input.changed.connect (() => { dialog.set_response_enabled ("save", input.text.strip () != ""); });
            dialog.response.connect ((response) => { if (!closing && response == "save") callback (input.text.strip ()); });
            dialog.present ();
        }

        private void report (Error e) {
            if (closing) return;
            PlaybackCoordinator.diagnostic (e);
            status.label = _("Could not update the library. Try again.");
            message (status.label);
        }

        public void stop () {
            clear_saved_views ();
            query_indicator.loading = false;
            creator_paging.stop ();
            cancel_older_load ();
            if (subscriptions != null) subscriptions.stop ();
            if (availability_handler != 0) { service.library.disconnect (availability_handler); availability_handler = 0; }
            if (history_handler != 0) { service.library.disconnect (history_handler); history_handler = 0; }
            if (service_handler != 0) { service.disconnect (service_handler); service_handler = 0; }
            if (playlist_handler != 0) { service.disconnect (playlist_handler); playlist_handler = 0; }
            if (refresh_handler != 0) { service.disconnect (refresh_handler); refresh_handler = 0; }
            if (playlist_loading != null) playlist_loading.loading = false;
            if (navigation != null && navigation_handler != 0) { navigation.disconnect (navigation_handler); navigation_handler = 0; }
            if (results != null) results.stop ();
            if (creator_results != null) creator_results.stop ();
            if (entry_rows != null) entry_rows.stop ();
            closing = true; cancel.cancel (); query_cancel.cancel (); playlist_cancel.cancel (); play_cancel.cancel ();
        }
    }
}
