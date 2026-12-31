namespace Anthology {
    // Horizontal lists and homogeneous boxes query width for the row height.
    // Keep creator names from unwrapping. For video thumbnails a wider card
    // increases the required height, so GtkBox cannot solve the inverse query.
    // Let the row choose the width and measure height at that width instead.
    private class HeightForWidthCardBin : Gtk.Widget {
        public MediaCard card;

        public HeightForWidthCardBin (MediaCard card) {
            this.card = card;
            card.set_parent (this);
        }

        public override Gtk.SizeRequestMode get_request_mode () { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            card.measure (orientation, orientation == Gtk.Orientation.HORIZONTAL ? -1 : for_size,
                out minimum, out natural, out minimum_baseline, out natural_baseline);
        }

        public override void size_allocate (int width, int height, int baseline) { card.allocate (width, height, baseline, null); }
        public override void snapshot (Gtk.Snapshot snapshot) { snapshot_child (card, snapshot); }
        public override void dispose () {
            if (card != null) { card.unparent (); card = null; }
            base.dispose ();
        }
    }

    public class LibraryResult : Object {
        public MediaItem item;
        public string subtitle;
        public Storage.Playlist? playlist;
        public Storage.Creator? creator;
        public Storage.Entry? entry;
        public int position;
        public int total;
        internal string? queue_display_signature;
        public signal void position_changed (int position, int total);

        public LibraryResult (MediaItem item, string subtitle = "") {
            this.item = item; this.subtitle = subtitle;
        }

        public string identity () {
            return entry != null ? "entry:" + entry.id : item.kind + ":" + item.id;
        }

        public bool same_content (LibraryResult other) {
            return identity () == other.identity () && subtitle == other.subtitle &&
                (queue_display_signature ?? item.display_signature ()) == (other.queue_display_signature ?? other.item.display_signature ()) &&
                item.duration == other.item.duration && item.view_count_text == other.item.view_count_text &&
                item.published_text == other.item.published_text &&
                (playlist == null) == (other.playlist == null) &&
                (playlist == null || playlist.revision == other.playlist.revision && playlist.title == other.playlist.title && playlist.refresh_state == other.playlist.refresh_state);
        }
    }

    internal class VirtualCardBindings : Object {
        private weak Gtk.Widget view;
        private Storage.Library? library;
        private string mode;
        private ulong activity_handler;
        private ulong map_handler;
        private ulong unmap_handler;
        private Gtk.EventControllerKey context_keys;
        private HashTable<MediaCard, bool> bound = new HashTable<MediaCard, bool> (direct_hash, direct_equal);
        private HashTable<MediaCard, bool> pending = new HashTable<MediaCard, bool> (direct_hash, direct_equal);
        private Cancellable? activity_cancel;
        private uint activity_idle;
        public uint count { get { return bound.size (); } }
        public signal void card_bound (MediaCard card);
        public GLib.List<unowned MediaCard> bound_cards () { return bound.get_keys (); }

        public VirtualCardBindings (Gtk.Widget view, Storage.Library? library, string mode) {
            this.view = view; this.library = library; this.mode = mode;
            context_keys = new Gtk.EventControllerKey ();
            context_keys.key_pressed.connect ((key, code, modifiers) => {
                if (!ContextMenu.is_context_key (key, modifiers)) return false;
                MediaCard? target = null;
                foreach (var card in bound.get_keys ()) {
                    if (!ContextMenu.is_list_focus (this.view, card)) continue;
                    // A multi-card row has no specific item until a card receives focus.
                    if (target != null) return false;
                    target = card;
                }
                return target != null && target.open_context_menu ();
            });
            view.add_controller (context_keys);
            map_handler = view.map.connect (() => {
                if (this.library == null) return;
                activity_cancel = new Cancellable ();
                activity_handler = this.library.activity_changed.connect ((id, section) => {
                    if (section != this.mode) return;
                    foreach (var card in bound.get_keys ()) if (id == "*" || card.item.id == id) queue_activity (card);
                });
                foreach (var card in bound.get_keys ()) queue_activity (card);
            });
            unmap_handler = view.unmap.connect (disconnect_activity);
        }

        public void add (MediaCard card) {
            bound[card] = true;
            queue_activity (card);
        }

        public void remove (MediaCard card) {
            pending.remove (card);
            bound.remove (card);
        }

        public void load_cards (BrowseRowWidget contents) {
            if (contents.populated) return;
            var row = contents.row;
            var box = contents.contents;
            foreach (var item in row.items) append_card (contents, row, item);
            if (box.homogeneous) {
                for (int i = row.items.length; i < row.columns; i++) {
                    var spacer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
                    spacer.hexpand = true; spacer.can_target = false; box.append (spacer);
                }
            }
            contents.append_handler = row.item_added.connect ((item) => {
                if (box.homogeneous) box.remove (box.get_last_child ());
                append_card (contents, row, item);
                if (box.homogeneous && row.items.length < row.columns) {
                    var child = box.get_last_child ();
                    var previous = box.get_first_child ();
                    while (previous != null && previous.get_next_sibling () is HeightForWidthCardBin) previous = previous.get_next_sibling ();
                    box.reorder_child_after (child, previous);
                }
            });
        }

        private void append_card (BrowseRowWidget contents, BrowseRow row, MediaItem item) {
            var card = new MediaCard (item, row.compact, item.library_sources, 0, row.video_row);
            if (row.video_row) card.set_video_thumbnail_width (contents.thumbnail_width);
            else if (row.compact) card.set_narrow_row (contents.narrow);
            card.hexpand = row.compact || !row.square;
            card_bound (card);
            if (contents.contents.homogeneous) contents.contents.append (new HeightForWidthCardBin (card));
            else if (!row.compact && row.square) contents.contents.append (new MediaCardTile (card));
            else contents.contents.append (card);
            add (card);
        }

        public void unload_cards (BrowseRowWidget contents) {
            if (contents.append_handler != 0) {
                contents.row.disconnect (contents.append_handler);
                contents.append_handler = 0;
            }
            var box = contents.contents;
            Gtk.Widget? child;
            while ((child = box.get_first_child ()) != null) {
                var card = (child is HeightForWidthCardBin) ? ((HeightForWidthCardBin) child).card :
                    (child is MediaCardTile) ? ((MediaCardTile) child).card : child as MediaCard;
                if (card != null) remove (card);
                box.remove (child);
            }
        }

        private void queue_activity (MediaCard card) {
            if (activity_cancel == null || (card.item.kind != "video" && card.item.kind != "live")) return;
            pending[card] = true;
            if (activity_idle != 0) return;
            // GTK can bind many rows in one pass. Read their states in one snapshot.
            activity_idle = Idle.add (() => {
                activity_idle = 0;
                refresh_activity.begin (activity_cancel);
                return Source.REMOVE;
            });
        }

        private async void refresh_activity (Cancellable cancel) {
            if (pending.size () == 0) return;
            var targets = pending;
            pending = new HashTable<MediaCard, bool> (direct_hash, direct_equal);
            var states = new HashTable<string, Storage.WatchState?> (str_hash, str_equal);
            foreach (var card in targets.get_keys ()) states[card.item.id] = null;
            try {
                yield library.run_read ((r) => {
                    foreach (string id in states.get_keys ()) states[id] = r.activity.watch_state (id, mode);
                }, cancel, "browse-watch-state");
                if (cancel.is_cancelled ()) return;
                foreach (var card in targets.get_keys ()) {
                    if (bound.contains (card)) card.set_watch_state (states[card.item.id]);
                }
            } catch (Error e) { if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e); }
        }

        private void disconnect_activity () {
            if (activity_handler != 0) library.disconnect (activity_handler);
            activity_handler = 0;
            if (activity_idle != 0) { Source.remove (activity_idle); activity_idle = 0; }
            if (activity_cancel != null) { activity_cancel.cancel (); activity_cancel = null; }
            pending.remove_all ();
        }

        public void stop () {
            if (map_handler != 0) view.disconnect (map_handler);
            if (unmap_handler != 0) view.disconnect (unmap_handler);
            map_handler = unmap_handler = 0;
            disconnect_activity ();
            view.remove_controller (context_keys);
            bound.remove_all ();
        }
    }

    // The view is the ScrolledWindow's direct child so GTK only binds the
    // visible rows and its small look-ahead. Models contain no GTK widgets.
    public class VirtualMediaView : Object {
        public Gtk.Widget widget { get; private set; }
        public ListStore model { get; private set; }
        public signal void card_bound (MediaCard card, LibraryResult result);
        public uint count { get { return model.get_n_items (); } }
        public uint bound_count { get { return cards.count; } }
        private VirtualCardBindings cards;
        private bool stopped;
        private Gtk.SizeGroup? creator_sizes;
        private bool compact;
        private bool horizontal;

        public VirtualMediaView (Storage.Library library, string mode, bool compact, bool horizontal = false) {
            this.compact = compact; this.horizontal = horizontal;
            if (horizontal) creator_sizes = new Gtk.SizeGroup (Gtk.SizeGroupMode.BOTH);
            model = new ListStore (typeof (LibraryResult));
            var selection = new Gtk.NoSelection (model);
            var factory = new Gtk.SignalListItemFactory ();
            factory.bind.connect (bind_card);
            factory.unbind.connect (unbind_card);
            if (compact || horizontal) {
                var list = new Gtk.ListView (selection, factory);
                if (horizontal) { list.orientation = Gtk.Orientation.HORIZONTAL; list.add_css_class ("library-creators"); }
                list.single_click_activate = false;
                list.add_css_class ("library-results"); widget = list;
            } else {
                var grid = new Gtk.GridView (selection, factory);
                grid.min_columns = 1; grid.max_columns = mode == "music" ? 20 : 5;
                grid.single_click_activate = false;
                grid.add_css_class ("library-results"); widget = grid;
            }
            widget.margin_start = widget.margin_end = 18;
            widget.margin_bottom = 12;
            cards = new VirtualCardBindings (widget, library, mode);
        }

        private void bind_card (Object object) {
            var list_item = (Gtk.ListItem) object;
            var result = (LibraryResult) list_item.item;
            var card = new MediaCard (result.item, compact, result.subtitle);
            card.margin_start = card.margin_end = compact ? 0 : 6;
            card.margin_top = card.margin_bottom = compact ? 2 : 8;
            if (horizontal) { card.width_request = 136; card.vexpand = false; }
            if (creator_sizes != null) creator_sizes.add_widget (card);
            list_item.selectable = list_item.activatable = false;
            card_bound (card, result);
            list_item.child = horizontal ? (Gtk.Widget) new HeightForWidthCardBin (card) :
                !compact && result.item.kind != "video" && result.item.kind != "live" ? (Gtk.Widget) new MediaCardTile (card) : card;
            cards.add (card);
        }

        private void unbind_card (Object object) {
            var list_item = (Gtk.ListItem) object;
            var card = (list_item.child is HeightForWidthCardBin) ? ((HeightForWidthCardBin) list_item.child).card :
                (list_item.child is MediaCardTile) ? ((MediaCardTile) list_item.child).card : list_item.child as MediaCard;
            if (card != null) {
                cards.remove (card);
                if (creator_sizes != null) creator_sizes.remove_widget (card);
            }
            list_item.child = null;
        }

        public void refresh_playlist_covers () {
            foreach (var card in cards.bound_cards ()) card.refresh_playlist_cover ();
        }

        public void append (LibraryResult result) { model.append (result); }
        // Keep unchanged model objects in place: GTK can retain their row widgets,
        // focused controls, and viewport while background data is reconciled.
        public void reconcile (LibraryResult[] desired) {
            reconcile_model (model, desired);
        }
        public static void reconcile_model (ListStore model, LibraryResult[] desired) {
            var wanted = new HashTable<string, bool> (str_hash, str_equal);
            foreach (var result in desired) wanted[result.identity ()] = true;
            // Remove obsolete rows before matching positions. Removing an early
            // row then shifts later rows without unbinding all of their widgets.
            for (int i = (int) model.get_n_items () - 1; i >= 0; i--) {
                var current = (LibraryResult) model.get_item ((uint) i);
                if (!wanted.contains (current.identity ())) model.remove ((uint) i);
            }
            for (uint i = 0; i < desired.length; i++) {
                var current = model.get_item (i) as LibraryResult;
                if (current != null && current.same_content (desired[i])) {
                    update_position (current, desired[i]); continue;
                }
                uint found = model.get_n_items ();
                for (uint j = i; j < model.get_n_items (); j++) {
                    var candidate = (LibraryResult) model.get_item (j);
                    if (candidate.identity () == desired[i].identity ()) { found = j; break; }
                }
                if (found < model.get_n_items ()) {
                    var previous = (LibraryResult) model.get_item (found);
                    model.remove (found);
                    if (previous.same_content (desired[i])) { update_position (previous, desired[i]); model.insert (i, previous); }
                    else model.insert (i, desired[i]);
                } else model.insert (i, desired[i]);
            }
            while (model.get_n_items () > desired.length) model.remove (model.get_n_items () - 1);
        }
        internal static void update_position (LibraryResult current, LibraryResult desired) {
            if (current.position == desired.position && current.total == desired.total) return;
            current.position = desired.position; current.total = desired.total; current.position_changed (current.position, current.total);
        }
        public void clear () { model.remove_all (); }
        public void stop () {
            if (stopped) return;
            stopped = true;
            model.remove_all ();
            cards.stop ();
            creator_sizes = null;
            if (widget is Gtk.ListView) { ((Gtk.ListView) widget).factory = null; ((Gtk.ListView) widget).model = null; }
            else { ((Gtk.GridView) widget).factory = null; ((Gtk.GridView) widget).model = null; }
        }

        public override void dispose () {
            stop ();
            base.dispose ();
        }
    }
}

