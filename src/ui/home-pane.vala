namespace Anthology {
    internal class QuickPicks : Gtk.Box {
        private Gtk.FlowBox rows;
        private Gtk.ToggleButton show_all;
        public bool compact { get; set; }

        public QuickPicks (HomePane home, Gtk.FlowBox rows) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 8);
            this.rows = rows;
            append (rows);
            show_all = new Gtk.ToggleButton.with_label (_("Show All")); show_all.visible = false;
            show_all.halign = Gtk.Align.START; show_all.margin_start = show_all.margin_end = 24;
            show_all.tooltip_text = _("Show All Quick Picks");
            show_all.toggled.connect (update_rows); append (show_all);
            notify["compact"].connect (() => { show_all.active = false; update_rows (); });
            home.bind_property ("compact", this, "compact", BindingFlags.SYNC_CREATE);
            update_rows ();
        }

        private void update_rows () {
            rows.max_children_per_line = compact ? 1 : 4;
            int index = 0;
            for (var row = rows.get_first_child (); row != null; row = row.get_next_sibling ()) {
                var card = (MediaCard) ((Gtk.FlowBoxChild) row).get_child ();
                card.set_narrow_row (compact);
                row.visible = !compact || show_all.active || index < 4;
                index++;
            }
            show_all.visible = compact && index > 4;
            show_all.label = show_all.active ? _("Show Less") : _("Show All");
            show_all.tooltip_text = show_all.active ? _("Show Fewer Quick Picks") : _("Show All Quick Picks");
            show_all.update_state (Gtk.AccessibleState.EXPANDED, show_all.active, -1);
        }
    }

    public class HomePane : Gtk.Box {
        public bool compact { get; set; }
        public signal void open_item (MediaItem item);
        public signal void details_requested (MediaItem item);
        public signal void artist_search_requested (MediaItem song);
        public signal void watch_state_requested (MediaItem item, string action);
        public signal void configure_card (MediaCard card);
        public signal void play_requested (MediaItem item, bool enqueue);
        public signal void radio_requested (MediaItem item);
        public signal void play_collection_requested (MediaItem[] items, bool shuffle);
        public signal void search_requested ();
        public bool working { get { return requests > 0; } }
        public uint count { get; private set; }
        private RecommendationService service;
        private string mode;
        private Gtk.Box sections;
        private Gtk.Box? active_section;
        private Gtk.Stack states;
        private LoadingIndicator loading;
        private bool rendered;
        private bool pressing;
        private SourceFunc? resume_refresh;
        private string render_signature = "";
        private Gtk.ScrolledWindow scroll;
        private ContentFocusAnchor focus_anchor;
        private bool first_map = true;
        private bool focus_on_map;
        private MediaItem[] recent = {};
        private MediaItem[] unfinished = {};
        private MediaItem[] favorites = {};
        private MediaItem[] recent_collections = {};
        private MediaItem[] saved_collections = {};
        private MediaItem[] artists = {};
        private Gtk.Label status;
        private Gtk.Button refresh;
        private bool closing;
        private bool reload_pending;
        private bool fetch_pending;
        private bool history_dirty;
        private int requests;
        private ulong changed_handler;
        private ulong history_handler;

        public HomePane (string mode, RecommendationService service) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 8);
            this.mode = mode; this.service = service;
            if (mode == "music") add_css_class ("music-home");
            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            content.vexpand = true;
            focus_anchor = new ContentFocusAnchor (_("Home"));
            content.append (focus_anchor);
            var tools = new PageHeading (mode == "music" ? _("Music for You") : _("Videos for You"));
            tools.add_css_class ("page-header");
            refresh = BrowsePane.icon_button ("view-refresh-symbolic", _("Refresh Home"));
            refresh.valign = Gtk.Align.CENTER;
            refresh.clicked.connect (() => { reload.begin (true); }); tools.add_action (refresh);
            loading = new LoadingIndicator (_("Refreshing Home…")); tools.add_action (loading);
            content.append (tools);
            status = BrowsePane.status_label ();
            content.append (status);
            sections = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            // Replacing a shelf between press and release cancels the card's
            // click. Observe in capture phase without claiming the gesture.
            var click = new Gtk.GestureClick ();
            click.button = Gdk.BUTTON_PRIMARY;
            click.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            click.pressed.connect (() => { pressing = true; });
            click.released.connect (finish_press);
            click.cancel.connect (finish_press);
            sections.add_controller (click);
            sections.unmap.connect (finish_press);
            sections.vexpand = true;
            sections.margin_bottom = 24;
            states = UiMotion.crossfade_stack (); states.vhomogeneous = false; states.hhomogeneous = false;
            states.vexpand = true;
            states.add_named (new MediaSkeletons (mode == "music"), "loading");
            states.add_named (sections, "content");
            var error = new Adw.StatusPage ();
            error.icon_name = "network-error-symbolic"; error.title = _("Could Not Load Home");
            error.description = _("Check your connection and try again");
            var retry = BrowsePane.placeholder_button (_("Try Again"));
            retry.clicked.connect (() => { reload.begin (true); }); error.child = retry;
            states.add_named (error, "error");
            states.visible_child_name = "loading"; content.append (states);
            scroll = new Gtk.ScrolledWindow ();
            scroll.focusable = true;
            focus_anchor.watch_scroll (scroll);
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.vexpand = true;
            scroll.child = content; append (scroll);
            changed_handler = service.changed.connect (invalidate);
            history_handler = service.library.history_changed.connect (invalidate);
            reload.begin ();
        }

        private void finish_press () {
            pressing = false;
            // Let the button handle release before changing the widget tree.
            if (resume_refresh != null) Idle.add ((owned) resume_refresh);
        }

        public void invalidate () {
            if (closing) return;
            history_dirty = true;
            if (get_mapped ()) reload.begin ();
        }

        protected override void map () {
            base.map ();
            if (history_dirty) { history_dirty = false; reload.begin (); }
            if (first_map || focus_on_map) { first_map = false; focus_start (); }
        }

        public void focus_start () {
            if (closing) return;
            focus_on_map = !scroll.get_mapped ();
            if (!focus_on_map) BrowsePane.focus_exact (focus_anchor);
            scroll.vadjustment.value = scroll.vadjustment.lower;
        }

        private void show_local_sections (bool initial) {
            if (!initial || pressing || closing) return;
            render (new HomeFeed ());
            if (count > 0) { rendered = true; states.visible_child_name = "content"; }
        }

        public async void reload (bool fetch = false) {
            if (closing) return;
            if (working) { reload_pending = true; fetch_pending = fetch_pending || fetch; return; }
            history_dirty = false;
            requests++; refresh.sensitive = false;
            status.label = "";
            loading.text = rendered ? _("Refreshing Home…") : _("Loading Home…"); loading.loading = true;
            states.update_state (Gtk.AccessibleState.BUSY, true, -1);
            if (!rendered) states.visible_child_name = "loading";
            try {
                MediaItem[] history = {};
                MediaItem[] in_progress = {};
                MediaItem[] liked = {}, collections = {}, saved = {}, creators = {};
                bool initial = !rendered;
                if (mode == "video") {
                    yield service.library.run_read ((r) => {
                        foreach (var media in r.recommendations.continue_watching ()) in_progress += LibraryService.load_item (r, media, mode);
                    }, null, "home-continue");
                    if (closing) return;
                    unfinished = in_progress;
                    show_local_sections (initial);
                    yield service.library.run_read ((r) => {
                        foreach (var media in r.recommendations.watch_again ()) history += LibraryService.load_item (r, media, mode);
                    }, null, "home-watch-again");
                    if (closing) return;
                    recent = history;
                } else {
                    yield service.library.run_read ((r) => {
                        foreach (var entry in r.activity.history (mode, 12)) {
                            if (r.activity.is_dismissed (entry.media_id, mode)) continue;
                            var item = LibraryService.load_item (r, r.catalog.get_media (entry.media_id), mode);
                            bool hidden = false;
                            foreach (var creator in r.catalog.creators_for_media (entry.media_id))
                                if (r.activity.is_hidden (creator.id, mode)) hidden = true;
                            if (!hidden && item.kind == "song" && !item.live) history += item;
                        }
                    }, null, "home-history");
                    if (closing) return;
                    recent = history;
                    show_local_sections (initial);
                    yield service.library.run_read ((r) => {
                        foreach (var media in r.catalog.likes (mode, 200)) {
                            if (liked.length >= 50) break;
                            if (!eligible_song (r, media)) continue;
                            liked += LibraryService.load_item (r, media, mode);
                        }
                    }, null, "home-likes");
                    if (closing) return;
                    favorites = liked;
                    show_local_sections (initial);
                    yield service.library.run_read ((r) => {
                        foreach (var entry in r.activity.recent_collections (mode)) {
                            var item = new MediaItem (entry.identity, entry.kind, entry.title);
                            item.local_playlist = entry.is_local; item.byline = entry.byline; item.artwork_uri = entry.artwork_uri;
                            if (entry.is_local) {
                                item.artwork_uris = r.playlists.artwork_uris (entry.identity);
                                item.artwork_uri = item.artwork_uris.length > 0 ? item.artwork_uris[0] : null;
                            }
                            collections += item;
                        }
                        foreach (var playlist in r.playlists.page (mode, "", "title", 8)) {
                            var item = new MediaItem (playlist.id, "playlist", playlist.title); item.local_playlist = true;
                            item.artwork_uris = r.playlists.artwork_uris (playlist.id);
                            item.artwork_uri = item.artwork_uris.length > 0 ? item.artwork_uris[0] : null;
                            saved += item;
                        }
                    }, null, "home-collections");
                    if (closing) return;
                    recent_collections = collections; saved_collections = saved;
                    show_local_sections (initial);
                    yield service.library.run_read ((r) => {
                        var seen_artists = new HashTable<string, bool> (str_hash, str_equal);
                        foreach (var artist in r.catalog.follows ("artist")) {
                            if (creators.length >= 12) break;
                            if (r.activity.is_hidden (artist.id, mode)) continue;
                            var item = new MediaItem (artist.service_id, "artist", artist.name); item.artwork_uri = artist.artwork_uri;
                            creators += item; seen_artists[artist.service_id] = true;
                        }
                        foreach (var item in history) foreach (var artist in item.creators) {
                            if (creators.length >= 12 || seen_artists.contains (artist.id)) continue;
                            creators += artist; seen_artists[artist.id] = true;
                        }
                    }, null, "home-artists");
                    if (closing) return;
                    artists = creators;
                }
                show_local_sections (initial);
                if (initial) {
                    var cached = yield service.local_feed (mode);
                    if (closing) return;
                    if (!pressing) {
                        render (cached);
                        if (count > 0) { rendered = true; states.visible_child_name = "content"; }
                    }
                }
                var feed = yield service.feed (mode, fetch);
                if (closing) return;
                if (mode == "video") {
                    // A refreshed channel can supply collaborator IDs missing
                    // from the history snapshot rendered before the request.
                    yield service.library.run_read ((r) => {
                        for (int i = 0; i < recent.length; i++) {
                            var media = r.catalog.find_media (recent[i].id);
                            if (media != null) recent[i] = LibraryService.load_item (r, media, mode);
                        }
                        for (int i = 0; i < unfinished.length; i++) {
                            var media = r.catalog.find_media (unfinished[i].id);
                            if (media != null) unfinished[i] = LibraryService.load_item (r, media, mode);
                        }
                    });
                    if (closing) return;
                }
                while (pressing && !closing) {
                    resume_refresh = reload.callback;
                    yield;
                }
                if (closing) return;
                render (feed);
                rendered = !feed.offline || count > 0;
                states.visible_child_name = rendered ? "content" : "error";
                if (!rendered) status.label = "";
            } catch (Error e) {
                if (!closing) {
                    PlaybackCoordinator.diagnostic (e);
                    if (rendered) status.label = _("Could not refresh Home; showing saved content");
                    else states.visible_child_name = "error";
                }
            } finally {
                requests--; refresh.sensitive = true;
                loading.loading = false; states.update_state (Gtk.AccessibleState.BUSY, false, -1);
                if (reload_pending && !closing) {
                    bool pending_fetch = fetch_pending; reload_pending = fetch_pending = false; reload.begin (pending_fetch);
                }
            }
        }

        private void render (HomeFeed feed) {
            status.label = feed.offline ? _("Could not refresh; showing local recommendations") : "";
            var signature = new StringBuilder ();
            foreach (var item in recent) signature.append ("recent:" + item_signature (item));
            foreach (var item in unfinished) signature.append ("unfinished:" + item_signature (item));
            foreach (var item in favorites) signature.append ("favorite:" + item_signature (item));
            foreach (var item in recent_collections) signature.append ("recent-collection:" + item_signature (item));
            foreach (var item in saved_collections) signature.append ("saved-collection:" + item_signature (item));
            foreach (var item in artists) signature.append ("artist:" + item_signature (item));
            foreach (var card in feed.cards) signature.append (card.reason + card.discovery.to_string () + item_signature (card.item));
            string next_signature = Checksum.compute_for_string (ChecksumType.SHA256, signature.str);
            if (render_signature == next_signature) return;
            render_signature = next_signature;
            var previous = sections;
            double position = scroll.vadjustment.value;
            // Build a detached update, then reuse each unchanged section with
            // its cards and carousel controls still bound to one another.
            sections = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            active_section = null;
            count = 0;
            if (mode == "music") {
                render_music (feed);
                finish_render (feed);
                reconcile_sections (previous, position);
                return;
            }
            var seen = new HashTable<string, bool> (str_hash, str_equal);
            foreach (var item in recent) seen[item.id] = true;
            foreach (var item in unfinished) seen[item.id] = true;
            foreach (string reason in new string[] {"followed", "liked", "saved", "related"}) {
                MediaCollection? collection = null;
                foreach (var card in feed.cards) {
                    if (card.reason != reason || seen.contains (card.item.id)) continue;
                    if (collection == null) collection = add_section (reason == "followed" ?
                        (mode == "music" ? _("From Followed Artists") : _("From Subscriptions")) :
                        reason == "liked" ? _("Favorites") : reason == "saved" ? _("From Playlists") : _("Picked for You"));
                    add_card (collection, card.item); seen[card.item.id] = true;
                }
            }
            if (mode == "video" && unfinished.length > 0) {
                var collection = add_section (_("Continue Watching"));
                foreach (var item in unfinished) add_card (collection, item);
            }
            if (mode == "video" && recent.length > 0) {
                var collection = add_section (_("Watch Again"));
                foreach (var item in recent) add_card (collection, item);
            }
            sections.margin_bottom = count == 0 ? 0 : 24;
            finish_render (feed);
            reconcile_sections (previous, position);
        }

        private static string section_signature (Gtk.Widget widget) {
            var signature = new StringBuilder (widget.get_type ().name ());
            if (widget is MediaCard) signature.append (item_signature (((MediaCard) widget).item));
            else {
                if (widget is Gtk.Label) signature.append (((Gtk.Label) widget).label);
                if (widget is Gtk.Button) signature.append (widget.tooltip_text ?? "");
                for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
                    signature.append (section_signature (child));
            }
            string? context = widget.get_data<string> ("home-context");
            if (context != null) signature.append (context);
            return Checksum.compute_for_string (ChecksumType.SHA256, signature.str);
        }

        private void reconcile_sections (Gtk.Box previous, double position) {
            Gtk.Widget[] old = {}, desired = {};
            for (var child = previous.get_first_child (); child != null; child = child.get_next_sibling ()) old += child;
            var retained = new HashTable<Gtk.Widget, bool> (direct_hash, direct_equal);
            for (var child = sections.get_first_child (); child != null; child = child.get_next_sibling ()) {
                string signature = section_signature (child);
                Gtk.Widget match = child;
                foreach (var candidate in old) if (!retained.contains (candidate) && section_signature (candidate) == signature) {
                    match = candidate; retained[candidate] = true; break;
                }
                desired += match;
            }
            var window = get_root () as Gtk.Window;
            var focused = window == null ? null : window.get_focus ();
            foreach (var child in old) if (!retained.contains (child)) {
                if (focused != null && focused.is_ancestor (child)) BrowsePane.focus_exact (scroll);
                previous.remove (child);
            }
            Gtk.Widget? sibling = null;
            foreach (var child in desired) {
                if (child.get_parent () == sections) { sections.remove (child); previous.insert_child_after (child, sibling); }
                else previous.reorder_child_after (child, sibling);
                sibling = child;
            }
            previous.margin_bottom = sections.margin_bottom;
            sections = previous; active_section = null;
            scroll.vadjustment.value = position;
        }

        private static string item_signature (MediaItem item) {
            var signature = new StringBuilder (item.display_signature ());
            foreach (string value in new string[] {(item.duration ?? -1).to_string (), item.published_text ?? "",
                item.view_count_text ?? "", item.local_playlist.to_string ()}) {
                signature.append_printf ("%d:", value.length); signature.append (value);
            }
            return signature.str;
        }

        private void finish_render (HomeFeed feed) {
            sections.margin_bottom = count == 0 ? 0 : 24;
            if (count == 0) {
                var empty = new Adw.StatusPage ();
                empty.vexpand = true;
                empty.icon_name = "go-home-symbolic";
                empty.title = _("No Recommendations");
                empty.description = _("Follow creators, like items, or save playlists for recommendations");
                if (mode == "music") {
                    empty.title = _("Find Your Next Favorite");
                    empty.description = _("Find songs and artists to build recommendations from listening, likes, and playlists");
                }
                var search = BrowsePane.placeholder_button (mode == "music" ? _("Find Music") : _("Find Videos"), true);
                search.clicked.connect (() => { search_requested (); }); empty.child = search;
                sections.append (empty);
            }
        }

        private bool eligible_song (Storage.Repositories r, Storage.Media media) throws Error {
            if (media.kind != "song" || media.is_live || r.activity.is_dismissed (media.id, "music")) return false;
            foreach (var creator in r.catalog.creators_for_media (media.id))
                if (r.activity.is_hidden (creator.id, "music")) return false;
            return true;
        }

        private Gtk.Box add_heading (string title, string subtitle = "") {
            active_section = new Gtk.Box (Gtk.Orientation.VERTICAL, 8); sections.append (active_section);
            var row = new PageHeading (title, "title-2");
            row.add_css_class ("home-section-heading");
            row.add_css_class ("section-header");
            var controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6); controls.valign = Gtk.Align.CENTER;
            controls.visible = false;
            row.add_action (controls); active_section.append (row);
            if (subtitle != "") {
                var explanation = new Gtk.Label (subtitle); explanation.xalign = 0; explanation.wrap = true;
                explanation.add_css_class ("dim-label"); explanation.margin_start = explanation.margin_end = 24;
                active_section.append (explanation);
            }
            return controls;
        }

        private void render_music (HomeFeed feed) {
            var seen = new HashTable<string, bool> (str_hash, str_equal);
            MediaItem[] picks = {}, discovery = {}, followed = {};
            foreach (var item in recent) if (picks.length < 8 && !seen.contains (item.id)) { picks += item; seen[item.id] = true; }
            foreach (var item in favorites) if (picks.length < 8 && !seen.contains (item.id)) { picks += item; seen[item.id] = true; }
            foreach (var card in feed.cards) {
                var item = card.item;
                if (item.kind != "song" || item.live || item.unavailable) continue;
                if (picks.length < 8 && !seen.contains (item.id)) { picks += item; seen[item.id] = true; }
                if (card.discovery) discovery += item;
                if (card.reason == "followed") followed += item;
            }
            if (picks.length > 0) {
                add_heading (_("Quick Picks"));
                var rows = new Gtk.FlowBox (); rows.homogeneous = true; rows.selection_mode = Gtk.SelectionMode.NONE;
                rows.min_children_per_line = 1;
                rows.column_spacing = 12; rows.row_spacing = 4; rows.margin_start = rows.margin_end = 24;
                rows.add_css_class ("quick-picks");
                for (int i = 0; i < picks.length; i++) {
                    var item = picks[i]; var card = new MediaCard (item, true, "", 0, false, 24, false, true);
                    card.activated.connect (() => { open_item (item); });
                    card.enqueue_requested.connect (() => { play_requested (item, true); });
                    card.details_requested.connect (() => { details_requested (item); });
                    card.creator_requested.connect ((artist) => { details_requested (artist); });
                    card.artist_search_requested.connect (() => { artist_search_requested (item); });
                    card.radio_requested.connect (() => { radio_requested (item); });
                    configure_home_card (card, item);
                    rows.insert (card, -1);
                }
                active_section.append (new QuickPicks (this, rows));
            }
            if (picks.length > 0 || favorites.length > 0 || discovery.length > 0) {
                add_heading (_("Start a Mix"));
                active_section.set_data<string> ("home-context", render_signature);
                var mixes = new Gtk.FlowBox (); mixes.selection_mode = Gtk.SelectionMode.NONE;
                mixes.min_children_per_line = 1; mixes.max_children_per_line = 3; mixes.homogeneous = true;
                mixes.column_spacing = mixes.row_spacing = 12; mixes.margin_start = mixes.margin_end = 24;
                mixes.add_css_class ("home-mixes");
                if (favorites.length > 0) {
                    var tracks = favorites;
                    var button = mix_button (_("Favorites Mix"), _("Shuffle your liked songs"), "anthology-favorite-symbolic");
                    button.clicked.connect (() => { play_collection_requested (tracks, true); }); mixes.insert (button, -1);
                }
                if (discovery.length > 0) {
                    var tracks = discovery;
                    var button = mix_button (_("Discovery Mix"), _("Songs you haven’t played yet"), "anthology-discover-symbolic");
                    button.clicked.connect (() => { play_collection_requested (tracks, true); }); mixes.insert (button, -1);
                }
                if (picks.length > 0) {
                    var seed = picks[0];
                    var button = mix_button (_("Song Radio"), _("Based on %s").printf (seed.title), "radio-waves-symbolic");
                    button.clicked.connect (() => { radio_requested (seed); }); mixes.insert (button, -1);
                }
                active_section.append (mixes);
            }
            var collections = recent_collections.length > 0 ? recent_collections : saved_collections;
            if (collections.length > 0) {
                var controls = add_heading (recent_collections.length > 0 ? _("Recently Played Collections") : _("Playlists"));
                // 176px of artwork plus the card and button padding.
                var shelf = new CreatorCarousel (controls, true, 192);
                shelf.add_css_class ("home-collections");
                shelf.activated.connect ((item) => { open_item (item); });
                shelf.details_requested.connect ((item) => { details_requested (item); });
                foreach (var item in collections) {
                    var card = shelf.add_item (item);
                    configure_card (card); count++;
                }
                active_section.append (shelf);
            }
            if (artists.length > 0) {
                var controls = add_heading (_("Artists"), _("From follows and recent listening"));
                var carousel = new CreatorCarousel (controls);
                carousel.activated.connect ((artist) => { details_requested (artist); });
                carousel.details_requested.connect ((artist) => { details_requested (artist); });
                foreach (var artist in artists) {
                    var card = carousel.add_item (artist);
                    configure_card (card);
                    if (!MediaItem.valid_artwork_uri (artist.artwork_uri)) card.load_creator_artwork.begin (service);
                    count++;
                }
                active_section.append (carousel);
            }
            if (discovery.length > 0) {
                MediaCollection? shelf = null; int added = 0;
                foreach (var item in discovery) if (!seen.contains (item.id) && added < 10) {
                    if (shelf == null) shelf = add_section (_("Discover Something New"));
                    add_card (shelf, item); seen[item.id] = true; added++;
                }
            }
            if (followed.length > 0) {
                MediaCollection? shelf = null; int added = 0;
                foreach (var item in followed) if (!seen.contains (item.id) && added < 8) {
                    if (shelf == null) shelf = add_section (_("From Followed Artists"));
                    add_card (shelf, item); seen[item.id] = true; added++;
                }
            }
        }

        private Gtk.Button mix_button (string title, string subtitle, string icon_name) {
            var button = new Gtk.Button (); button.add_css_class ("home-mix");
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            var icon = new Gtk.Image.from_icon_name (icon_name); icon.pixel_size = 24; box.append (icon);
            var labels = new Gtk.Box (Gtk.Orientation.VERTICAL, 4); labels.hexpand = true;
            var heading = new Gtk.Label (title); heading.xalign = 0; heading.add_css_class ("heading"); labels.append (heading);
            var detail = new Gtk.Label (subtitle); detail.xalign = 0; detail.ellipsize = Pango.EllipsizeMode.END;
            detail.max_width_chars = 24; detail.add_css_class ("caption"); detail.add_css_class ("dim-label"); labels.append (detail);
            box.append (labels); button.child = box; button.tooltip_text = subtitle;
            return button;
        }

        private MediaCollection add_section (string title) {
            active_section = new Gtk.Box (Gtk.Orientation.VERTICAL, 8); sections.append (active_section);
            var heading = BrowsePane.section_label (title);
            active_section.append (heading);
            var collection = new MediaCollection (false, true);
            collection.vexpand = false;
            collection.margin_top = 0;
            collection.bind_activity (service.library, mode);
            collection.watch_state_requested.connect ((item, action) => { watch_state_requested (item, action); });
            collection.activated.connect ((item) => { open_item (item); });
            collection.enqueue_requested.connect ((item) => { play_requested (item, true); });
            collection.radio_requested.connect ((item) => { radio_requested (item); });
            collection.details_requested.connect ((item) => { details_requested (item); });
            active_section.append (collection);
            return collection;
        }

        private void add_card (MediaCollection collection, MediaItem item) {
            var widget = collection.add_item (item);
            configure_home_card (widget, item);
        }

        private void configure_home_card (MediaCard widget, MediaItem item) {
            configure_card (widget);
            var menu = new Menu ();
            // Each row owns its actions, so identity never depends on its position.
            var group = new SimpleActionGroup ();
            var dismiss = new SimpleAction ("dismiss", null);
            dismiss.activate.connect (() => { feedback.begin (item, false); }); group.add_action (dismiss);
            menu.append (_("Not Interested"), "feedback.dismiss");
            if (item.creators.length > 0) {
                var hide = new SimpleAction ("hide", null);
                hide.activate.connect (() => { feedback.begin (item, true); }); group.add_action (hide);
                menu.append (mode == "music" ? (item.creators.length > 1 ? _("Hide Artists") : _("Hide Artist")) : _("Hide Channel"), "feedback.hide");
            }
            widget.insert_action_group ("feedback", group);
            widget.menu.append_section (null, menu);
            count++;
        }

        private async void feedback (MediaItem item, bool hide) {
            if (closing) return;
            requests++;
            try { yield service.feedback (item, mode, hide); }
            catch (Error e) {
                PlaybackCoordinator.diagnostic (e);
                if (!closing) { status.label = _("Could not save recommendation feedback"); status.visible = true; }
                return;
            }
            finally { requests--; }
            yield reload ();
        }

        public void stop () {
            loading.loading = false;
            closing = true; finish_press (); service.disconnect (changed_handler);
            service.library.disconnect (history_handler);
        }
    }
}
