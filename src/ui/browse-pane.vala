namespace Anthology {
    // Keep page actions at the trailing edge, wrapping below long headings
    // when the available width cannot accommodate both at a readable size.
    public class PageHeading : Gtk.Widget {
        public Gtk.Label heading { get; private set; }
        private Gtk.FlowBox actions;

        public PageHeading (string title, string title_class = "title-1") {
            heading = new Gtk.Label (title);
            heading.xalign = 0; heading.wrap = true; heading.wrap_mode = Pango.WrapMode.WORD_CHAR;
            heading.add_css_class (title_class); heading.set_parent (this);
            actions = new Gtk.FlowBox ();
            actions.selection_mode = Gtk.SelectionMode.NONE;
            actions.min_children_per_line = 1; actions.max_children_per_line = 4;
            actions.column_spacing = actions.row_spacing = 8;
            actions.add_css_class ("heading-actions"); actions.visible = false;
            actions.set_parent (this); hexpand = true;
        }

        public void add_action (Gtk.Widget action) {
            action.valign = Gtk.Align.CENTER;
            actions.insert (action, -1);
            action.bind_property ("visible", action.get_parent (), "visible", BindingFlags.SYNC_CREATE);
            action.notify["visible"].connect (update_actions);
            update_actions ();
        }

        private void update_actions () {
            int count = 0;
            for (var child = actions.get_first_child (); child != null; child = child.get_next_sibling ())
                if (child.visible) count++;
            actions.max_children_per_line = uint.max (1, count);
            actions.visible = count > 0;
            queue_resize ();
        }

        public override Gtk.SizeRequestMode get_request_mode () { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }

        private void sizes (int width, out int action_width, out int title_height, out int action_height, out bool stacked) {
            int minimum, natural, title_minimum;
            actions.measure (Gtk.Orientation.HORIZONTAL, -1, out minimum, out natural, null, null);
            // GTK can probe offscreen children at width zero while navigating.
            // Their own layouts still need valid minimum-width measurements.
            action_width = int.max (minimum, int.min (width, natural));
            stacked = action_width > 0 && width - action_width < 180;
            heading.measure (Gtk.Orientation.HORIZONTAL, -1, out title_minimum, out natural, null, null);
            heading.measure (Gtk.Orientation.VERTICAL, int.max (title_minimum, stacked ? width : width - action_width - 12),
                out minimum, out title_height, null, null);
            actions.measure (Gtk.Orientation.VERTICAL, action_width, out minimum, out action_height, null, null);
        }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            minimum_baseline = natural_baseline = -1;
            if (orientation == Gtk.Orientation.HORIZONTAL) {
                actions.measure (orientation, -1, out minimum, out natural, null, null);
                minimum = int.max (180, minimum); natural += 360;
            } else {
                int action_width, title_height, action_height; bool stacked;
                sizes (for_size < 0 ? 600 : for_size, out action_width, out title_height, out action_height, out stacked);
                minimum = natural = stacked ? title_height + 8 + action_height : int.max (title_height, action_height);
            }
        }

        public override void size_allocate (int width, int height, int baseline) {
            int action_width, title_height, action_height; bool stacked;
            sizes (width, out action_width, out title_height, out action_height, out stacked);
            bool rtl = get_direction () == Gtk.TextDirection.RTL;
            int title_minimum;
            heading.measure (Gtk.Orientation.HORIZONTAL, -1, out title_minimum, null, null, null);
            int title_width = int.max (title_minimum, stacked ? width : width - action_width - 12);
            var title_position = Graphene.Point ().init (!stacked && rtl ? action_width + 12 : 0,
                stacked ? 0 : (height - title_height) / 2);
            heading.allocate (title_width, title_height, -1, new Gsk.Transform ().translate (title_position));
            var action_position = Graphene.Point ().init (rtl ? 0 : width - action_width,
                stacked ? title_height + 8 : (height - action_height) / 2);
            actions.allocate (action_width, action_height, -1, new Gsk.Transform ().translate (action_position));
        }

        public override void snapshot (Gtk.Snapshot snapshot) {
            snapshot_child (heading, snapshot);
            if (actions.visible) snapshot_child (actions, snapshot);
        }

        public override void dispose () {
            if (heading != null) { heading.unparent (); heading = null; }
            if (actions != null) { actions.unparent (); actions = null; }
            base.dispose ();
        }
    }
    public class ContentFocusAnchor : Gtk.Box {
        private weak Gtk.ScrolledWindow? scroll;
        private Gtk.Adjustment? adjustment;
        private ulong scroll_handler;

        public ContentFocusAnchor (string label) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            focusable = true; height_request = 1;
            add_css_class ("content-focus-anchor");
            update_property (Gtk.AccessibleProperty.LABEL, label, -1);
        }

        public void watch_scroll (Gtk.ScrolledWindow scroll) {
            if (adjustment != null && scroll_handler != 0) adjustment.disconnect (scroll_handler);
            this.scroll = scroll;
            adjustment = scroll.vadjustment;
            scroll_handler = adjustment.value_changed.connect (on_scroll);
        }

        private void on_scroll () {
            var root = get_root ();
            if (scroll != null && adjustment != null && root != null && root.get_focus () == this &&
                adjustment.value > adjustment.lower + 1) {
                // Keep a manually scrolled page's saved focus outside the
                // viewport child, so restoring it with Back cannot jump to top.
                BrowsePane.focus_exact (scroll);
            }
        }

        public override void dispose () {
            if (adjustment != null && scroll_handler != 0) adjustment.disconnect (scroll_handler);
            scroll_handler = 0;
            base.dispose ();
        }
    }
    private class CollectionHeaderLayout : Gtk.Widget {
        private const int COLUMN_SPACING = 24;
        private const int ROW_SPACING = 16;
        private Gtk.Widget cover;
        private Gtk.Widget details;

        public CollectionHeaderLayout (Gtk.Widget cover, Gtk.Widget details) {
            this.cover = cover;
            this.details = details;
            cover.set_parent (this);
            details.set_parent (this);
        }

        public override Gtk.SizeRequestMode get_request_mode () { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }

        private void columns (int width, out int cover_width, out int details_width, out bool stacked) {
            cover.measure (Gtk.Orientation.HORIZONTAL, -1, out cover_width, null, null, null);
            int details_min;
            details.measure (Gtk.Orientation.HORIZONTAL, -1, out details_min, null, null, null);
            stacked = width < cover_width + COLUMN_SPACING + int.max (240, details_min);
            int available = stacked ? width : width - cover_width - COLUMN_SPACING;
            details_width = int.max (details_min, int.min (available, 680));
        }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            minimum_baseline = natural_baseline = -1;
            if (orientation == Gtk.Orientation.HORIZONTAL) {
                int cover_min, details_min, details_natural;
                cover.measure (orientation, -1, out cover_min, null, null, null);
                details.measure (orientation, -1, out details_min, out details_natural, null, null);
                minimum = int.max (cover_min, details_min);
                natural = cover_min + COLUMN_SPACING + int.max (details_min, int.min (680, int.max (240, details_natural)));
                return;
            }
            int cover_width, details_width, cover_min, cover_natural, details_min, details_natural;
            bool stacked;
            columns (for_size < 0 ? 680 : for_size, out cover_width, out details_width, out stacked);
            cover.measure (orientation, cover_width, out cover_min, out cover_natural, null, null);
            details.measure (orientation, details_width, out details_min, out details_natural, null, null);
            minimum = stacked ? cover_min + ROW_SPACING + details_min : int.max (cover_min, details_min);
            natural = stacked ? cover_natural + ROW_SPACING + details_natural : int.max (cover_natural, details_natural);
        }

        public override void size_allocate (int width, int height, int baseline) {
            int cover_width, details_width, cover_height;
            bool stacked;
            columns (width, out cover_width, out details_width, out stacked);
            cover.measure (Gtk.Orientation.VERTICAL, cover_width, null, out cover_height, null, null);
            bool rtl = get_direction () == Gtk.TextDirection.RTL;
            int details_offset = stacked ? 0 : cover_width + COLUMN_SPACING;
            int details_top = stacked ? cover_height + ROW_SPACING : 0;
            var cover_point = Graphene.Point ().init (rtl ? width - cover_width : 0, 0);
            var details_point = Graphene.Point ().init (rtl ? width - details_offset - details_width : details_offset, details_top);
            cover.allocate (cover_width, cover_height, -1, new Gsk.Transform ().translate (cover_point));
            details.allocate (details_width, int.max (0, height - details_top), -1, new Gsk.Transform ().translate (details_point));
        }

        public override void snapshot (Gtk.Snapshot snapshot) {
            snapshot_child (cover, snapshot);
            snapshot_child (details, snapshot);
        }

        public override void dispose () {
            if (cover != null) { cover.unparent (); cover = null; }
            if (details != null) { details.unparent (); details = null; }
            base.dispose ();
        }
    }

    // A content header, not a second window toolbar. The cover and heading
    // share the page scroll area, including at narrow window widths.
    public class DetailHeader : Gtk.Box {
        private PageHeading heading;
        private Gtk.FlowBox? collection_actions;
        private Gtk.Label description_label;
        private Gtk.Label metadata_label;
        private CreatorLinks credits;
        private Gtk.Button album_link;
        private Gtk.Button expand_description;
        private string description_text = "";
        private bool description_expanded;
        private MediaItem? display_item;
        private Artwork artwork;
        private Gtk.Box artwork_box;
        private bool square = true;
        private Gtk.Box text;
        private Gtk.Widget? actions;
        public signal void open_item (MediaItem item);
        public string title { get { return heading.heading.label; } set { heading.heading.label = value; } }
        public string metadata { set {
            bool inline_credits = display_item != null && display_item.kind == "playlist" && credits.visible;
            if (inline_credits)
                credits.set_item (display_item, false, false, value == "" ? "" : " · " + value);
            metadata_label.label = value;
            metadata_label.visible = !inline_credits && value != "";
        } }
        public string description { set {
            if (description_text != value) description_expanded = false;
            description_text = value;
            update_description ();
        } }
        public Gtk.Widget child { set {
            if (actions != null) text.remove (actions);
            actions = value;
            if (collection_actions != null) text.insert_child_after (value, collection_actions);
            else text.append (value);
        } }
        public DetailHeader (bool collection = false) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 16);
            add_css_class ("detail-header");
            margin_start = margin_end = 24;
            margin_top = 24; margin_bottom = 18;
            heading = new PageHeading ("");
            if (!collection) append (heading);
            artwork_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            artwork_box.valign = Gtk.Align.START;
            artwork_box.halign = Gtk.Align.START;
            artwork = new Artwork (null, true, collection ? 152 : 180);
            artwork.add_css_class ("detail-artwork");
            artwork_box.append (artwork);
            text = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            text.hexpand = true;
            text.width_request = collection ? 180 : 220;
            text.valign = collection ? Gtk.Align.START : Gtk.Align.CENTER;
            if (collection) {
                text.add_css_class ("detail-info");
                text.append (heading);
            }
            credits = new CreatorLinks ();
            credits.creator_requested.connect ((item) => { open_item (item); }); text.append (credits);
            metadata_label = new Gtk.Label (""); metadata_label.xalign = 0; metadata_label.wrap = true;
            metadata_label.add_css_class ("dim-label"); metadata_label.visible = false; text.append (metadata_label);
            album_link = new Gtk.Button (); album_link.add_css_class ("flat");
            album_link.halign = Gtk.Align.START; album_link.visible = false; text.append (album_link);
            album_link.clicked.connect (() => {
                if (display_item != null && display_item.album != null) open_item (display_item.album);
            });
            if (collection) {
                collection_actions = new Gtk.FlowBox ();
                collection_actions.add_css_class ("detail-actions");
                collection_actions.selection_mode = Gtk.SelectionMode.NONE;
                collection_actions.halign = Gtk.Align.START;
                collection_actions.max_children_per_line = 4;
                collection_actions.column_spacing = collection_actions.row_spacing = 8;
                text.append (collection_actions);
            }
            description_label = new Gtk.Label ("");
            description_label.xalign = 0; description_label.wrap = true;
            description_label.wrap_mode = Pango.WrapMode.WORD_CHAR;
            description_label.max_width_chars = 72;
            description_label.lines = 4; description_label.ellipsize = Pango.EllipsizeMode.END;
            description_label.add_css_class ("detail-description"); text.append (description_label);
            expand_description = new Gtk.Button.with_label (_("Show More"));
            expand_description.add_css_class ("flat"); expand_description.halign = Gtk.Align.START;
            expand_description.visible = false;
            expand_description.clicked.connect (() => {
                description_expanded = !description_expanded;
                update_description ();
            });
            text.append (expand_description);
            if (collection) append (new CollectionHeaderLayout (artwork_box, text));
            else {
                var layout = new Gtk.FlowBox ();
                layout.selection_mode = Gtk.SelectionMode.NONE;
                layout.add_css_class ("detail-layout");
                layout.halign = Gtk.Align.START;
                layout.max_children_per_line = 2;
                layout.column_spacing = 24; layout.row_spacing = 16;
                layout.insert (artwork_box, -1);
                layout.insert (text, -1);
                append (layout);
            }
        }
        private void update_description () {
            string summary = description_text.replace ("\r", " ").replace ("\n", " ").strip ();
            bool long_description = description_text.char_count () > 240 || description_text.split ("\n").length > 4;
            if (description_expanded) description_label.set_markup (WatchDetails.description_markup (description_text));
            else if (summary.char_count () > 240) {
                int end = summary.index_of_nth_char (240);
                end = summary.substring (0, end).chomp ().length;
                description_label.set_markup (WatchDetails.description_markup (summary, end) + "…");
            } else description_label.set_markup (WatchDetails.description_markup (summary));
            description_label.visible = description_text != "";
            description_label.lines = description_expanded ? -1 : 4;
            description_label.ellipsize = description_expanded ? Pango.EllipsizeMode.NONE : Pango.EllipsizeMode.END;
            expand_description.visible = long_description;
            expand_description.label = description_expanded ? _("Show Less") : _("Show More");
            expand_description.update_state (Gtk.AccessibleState.EXPANDED, description_expanded, -1);
        }
        public void add_action (Gtk.Widget action) {
            if (collection_actions == null) {
                heading.add_action (action);
                return;
            }
            collection_actions.insert (action, -1);
            action.bind_property ("visible", action.get_parent (), "visible", BindingFlags.SYNC_CREATE);
        }
        public void set_item (MediaItem item) {
            display_item = item;
            title = item.title;
            bool playlist = item.kind == "playlist";
            credits.text.wrap = playlist;
            credits.text.ellipsize = playlist ? Pango.EllipsizeMode.NONE : Pango.EllipsizeMode.END;
            if (playlist) {
                credits.text.wrap_mode = Pango.WrapMode.WORD_CHAR;
                credits.text.remove_css_class ("caption");
                if (item.creators.length == 0) credits.text.add_css_class ("dim-label");
                else credits.text.remove_css_class ("dim-label");
            }
            if (!playlist) credits.set_item (item, item.kind in new string[] {"song", "album", "artist"});
            credits.visible = item.byline != "" || item.creators.length > 0;
            metadata = item.duration != null ? MediaCard.duration_text (item.duration ?? 0) : "";
            album_link.visible = item.album != null;
            if (item.album != null) {
                album_link.label = item.album.title;
                var label = album_link.child as Gtk.Label;
                label.ellipsize = Pango.EllipsizeMode.END; label.max_width_chars = 40;
            }
            bool next_square = item.kind != "video" && item.kind != "live";
            if (next_square != square) {
                artwork_box.remove (artwork);
                artwork = new Artwork (null, next_square, 180);
                artwork.add_css_class ("detail-artwork");
                artwork_box.append (artwork); square = next_square;
            }
            artwork.set_item (item);
            if (item.kind == "artist" || item.kind == "channel") artwork.add_css_class ("avatar-artwork");
            var presentation = get_data<CommunityPresentation> ("community-presentation");
            if (presentation != null) presentation.set_item (item);
        }

        public void bind_community (MediaItem item, CommunityService? service) {
            if (service == null || item.kind != "video") return;
            set_data<CommunityPresentation> ("community-presentation",
                new CommunityPresentation (this, heading.heading, artwork, item, service));
        }
    }

    // Own the debounce timer and signal subscriptions explicitly. Weak widget
    // references let removing a page release its scroll container normally.
    internal class ScrollPager : Object {
        private WeakRef page_ref;
        private WeakRef scroll_ref;
        private WeakRef adjustment_ref;
        public Adw.NavigationPage? page { owned get { return page_ref.get () as Adw.NavigationPage; } }
        private UiAction? load_next;
        private ulong value_handler;
        private ulong size_handler;
        private ulong map_handler;
        private ulong unmap_handler;
        private uint timer;

        public ScrollPager (Gtk.ScrolledWindow scroll, owned UiAction load_next, Adw.NavigationPage? page = null) {
            scroll_ref = WeakRef (scroll); page_ref = WeakRef (page);
            this.load_next = (owned) load_next;
            var adjustment = scroll.vadjustment; adjustment_ref = WeakRef (adjustment);
            value_handler = adjustment.value_changed.connect (queue_check);
            size_handler = adjustment.changed.connect (queue_check);
            map_handler = scroll.map.connect (queue_check);
            unmap_handler = scroll.unmap.connect (cancel_check);
        }

        public void queue_check () {
            if (timer == 0 && load_next != null) timer = Timeout.add (100, check);
        }

        private bool check () {
            timer = 0;
            var scroll = scroll_ref.get () as Gtk.ScrolledWindow;
            var adjustment = adjustment_ref.get () as Gtk.Adjustment;
            if (scroll != null && adjustment != null && scroll.get_mapped () && adjustment.page_size > 0 &&
                adjustment.upper - adjustment.value - adjustment.page_size < 320 && load_next != null) load_next ();
            return Source.REMOVE;
        }

        private void cancel_check () {
            if (timer != 0) { Source.remove (timer); timer = 0; }
        }

        public void stop () {
            cancel_check ();
            var scroll = scroll_ref.get () as Gtk.ScrolledWindow;
            var adjustment = adjustment_ref.get () as Gtk.Adjustment;
            if (adjustment != null) {
                if (value_handler != 0) adjustment.disconnect (value_handler);
                if (size_handler != 0) adjustment.disconnect (size_handler);
            }
            if (scroll != null) {
                if (map_handler != 0) scroll.disconnect (map_handler);
                if (unmap_handler != 0) scroll.disconnect (unmap_handler);
            }
            value_handler = size_handler = map_handler = unmap_handler = 0;
            load_next = null; scroll_ref.set (null); adjustment_ref.set (null); page_ref.set (null);
        }

        ~ScrollPager () { stop (); }
    }

    public class ChannelControls : Gtk.Box {
        public signal void changed ();
        public string selected_tab { get; private set; default = "videos"; }
        public string selected_sort { get; private set; default = "newest"; }
        private Gtk.ToggleButton[] tabs = {};
        private Gtk.DropDown sorting;
        private string[] sorts = {};
        private bool updating;
        private const string[] TAB_IDS = {"videos", "live", "playlists"};

        public ChannelControls () {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            margin_start = margin_end = 24;
            var layout = new Gtk.FlowBox ();
            layout.add_css_class ("heading-actions"); layout.selection_mode = Gtk.SelectionMode.NONE;
            layout.min_children_per_line = 1; layout.max_children_per_line = 2;
            layout.row_spacing = 8; layout.column_spacing = 12;
            append (layout);
            var switcher = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0); switcher.add_css_class ("linked");
            string[] titles = {_("Videos"), _("Live"), _("Playlists")};
            for (int i = 0; i < TAB_IDS.length; i++) {
                string id = TAB_IDS[i];
                var button = new Gtk.ToggleButton.with_label (titles[i]);
                if (i > 0) button.group = tabs[0];
                button.active = i == 0; button.visible = i == 0;
                button.clicked.connect (() => {
                    if (!updating && button.active && selected_tab != id) {
                        selected_tab = id; selected_sort = "newest"; changed ();
                    }
                });
                tabs += button; switcher.append (button);
            }
            switcher.halign = Gtk.Align.START; layout.insert (switcher, -1);
            sorting = new Gtk.DropDown.from_strings ({_("Newest")}); sorting.visible = false;
            sorting.update_property (Gtk.AccessibleProperty.LABEL, _("Sort channel content"), -1);
            sorting.notify["selected"].connect (() => {
                if (!updating && sorting.selected < sorts.length && selected_sort != sorts[sorting.selected]) {
                    selected_sort = sorts[sorting.selected]; changed ();
                }
            });
            sorting.halign = Gtk.Align.END; layout.insert (sorting, -1);
            sorting.bind_property ("visible", sorting.get_parent (), "visible", BindingFlags.SYNC_CREATE);
        }

        public void update (Json.Object response) {
            updating = true;
            if (response.has_member ("channel_tabs")) {
                var available = response.get_array_member ("channel_tabs");
                for (int i = 0; i < tabs.length; i++) {
                    bool found = false;
                    foreach (var node in available.get_elements ()) if (node.get_string () == TAB_IDS[i]) found = true;
                    tabs[i].visible = found;
                }
            }
            if (response.has_member ("channel_tab")) selected_tab = response.get_string_member ("channel_tab");
            for (int i = 0; i < tabs.length; i++) tabs[i].active = TAB_IDS[i] == selected_tab;
            if (response.has_member ("channel_sorts")) {
                sorts = {}; var labels = new Gtk.StringList ({});
                foreach (var node in response.get_array_member ("channel_sorts").get_elements ()) {
                    string id = node.get_string (); sorts += id;
                    labels.append (id == "popular" ? _("Popular") : id == "oldest" ? _("Oldest") : _("Newest"));
                }
                sorting.model = labels; sorting.visible = sorts.length > 1;
            }
            if (response.has_member ("channel_sort")) selected_sort = response.get_string_member ("channel_sort");
            for (uint i = 0; i < sorts.length; i++) if (sorts[i] == selected_sort) sorting.selected = i;
            updating = false;
        }
    }

    internal class DetailFeed : Object {
        public signal void changed ();
        public signal void collection_requested (bool shuffle, bool enqueue);
        public string? continuation;
        public uint pages;
        public MediaItem[] playable = {};
        public Cancellable cancel = new Cancellable ();
        public bool loading;
        public Gtk.Label? status;
        public Gtk.Label? paging_status;
        public Gtk.Button? paging_retry;
        public VirtualBrowseSection? releases;
        public Gtk.Label? releases_heading;
        public VirtualBrowseSection? singles;
        public Gtk.Label? singles_heading;
        public Gtk.Box? similar_section;
        public Gtk.Button? more_songs;
        public string? songs_playlist;
        public int64 total_items = -1;
        public bool activating;
        public ChannelControls? channel;
        public uint64 generation;
        public string description = "";
        public string release_type = "";
        public string channel_metadata = "";
        public Gtk.Label? items_heading;
        public bool complete;
        public bool safe = true;
        public int64 source_count;
        public VirtualBrowseView view;
        public HashTable<string, bool> cursors = new HashTable<string, bool> (str_hash, str_equal);
    }
    private class SearchSnapshot : Object {
        public string query;
        public uint filter;
        public bool local;
        public bool library_dirty;
        public string state;
        public MediaItem[] items;
        public string? continuation;
        public GenericSet<string> cursors;
        public GenericSet<string> result_ids;
        public uint pages;
        public double scroll_offset;
        public string status_title;
        public string status_description;
        public bool retry_visible;
        public string notice;
        public bool refresh_visible;
        public bool more_visible;
        public string more_label;
    }

    private class PublicPlaylistButton : Gtk.Button {
        private weak BrowsePane owner;
        private LibraryService service;
        private MediaItem item;
        private Cancellable? lookup;
        private ulong changed_handler;
        private string? saved_id;

        public PublicPlaylistButton (BrowsePane owner, LibraryService service, MediaItem item) {
            this.owner = owner;
            this.service = service;
            this.item = item;
            BrowsePane.set_button_content (this, _("Save Playlist"), "document-save-symbolic");
        }

        protected override void map () {
            base.map ();
            changed_handler = service.changed.connect (refresh);
            refresh ();
        }

        protected override void unmap () {
            lookup?.cancel ();
            if (changed_handler != 0) { service.disconnect (changed_handler); changed_handler = 0; }
            base.unmap ();
        }

        private void refresh () {
            lookup?.cancel ();
            lookup = new Cancellable ();
            refresh_state.begin (lookup);
        }

        private async void refresh_state (Cancellable token) {
            var pane = owner;
            if (pane == null) return;
            try {
                string? id = yield pane.find_saved_playlist (item.id, token);
                if (token.is_cancelled () || !get_mapped ()) return;
                saved_id = id;
                string label = id != null ? _("Open Saved Playlist") : _("Save Playlist");
                if (tooltip_text != label)
                    BrowsePane.set_button_content (this, label, id != null ? "document-open-symbolic" : "document-save-symbolic");
            } catch (Error e) {
                if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e);
            }
        }

        public override void clicked () {
            if (sensitive) activate_playlist.begin ();
        }

        private async void activate_playlist () {
            var pane = owner?.library_pane;
            if (pane == null) return;
            sensitive = false;
            if (saved_id != null) yield pane.open_playlist (saved_id);
            else yield pane.save_mirror (item, true);
            sensitive = true;
            if (get_mapped ()) refresh ();
        }
    }

    public class BrowsePane : Gtk.Box {
        public signal void watch_state_requested (MediaItem item, string action);
        public signal void play_requested (MediaItem item, bool enqueue);
        public signal void play_next_requested (MediaItem item);
        public signal void radio_requested (MediaItem item);
        public signal void link_requested (LinkTarget target);
        public signal void search_requested ();
        public signal void library_download_requested (string id);
        public signal void search_focus_requested ();
        public signal void play_collection_requested (MediaItem[] items, bool shuffle, MediaItem? origin);
        public signal void enqueue_collection_requested (MediaItem[] items);
        public signal void navigation_changed ();
        public signal void message (string text);
        public bool playback_busy { get; set; }
        public string destination { get; private set; default = "home"; }
        private string library_destination = "library";
        private string search_state = "status";
        private WatchDetails? watch_details;
        public string section { get; private set; }
        public CommunityService? community { get; set; }
        public Gtk.SearchEntry search { get; private set; }
        public Gtk.Box search_controls { get; private set; }
        private Gtk.DropDown scope;
        private bool last_local;
        private bool library_dirty;
        private ulong history_handler;
        private ulong downloads_handler;
        // Keep the search page open even when switching scopes clears its query.
        public bool has_submitted_search { get; private set; }
        private bool local_scope { get { return scope != null && scope.selected == 1; } }
        public Adw.NavigationView navigation { get; private set; }
        public HomePane? home { get; private set; }
        private Provider provider;
        private LibraryService? service;
        public LibraryPane? library_pane { get; private set; }
        private Gtk.DropDown filter;
        private Gtk.Button more_results;
        private LoadingIndicator paging_spinner;
        private LoadingIndicator search_loading;
        private Gtk.Label search_notice;
        private Gtk.Button refresh_retry;
        private ScrollPager search_pager;
        private string? continuation;
        private GenericSet<string> search_cursors = new GenericSet<string> (str_hash, str_equal);
        private GenericSet<string> search_result_ids = new GenericSet<string> (str_hash, str_equal);
        private string last_query = "";
        private uint last_filter;
        private uint pages;
        private bool searching;
        private VirtualBrowseView search_results;
        private VirtualBrowseSection results;
        private Gtk.Stack states;
        private Gtk.Box search_content;
        private Adw.NavigationPage search_page;
        private Adw.NavigationPage search_host;
        private uint contextual_page_serial;
        private bool restoring_search;
        private double? search_scroll_offset;
        private uint search_scroll_tick;
        private bool contextual_search;
        private HashTable<Adw.NavigationPage, SearchSnapshot> search_history =
            new HashTable<Adw.NavigationPage, SearchSnapshot> (direct_hash, direct_equal);
        private Adw.StatusPage status;
        private Gtk.Button retry;
        private Cancellable? search_cancel;
        private Cancellable? quick_pick_artist_cancel;
        private SearchSuggestions? search_suggestions;
        private ulong creator_follow_handler;
        private ulong media_like_handler;
        private ulong playlist_handler;
        private List<Cancellable> detail_cancels;
        private List<ScrollPager> scroll_pagers;
        private HashTable<Adw.NavigationPage, DetailFeed> detail_feeds = new HashTable<Adw.NavigationPage, DetailFeed> (direct_hash, direct_equal);
        private bool closing;
        private uint64 generation;
        private int requests;
        public bool working { get { return requests > 0 || (search_suggestions != null && search_suggestions.working) || (library_pane != null && library_pane.working) || (home != null && home.working) || (watch_details != null && watch_details.working); } }
        public uint result_count { get; private set; }
        public string state_name { get { return destination == "home" ? "home" : states.visible_child_name; } }
        public bool can_go_back { get { return navigation.get_navigation_stack ().get_n_items () > 1; } }
        public string page_title {
            owned get {
                if (destination == "home") return _("Home");
                if (destination == "search") return _("Search");
                return navigation.visible_page?.title ?? _("Browse");
            }
        }

        public BrowsePane (string section, Provider provider, LibraryService? service = null, RecommendationService? recommendations = null) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.section = section;
            this.provider = provider;
            this.service = service;
            navigation = new Adw.NavigationView ();
            navigation.vexpand = true;
            navigation.notify["visible-page"].connect (update_destination);
            navigation.popped.connect ((page) => {
                release_pager (page);
                search_history.remove (page);
                if (page == search_host && page != search_page) {
                    var stack = navigation.get_navigation_stack ();
                    for (uint i = stack.get_n_items (); i > 0; i--) {
                        var previous = stack.get_item (i - 1) as Adw.NavigationPage;
                        if (previous != page && is_search_page (previous)) {
                            restore_search (previous);
                            return;
                        }
                    }
                    restore_search (search_page);
                }
            });
            append (navigation);
            search_content = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            search = new Gtk.SearchEntry ();
            search.width_chars = 12;
            search.hexpand = true;
            search.placeholder_text = section == "music" ? _("Search YouTube Music or paste a link") : _("Search YouTube or paste a link");
            search.update_property (Gtk.AccessibleProperty.LABEL, section == "music" ? _("Search YouTube Music") : _("Search YouTube"), -1);
            search_controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            search_controls.append (search);
            search.activate.connect (() => { find.begin (); });
            if (service != null) {
                search_suggestions = new SearchSuggestions (search, section, service.library, provider);
                search_suggestions.activated.connect (() => { find.begin (); });
                scope = new Gtk.DropDown.from_strings ({section == "music" ? _("YouTube Music") : _("YouTube"), _("Your Library")});
                scope.update_property (Gtk.AccessibleProperty.LABEL, _("Search scope"), -1);
                search_controls.append (scope);
                scope.notify["selected"].connect (() => {
                    // Clear private input before re-enabling provider suggestions.
                    if (!local_scope && !restoring_search) search.text = "";
                    update_search_scope ();
                    if (restoring_search || !has_submitted_search || destination != "search" || contextual_search) return;
                    stop_search ();
                    if (local_scope && search.text.strip () != "") find.begin ();
                    else clear_scope_results ();
                });
            }
            var tools = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            tools.margin_start = tools.margin_end = 24;
            filter = new Gtk.DropDown.from_strings (section == "music" ?
                new string[] {_("Songs"), _("Artists"), _("Albums"), _("Playlists"), _("Videos")} :
                new string[] {_("All"), _("Videos"), _("Channels"), _("Playlists")});
            filter.add_css_class ("search-categories");
            filter.update_property (Gtk.AccessibleProperty.LABEL, _("Search category"), -1);
            filter.visible = false; filter.halign = Gtk.Align.START;
            tools.append (filter);
            search_loading = new LoadingIndicator (_("Searching…")); tools.append (search_loading);
            refresh_retry = new Gtk.Button.with_label (_("Try Again")); refresh_retry.visible = false;
            refresh_retry.clicked.connect (() => { retry_search (); }); tools.append (refresh_retry);
            filter.notify["selected"].connect (() => {
                // A category applies to the submitted provider query, even while editing a draft.
                if (!closing && !restoring_search && !local_scope && !last_local && last_query != "" &&
                    destination == "search" && !LinkTarget.looks_like_link (last_query))
                    find_request.begin (false, false, null, true);
            });
            if (service != null) {
                library_pane = new LibraryPane (section, service, navigation);
                library_pane.recommendations = recommendations;
                library_pane.community = community;
                notify["community"].connect (() => { library_pane.community = community; });
                library_pane.search_requested.connect (() => {
                    if (scope != null) scope.selected = 0;
                    search.text = "";
                    filter.selected = library_pane.active_category == 0 ? (section == "music" ? 1 : 2) : 0;
                    search_focus_requested ();
                });
                bind_property ("playback-busy", library_pane, "playback-busy", BindingFlags.SYNC_CREATE);
                media_like_handler = service.media_like_changed.connect ((id, mode, enabled) => {
                    if (closing || mode != section) return;
                    if (home != null) home.invalidate ();
                    invalidate_library_search ();
                });
                playlist_handler = service.playlist_changed.connect ((mode, id) => {
                    if (closing || mode != section) return;
                    if (mode == "music" && home != null) home.invalidate ();
                    invalidate_library_search ();
                });
                history_handler = service.library.history_changed.connect (invalidate_library_search);
                if (service.downloads != null)
                    downloads_handler = service.downloads.changed.connect (invalidate_library_search);
                library_pane.category_changed.connect ((index) => {
                    library_destination = new string[] {"following", "likes", "history", "library", "cached"}[index];
                    var library_page = navigation.find_page ("library");
                    if (library_page != null) library_page.title = NavigationPane.destination_title (section, library_destination);
                    update_destination ();
                });
                library_pane.open_item.connect (show_item);
                library_pane.watch_state_requested.connect ((item, action) => { watch_state_requested (item, action); });
                library_pane.play_requested.connect ((item, enqueue) => { play_requested (item, enqueue); });
                library_pane.play_next_requested.connect ((item) => { play_next_requested (item); });
                library_pane.radio_requested.connect ((item) => { radio_requested (item); });
                library_pane.collection_action_requested.connect (activate_card_collection);
                library_pane.enqueue_collection_requested.connect ((items) => { enqueue_collection_requested (items); });
                library_pane.play_collection_requested.connect ((items, shuffle, origin) => { play_collection_requested (items, shuffle, origin); });
            }
            if (recommendations != null) {
                home = new HomePane (section, recommendations);
                home.watch_state_requested.connect ((item, action) => { watch_state_requested (item, action); });
                home.open_item.connect (activate_item);
                home.details_requested.connect (show_item);
                home.artist_search_requested.connect ((song) => { open_quick_pick_artist.begin (song); });
                home.unmap.connect (() => { quick_pick_artist_cancel?.cancel (); });
                home.play_requested.connect ((item, enqueue) => { play_requested (item, enqueue); });
                home.radio_requested.connect ((item) => { radio_requested (item); });
                home.configure_card.connect (configure_media_card);
                home.search_requested.connect (() => { search_focus_requested (); });
                home.play_collection_requested.connect ((items, shuffle) => { play_collection_requested (items, shuffle, null); });
                if (service != null) creator_follow_handler = service.creator_follow_changed.connect ((id, kind, followed) => {
                    if (!closing && kind == (section == "music" ? "artist" : "channel")) home.invalidate ();
                });
            }
            search_content.append (tools);
            search_notice = status_label (); search_content.append (search_notice);
            states = UiMotion.crossfade_stack ();
            states.hhomogeneous = false;
            states.vhomogeneous = false;
            states.vexpand = true;
            status = new Adw.StatusPage ();
            status.icon_name = section == "music" ? "audio-x-generic-symbolic" : "video-x-generic-symbolic";
            status.title = section == "music" ? _("Find Music") : _("Find a Video");
            status.description = _("Search YouTube without an account");
            retry = placeholder_button (_("Try Again"));
            retry.visible = false;
            retry.clicked.connect (() => { retry_search (); });
            status.child = retry;
            states.add_named (status, "status");
            var loading_scroll = new Gtk.ScrolledWindow ();
            loading_scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            loading_scroll.vexpand = true;
            loading_scroll.child = new MediaSkeletons (false, 6, section == "music");
            states.add_named (loading_scroll, "loading");
            search_results = browse_view (section == "music");
            results = search_results.add_section ();
            var scroll = search_results.scroll;
            var footer = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            more_results = new Gtk.Button.with_label (_("Try Again"));
            more_results.halign = Gtk.Align.CENTER;
            more_results.margin_bottom = 12;
            more_results.visible = false;
            more_results.clicked.connect (() => { retry_search (true); });
            footer.append (more_results);
            paging_spinner = new LoadingIndicator (_("Loading more…")); paging_spinner.halign = Gtk.Align.CENTER;
            paging_spinner.margin_bottom = 12; paging_spinner.visible = false; footer.append (paging_spinner);
            search_results.add_fixed (footer);
            scroll.map.connect (restore_search_scroll);
            search_pager = watch_pagination (scroll, () => {
                if (!closing && !restoring_search && search_scroll_offset == null && destination == "search" &&
                    states.visible_child_name == "results" && !searching && !more_results.visible && !refresh_retry.visible && continuation != null && pages < 100)
                    find.begin (true);
            });
            states.add_named (scroll, "results");
            search_content.append (states);
            search_page = new Adw.NavigationPage (search_content, _("Search"));
            search_page.tag = "search";
            search_host = search_page;
            if (home != null) {
                var home_page = new Adw.NavigationPage (home, _("Home"));
                home_page.tag = "home";
                navigation.add (home_page);
            }
            navigation.add (search_page);
            search.notify["text"].connect (() => {
                if (!restoring_search && searching && search.text.strip () != last_query) stop_search ();
            });
            map.connect (refresh_library_search);
            unmap.connect (() => { if (searching) stop_search (); });
            update_destination ();
        }

        private void update_destination () {
            var previous = destination;
            var page = navigation.visible_page;
            destination = page == null ? "home" : page.tag == "library" ? library_destination :
                is_search_page (page) ? "search" :
                page.tag == "home" ? "home" : "detail";
            if (previous == "search" && destination != "search" && searching) stop_search ();
            navigation_changed ();
            refresh_library_search ();
        }

        private void clear_scope_results () {
            last_query = "";
            last_local = local_scope;
            library_dirty = false;
            search_scroll_offset = null;
            continuation = null;
            pages = 0;
            search_cursors.remove_all ();
            search_result_ids.remove_all ();
            results.clear ();
            result_count = 0;
            filter.visible = more_results.visible = false;
            show_status (search.placeholder_text, "", false);
        }

        private void invalidate_library_search () {
            if (closing) return;
            foreach (var snapshot in search_history.get_values ())
                if (snapshot.local && snapshot.query != "") snapshot.library_dirty = true;
            if (!last_local || last_query == "") return;
            library_dirty = true;
            refresh_library_search ();
        }

        private void refresh_library_search () {
            if (!library_dirty || closing || searching || !last_local || !local_scope ||
                !get_mapped () || navigation.visible_page != search_host) return;
            // Reuse the submitted local query without submitting any draft text.
            find_request.begin (false, true);
        }

        private void retry_search (bool more = false) {
            // Retry the submitted request, including its filter and cursor.
            // Never send an unsubmitted edit to the provider.
            dismiss_search_entry ();
            find_request.begin (more, true);
        }

        private bool is_search_page (Adw.NavigationPage page) {
            return page == search_page || (page.tag != null && page.tag.has_prefix ("search-"));
        }

        private void move_search_content (Adw.NavigationPage page) {
            search_host.child = null;
            page.child = search_content;
            search_host = page;
        }

        public void set_contextual_search (bool requested) {
            contextual_search = requested;
        }

        private void show_search () {
            has_submitted_search = true;
            bool contextual = contextual_search;
            contextual_search = false;
            if (destination == "search" && !contextual) return;
            var stack = navigation.get_navigation_stack ();
            for (uint i = 0; i < stack.get_n_items (); i++) {
                if (stack.get_item (i) == search_page) {
                    save_search ();
                    var page = new Adw.NavigationPage (new Gtk.Box (Gtk.Orientation.VERTICAL, 0), _("Search"));
                    page.tag = "search-%u".printf (++contextual_page_serial);
                    move_search_content (page);
                    navigation.push (page);
                    return;
                }
            }
            navigation.push (search_page);
        }

        private void save_search () {
            if (searching) stop_search ();
            var snapshot = new SearchSnapshot ();
            snapshot.query = last_query;
            snapshot.local = last_local;
            snapshot.library_dirty = library_dirty;
            snapshot.filter = last_filter;
            snapshot.state = search_state;
            snapshot.items = results.copy_items ();
            snapshot.continuation = continuation;
            snapshot.cursors = search_cursors;
            snapshot.result_ids = search_result_ids;
            snapshot.pages = pages;
            snapshot.scroll_offset = search_results.scroll.vadjustment.value;
            snapshot.status_title = status.title;
            snapshot.status_description = status.description;
            snapshot.retry_visible = retry.visible;
            snapshot.notice = search_notice.label;
            snapshot.refresh_visible = refresh_retry.visible;
            snapshot.more_visible = more_results.visible;
            snapshot.more_label = more_results.label;
            search_history[search_host] = snapshot;
        }

        private void restore_search (Adw.NavigationPage page) {
            var snapshot = search_history[page];
            move_search_content (page);
            if (snapshot == null) return;
            stop_search ();
            search_history.remove (page);
            restoring_search = true;
            filter.selected = last_filter = snapshot.filter;
            last_local = snapshot.local;
            library_dirty = snapshot.library_dirty;
            if (scope != null) scope.selected = last_local ? 1 : 0;
            search.text = last_query = snapshot.query;
            if (search_suggestions != null) search_suggestions.hide ();
            filter.visible = !last_local && last_query != "";
            search_state = snapshot.state;
            status.title = snapshot.status_title;
            status.description = snapshot.status_description;
            retry.visible = snapshot.retry_visible;
            search_notice.label = snapshot.notice;
            refresh_retry.visible = snapshot.refresh_visible;
            more_results.visible = snapshot.more_visible;
            more_results.label = snapshot.more_label;
            continuation = snapshot.continuation;
            search_cursors = snapshot.cursors;
            search_result_ids = snapshot.result_ids;
            pages = snapshot.pages;
            results.replace (snapshot.items);
            result_count = results.count;
            states.visible_child_name = snapshot.state;
            search_scroll_offset = snapshot.scroll_offset;
            restore_search_scroll ();
            restoring_search = false;
            refresh_library_search ();
        }

        private void restore_search_scroll () {
            var scroll = search_results.scroll;
            if (search_scroll_offset == null || search_scroll_tick != 0 || !scroll.get_mapped ()) return;
            bool laid_out = false;
            search_scroll_tick = scroll.add_tick_callback (() => {
                if (!laid_out) { laid_out = true; return Source.CONTINUE; }
                if (scroll.get_mapped () && search_scroll_offset != null) {
                    search_results.restore_scroll_offset (search_scroll_offset);
                    search_scroll_offset = null;
                }
                search_scroll_tick = 0;
                return Source.REMOVE;
            });
        }

        internal double? capture_search_scroll () {
            return destination == "search" && search_results.scroll.get_mapped () ?
                (double?) search_results.scroll.vadjustment.value : null;
        }

        internal void restore_search_scroll_after_player (double offset) {
            search_scroll_offset = offset;
            restore_search_scroll ();
        }

        public void show_home () {
            if (home == null || closing) return;
            stop_search ();
            navigation.pop_to_tag ("home");
            home.focus_start ();
            home.reload.begin ();
        }

        private void stop_search () {
            if (search_cancel != null) search_cancel.cancel ();
            if (searching && search_state == "loading")
                show_status (_("Search Canceled"), _("Run the search again to see results"), true);
            generation++; searching = false; more_results.sensitive = true;
            paging_spinner.loading = search_loading.loading = false;
            search_notice.label = ""; refresh_retry.visible = false;
            states.update_state (Gtk.AccessibleState.BUSY, false, -1);
        }

        private void update_search_scope () {
            search_suggestions.library_only = local_scope;
            string label = local_scope ? _("Search Your Library") : section == "music" ? _("Search YouTube Music") : _("Search YouTube");
            search.placeholder_text = label;
            search.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
            filter.visible = !local_scope && last_query != "";
        }

        public void dismiss_search_entry () {
            restoring_search = true;
            if (scope != null) scope.selected = last_local ? 1 : 0;
            search.text = last_query;
            restoring_search = false;
            if (search_suggestions != null) search_suggestions.hide ();
        }

        public bool navigate_back () {
            if (!can_go_back) return false;
            if (destination == "search") stop_search ();
            return navigation.pop ();
        }

        public WatchDetails create_watch_details () {
            if (watch_details == null) watch_details = new WatchDetails (this, provider, service);
            return watch_details;
        }

        public void show_library () { show_library_category (3); }
        public void show_following () { show_library_category (0); }

        public void show_library_category (uint category) {
            if (library_pane == null || closing || category > 4 || (category == 4 && section != "music")) return;
            library_destination = new string[] {"following", "likes", "history", "library", "cached"}[category];
            var page = navigation.find_page ("library");
            if (page == null || navigation.visible_page != page) navigation.pop_to_tag (home != null ? "home" : "search");
            if (page == null) {
                page = new Adw.NavigationPage (library_pane, _("Library")); page.tag = "library";
                navigation.add (page);
            }
            page.title = NavigationPane.destination_title (section, library_destination);
            if (navigation.visible_page != page) navigation.push (page);
            library_pane.show_category (category);
            update_destination ();
        }

        public void activate_item (MediaItem item) {
            if (closing || item.unavailable) return;
            if (item.library_download_id != null) library_download_requested (item.library_download_id);
            else if (item.playable) play_requested (item, false);
            else show_item (item);
        }

        public async void find (bool more = false) {
            yield find_request (more);
        }

        private async void open_quick_pick_artist (MediaItem song) {
            string credit = song.byline.strip ();
            if (closing || credit == "") return;
            quick_pick_artist_cancel?.cancel ();
            var token = new Cancellable ();
            quick_pick_artist_cancel = token;
            MediaItem? match = null;
            string folded_credit = credit.casefold ();
            requests++;
            try {
                var options = new Json.Object ();
                options.set_int_member ("limit", 1);
                var response = yield provider.request_page ("music", "related", song.id, options, token);
                if (response.has_member ("metadata")) {
                    ResultValidator.validate (response, "related");
                    var seed = new MediaItem.from_json (response.get_object_member ("metadata"));
                    if (seed.id == song.id && seed.kind == "song" && seed.playable)
                        foreach (var artist in seed.creators) {
                            if (artist.title.strip ().casefold () != folded_credit ||
                                !Regex.match_simple ("^UC[A-Za-z0-9_-]{1,254}$", artist.id)) continue;
                            if (match != null && match.id != artist.id) { match = null; break; }
                            match = artist;
                        }
                }
            } catch (Error e) {
                if (!token.is_cancelled ()) PlaybackCoordinator.diagnostic (e);
            } finally {
                requests--;
                if (quick_pick_artist_cancel == token) quick_pick_artist_cancel = null;
            }
            if (closing || token.is_cancelled () || destination != "home" || !home.get_mapped ()) return;
            if (match != null) show_item (new MediaItem (match.id, "artist", match.title));
            else yield find_request (false, false, credit);
        }

        private async void find_request (bool more, bool explicit_retry = false, string? artist_credit = null,
                                         bool category_change = false) {
            if (closing) return;
            if (more && (searching || continuation == null || pages >= 100)) return;
            bool submitting = !more && !explicit_retry && !category_change;
            string query = artist_credit ?? (submitting ? search.text.strip () : last_query);
            uint requested_filter = artist_credit != null ? 1 : (more || explicit_retry ? last_filter : filter.selected);
            bool local = artist_credit == null && (more || explicit_retry ? last_local : local_scope);
            if (query == "") return;
            if (!more && search_suggestions != null) search_suggestions.hide ();
            if (artist_credit == null && !local && submitting && LinkTarget.looks_like_link (query)) {
                stop_search ();
                try {
                    var target = LinkTarget.parse (query);
                    search.text = last_query;
                    link_requested (target);
                } catch (LinkError e) {
                    show_search ();
                    last_query = query;
                    last_local = false;
                    search_requested ();
                    show_status (_("Could Not Open Link"), e.message, false);
                }
                return;
            }
            if (submitting) {
                show_search ();
                search_scroll_offset = null;
                if (artist_credit == null && !local && search_suggestions != null) search_suggestions.remember.begin (query);
            }
            if (search_cancel != null) search_cancel.cancel ();
            search_cancel = new Cancellable ();
            var token = search_cancel;
            uint64 serial = ++generation;
            requests++;
            searching = true;
            more_results.sensitive = false;
            bool refreshing = !more && result_count > 0 && search_state == "results" &&
                query == last_query && requested_filter == last_filter && local == last_local;
            search_notice.label = ""; refresh_retry.visible = false;
            paging_spinner.loading = more; search_loading.loading = !more;
            search_loading.text = refreshing ? _("Refreshing results…") : _("Searching…");
            states.update_state (Gtk.AccessibleState.BUSY, true, -1);
            if (!more) {
                search_state = refreshing ? "results" : "loading";
                states.visible_child_name = search_state;
                library_dirty = false;
                last_query = query; last_filter = requested_filter; last_local = local; more_results.visible = false;
                if (submitting) {
                    restoring_search = true;
                    if (artist_credit != null) {
                        if (scope != null) scope.selected = 0;
                        filter.selected = requested_filter;
                    }
                    search.text = query;
                    restoring_search = false;
                }
                if (search_suggestions != null) search_suggestions.hide ();
                filter.visible = !local;
                if (submitting) search_requested ();
            }
            try {
                string? next;
                MediaItem[] items;
                if (local) {
                    int offset = more ? int.parse (continuation) : 0;
                    bool has_more;
                    items = yield search_library (query, offset, token, out has_more);
                    if (refreshing && has_more && items.length < result_count) {
                        // Keep already loaded pages when membership changes.
                        var loaded = new GenericArray<MediaItem> ();
                        foreach (var item in items) loaded.add (item);
                        while (has_more && loaded.length < result_count) {
                            var page = yield search_library (query, (int) loaded.length, token, out has_more);
                            foreach (var item in page) loaded.add (item);
                        }
                        items = loaded.data;
                    }
                    next = has_more ? (offset + items.length).to_string () : null;
                } else {
                    var options = new Json.Object ();
                    string[] filters = section == "music" ?
                        new string[] {"songs", "artists", "albums", "playlists", "videos"} :
                        new string[] {"all", "video", "channel", "playlist"};
                    options.set_string_member ("filter", filters[requested_filter]);
                    if (more) options.set_string_member ("continuation", continuation);
                    string operation = section == "music" ? "music_search" : "video_search";
                    var response = explicit_retry
                        ? yield provider.retry_page (section, operation, query, options, token)
                        : yield provider.request_page (section, operation, query, options, token);
                    items = read_items (response.get_array_member ("items"));
                    next = response.get_null_member ("continuation") ? null : response.get_string_member ("continuation");
                }
                if (token.is_cancelled () || serial != generation) return;
                if (!more) {
                    search_cursors = new GenericSet<string> (str_hash, str_equal);
                    search_result_ids = new GenericSet<string> (str_hash, str_equal);
                }
                if (!local) {
                    var unique = new GenericArray<MediaItem> ();
                    foreach (var item in items) {
                        string kind = item.kind == "live" ? "video" : item.kind;
                        if (search_result_ids.add (kind + ":" + item.id)) unique.add (item);
                    }
                    items = unique.data;
                }
                search_results.prepare_width (get_width ());
                bool replaced = false;
                if (more) {
                    var position = search_results.capture_position ();
                    foreach (var item in items) results.append (item);
                    search_results.restore_position (position);
                } else {
                    double offset = search_results.scroll.vadjustment.value;
                    replaced = results.replace (items);
                    pages = local && items.length > 0 ? (items.length - 1) / 50 : 0;
                    if (replaced && refreshing && local) search_results.restore_scroll_offset (offset);
                }
                result_count = results.count;
                continuation = next != null && next != "" && search_cursors.add (next) ? next : null;
                pages++;
                // A page of duplicates can advance the cursor without changing the scroll bounds.
                if (items.length == 0 && continuation != null) search_pager.queue_check ();
                more_results.visible = false;
                if (result_count == 0 && continuation == null) show_status (_("No Results"), _("Try a different search"), false);
                else {
                    search_state = "results";
                    states.visible_child_name = "results";
                    if (replaced && !(refreshing && local)) search_results.reset_position ();
                }
            } catch (Error e) {
                if (!token.is_cancelled () && serial == generation) {
                    PlaybackCoordinator.diagnostic (e);
                    string description = local ? _("Could not search your library") : provider_error_description (e, provider, section);
                    if (more) {
                        search_notice.label = description;
                        more_results.label = _("Retry Loading Results"); more_results.visible = true;
                    } else if (refreshing) { search_notice.label = description; refresh_retry.visible = true; }
                    else show_status (error_title (e), description, true);
                }
            } finally {
                requests--;
                if (serial == generation) {
                    searching = false; more_results.sensitive = true;
                    paging_spinner.loading = search_loading.loading = false;
                    states.update_state (Gtk.AccessibleState.BUSY, false, -1);
                    refresh_library_search ();
                }
            }
        }

        private async MediaItem[] search_library (string query, int offset, Cancellable token, out bool more) throws Error {
            MediaItem[] found = {};
            bool has_more = false;
            yield service.library.run_read ((r) => {
                var hits = r.search.library_items (section, "all", query, 51, offset);
                has_more = hits.length > 50;
                for (int i = 0; i < int.min (hits.length, 50); i++) {
                    var hit = hits[i];
                    MediaItem item;
                    string[] labels = {};
                    foreach (string source in hit.sources.split (",")) {
                        switch (source) {
                            case "likes": labels += _("Likes"); break;
                            case "history": labels += _("History"); break;
                            case "playlists": labels += _("Playlists"); break;
                            case "playlist_tracks": labels += _("Playlist Entry"); break;
                            case "downloads": labels += _("Downloads"); break;
                        }
                    }
                    if (hit.sources == "playlists") {
                        var playlist = r.playlists.get_playlist (hit.id);
                        item = new MediaItem (playlist.id, "playlist", playlist.title);
                        item.local_playlist = true;
                    } else {
                        item = LibraryService.load_item (r, r.catalog.get_media (hit.id), section);
                        if (hit.sources == "downloads")
                            item.library_download_id = r.downloads.library_job_id (hit.id, section == "music" ? "audio" : "video") ?? "";
                    }
                    item.library_sources = string.joinv (" · ", labels);
                    found += item;
                }
            }, token, "library-search");
            more = has_more;
            return found;
        }

        private void show_status (string title, string description, bool can_retry) {
            status.title = title;
            status.description = description;
            retry.visible = can_retry;
            search_state = "status";
            states.visible_child_name = "status";
        }

        public void show_item (MediaItem item) { show_item_action (item, null); }

        public void activate_card_collection (MediaItem item, string action) {
            if (closing || playback_busy) return;
            if (item.local_playlist && library_pane != null) { library_pane.activate_saved_collection.begin (item, action); return; }
            show_item_action (item, action);
        }

        internal async string? find_saved_playlist (string id, Cancellable token) throws Error {
            if (closing) throw new IOError.CANCELLED ("Browse page is closing");
            requests++;
            try {
                string? saved_id = null;
                yield service.library.run_read ((r) => { saved_id = r.playlists.find_mirror (section, id)?.id; }, token);
                return saved_id;
            } finally { requests--; }
        }

        private void show_item_action (MediaItem item, string? pending_action) {
            if (closing) return;
            if (item.local_playlist && library_pane != null) { library_pane.open_playlist.begin (item.id); return; }
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            var state = new DetailHeader (item.kind in new string[] {"artist", "album", "playlist"});
            state.set_item (item);
            if (section == "video") state.bind_community (item, community);
            state.open_item.connect (show_item);
            var feed = new DetailFeed ();
            var actions = new Gtk.FlowBox ();
            actions.add_css_class ("detail-actions");
            actions.selection_mode = Gtk.SelectionMode.NONE;
            actions.min_children_per_line = 1; actions.max_children_per_line = 3;
            actions.column_spacing = actions.row_spacing = 8;
            actions.halign = Gtk.Align.START;
            if (item.playable) {
                var play = labeled_button (_("Play"), "media-playback-start-symbolic");
                play.add_css_class ("suggested-action");
                play.clicked.connect (() => { play_requested (item, false); });
                state.add_action (play);
                var add = labeled_button (_("Add to Queue"), "list-add-symbolic");
                add.clicked.connect (() => { play_requested (item, true); });
                state.add_action (add);
                if (section == "music" && item.kind == "song" && !item.live) {
                    var radio = labeled_button (_("Start Radio"), "radio-waves-symbolic");
                    radio.clicked.connect (() => { radio_requested (item); });
                    state.add_action (radio);
                }
            }
            if (item.kind == "album" || item.kind == "playlist" || item.kind == "artist") {
                var play = labeled_button (_("Play"), "media-playback-start-symbolic");
                play.add_css_class ("suggested-action");
                play.sensitive = false;
                feed.changed.connect (() => { play.sensitive = !feed.loading && !feed.activating && feed.playable.length > 0; });
                play.clicked.connect (() => { feed.collection_requested (false, false); });
                state.add_action (play);
                var shuffle = labeled_button (_("Shuffle"), "media-playlist-shuffle-symbolic");
                shuffle.sensitive = false;
                feed.changed.connect (() => { shuffle.sensitive = !feed.loading && !feed.activating && feed.playable.length > 0; });
                shuffle.clicked.connect (() => { feed.collection_requested (true, false); });
                state.add_action (shuffle);
                if (item.kind == "artist") {
                    var radio = labeled_button (_("Start Radio"), "radio-waves-symbolic");
                    radio.sensitive = false;
                    feed.changed.connect (() => { radio.sensitive = !feed.loading && !feed.activating && feed.playable.length > 0; });
                    radio.clicked.connect (() => { if (feed.playable.length > 0) radio_requested (feed.playable[0]); });
                    state.add_action (radio);
                } else {
                    var add = labeled_button (_("Add to Queue"), "list-add-symbolic");
                    add.sensitive = false;
                    feed.changed.connect (() => { add.sensitive = !feed.loading && !feed.activating && feed.playable.length > 0; });
                    add.clicked.connect (() => { feed.collection_requested (false, true); });
                    state.add_action (add);
                }
            }
            if (service != null) {
                if (item.playable) {
                    var like = new MediaLikeButton (service, item, section);
                    like.operation_started.connect (() => { requests++; });
                    like.operation_finished.connect (() => { requests--; });
                    like.message.connect ((text) => { message (text); });
                    actions.insert (like, -1);
                    var save = labeled_button (_("Add to Playlist…"), "list-add-symbolic");
                    save.clicked.connect (() => { library_pane.choose_playlist.begin (item); });
                    actions.insert (save, -1);
                    if (service.downloads != null && !item.live) {
                        var download = labeled_button (_("Download…"), "folder-download-symbolic");
                        download.clicked.connect (() => { new DownloadDialog (get_root () as Gtk.Window, service.downloads, item, section).present (); });
                        actions.insert (download, -1);
                    }
                } else if (item.kind == "channel" || item.kind == "artist") {
                    var follow = new CreatorFollowButton (service, item);
                    follow.operation_started.connect (() => { requests++; });
                    follow.operation_finished.connect (() => { requests--; });
                    state.add_action (follow);
                } else if (item.kind == "playlist") {
                    state.add_action (new PublicPlaylistButton (this, service, item));
                }
            }
            var reload = new Gtk.Button.with_label (_("Try Again"));
            reload.visible = false;
            actions.insert (reload, -1);
            for (var wrapper = actions.get_first_child (); wrapper != null; wrapper = wrapper.get_next_sibling ()) {
                var action = ((Gtk.FlowBoxChild) wrapper).get_child ();
                if (action != null) action.bind_property ("visible", wrapper, "visible", BindingFlags.SYNC_CREATE);
            }
            state.child = actions;
            feed.view = browse_view ();
            var detail = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            var focus_anchor = new ContentFocusAnchor (item.title);
            detail.append (focus_anchor);
            detail.append (state);
            feed.status = status_label (); detail.append (feed.status);
            var detail_loading = new LoadingIndicator (_("Loading details…"));
            actions.insert (detail_loading, -1);
            detail_loading.bind_property ("visible", detail_loading.get_parent (), "visible", BindingFlags.SYNC_CREATE);
            if (item.kind == "channel") {
                feed.channel = new ChannelControls ();
                detail.append (feed.channel);
            }
            var section_heading = section_label (item.kind == "artist" ? _("Popular Songs") : item.kind == "channel" ? _("Uploads") :
                item.kind == "album" || item.kind == "playlist" ? _("Tracks") : _("Suggestions"));
            feed.items_heading = section_heading;
            detail.append (section_heading);
            var placeholders = new MediaSkeletons (false, 6, section == "music");
            detail.append (placeholders);
            feed.view.add_fixed (detail);
            var entries = feed.view.add_section ();
            if (item.kind == "artist") {
                feed.more_songs = new Gtk.Button.with_label (_("Show More"));
                feed.more_songs.tooltip_text = _("Show More Songs");
                feed.more_songs.update_property (Gtk.AccessibleProperty.LABEL, _("Show More Songs"), -1);
                feed.more_songs.halign = Gtk.Align.START; feed.more_songs.margin_start = 24;
                feed.more_songs.visible = false;
                feed.more_songs.clicked.connect (() => {
                    if (feed.songs_playlist != null) show_item (new MediaItem (feed.songs_playlist, "playlist", _("Popular songs · %s").printf (item.title)));
                });
                feed.view.add_fixed (feed.more_songs);
                feed.releases_heading = section_label (_("Albums"));
                feed.releases_heading.visible = false;
                feed.view.add_fixed (feed.releases_heading);
                feed.releases = feed.view.add_section ();
                feed.singles_heading = section_label (_("Singles & EPs"));
                feed.singles_heading.visible = false;
                feed.view.add_fixed (feed.singles_heading);
                feed.singles = feed.view.add_section ();
                feed.similar_section = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
                feed.similar_section.visible = false; feed.view.add_fixed (feed.similar_section);
            }
            var scroll = feed.view.scroll;
            scroll.focusable = true;
            focus_anchor.watch_scroll (scroll);
            box.append (scroll);
            var page = new Adw.NavigationPage (box, item.title);
            detail_feeds[page] = feed;
            bool first_show = true;
            page.shown.connect (() => {
                if (!first_show || closing) return;
                first_show = false;
                // Navigation's default focus can scroll directly to Play and
                // hide the cover/title. Only a fresh push starts at the top;
                // returning with Back keeps the user's previous position.
                focus_exact (focus_anchor);
                scroll.vadjustment.value = scroll.vadjustment.lower;
            });
            navigation.push (page);
            string operation = item.kind == "artist" ? "artist" : item.kind == "album" ? "album" :
                item.kind == "channel" ? "channel" : item.kind == "playlist" ? (section == "music" ? "music_playlist" : "video_playlist") : "related";
            feed.collection_requested.connect ((shuffled, enqueue) => {
                activate_collection.begin (item, operation, state, entries, reload, feed, shuffled, enqueue);
            });
            if (feed.channel != null) feed.channel.changed.connect (() => {
                feed.generation++; feed.cancel.cancel ();
                reload_channel.begin (item, state, entries, reload, feed, feed.generation);
            });
            var paging_footer = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            var paging = new LoadingIndicator (_("Loading more…")); paging.halign = Gtk.Align.CENTER;
            paging.margin_bottom = 12; paging.visible = false; paging_footer.append (paging);
            feed.paging_status = status_label (); paging_footer.append (feed.paging_status);
            feed.paging_retry = new Gtk.Button.with_label (_("Try Again"));
            feed.paging_retry.halign = Gtk.Align.CENTER; feed.paging_retry.margin_bottom = 12;
            feed.paging_retry.visible = false; paging_footer.append (feed.paging_retry);
            feed.view.add_fixed (paging_footer);
            feed.changed.connect (() => {
                bool more = feed.continuation != null;
                detail_loading.loading = feed.loading && !more;
                paging.loading = feed.loading && more;
                placeholders.visible = feed.loading && feed.pages == 0 && entries.count == 0;
                detail.update_state (Gtk.AccessibleState.BUSY, feed.loading, -1);
            });
            watch_pagination (scroll, () => {
                if (!closing && navigation.visible_page == page && !feed.loading && !feed.activating && !reload.visible && !feed.paging_retry.visible &&
                    feed.continuation != null && feed.pages < 100)
                    load_detail.begin (item, operation, state, entries, reload, feed);
            }, page);
            reload.clicked.connect (() => { load_detail.begin (item, operation, state, entries, reload, feed, true); });
            feed.paging_retry.clicked.connect (() => { load_detail.begin (item, operation, state, entries, reload, feed, true); });
            load_detail.begin (item, operation, state, entries, reload, feed, false, (object, result) => {
                load_detail.end (result);
                if (pending_action == null || closing || !get_mapped () || playback_busy || feed.cancel.is_cancelled () ||
                    navigation.visible_page != page || reload.visible || feed.playable.length == 0) return;
                if (pending_action == "radio") radio_requested (feed.playable[0]);
                else feed.collection_requested (pending_action == "shuffle", pending_action == "enqueue");
            });
        }

        private async void reload_channel (MediaItem item, DetailHeader state, VirtualBrowseSection entries,
                                           Gtk.Button reload, DetailFeed feed, uint64 serial) {
            while (feed.loading && !closing) {
                Timeout.add (10, () => { reload_channel.callback (); return Source.REMOVE; }); yield;
            }
            if (closing || serial != feed.generation) return;
            feed.cancel = new Cancellable (); feed.continuation = null; feed.pages = 0;
            yield load_detail (item, "channel", state, entries, reload, feed);
        }

        private async void activate_collection (MediaItem item, string operation, DetailHeader state, VirtualBrowseSection entries,
                                                Gtk.Button reload, DetailFeed feed, bool shuffled, bool enqueue) {
            if (closing || playback_busy || feed.loading || feed.activating || feed.playable.length == 0) return;
            feed.activating = true; feed.changed ();
            try {
                // A collection action includes its remaining pages. Keep the
                // previous playback/queue intact if any page fails.
                while (!closing && !feed.cancel.is_cancelled () && feed.continuation != null && feed.pages < 100) {
                    yield load_detail (item, operation, state, entries, reload, feed);
                    if (reload.visible || feed.paging_retry.visible) return;
                }
                if (closing || playback_busy || feed.cancel.is_cancelled () || feed.continuation != null) return;
                if (item.kind != "artist" && (!feed.complete || !feed.safe ||
                    (feed.total_items >= 0 && feed.source_count != feed.total_items))) {
                    state.description = _("Some tracks are missing. Try loading the collection again before playing.");
                    reload.visible = true;
                    return;
                }
                if (enqueue) enqueue_collection_requested (feed.playable);
                else play_collection_requested (feed.playable, shuffled, item);
            } finally { feed.activating = false; feed.changed (); }
        }

        private async void load_detail (MediaItem item, string operation, DetailHeader state,
                                        VirtualBrowseSection entries, Gtk.Button reload, DetailFeed feed, bool explicit_retry = false) {
            if (closing || feed.loading) return;
            var token = feed.cancel;
            detail_cancels.append (token);
            feed.loading = true; feed.changed ();
            requests++;
            reload.visible = feed.paging_retry.visible = false;
            feed.status.label = feed.paging_status.label = "";
            bool replacing = feed.continuation == null;
            if (replacing) feed.playable = {};
            try {
                var options = new Json.Object ();
                if (feed.continuation != null) options.set_string_member ("continuation", feed.continuation);
                if (feed.channel != null) {
                    options.set_string_member ("channel_tab", feed.channel.selected_tab);
                    options.set_string_member ("channel_sort", feed.channel.selected_sort);
                }
                var response = explicit_retry
                    ? yield provider.retry_page (section, operation, item.id, options, token)
                    : yield provider.request_page (section, operation, item.id, options, token);
                if (token.is_cancelled ()) return;
                string? next = response.get_null_member ("continuation") ? null : response.get_string_member ("continuation");
                if (!replacing && next != null && feed.cursors.contains (next))
                    throw new HelperError.PROTOCOL ("Repeated collection continuation");
                if (replacing) {
                    entries.clear (); feed.playable = {};
                    feed.complete = false; feed.safe = true; feed.source_count = 0; feed.cursors.remove_all ();
                    if (feed.releases != null) feed.releases.clear ();
                    if (feed.singles != null) feed.singles.clear ();
                    if (feed.similar_section != null) {
                        while (feed.similar_section.get_first_child () != null) feed.similar_section.remove (feed.similar_section.get_first_child ());
                        feed.similar_section.visible = false;
                    }
                }
                if (response.has_member ("artwork_uri") && !response.get_null_member ("artwork_uri")) {
                    string uri = response.get_string_member ("artwork_uri");
                    if (MediaItem.valid_artwork_uri (uri)) { item.artwork_uri = uri; state.set_item (item); }
                }
                if (response.has_member ("title") && response.get_string_member ("title") != "") {
                    item.title = response.get_string_member ("title");
                    state.title = item.title;
                }
                if (response.has_member ("metadata")) {
                    var metadata = new MediaItem.from_json (response.get_object_member ("metadata"));
                    if (metadata.id == item.id && metadata.kind == item.kind) {
                        if (metadata.byline != "") { item.byline = metadata.byline; item.creators = metadata.creators; }
                        if (metadata.duration != null) item.duration = metadata.duration;
                        if (metadata.album != null) item.album = metadata.album;
                        if (metadata.published_text != null) item.published_text = metadata.published_text;
                    }
                }
                state.set_item (item);
                if (response.has_member ("description")) feed.description = response.get_string_member ("description");
                state.description = feed.description;
                if (response.has_member ("release_type")) {
                    string type = response.get_string_member ("release_type");
                    if (type == "single") feed.release_type = _("Single");
                    else if (type == "ep") feed.release_type = _("EP");
                }
                string summary = feed.release_type;
                if (item.published_text != null)
                    summary += (summary == "" ? "" : " · ") + item.published_text;
                if (response.has_member ("total_items")) feed.total_items = response.get_int_member ("total_items");
                if (feed.total_items >= 0) summary += (summary == "" ? "" : " · ") +
                    ngettext ("%u track", "%u tracks", (ulong) feed.total_items).printf ((uint) feed.total_items);
                if (item.duration != null) summary += (summary == "" ? "" : " · ") + MediaCard.duration_text (item.duration ?? 0);
                if (response.has_member ("monthly_listeners")) summary = _("%s monthly listeners").printf (response.get_string_member ("monthly_listeners"));
                if (feed.channel != null) {
                    feed.channel.update (response);
                    string channel_metadata = "";
                    foreach (string field in new string[] {"handle", "subscriber_count_text", "video_count_text"})
                        if (response.has_member (field)) channel_metadata += (channel_metadata == "" ? "" : " · ") + response.get_string_member (field);
                    if (channel_metadata != "") feed.channel_metadata = channel_metadata;
                    summary = feed.channel_metadata;
                    if (feed.items_heading != null) feed.items_heading.label = feed.channel.selected_tab == "playlists" ? _("Playlists") :
                        feed.channel.selected_tab == "live" ? _("Live") : _("Uploads");
                }
                state.metadata = summary;
                var position = replacing ? null : feed.view.capture_position ();
                foreach (var item_entry in read_items (response.get_array_member ("items"))) {
                    if (item.playable && item_entry.id == item.id) continue;
                    if (item_entry.playable) feed.playable += item_entry;
                    entries.append (item_entry);
                }
                if (feed.more_songs != null) {
                    feed.songs_playlist = response.has_member ("songs_playlist") ? response.get_string_member ("songs_playlist") : null;
                    feed.more_songs.visible = feed.songs_playlist != null;
                }
                if (response.has_member ("albums")) {
                    if (feed.releases != null) {
                        foreach (var release in read_items (response.get_array_member ("albums"))) feed.releases.append (release);
                        feed.releases_heading.visible = feed.releases.count > 0;
                    } else foreach (var release in read_items (response.get_array_member ("albums"))) entries.append (release);
                }
                if (feed.singles != null && response.has_member ("singles")) {
                    foreach (var single in read_items (response.get_array_member ("singles"))) feed.singles.append (single);
                    feed.singles_heading.visible = feed.singles.count > 0;
                }
                if (feed.similar_section != null && response.has_member ("related_artists") &&
                    response.get_array_member ("related_artists").get_length () > 0) {
                    var similar_heading = new PageHeading (_("Similar Artists"), "title-2");
                    similar_heading.add_css_class ("section-header");
                    var controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6); similar_heading.add_action (controls);
                    var similar = new CreatorCarousel (controls);
                    similar.activated.connect (show_item); similar.details_requested.connect (show_item);
                    foreach (var node in response.get_array_member ("related_artists").get_elements ())
                        configure_media_card (similar.add_item (new MediaItem.from_json (node.get_object ())));
                    feed.similar_section.append (similar_heading); feed.similar_section.append (similar);
                    feed.similar_section.visible = true;
                }
                feed.view.restore_position (position);
                feed.pages++;
                feed.continuation = next;
                if (next != null) feed.cursors[next] = true;
                feed.complete = next == null && response.get_boolean_member ("complete");
                feed.safe = feed.safe && (!response.has_member ("snapshot_safe") || response.get_boolean_member ("snapshot_safe"));
                feed.source_count += response.has_member ("source_count") ? response.get_int_member ("source_count") : response.get_array_member ("items").get_length ();
                reload.visible = false;
                reload.label = _("Try Again");
                if (item.kind == "playlist" && !response.get_boolean_member ("complete") && feed.continuation == null)
                    state.description = _("Some items are missing; the saved playlist is unchanged");
                if (item.kind == "artist" && feed.items_heading != null) feed.items_heading.visible = entries.count > 0;
                if (feed.description == "" && entries.count == 0 && (feed.releases == null || feed.releases.count == 0) &&
                    (feed.singles == null || feed.singles.count == 0) && (feed.similar_section == null || !feed.similar_section.visible))
                    state.description = _("No items available");
            } catch (Error e) {
                if (!token.is_cancelled ()) {
                    PlaybackCoordinator.diagnostic (e);
                    string description = provider_error_description (e, provider, section);
                    if (replacing) {
                        feed.status.label = description;
                        reload.label = _("Try Again");
                        reload.visible = true;
                    } else {
                        feed.paging_status.label = description;
                        feed.paging_retry.visible = true;
                    }
                }
            } finally { detail_cancels.remove (token); feed.loading = false; feed.changed (); requests--; }
        }

        private ScrollPager watch_pagination (Gtk.ScrolledWindow scroll, owned UiAction load_next, Adw.NavigationPage? page = null) {
            var pager = new ScrollPager (scroll, (owned) load_next, page);
            scroll_pagers.append (pager);
            return pager;
        }

        private void release_pager (Adw.NavigationPage page) {
            var feed = detail_feeds[page];
            if (feed != null) { feed.generation++; feed.cancel.cancel (); feed.loading = false; feed.changed (); feed.view.stop (); detail_feeds.remove (page); }
            ScrollPager? removed = null;
            foreach (var pager in scroll_pagers) if (pager.page == page) { removed = pager; break; }
            if (removed != null) { removed.stop (); scroll_pagers.remove (removed); }
        }

        private VirtualBrowseView browse_view (bool responsive_songs = false) {
            var view = new VirtualBrowseView (service == null ? null : service.library, section, responsive_songs);
            view.card_bound.connect ((card) => {
                var item = card.item;
                card.watch_state_requested.connect ((action) => { watch_state_requested (item, action); });
                card.activated.connect (() => { activate_item (item); });
                card.enqueue_requested.connect (() => { play_requested (item, true); });
                card.radio_requested.connect (() => { radio_requested (item); });
                card.details_requested.connect (() => { show_item (item); });
                card.creator_requested.connect (show_item);
                configure_media_card (card);
            });
            return view;
        }

        private static MediaItem[] read_items (Json.Array items) {
            MediaItem[] available = {};
            foreach (var node in items.get_elements ()) {
                var item = new MediaItem.from_json (node.get_object ());
                if (!item.unavailable) available += item;
            }
            return available;
        }

        public void configure_media_card (MediaCard card) {
            var item = card.item;
            card.play_next_requested.connect (() => { play_next_requested (item); });
            card.public_playlist_save_requested.connect ((item) => {
                if (library_pane != null) library_pane.save_mirror.begin (item);
            });
            card.collection_action_requested.connect (activate_card_collection);
            if (section == "video") card.bind_community (community);
            bind_property ("playback-busy", card, "playback-busy", BindingFlags.SYNC_CREATE);
            card.message.connect ((text) => { message (text); });
            if (service == null) return;
            card.bind_library_actions (service, section, () => {
                if (library_pane != null) library_pane.choose_playlist.begin (item);
            });
        }

        public static Gtk.Button labeled_button (string label, string icon) {
            var button = new Gtk.Button ();
            set_button_content (button, label, icon);
            return button;
        }

        public static Gtk.Button placeholder_button (string label, bool primary = false) {
            var button = new Gtk.Button.with_label (label);
            button.halign = Gtk.Align.CENTER;
            button.add_css_class ("pill");
            if (primary) button.add_css_class ("suggested-action");
            return button;
        }

        public static Gtk.MenuButton menu_button (string icon, string label) {
            var button = new Gtk.MenuButton ();
            button.icon_name = icon;
            button.tooltip_text = label;
            button.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
            return button;
        }

        public static void set_button_content (Gtk.Button button, string label, string icon) {
            var content = new Adw.ButtonContent (); content.label = label; content.icon_name = icon;
            button.child = content; button.tooltip_text = label;
            button.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
        }

        public void cancel () {
            search_loading.loading = paging_spinner.loading = false;
            states.update_state (Gtk.AccessibleState.BUSY, false, -1);
            if (downloads_handler != 0) { service.downloads.disconnect (downloads_handler); downloads_handler = 0; }
            if (history_handler != 0) { service.library.disconnect (history_handler); history_handler = 0; }
            if (playlist_handler != 0) { service.disconnect (playlist_handler); playlist_handler = 0; }
            if (media_like_handler != 0) { service.disconnect (media_like_handler); media_like_handler = 0; }
            if (creator_follow_handler != 0) { service.disconnect (creator_follow_handler); creator_follow_handler = 0; }
            foreach (var pager in scroll_pagers) pager.stop ();
            scroll_pagers = null;
            closing = true;
            if (search_scroll_tick != 0) {
                search_results.scroll.remove_tick_callback (search_scroll_tick);
                search_scroll_tick = 0;
            }
            search_history.remove_all ();
            if (search_suggestions != null) search_suggestions.stop ();
            search_results.stop ();
            foreach (var feed in detail_feeds.get_values ()) {
                feed.cancel.cancel (); feed.loading = false; feed.changed (); feed.view.stop ();
            }
            detail_feeds.remove_all ();
            if (search_cancel != null) search_cancel.cancel ();
            quick_pick_artist_cancel?.cancel ();
            foreach (var token in detail_cancels) token.cancel ();
            if (library_pane != null) library_pane.stop ();
            if (home != null) home.stop ();
            if (watch_details != null) watch_details.stop ();
        }

        public static void focus_exact (Gtk.Widget widget) {
            // Container grab_focus implementations can delegate to a descendant.
            // Root focus must stay on this top anchor rather than an action row.
            widget.grab_focus ();
            var root = widget.get_root ();
            if (root != null) root.set_focus (widget);
        }

        public static Gtk.ListBox list () {
            var widget = new Gtk.ListBox ();
            widget.selection_mode = Gtk.SelectionMode.NONE;
            widget.valign = Gtk.Align.START;
            widget.add_css_class ("boxed-list");
            widget.margin_start = widget.margin_end = 24;
            widget.margin_top = widget.margin_bottom = 12;
            return widget;
        }

        public static void clear (Gtk.ListBox widget) {
            while (widget.get_first_child () != null) widget.remove (widget.get_first_child ());
        }

        public static Gtk.Button icon_button (string icon, string label) {
            var button = new Gtk.Button.from_icon_name (icon);
            button.tooltip_text = label;
            button.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
            return button;
        }

        public static Gtk.Label section_label (string title) {
            var label = new Gtk.Label (title);
            label.xalign = 0; label.wrap = true; label.wrap_mode = Pango.WrapMode.WORD_CHAR;
            label.add_css_class ("title-2"); label.add_css_class ("section-header");
            return label;
        }

        public static Gtk.Label status_label () {
            var label = new Gtk.Label ("");
            label.xalign = 0;
            label.wrap = true;
            label.wrap_mode = Pango.WrapMode.WORD_CHAR;
            label.add_css_class ("dim-label");
            label.add_css_class ("page-status");
            label.visible = false;
            label.notify["label"].connect ((sender, property) => {
                var status = (Gtk.Label) sender;
                status.visible = status.label != "";
            });
            return label;
        }

        public static string error_title (Error e) {
            return (e is HelperError.NETWORK) ? _("Connection Failed") :
                (e is HelperError.UNAVAILABLE) ? _("Content Unavailable") : _("Could Not Load Content");
        }

        internal static string provider_error_description (Error e, Provider provider, string mode) {
            int64 remaining = provider.retry_available_at (mode) - get_monotonic_time ();
            if (e is HelperError.RATE_LIMITED && remaining > 0) {
                var available = new DateTime.now_local ().add (remaining);
                return _("The provider is limiting requests. Try again after %s.").printf (available.format ("%c"));
            }
            return error_description (e);
        }

        public static string error_description (Error e) {
            return (e is HelperError.NETWORK) ? _("Check your connection and try again") :
                (e is HelperError.UNAVAILABLE) ? _("The item may be private, removed, or require an account") :
                _("Try again shortly; check playback helpers in Preferences if the problem continues");
        }
    }
}