namespace Anthology {
    internal class BrowseRow : Object {
        public Gtk.Widget? fixed_widget;
        public string? heading;
        public bool compact;
        public bool square;
        public bool video_row;
        public int columns;
        public GenericArray<MediaItem> items = new GenericArray<MediaItem> ();
        public signal void item_added (MediaItem item);

        public void append (MediaItem item) {
            items.add (item);
            item_added (item);
        }
    }

    internal class BrowseRowWidget : Gtk.Widget {
        public BrowseRow row;
        public Gtk.Box contents;
        public ulong append_handler;
        public int thumbnail_width = 144;
        public bool populated { get { return contents.get_first_child () != null; } }
        private int estimated_height;
        private int viewport_width;
        public bool narrow { get { return viewport_width > 0 && viewport_width <= 550; } }
        private bool allocated;
        public signal void first_layout ();

        public BrowseRowWidget (BrowseRow row, int width) {
            this.row = row;
            contents = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            contents.homogeneous = !row.compact && !row.square;
            contents.set_parent (this);
            margin_start = margin_end = 18;
            margin_top = margin_bottom = row.compact ? 2 : 8;
            overflow = Gtk.Overflow.HIDDEN;
            set_viewport_width (width);
        }

        public void set_viewport_width (int width) {
            bool was_narrow = narrow;
            viewport_width = width;
            if (row.compact && !row.video_row && was_narrow != narrow) {
                var card = contents.get_first_child () as MediaCard;
                if (card != null) card.set_narrow_row (narrow);
            }
            int cell = (width - 36 - 12 * (row.columns - 1)) / row.columns;
            string kind = row.items[0].kind;
            bool creator = kind == "channel" || kind == "artist";
            estimated_height = row.video_row ? (thumbnail_width * 9 / 16 + 10) : row.compact ? 61 :
                creator ? 172 : row.square ? 273 : int.max (160, cell - 24) * 9 / 16 + 91;
            queue_resize ();
        }

        public void set_thumbnail_width (int width) {
            if (!row.video_row || width == thumbnail_width) return;
            thumbnail_width = width;
            set_viewport_width (viewport_width);
            var card = contents.get_first_child () as MediaCard;
            if (card != null) card.set_video_thumbnail_width (width);
        }

        public override Gtk.SizeRequestMode get_request_mode () { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            if (orientation == Gtk.Orientation.VERTICAL && for_size >= 0 && populated && viewport_width > 0) {
                int min_width, ignored_natural, ignored_minimum_baseline, ignored_natural_baseline;
                contents.measure (Gtk.Orientation.HORIZONTAL, -1, out min_width, out ignored_natural,
                    out ignored_minimum_baseline, out ignored_natural_baseline);
                for_size = for_size.clamp (min_width, int.max (min_width, viewport_width));
            }
            contents.measure (orientation, for_size, out minimum, out natural, out minimum_baseline, out natural_baseline);
            if (orientation == Gtk.Orientation.HORIZONTAL) {
                // Existing columns may be wider than the window during a
                // resize. Let the viewport shrink so the model can reflow.
                minimum = int.min (minimum, 224);
            } else {
                minimum = int.max (minimum, estimated_height);
                natural = int.max (natural, estimated_height);
            }
            minimum_baseline = natural_baseline = -1;
        }

        public override void size_allocate (int width, int height, int baseline) {
            int minimum, natural, minimum_baseline, natural_baseline;
            contents.measure (Gtk.Orientation.HORIZONTAL, -1, out minimum, out natural, out minimum_baseline, out natural_baseline);
            contents.allocate (int.max (width, minimum), height, baseline, null);
            if (!allocated && width > 0 && height > 0) {
                allocated = true;
                first_layout ();
            }
        }

        public override void snapshot (Gtk.Snapshot snapshot) { snapshot_child (contents, snapshot); }

        public override void dispose () {
            if (contents != null) { contents.unparent (); contents = null; }
            base.dispose ();
        }
    }

    private class BrowseGroup : Object {
        public string kind;
        public ListStore rows = new ListStore (typeof (BrowseRow));
        public GenericArray<MediaItem> items = new GenericArray<MediaItem> ();
        public BrowseRow? last;
        public bool heading;
        public int columns;
        public bool compact { get; private set; }
        private bool responsive_songs;
        private bool library_results;

        private bool compact_at (int width) {
            return (kind == "song" && !responsive_songs) || (width <= 550 && (kind == "song" || library_results));
        }

        public BrowseGroup (string kind, int width, bool responsive_songs, bool library_results) {
            this.kind = kind; this.responsive_songs = responsive_songs; this.library_results = library_results;
            compact = compact_at (width);
            columns = compact ? 1 : columns_for (kind, width);
        }

        public void show_heading () {
            heading = true;
            var row = new BrowseRow ();
            row.heading = title_for (kind);
            rows.insert (0, row);
        }

        public static string title_for (string kind) {
            switch (kind) {
                case "video": return _("Videos");
                case "song": return _("Songs");
                case "channel": return _("Channels");
                case "artist": return _("Artists");
                case "album": return _("Albums");
                default: return _("Playlists");
            }
        }

        private void pack (MediaItem item) {
            if (last != null && last.items.length < last.columns) {
                last.append (item);
                return;
            }
            last = new BrowseRow ();
            last.compact = compact; last.square = kind != "video";
            last.columns = compact ? 1 : columns;
            last.append (item); rows.append (last);
        }

        public void append (MediaItem item) {
            items.add (item);
            pack (item);
        }

        public bool needs_resize (int width) {
            return compact != compact_at (width) || (!compact && columns != columns_for (kind, width));
        }

        public void resize (int width) {
            if (!needs_resize (width)) return;
            compact = compact_at (width);
            columns = compact ? 1 : columns_for (kind, width);
            var packed = new GenericArray<BrowseRow> ();
            last = null;
            foreach (var item in items) {
                if (last == null || last.items.length >= columns) {
                    last = new BrowseRow ();
                    last.compact = compact; last.square = kind != "video"; last.columns = columns;
                    packed.add (last);
                }
                last.append (item);
            }
            rows.splice (heading ? 1 : 0, rows.get_n_items () - (heading ? 1 : 0), packed.data);
        }

        public static int columns_for (string kind, int width) {
            return kind == "video" ? ((width - 24) / 228).clamp (1, 5) : (width / 236).clamp (1, 20);
        }
    }

    internal class VirtualBrowseSection : Object {
        public ListStore stores = new ListStore (typeof (ListStore));
        private GenericArray<BrowseGroup> groups = new GenericArray<BrowseGroup> ();
        private HashTable<string, BrowseGroup> by_kind = new HashTable<string, BrowseGroup> (str_hash, str_equal);
        private GenericArray<MediaItem> items = new GenericArray<MediaItem> ();
        private int width;
        public uint count { get; private set; }

        private bool responsive_songs;

        public VirtualBrowseSection (int width, bool responsive_songs) {
            this.width = width; this.responsive_songs = responsive_songs;
        }

        public void append (MediaItem item) {
            string kind = item.kind == "live" ? "video" : item.kind;
            var group = by_kind[kind];
            if (group == null) {
                group = new BrowseGroup (kind, width, responsive_songs, item.library_sources != "");
                by_kind[kind] = group; groups.add (group); stores.append (group.rows);
                if (groups.length == 2) groups[0].show_heading ();
                if (groups.length > 1) group.show_heading ();
            }
            group.append (item); items.add (item); count++;
        }

        public MediaItem[] copy_items () {
            var snapshot = new MediaItem[items.length];
            for (uint i = 0; i < items.length; i++) snapshot[i] = items[i];
            return snapshot;
        }

        public bool replace (MediaItem[] next) {
            if (next.length == count) {
                bool matches = true;
                for (int i = 0; i < next.length && matches; i++) {
                    var previous = items[i];
                    matches = previous.display_signature () == next[i].display_signature () &&
                        previous.duration == next[i].duration && previous.view_count_text == next[i].view_count_text &&
                        previous.published_text == next[i].published_text &&
                        previous.library_sources == next[i].library_sources &&
                        previous.library_download_id == next[i].library_download_id;
                }
                if (matches) return false;
            }
            clear ();
            foreach (var item in next) append (item);
            return true;
        }

        public bool needs_resize (int width) {
            foreach (var group in groups) if (group.needs_resize (width)) return true;
            return false;
        }

        public void resize (int width) {
            this.width = width;
            foreach (var group in groups) group.resize (width);
        }

        public void clear () {
            stores.remove_all (); groups = new GenericArray<BrowseGroup> ();
            items = new GenericArray<MediaItem> (); by_kind.remove_all (); count = 0;
        }
    }

    internal class BrowsePosition : Object {
        public MediaItem item;
        public float y;
        public int[] focus_path = {};
        public Gtk.Widget? old_focus;

        public BrowsePosition (MediaItem item, float y) { this.item = item; this.y = y; }
    }

    internal class VirtualBrowseView : Object {
        public Gtk.ScrolledWindow scroll { get; private set; }
        public signal void card_bound (MediaCard card);
        private Gtk.ListView view;
        private Gtk.FlattenListModel model;
        private ListStore sections = new ListStore (typeof (ListModel));
        private GenericArray<VirtualBrowseSection> media_sections = new GenericArray<VirtualBrowseSection> ();
        private VirtualCardBindings cards;
        private HashTable<BrowseRowWidget, bool> bound_rows = new HashTable<BrowseRowWidget, bool> (direct_hash, direct_equal);
        private uint visible_tick;
        private uint restore_tick;
        private uint resize_idle;
        private bool reset_on_map;
        private int width = 480;
        private bool responsive_songs;
        private bool stopped;

        public VirtualBrowseView (Storage.Library? library, string mode, bool responsive_songs = false) {
            this.responsive_songs = responsive_songs;
            model = new Gtk.FlattenListModel (sections);
            var factory = new Gtk.SignalListItemFactory ();
            factory.bind.connect (bind_row);
            factory.unbind.connect (unbind_row);
            view = new Gtk.ListView (new Gtk.NoSelection (model), factory);
            view.add_css_class ("browse-results");
            cards = new VirtualCardBindings (view, library, mode);
            cards.card_bound.connect ((card) => { card_bound (card); });
            scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER; scroll.vexpand = true;
            scroll.child = view;
            scroll.hadjustment.changed.connect (queue_resize);
            scroll.vadjustment.value_changed.connect (queue_visible);
            scroll.vadjustment.changed.connect (queue_visible);
            scroll.map.connect (queue_resize);
            view.map.connect (() => {
                if (reset_on_map) reset_position ();
                queue_visible ();
            });
            scroll.unmap.connect (cancel_restore);
            var user_scroll = new Gtk.EventControllerScroll (Gtk.EventControllerScrollFlags.VERTICAL);
            user_scroll.scroll.connect (() => { cancel_restore (); return false; });
            scroll.add_controller (user_scroll);
            var user_keys = new Gtk.EventControllerKey ();
            user_keys.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            user_keys.key_pressed.connect (() => { cancel_restore (); return false; });
            scroll.add_controller (user_keys);
        }

        public VirtualBrowseSection add_section () {
            var section = new VirtualBrowseSection (width, responsive_songs);
            media_sections.add (section);
            sections.append (new Gtk.FlattenListModel (section.stores));
            return section;
        }

        public void add_fixed (Gtk.Widget widget) {
            var row = new BrowseRow (); row.fixed_widget = widget;
            var store = new ListStore (typeof (BrowseRow)); store.append (row); sections.append (store);
        }

        public void prepare_width (int available) {
            if (available <= 0 || available == width) return;
            BrowsePosition? position = null;
            foreach (var section in media_sections) if (section.needs_resize (available)) {
                position = capture_position ();
                break;
            }
            width = available;
            foreach (var section in media_sections) section.resize (width);
            foreach (var row in bound_rows.get_keys ()) row.set_viewport_width (width);
            queue_visible ();
            restore_position (position);
        }

        public BrowsePosition? capture_position () {
            var root = view.get_root ();
            if (root == null || !view.get_mapped () || scroll.vadjustment.value <= 0 && root.get_focus () == null) return null;
            var focus = root.get_focus ();
            BrowsePosition? first = null;
            float left = float.MAX;
            foreach (var card in cards.bound_cards ()) {
                Graphene.Rect bounds = Graphene.Rect ();
                if (!card.get_mapped () || !card.compute_bounds (view, out bounds) ||
                    bounds.origin.y + bounds.size.height <= 0 || bounds.origin.y >= view.get_height ()) continue;
                if (focus != null && focus.is_ancestor (card)) {
                    var position = new BrowsePosition (card.item, bounds.origin.y);
                    position.old_focus = focus;
                    for (var child = focus; child != card; child = child.get_parent ()) {
                        int offset = 0;
                        for (var sibling = child.get_prev_sibling (); sibling != null; sibling = sibling.get_prev_sibling ()) offset++;
                        position.focus_path += offset;
                    }
                    return position;
                }
                if (first == null || bounds.origin.y < first.y || bounds.origin.y == first.y && bounds.origin.x < left) {
                    first = new BrowsePosition (card.item, bounds.origin.y);
                    left = bounds.origin.x;
                }
            }
            // Leave the heading visible when the viewport is at the start.
            return scroll.vadjustment.value > 0 ? first : null;
        }

        private void cancel_restore () {
            if (restore_tick != 0) { view.remove_tick_callback (restore_tick); restore_tick = 0; }
        }

        internal void restore_scroll_offset (double offset) {
            cancel_restore ();
            var adjustment = scroll.vadjustment;
            double target = offset.clamp (adjustment.lower,
                double.max (adjustment.lower, adjustment.upper - adjustment.page_size));
            if (adjustment.value == target) return;
            // GtkListView retains the anchor alignment from the outgoing
            // layout. Start the absolute seek at the leading edge instead of
            // deriving a new anchor from a row partway down the old viewport.
            // Both operations happen before allocation, without moving focus.
            if (model.get_n_items () > 0) view.scroll_to (0, Gtk.ListScrollFlags.NONE, null);
            adjustment.value = target;
        }

        public void reset_position () {
            cancel_restore ();
            var adjustment = scroll.vadjustment;
            adjustment.value = adjustment.lower;
            reset_on_map = !view.get_mapped ();
            if (reset_on_map || model.get_n_items () == 0) return;
            view.scroll_to (0, Gtk.ListScrollFlags.NONE, null);
            // The list can still apply the previous model's anchor during
            // allocation. Set the replacement snapshot's position afterward.
            bool laid_out = false;
            restore_tick = view.add_tick_callback (() => {
                if (!laid_out) { laid_out = true; return Source.CONTINUE; }
                adjustment.value = adjustment.lower;
                restore_tick = 0;
                return Source.REMOVE;
            });
        }

        public void restore_position (BrowsePosition? position) {
            if (position == null) return;
            cancel_restore ();
            int frames = 0;
            restore_tick = view.add_tick_callback (() => {
                var root = view.get_root ();
                if (root == null || !view.get_mapped ()) { restore_tick = 0; return Source.REMOVE; }
                if (frames++ == 0) return Source.CONTINUE;
                MediaCard? bound_card = null;
                foreach (var card in cards.bound_cards ()) if (card.item == position.item) { bound_card = card; break; }
                if (bound_card == null && frames == 2) {
                    for (uint index = 0; index < model.get_n_items (); index++) {
                        var row = (BrowseRow) model.get_item (index);
                        if (row.items.find (position.item)) {
                            view.scroll_to (index, Gtk.ListScrollFlags.NONE, null);
                            break;
                        }
                    }
                }
                Graphene.Rect bounds = Graphene.Rect ();
                if (bound_card != null && bound_card.compute_bounds (view, out bounds) && bounds.size.height > 0) {
                    var adjustment = scroll.vadjustment;
                    adjustment.value = (adjustment.value + bounds.origin.y - position.y).clamp (0,
                        double.max (0, adjustment.upper - adjustment.page_size));
                    if (position.old_focus != null && root.get_focus () != position.old_focus) {
                        Gtk.Widget? focus = bound_card;
                        for (int index = position.focus_path.length - 1; focus != null && index >= 0; index--) {
                            focus = focus.get_first_child ();
                            for (int sibling = 0; focus != null && sibling < position.focus_path[index]; sibling++)
                                focus = focus.get_next_sibling ();
                        }
                        if (focus != null) focus.grab_focus ();
                    }
                } else if (frames < 6) return Source.CONTINUE;
                restore_tick = 0; return Source.REMOVE;
            });
        }

        private void queue_resize () {
            if (!stopped && resize_idle == 0) resize_idle = Idle.add (() => {
                resize_idle = 0;
                prepare_width (scroll.get_width ());
                return Source.REMOVE;
            });
        }

        private void queue_visible () {
            if (stopped || visible_tick != 0 || !view.get_mapped ()) return;
            bool relayout = false;
            visible_tick = view.add_tick_callback (() => {
                refresh_viewport ();
                if (!relayout) {
                    relayout = true;
                    return Source.CONTINUE;
                }
                visible_tick = 0;
                return Source.REMOVE;
            });
        }

        private void refresh_viewport () {
            int height = view.get_height ();
            if (height <= 0) return;
            var root = view.get_root ();
            var focus = root == null ? null : root.get_focus ();
            foreach (var contents in bound_rows.get_keys ()) {
                Graphene.Rect bounds = Graphene.Rect ();
                if (!contents.get_mapped () || !contents.compute_bounds (view, out bounds)) continue;
                bool near_view = bounds.size.height > 0 && bounds.origin.y < 2 * height && bounds.origin.y + bounds.size.height > -height;
                bool focused = focus != null && (focus.is_ancestor (contents) || focus == contents.get_parent ());
                if (near_view || focused) cards.load_cards (contents);
                else cards.unload_cards (contents);
            }
        }

        private void bind_row (Object object) {
            var list_item = (Gtk.ListItem) object;
            var row = (BrowseRow) list_item.item;
            list_item.selectable = list_item.activatable = false;
            if (row.fixed_widget != null) {
                list_item.child = row.fixed_widget;
                return;
            }
            if (row.heading != null) {
                var label = BrowsePane.section_label (row.heading);
                label.add_css_class ("title-3");
                list_item.child = label;
                return;
            }
            var contents = new BrowseRowWidget (row, width);
            contents.first_layout.connect (queue_visible);
            list_item.child = contents;
            bound_rows[contents] = true;
            queue_visible ();
        }

        private void unbind_row (Object object) {
            var list_item = (Gtk.ListItem) object;
            var contents = list_item.child as BrowseRowWidget;
            if (contents != null) {
                cards.unload_cards (contents);
                bound_rows.remove (contents);
            }
            list_item.child = null;
        }

        public void stop () {
            if (stopped) return;
            stopped = true;
            if (resize_idle != 0) { Source.remove (resize_idle); resize_idle = 0; }
            if (visible_tick != 0) { view.remove_tick_callback (visible_tick); visible_tick = 0; }
            cancel_restore ();
            view.model = null; view.factory = null;
            cards.stop ();
            sections.remove_all ();
        }
    }
}

namespace Anthology {
    // The adaptive watch page shares one scroll adjustment between playback
    // details and suggestions. Keep lightweight row extents in that viewport
    // and build the same cards near its visible range.
    internal class VirtualRelatedView : Gtk.Box {
        private VirtualCardBindings cards;
        private HashTable<string, BrowseRowWidget> rows = new HashTable<string, BrowseRowWidget> (str_hash, str_equal);
        private HashTable<string, Gtk.Box> groups = new HashTable<string, Gtk.Box> (str_hash, str_equal);
        private string? hidden_id;
        private int thumbnail_width = 144;
        private weak Gtk.ScrolledWindow? scroll;
        private ulong value_handler;
        private ulong size_handler;
        private uint visible_tick;
        public uint count { get { return rows.size (); } }
        public uint visible_count { get { return count - (hidden_id != null && rows.contains (hidden_id) ? 1 : 0); } }
        public signal void card_bound (MediaCard card);

        public VirtualRelatedView (Storage.Library? library, string mode) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 20);
            margin_start = margin_end = 24;
            margin_bottom = 12;
            cards = new VirtualCardBindings (this, library, mode);
            cards.card_bound.connect ((card) => { card_bound (card); });
            map.connect (attach_scroll);
            unmap.connect (detach_scroll);
        }

        private Gtk.Box group_for (string kind) {
            var group = groups[kind];
            if (group != null) return group;
            group = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            var label = new Gtk.Label (BrowseGroup.title_for (kind));
            label.xalign = 0; label.add_css_class ("title-3"); label.visible = groups.size () > 0;
            group.append (label); append (group);
            groups[kind] = group;
            if (groups.size () == 2) get_first_child ().get_first_child ().visible = true;
            return group;
        }

        public void append_item (MediaItem item) {
            if (rows.contains (item.id)) return;
            string kind = item.kind == "live" ? "video" : item.kind;
            var row = new BrowseRow ();
            row.columns = 1; row.video_row = kind == "video";
            row.compact = row.video_row || kind == "song";
            row.square = kind != "video";
            row.append (item);
            // This box measures rows at the current column width during each resize.
            var contents = new BrowseRowWidget (row, -1);
            contents.first_layout.connect (queue_visible);
            contents.margin_top = contents.margin_bottom = contents.margin_start = contents.margin_end = 0;
            contents.set_thumbnail_width (thumbnail_width);
            contents.visible = item.id != hidden_id;
            rows[item.id] = contents;
            group_for (kind).append (contents);
            queue_visible ();
        }

        public void hide_item (string? id) {
            if (id == hidden_id) return;
            if (hidden_id != null && rows[hidden_id] != null) rows[hidden_id].visible = true;
            hidden_id = id;
            if (id != null && rows[id] != null) rows[id].visible = false;
            queue_visible ();
        }

        public void set_thumbnail_width (int width) {
            if (width == thumbnail_width) return;
            thumbnail_width = width;
            foreach (var row in rows.get_values ()) row.set_thumbnail_width (width);
            queue_visible ();
        }

        private void attach_scroll () {
            for (var parent = get_parent (); parent != null; parent = parent.get_parent ()) {
                if (!(parent is Gtk.ScrolledWindow)) continue;
                scroll = (Gtk.ScrolledWindow) parent;
                value_handler = scroll.vadjustment.value_changed.connect (queue_visible);
                size_handler = scroll.vadjustment.changed.connect (queue_visible);
                break;
            }
            queue_visible ();
        }

        private void detach_scroll () {
            if (scroll != null) {
                scroll.vadjustment.disconnect (value_handler);
                scroll.vadjustment.disconnect (size_handler);
                scroll = null;
            }
            if (visible_tick != 0) { remove_tick_callback (visible_tick); visible_tick = 0; }
        }

        private void queue_visible () {
            if (visible_tick != 0 || !get_mapped ()) return;
            visible_tick = add_tick_callback (() => {
                visible_tick = 0;
                var root = get_root ();
                var viewport = scroll != null ? (Gtk.Widget) scroll : root as Gtk.Widget;
                if (viewport == null || viewport.get_height () <= 0) return Source.REMOVE;
                var focus = root.get_focus ();
                int height = viewport.get_height ();
                foreach (var row in rows.get_values ()) {
                    Graphene.Rect bounds = Graphene.Rect ();
                    bool near_view = row.get_mapped () && row.compute_bounds (viewport, out bounds) &&
                        bounds.size.height > 0 && bounds.origin.y < 2 * height && bounds.origin.y + bounds.size.height > -height;
                    if (near_view || (focus != null && focus.is_ancestor (row))) cards.load_cards (row);
                    else cards.unload_cards (row);
                }
                return Source.REMOVE;
            });
        }

        public void clear () {
            foreach (var row in rows.get_values ()) cards.unload_cards (row);
            while (get_first_child () != null) remove (get_first_child ());
            rows.remove_all (); groups.remove_all ();
        }

        public void stop () {
            detach_scroll ();
            clear ();
            cards.stop ();
        }
    }
}
