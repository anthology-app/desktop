namespace Anthology {
    // Card menus and detail headers share saved state. Visible controls
    // listen for committed changes; recycled/unmapped controls disconnect and
    // query local state again when they return.
    private class CreatorFollowState : Object {
        private LibraryService service;
        private MediaItem item;
        private Cancellable read_cancel = new Cancellable ();
        private ulong follow_handler;
        private bool writing;
        private bool loading = true;
        private bool saved;
        private uint64 generation;
        public bool followed { get { return saved; } }
        public bool working { get { return writing || loading; } }
        public bool sensitive { get { return !working && !read_cancel.is_cancelled (); } }
        public string caption { get; private set; }
        public signal void changed ();
        public signal void operation_started ();
        public signal void operation_finished ();

        public CreatorFollowState (LibraryService service, MediaItem item) {
            this.service = service; this.item = item;
            set_saved (false);
        }

        public void connect_state () {
            if (follow_handler == 0) follow_handler = service.creator_follow_changed.connect ((id, kind, enabled) => {
                if (id == "" && kind == item.kind) {
                    generation++; read_cancel.cancel (); read_cancel = new Cancellable (); read_state.begin (read_cancel); return;
                }
                if (id == item.id && kind == item.kind) { generation++; set_saved (enabled); }
            });
            read_cancel.cancel (); read_cancel = new Cancellable ();
            read_state.begin (read_cancel);
        }

        private void update_caption (bool enabled) {
            caption = writing ? (item.kind == "channel" ? (enabled ? _("Subscribing…") : _("Unsubscribing…")) :
                (enabled ? _("Following…") : _("Unfollowing…"))) :
                item.kind == "channel" ? (enabled ? _("Unsubscribe") : _("Subscribe")) : (enabled ? _("Unfollow") : _("Follow"));
        }

        private void set_saved (bool enabled) {
            saved = enabled; update_caption (enabled); changed ();
        }

        private async void read_state (Cancellable token) {
            uint64 serial = generation;
            loading = true; changed (); operation_started ();
            try {
                bool enabled = yield service.creator_is_followed (item, token);
                if (!token.is_cancelled () && serial == generation) set_saved (enabled);
            } catch (Error e) { if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e); }
            finally {
                if (read_cancel == token) { loading = false; changed (); }
                operation_finished ();
            }
        }

        public async void save (bool enabled) {
            if (!sensitive) return;
            bool previous = saved;
            uint64 serial = generation;
            writing = true; update_caption (enabled); changed (); operation_started ();
            try {
                yield service.set_creator_followed (item, enabled);
                if (serial == generation) { generation++; set_saved (enabled); }
            } catch (Error e) {
                if (serial == generation) set_saved (previous);
                if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e);
            } finally { writing = false; update_caption (saved); changed (); operation_finished (); }
        }

        public void disconnect_state () {
            read_cancel.cancel (); loading = false;
            if (follow_handler != 0) { service.disconnect (follow_handler); follow_handler = 0; }
            changed ();
        }

        public override void dispose () { disconnect_state (); base.dispose (); }
    }

    public class CreatorFollowButton : Gtk.ToggleButton {
        private CreatorFollowState state;
        private uint operations;
        private bool disposing;
        private MediaItem item;
        private Adw.ButtonContent content;
        public bool followed { get { return state.followed; } }
        public bool working { get { return state.working; } }
        public signal void operation_started ();
        public signal void operation_finished ();

        public CreatorFollowButton (LibraryService service, MediaItem item) {
            this.item = item;
            state = new CreatorFollowState (service, item);
            content = new Adw.ButtonContent (); child = content;
            state.changed.connect (update_state);
            state.operation_started.connect (() => { operations++; operation_started (); });
            state.operation_finished.connect (() => { if (operations > 0) { operations--; operation_finished (); } });
            map.connect (state.connect_state);
            unmap.connect (state.disconnect_state);
            clicked.connect (() => { state.save.begin (!state.followed); });
            update_state ();
        }

        private void update_state () {
            if (disposing) return;
            active = state.followed; sensitive = state.sensitive;
            content.label = state.caption;
            content.icon_name = state.followed ? "list-remove-symbolic" : "list-add-symbolic";
            tooltip_text = state.caption;
            string accessible = item.kind == "channel" ?
                (state.followed ? _("Unsubscribe from %s") : _("Subscribe to %s")).printf (item.title) :
                (state.followed ? _("Unfollow %s") : _("Follow %s")).printf (item.title);
            update_property (Gtk.AccessibleProperty.LABEL, accessible, -1);
            ((Gtk.Accessible) this).update_state (Gtk.AccessibleState.BUSY, state.working, -1);
        }

        public override void dispose () {
            disposing = true;
            state.disconnect_state ();
            while (operations > 0) { operations--; operation_finished (); }
            base.dispose ();
        }
    }

    // Links are separate from playback buttons, so pointer and keyboard
    // activation navigate without also starting the song.
    public class CreatorLinks : Gtk.Box {
        public Gtk.Label text { get; private set; }
        private MediaItem[] creators = {};
        public signal void creator_requested (MediaItem creator);
        public signal void artist_search_requested ();

        public CreatorLinks () {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 0);
            text = new Gtk.Label (""); text.xalign = 0; text.hexpand = true;
            text.ellipsize = Pango.EllipsizeMode.END;
            text.add_css_class ("caption");
            text.add_css_class ("creator-links");
            append (text);
            text.activate_link.connect ((uri) => {
                if (uri == "artist-search:") { artist_search_requested (); return true; }
                for (int i = 0; i < creators.length; i++) if (uri == creator_uri (creators[i], i) || uri == "creator:%d".printf (i)) {
                    creator_requested (creators[i]); return true;
                }
                return true;
            });
        }

        private string creator_uri (MediaItem creator, int index) {
            try { return LinkTarget.public_url (creator.id, creator.kind, creator.kind == "artist" ? "music" : "video"); }
            catch (LinkError e) { return "creator:%d".printf (index); }
        }

        private static string compact_count (string? text) {
            if (text == null || text == "") return "";
            string number = text.split (" ", 2)[0].replace (",", "");
            int64 count;
            if (!int64.try_parse (number, out count, null, 10) || count < 0)
                return Regex.match_simple ("^[0-9]+([.][0-9]+)?[KMB]$", number) ? number : "";
            if (count < 1000) return count.to_string ();
            double scaled = count;
            string unit = "";
            foreach (string suffix in new string[] {"K", "M", "B"}) {
                if (scaled < 999.95) break;
                scaled /= 1000;
                unit = suffix;
            }
            string value = "%.1f".printf (scaled);
            return (value.has_suffix (".0") ? value.substring (0, value.length - 2) : value) + unit;
        }

        internal static string song_statistics (MediaItem? item) {
            if (item == null || item.kind != "song" || item.live) return "";
            string views = compact_count (item.view_count_text);
            string likes = compact_count (item.like_count_text);
            string suffix = "";
            string separator = item.byline != "" || item.creators.length > 0 ? " · " : "";
            if (views != "") {
                suffix += separator + (views == "1" ? _("1 view") : _("%s views").printf (views));
                separator = " · ";
            }
            if (likes != "") suffix += separator + (likes == "1" ? _("1 like") : _("%s likes").printf (likes));
            return suffix;
        }

        public void set_item (MediaItem? item, bool music = true, bool search_missing_artist = false, string suffix = "") {
            creators = {};
            if (item == null) { text.label = ""; return; }
            if (!music && item.primary_creator != null) {
                var primary = item.primary_creator;
                var channel = new MediaItem (primary.id, "channel", primary.title);
                channel.artwork_uri = primary.artwork_uri;
                creators += channel;
                text.set_markup ("<a href=\"%s\" title=\"%s\">%s</a>%s".printf (
                    Markup.escape_text (creator_uri (channel, 0)), Markup.escape_text (primary.title),
                    Markup.escape_text (primary.title), Markup.escape_text (suffix)));
                return;
            }
            string text = item.byline;
            if (text == "") foreach (var creator in item.creators)
                text += (text == "" ? "" : ", ") + creator.title;
            var markup = new StringBuilder ();
            int offset = 0;
            // Stored creator records are sorted by name, while the displayed
            // credit keeps YouTube's order. Link in text order so a collaborator
            // appearing first in storage cannot hide the uploader's link.
            var linked = new HashTable<string, bool> (str_hash, str_equal);
            while (true) {
                MediaItem? creator = null;
                int index = -1;
                foreach (var candidate in item.creators) {
                    if (candidate.id == "" || candidate.title == "" || linked.contains (candidate.id)) continue;
                    int position = text.index_of (candidate.title, offset);
                    if (position >= 0 && (index < 0 || position < index ||
                        (position == index && candidate.title.length > creator.title.length))) {
                        creator = candidate; index = position;
                    }
                }
                if (creator == null) break;
                markup.append (Markup.escape_text (text.substring (offset, index - offset)));
                var target = new MediaItem (creator.id, music ? "artist" : "channel", creator.title);
                markup.append_printf ("<a href=\"%s\" title=\"%s\">%s</a>", Markup.escape_text (creator_uri (target, creators.length)),
                    Markup.escape_text (creator.title), Markup.escape_text (creator.title));
                target.artwork_uri = creator.artwork_uri;
                creators += target;
                linked[creator.id] = true;
                offset = index + creator.title.length;
            }
            var remainder = Markup.escape_text (text.substring (offset));
            if (search_missing_artist && music && creators.length == 0 && text.strip () != "")
                markup.append_printf ("<a href=\"artist-search:\">%s</a>", remainder);
            else markup.append (remainder);
            markup.append (Markup.escape_text (suffix));
            this.text.set_markup (markup.str);
        }
    }

    // Community edits are presentation only. Fetch for visible artwork and
    // disconnect on unmap so saved metadata and offscreen cards stay untouched.
    public class CommunityPresentation : Object {
        private WeakRef owner;
        private WeakRef title;
        private WeakRef image;
        private MediaItem item;
        private CommunityService service;
        private Cancellable cancel = new Cancellable ();
        private ulong handler;
        private VideoBranding? branding;
        private SimpleAction? original;
        private Menu? original_menu;
        private bool revealed;
        private uint fallback;

        public CommunityPresentation (Gtk.Widget widget, Gtk.Label? label, Artwork? artwork, MediaItem item, CommunityService service) {
            owner = WeakRef (widget); title = WeakRef (label); image = WeakRef (artwork);
            this.item = item; this.service = service;
            widget.map.connect (activate);
            widget.unmap.connect (deactivate);
            if (artwork != null) artwork.viewport_changed.connect ((visible) => {
                if (visible) refresh (); else stop_loading ();
            });
            if (widget.get_mapped ()) activate (); else refresh ();
        }

        private void activate () {
            if (handler == 0) handler = service.branding_changed.connect (refresh);
            refresh ();
        }

        private void deactivate () {
            stop_loading ();
            if (handler != 0) { service.disconnect (handler); handler = 0; }
        }

        private void stop_loading () {
            cancel.cancel ();
            if (fallback != 0) { Source.remove (fallback); fallback = 0; }
        }

        public void bind_menu (Menu menu) {
            var widget = owner.get () as Gtk.Widget;
            if (widget == null) return;
            original = new SimpleAction.stateful ("original", null, new Variant.boolean (false));
            original.activate.connect (toggle_original);
            var actions = new SimpleActionGroup ();
            actions.add_action (original);
            widget.insert_action_group ("dearrow", actions);
            original_menu = new Menu ();
            menu.append_section (null, original_menu);
            update_original_action ();
        }

        private void toggle_original () {
            original.set_state (new Variant.boolean (!original.get_state ().get_boolean ()));
            present (branding);
        }

        private void update_original_action () {
            if (original_menu == null) return;
            bool available = branding != null && ((service.dearrow_titles && branding.title != null && title.get () != null) ||
                (service.dearrow_thumbnails && branding.timestamp >= 0 && image.get () != null));
            if (available && original_menu.get_n_items () == 0)
                original_menu.append (_("Show Original Metadata"), "dearrow.original");
            if (!available && original_menu.get_n_items () > 0) original_menu.remove_all ();
        }

        public void set_item (MediaItem item) {
            if (this.item.id != item.id || this.item.kind != item.kind) {
                branding = null; revealed = false;
                if (original != null) original.set_state (new Variant.boolean (false));
            }
            this.item = item; refresh ();
        }

        public void refresh () {
            stop_loading ();
            var widget = owner.get () as Gtk.Widget;
            if (widget == null) return;
            var label = title.get () as Gtk.Label;
            var artwork = image.get () as Artwork;
            if (item.kind != "video" || item.live || item.unavailable ||
                !((label != null && service.dearrow_titles) || (artwork != null && service.dearrow_thumbnails))) {
                branding = null; present (null); return;
            }
            // A resolved replacement survives remapping. Expired misses can
            // retry on the next visit without hiding a visible provider title.
            if (branding == null || (branding.title == null && branding.timestamp < 0))
                branding = service.cached_branding (item.id);
            present (branding);
            if (branding != null) return;
            if (label != null && service.dearrow_titles && !revealed) label.opacity = 0;
            if (!widget.get_mapped () || (artwork != null && !artwork.viewport_visible)) return;
            if (label != null && label.opacity == 0) {
                fallback = Timeout.add (400, () => {
                    fallback = 0; revealed = true;
                    present (null);
                    return Source.REMOVE;
                });
            }
            cancel = new Cancellable ();
            load.begin (cancel);
        }

        private void present (VideoBranding? result) {
            update_original_action ();
            if (original != null && original.get_state ().get_boolean ()) result = null;
            var label = title.get () as Gtk.Label;
            var artwork = image.get () as Artwork;
            bool replaced = service.dearrow_titles && result != null && result.title != null;
            if (label != null) {
                label.label = replaced ? result.title : item.title;
                label.tooltip_text = replaced ? _("DeArrow · Original title: %s").printf (item.title) : null;
                label.opacity = 1;
            }
            if (artwork != null) artwork.set_alternative_uri (service.dearrow_thumbnails && result != null ? result.thumbnail_uri (item.id) : null);
        }

        private async void load (Cancellable token) {
            VideoBranding? result = null;
            try { result = yield service.branding (item.id, token); }
            catch (Error ignored) {}
            if (token.is_cancelled ()) return;
            if (fallback != 0) { Source.remove (fallback); fallback = 0; }
            var widget = owner.get () as Gtk.Widget;
            if (widget == null || !widget.get_mapped ()) return;
            revealed = true;
            branding = result; present (result);
        }
    }

    // Give sparse and full rows the same tile width, independent of title length.
    internal class MediaCardTile : Gtk.Widget {
        public MediaCard card { get; private set; }
        private int tile_width;

        public MediaCardTile (MediaCard card, int width = 224) {
            this.card = card;
            tile_width = width;
            halign = Gtk.Align.START;
            hexpand = false;
            vexpand = card.vexpand;
            card.set_parent (this);
        }

        public override Gtk.SizeRequestMode get_request_mode () { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            if (orientation == Gtk.Orientation.HORIZONTAL) {
                minimum = natural = tile_width;
                minimum_baseline = natural_baseline = -1;
                return;
            }
            // Measure wrapped labels at the same width as the artwork, even
            // when a scrollable parent asks for an unconstrained height.
            int width = for_size < 0 ? tile_width : int.min (for_size, tile_width);
            card.measure (orientation, width, out minimum, out natural, out minimum_baseline, out natural_baseline);
        }

        public override void size_allocate (int width, int height, int baseline) {
            card.allocate (int.min (width, tile_width), height, baseline, null);
        }

        public override void snapshot (Gtk.Snapshot snapshot) { snapshot_child (card, snapshot); }

        public override void dispose () {
            if (card != null) { card.unparent (); card = null; }
            base.dispose ();
        }
    }

    // Keep the primary action and the menu as siblings: every action remains
    // reachable with a keyboard and never depends on a hover-only control.
    public class MediaCard : Gtk.Box {
        public MediaItem item { get; private set; }
        public string subtitle { get; private set; }
        private Artwork? channel_avatar;
        private RecommendationService? channel_artwork;
        private Cancellable? channel_lookup;
        public Menu menu { get; private set; }
        public Gtk.MenuButton options { get; private set; }
        public bool playback_busy { get; set; }
        private Gtk.Button primary;
        private Artwork artwork;
        private Storage.Library? playlist_library;
        private Cancellable? cover_lookup;
        private Gtk.Label title_label;
        private Gtk.GestureClick background_click;
        private Gtk.Label? watch_badge;
        private Gtk.ProgressBar? watch_progress;
        private CreatorFollowState? follow_state;
        private Menu? follow_menu;
        private SimpleAction? follow_action;
        private SimpleAction play_action;
        private SimpleAction enqueue_action;
        private SimpleAction? play_next_action;
        private SimpleAction? shuffle_action;
        private SimpleAction? radio_action;
        private SimpleAction? watch_action;
        private Menu? history_menu;
        private MediaLibraryActions? library_actions;
        private string share_mode;
        public signal void message (string text);
        public signal void activated ();
        public signal void enqueue_requested ();
        public signal void play_next_requested ();
        public signal void collection_action_requested (MediaItem item, string action);
        public signal void public_playlist_save_requested (MediaItem item);
        public signal void details_requested ();
        public signal void radio_requested ();
        public signal void creator_requested (MediaItem creator);
        public signal void artist_search_requested ();
        public signal void watch_state_requested (string action);

        public MediaCard (MediaItem item, bool compact = false, string subtitle = "", int title_lines = 0, bool video_row = false,
                          int text_width = 0, bool show_duration = true, bool search_missing_artist = false, bool defer_menu = false) {
            Object (orientation: compact || video_row ? Gtk.Orientation.HORIZONTAL : Gtk.Orientation.VERTICAL, spacing: 4);
            compact = compact || video_row;
            this.item = item; this.subtitle = subtitle;
            share_mode = item.kind in new string[] {"song", "album", "artist"} ? "music" : "video";
            bool can_open = !item.unavailable && item.kind in new string[] {"video", "live", "song", "album", "playlist", "artist", "channel"};
            // FlowBox allocates homogeneous cells; grid cards must fill those
            // cells so differing cover shapes never leave uneven outer cards.
            valign = compact ? Gtk.Align.START : Gtk.Align.FILL;
            vexpand = !compact;
            add_css_class (compact ? "media-row" : "media-card");
            if (video_row) add_css_class ("video-suggestion-row");
            bool creator = item.kind == "artist" || item.kind == "channel";
            bool square = item.kind != "video" && item.kind != "live";
            bool pin_metadata = !compact && (!square || item.kind == "song");
            if (creator) add_css_class ("creator-card");
            primary = new Gtk.Button ();
            primary.add_css_class ("flat");
            primary.add_css_class ("media-primary");
            primary.hexpand = !compact;
            primary.vexpand = false;
            primary.sensitive = can_open;
            primary.tooltip_text = item.playable ? _("Play %s").printf (item.title) : item.title;
            primary.update_property (Gtk.AccessibleProperty.LABEL, primary.tooltip_text, -1);
            primary.clicked.connect (() => { activated (); });
            var contents = new Gtk.Box (compact ? Gtk.Orientation.HORIZONTAL : Gtk.Orientation.VERTICAL, compact ? 12 : 8);
            contents.hexpand = true;
            contents.vexpand = !compact;
            contents.valign = compact ? Gtk.Align.CENTER : pin_metadata ? Gtk.Align.FILL : Gtk.Align.START;
            artwork = new Artwork (item.artwork_uri, video_row ? false : compact || square, video_row ? 144 : compact ? 48 : creator ? 96 : 160);
            artwork.set_item (item);
            artwork.hexpand = !compact && !creator;
            artwork.halign = compact ? Gtk.Align.START : creator ? Gtk.Align.CENTER : Gtk.Align.FILL;
            if (creator) artwork.add_css_class ("avatar-artwork");

            var overlay = new Gtk.Overlay ();
            overlay.child = artwork;
            if (!compact && item.kind == "video" && !item.live && !item.unavailable) {
                var preview = new HoverPreview (item.id, overlay, primary);
                overlay.add_overlay (preview);
            }
            if (show_duration && (!compact || video_row) && item.playable && (item.live || item.duration != null)) {
                var duration = new Gtk.Label (item.live ? _("LIVE") : duration_text (item.duration ?? 0));
                duration.add_css_class ("duration-badge");
                duration.halign = Gtk.Align.END;
                duration.valign = Gtk.Align.END;
                duration.margin_end = duration.margin_bottom = 8;
                overlay.add_overlay (duration);
            }
            if (item.kind == "video" || item.kind == "live") {
                watch_badge = new Gtk.Label (_("Watched"));
                watch_badge.add_css_class ("duration-badge");
                watch_badge.halign = Gtk.Align.START; watch_badge.valign = Gtk.Align.START;
                watch_badge.margin_start = watch_badge.margin_top = 8;
                watch_badge.can_target = false;
                overlay.add_overlay (watch_badge);
                watch_badge.visible = false;
                watch_progress = new Gtk.ProgressBar ();
                watch_progress.add_css_class ("watch-progress");
                watch_progress.valign = Gtk.Align.END;
                watch_progress.halign = Gtk.Align.FILL;
                watch_progress.margin_start = watch_progress.margin_end = 10;
                watch_progress.can_target = false;
                watch_progress.visible = false;
                overlay.add_overlay (watch_progress);
            }
            primary.child = overlay;
            contents.append (primary);
            var info = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
            info.hexpand = true;
            info.valign = compact ? Gtk.Align.CENTER : pin_metadata ? Gtk.Align.FILL : Gtk.Align.START;
            info.vexpand = pin_metadata;
            if (!compact) {
                info.margin_start = 4;
                info.margin_end = 44;
                info.margin_bottom = creator ? 12 : 6;
            }
            var title = new Gtk.Label (item.title);
            title_label = title;
            title.xalign = 0;
            title.wrap = true;
            title.wrap_mode = Pango.WrapMode.WORD_CHAR;
            title.ellipsize = Pango.EllipsizeMode.END;
            title.lines = title_lines > 0 ? title_lines : video_row ? 2 : compact ? 1 : 2;
            title.max_width_chars = text_width > 0 ? text_width : video_row ? 20 : compact ? 60 : 28;
            if (creator && !compact) title.width_chars = title.max_width_chars = 14;
            title.add_css_class ("heading");
            var title_button = new Gtk.Button ();
            title_button.add_css_class ("flat");
            title_button.add_css_class ("media-title");
            title_button.child = title;
            title_button.hexpand = true;
            title_button.valign = Gtk.Align.START;
            title_button.sensitive = can_open;
            title_button.tooltip_text = primary.tooltip_text;
            title_button.clicked.connect (() => { activated (); });
            info.append (title_button);
            // Let the space below shorter titles grow while keeping the channel
            // and statistics together at the bottom of each video card.
            var metadata_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
            metadata_box.vexpand = pin_metadata;
            metadata_box.valign = pin_metadata ? Gtk.Align.END : Gtk.Align.START;
            string detail = subtitle != "" ? subtitle : item.byline;
            if (detail == "" && !creator) foreach (var person in item.creators)
                detail += (detail == "" ? "" : ", ") + person.title;
            if (creator && (detail == item.title || detail == kind_label (item.kind))) detail = "";
            var channel_line = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            var channel_text = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
            channel_text.hexpand = true;
            if (!square && !video_row && item.creators.length > 0) {
                channel_avatar = new Artwork (null, true, 32);
                channel_avatar.set_item (item.primary_creator);
                channel_avatar.add_css_class ("avatar-artwork");
                channel_avatar.valign = Gtk.Align.CENTER;
                channel_line.append (channel_avatar);
            }
            if (detail != "") {
                Gtk.Widget byline;
                Gtk.Label label;
                if (!creator && (item.creators.length > 0 || search_missing_artist) && (subtitle == "" || subtitle == item.byline)) {
                    var links = new CreatorLinks ();
                    links.set_item (item, item.kind == "song" || item.kind == "album", search_missing_artist);
                    links.creator_requested.connect ((target) => { creator_requested (target); });
                    if (search_missing_artist) links.artist_search_requested.connect (() => { artist_search_requested (); });
                    byline = links;
                    label = links.text;
                } else {
                    label = new Gtk.Label (detail);
                    label.add_css_class ("dim-label");
                    byline = label;
                }
                label.xalign = 0;
                label.ellipsize = Pango.EllipsizeMode.END;
                label.max_width_chars = text_width > 0 ? text_width : video_row ? 20 : compact ? 60 : 28;
                label.add_css_class ("caption");
                if (!square) {
                    label.wrap = true; label.wrap_mode = Pango.WrapMode.WORD_CHAR; label.lines = 2;
                }
                byline.hexpand = true;
                channel_text.append (byline);
            }
            if (item.kind == "album" && item.published_text != null) {
                var year = new Gtk.Label (item.published_text); year.xalign = 0;
                year.add_css_class ("caption"); year.add_css_class ("dim-label"); metadata_box.append (year);
            }
            if (item.kind == "video" || item.kind == "live") {
                string metadata = item.view_count_text ?? "";
                if (item.published_text != null) metadata += (metadata == "" ? "" : " · ") + item.published_text;
                if (metadata != "") {
                    var stats = new Gtk.Label (metadata);
                    stats.xalign = 0;
                    stats.wrap = true;
                    stats.wrap_mode = Pango.WrapMode.WORD_CHAR;
                    stats.max_width_chars = text_width > 0 ? text_width : video_row ? 20 : compact ? 60 : 28;
                    stats.add_css_class ("caption");
                    stats.add_css_class ("dim-label");
                    channel_text.append (stats);
                }
            }
            if (channel_text.get_first_child () != null) channel_line.append (channel_text);
            if (channel_line.get_first_child () != null) metadata_box.prepend (channel_line);
            if (metadata_box.get_first_child () != null) info.append (metadata_box);
            contents.append (info);
            if (compact) append (contents);
            bool collection = collection_item ();
            var actions = new SimpleActionGroup ();
            play_action = new SimpleAction ("play", null);
            play_action.activate.connect (() => { if (collection_item ()) collection_action_requested (this.item, "play"); else activated (); });
            actions.add_action (play_action);
            enqueue_action = new SimpleAction ("enqueue", null);
            enqueue_action.activate.connect (() => { if (collection_item ()) collection_action_requested (this.item, "enqueue"); else enqueue_requested (); });
            actions.add_action (enqueue_action);
            var details = new SimpleAction ("details", null);
            details.activate.connect (() => { details_requested (); });
            details.set_enabled (can_open);
            actions.add_action (details);
            insert_action_group ("mediacard", actions);
            menu = new Menu ();
            if (item.playable || collection) {
                menu.append (_("Play"), "mediacard.play");
                if (collection) {
                    shuffle_action = new SimpleAction ("shuffle", null);
                    shuffle_action.activate.connect (() => { collection_action_requested (this.item, "shuffle"); });
                    actions.add_action (shuffle_action); menu.append (_("Shuffle"), "mediacard.shuffle");
                }
                if (item.playable && item.kind in new string[] {"video", "live"}) {
                    play_next_action = new SimpleAction ("play-next", null);
                    play_next_action.activate.connect (() => { play_next_requested (); });
                    actions.add_action (play_next_action);
                    menu.append (_("Play Next"), "mediacard.play-next");
                }
                menu.append (_("Add to Queue"), "mediacard.enqueue");
            }
            if ((item.kind == "song" && item.playable && !item.live) || (item.kind == "artist" && can_open)) {
                radio_action = new SimpleAction ("radio", null);
                radio_action.activate.connect (() => { if (collection_item ()) collection_action_requested (this.item, "radio"); else radio_requested (); });
                actions.add_action (radio_action);
                menu.append (_("Start Radio"), "mediacard.radio");
            }
            if (can_open) menu.append (_("View Details"), "mediacard.details");
            if (can_open && item.creators.length > 0 && !creator) {
                var creators = new Menu ();
                var open_creator = new SimpleAction ("creator", VariantType.INT32);
                open_creator.activate.connect ((value) => {
                    int index = value.get_int32 ();
                    if (index >= 0 && index < this.item.creators.length) creator_requested (this.item.creators[index]);
                });
                actions.add_action (open_creator);
                for (int i = 0; i < item.creators.length; i++) {
                    if (!square && item.creators[i] != item.primary_creator) continue;
                    var link = new MenuItem (item.creators.length == 1 || !square ?
                        (square ? _("View Artist") : _("View Channel")) : item.creators[i].title, null);
                    link.set_action_and_target_value ("mediacard.creator", new Variant.int32 (i)); creators.append_item (link);
                }
                if (square && item.creators.length > 1) menu.append_submenu (_("Artists"), creators);
                else menu.append_section (null, creators);
            }
            if (can_open && item.album != null) {
                var album = new SimpleAction ("album", null);
                album.activate.connect (() => { creator_requested (this.item.album); }); actions.add_action (album);
                menu.append (_("View Album"), "mediacard.album");
            }
            if (can_open && !item.local_playlist) {
                try {
                    LinkTarget.public_url (item.id, item.kind, share_mode);
                    var copy = new SimpleAction ("copy-link", null);
                    copy.activate.connect (() => { copy_link (); });
                    actions.add_action (copy);
                    var share = new SimpleAction ("share", null);
                    share.activate.connect (() => { share_item (); });
                    actions.add_action (share); menu.append (_("Share…"), "mediacard.share");
                    menu.append (_("Copy Link"), "mediacard.copy-link");
                } catch (LinkError ignored) {}
            }
            if (item.kind == "video" && !item.live && !item.unavailable) {
                watch_action = new SimpleAction ("watch-state", VariantType.STRING);
                watch_action.activate.connect ((value) => { watch_state_requested (value.get_string ()); });
                actions.add_action (watch_action);
                history_menu = new Menu ();
                history_menu.append (_("Mark Watched"), "mediacard.watch-state::watched");
                menu.append_section (null, history_menu);
            }
            options = BrowsePane.menu_button ("view-more-symbolic", _("More Actions for %s").printf (item.title));
            if (defer_menu) ContextMenu.defer_menu (options, menu);
            else options.menu_model = menu;
            options.visible = menu.get_n_items () > 0;
            menu.items_changed.connect (() => { options.visible = menu.get_n_items () > 0; });
            notify["playback-busy"].connect (update_playback_actions);
            update_playback_actions ();
            ContextMenu.bind (this, options);
            options.halign = Gtk.Align.END;
            options.valign = Gtk.Align.CENTER;
            if (compact) {
                append (options);
            } else {
                var surface = new Gtk.Overlay ();
                surface.child = contents;
                surface.vexpand = true;
                options.add_css_class ("flat");
                options.valign = Gtk.Align.END;
                options.margin_end = options.margin_bottom = 4;
                surface.add_overlay (options);
                append (surface);
            }
            // Row padding and the space around metadata are part of the play
            // target too. Child buttons and creator links keep their own actions.
            background_click = new Gtk.GestureClick ();
            background_click.button = Gdk.BUTTON_PRIMARY;
            background_click.released.connect (activate_background);
            add_controller (background_click);
        }

        public void bind_community (CommunityService? service) {
            if (service == null || item.kind != "video" || get_data<CommunityPresentation> ("community-presentation") != null) return;
            var presentation = new CommunityPresentation (this, title_label, artwork, item, service);
            presentation.bind_menu (menu);
            set_data<CommunityPresentation> ("community-presentation", presentation);
        }

        private void activate_background (int presses, double x, double y) {
            if (!primary.sensitive || presses != 1) return;
            var target = pick (x, y, Gtk.PickFlags.DEFAULT);
            if (target == null) return;
            for (; target != null && target != this; target = target.get_parent ()) {
                if (target is Gtk.Button || target is Gtk.MenuButton ||
                    (target is Gtk.Label && ((Gtk.Label) target).get_current_uri () != null)) return;
            }
            background_click.set_state (Gtk.EventSequenceState.CLAIMED);
            activated ();
        }

        internal void bind_playlist_artwork (Storage.Library library) {
            playlist_library = library;
            artwork.viewport_changed.connect (update_playlist_cover);
        }

        internal void refresh_playlist_cover () {
            if (playlist_library != null && artwork.viewport_visible) update_playlist_cover (true);
        }

        private void update_playlist_cover (bool visible) {
            cover_lookup?.cancel ();
            cover_lookup = null;
            if (!visible) return;
            cover_lookup = new Cancellable ();
            load_playlist_cover.begin (cover_lookup);
        }

        private async void load_playlist_cover (Cancellable token) {
            string id = item.id;
            string[] covers = {};
            try {
                yield playlist_library.run_read ((r) => {
                    covers = r.playlists.artwork_uris (id);
                }, token, "playlist-cover");
                if (!token.is_cancelled () && id == item.id) artwork.set_uris (covers);
            } catch (Error e) {
                if (!(e is IOError.CANCELLED || e is Storage.StorageError.NOT_FOUND)) PlaybackCoordinator.diagnostic (e);
            }
        }

        public async void load_creator_artwork (RecommendationService service) {
            try {
                var uri = yield service.creator_artwork (item);
                if (uri != null) { item.artwork_uri = uri; artwork.set_uri (uri); }
            } catch (Error e) { if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e); }
        }

        internal void bind_history_channel_artwork (RecommendationService service) {
            if (channel_avatar == null || channel_artwork != null || MediaItem.valid_artwork_uri (item.primary_creator?.artwork_uri))
                return;
            channel_artwork = service;
            channel_avatar.viewport_changed.connect (channel_visibility_changed);
        }

        private void channel_visibility_changed (bool visible) {
            if (!visible) { channel_lookup?.cancel (); channel_lookup = null; return; }
            var creator = item.primary_creator;
            if (creator == null || !creator.id.has_prefix ("UC") || MediaItem.valid_artwork_uri (creator.artwork_uri) || channel_lookup != null)
                return;
            channel_lookup = new Cancellable ();
            load_channel_artwork.begin (creator, channel_lookup);
        }

        private async void load_channel_artwork (MediaItem creator, Cancellable token) {
            try {
                var uri = yield channel_artwork.creator_artwork (creator, token);
                if (uri != null && !token.is_cancelled ()) {
                    creator.artwork_uri = uri;
                    channel_avatar.set_item (creator);
                }
            } catch (Error ignored) {
            } finally {
                if (channel_lookup == token) channel_lookup = null;
            }
        }

        public void bind_creator_follow (LibraryService service) {
            if (!(item.kind in new string[] {"artist", "channel"}) || follow_state != null) return;
            follow_state = new CreatorFollowState (service, item);
            var actions = new SimpleActionGroup ();
            follow_action = new SimpleAction ("follow", null);
            follow_action.activate.connect (() => { follow_state.save.begin (!follow_state.followed); });
            actions.add_action (follow_action); insert_action_group ("creator", actions);
            follow_menu = new Menu (); menu.append_section (null, follow_menu);
            follow_state.changed.connect (update_follow_menu);
            map.connect (follow_state.connect_state);
            unmap.connect (follow_state.disconnect_state);
            if (get_mapped ()) follow_state.connect_state ();
            update_follow_menu ();
        }

        public void bind_library_actions (LibraryService service, string mode, owned PlaylistAction choose_playlist) {
            bind_creator_follow (service);
            share_mode = mode;
            if (item.kind == "playlist" && !item.local_playlist && !item.unavailable &&
                get_data<SimpleActionGroup> ("public-playlist-actions") == null) {
                var actions = new SimpleActionGroup ();
                var save = new SimpleAction ("save", null);
                save.activate.connect (() => { public_playlist_save_requested (this.item); }); actions.add_action (save);
                insert_action_group ("public-playlist", actions);
                set_data<SimpleActionGroup> ("public-playlist-actions", actions);
                var saved = new Menu (); saved.append (_("Save Public Playlist"), "public-playlist.save");
                menu.append_section (null, saved);
            }
            if (!item.playable || library_actions != null) return;
            library_actions = new MediaLibraryActions (this, service, item, mode, (owned) choose_playlist);
            library_actions.message.connect ((text) => { message (text); });
            menu.append_section (null, library_actions.menu);
        }

        private bool collection_item () {
            return !item.unavailable && item.kind in new string[] {"artist", "album", "playlist"};
        }

        private void update_playback_actions () {
            bool collection = collection_item ();
            // A new song/video selection can replace extraction already in
            // flight; queue mutations still wait for the current operation.
            play_action.set_enabled (item.playable || (collection && !playback_busy));
            enqueue_action.set_enabled ((item.playable || collection) && !playback_busy);
            if (play_next_action != null) play_next_action.set_enabled (item.playable && !playback_busy);
            if (shuffle_action != null) shuffle_action.set_enabled (!playback_busy);
            if (radio_action != null) radio_action.set_enabled (!playback_busy);
            if (watch_action != null) watch_action.set_enabled (!playback_busy);
        }

        private void copy_link () {
            try {
                get_clipboard ().set_text (LinkTarget.public_url (item.id, item.kind, share_mode));
                message (_("Link copied"));
            } catch (LinkError e) { message (_("Could not copy this link")); }
        }

        private void share_item () {
            try { ShareDialog.create (item, null, share_mode).present (this); }
            catch (LinkError e) { message (_("Could not share this item")); }
        }

        internal void set_narrow_row (bool narrow) {
            title_label.lines = narrow ? 2 : 1;
        }

        public void set_video_thumbnail_width (int width) {
            if (!has_css_class ("video-suggestion-row")) return;
            width = int.max (1, width);
            artwork.display_size = width;
            artwork.height_request = width * 9 / 16;
        }

        private void update_follow_menu () {
            follow_action.set_enabled (follow_state.sensitive);
            follow_menu.remove_all ();
            follow_menu.append (follow_state.caption, "creator.follow");
        }

        public override void dispose () {
            channel_lookup?.cancel ();
            if (follow_state != null) follow_state.disconnect_state ();
            if (library_actions != null) library_actions.disconnect_state ();
            base.dispose ();
        }

        internal bool open_context_menu () {
            return get_data<ContextMenu> ("context-menu").popup ();
        }

        public void set_watch_state (Storage.WatchState state) {
            if (watch_badge == null) return;
            if (history_menu != null) {
                history_menu.remove_all ();
                history_menu.append (state.completed ? _("Mark Unwatched") : _("Mark Watched"),
                    state.completed ? "mediacard.watch-state::unwatched" : "mediacard.watch-state::watched");
                if (state.seconds > 0) history_menu.append (_("Reset Progress"), "mediacard.watch-state::reset");
            }
            watch_badge.visible = !item.live && state.completed;
            double duration = item.duration ?? state.duration;
            double fraction = state.completed ? 1 : duration > 0 ? double.min (1, state.seconds / duration) : 0;
            watch_progress.fraction = fraction;
            watch_progress.visible = !item.live && !state.completed && fraction > 0 && fraction < 1;
            watch_progress.tooltip_text = _("Playback position: %s").printf (duration_text (state.seconds));
            primary.update_property (Gtk.AccessibleProperty.DESCRIPTION,
                (watch_badge.visible ? _("Watched") : "") + (state.seconds > 0 ? " · " + duration_text (state.seconds) : ""), -1);
        }

        public static string duration_text (double seconds) {
            int value = seconds.is_finite () ? (int) double.max (0, seconds) : 0;
            return value >= 3600 ? "%d:%02d:%02d".printf (value / 3600, value / 60 % 60, value % 60) :
                "%d:%02d".printf (value / 60, value % 60);
        }

        public static string kind_label (string kind) {
            switch (kind) {
                case "video": return _("Video");
                case "live": return _("Live");
                case "song": return _("Song");
                case "album": return _("Album");
                case "playlist": return _("Playlist");
                case "artist": return _("Artist");
                case "channel": return _("Channel");
                default: return "";
            }
        }
    }

    // Virtual lists share the card actions, with compact landscape thumbnails
    // for video queues and square artwork for songs.
    public class MediaRow : Gtk.Box {
        internal MediaCard card;
        private Gtk.Box contents;
        private Gtk.Label? status;
        public string title { get { return card.item.title; } }
        public string subtitle {
            get { return status == null ? card.item.byline : status.label; }
            set {
                if (status == null) {
                    status = new Gtk.Label (""); status.xalign = 0;
                    status.wrap = true; status.margin_start = 60;
                    status.add_css_class ("caption"); status.add_css_class ("dim-label");
                    contents.append (status);
                }
                status.label = value;
            }
        }
        public signal void activated ();
        public signal void creator_requested (MediaItem creator);

        public MediaRow (MediaItem item, bool show_duration = true, bool video_row = false) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 2);
            // QueueWatch observes the popover for watchable videos immediately.
            card = new MediaCard (item, true, "", 2, video_row, 0, show_duration, false, item.kind == "song");
            if (video_row) card.set_video_thumbnail_width (112);
            card.remove_css_class ("media-row");
            card.options.visible = false;
            card.activated.connect (() => { activated (); });
            card.creator_requested.connect ((creator) => { creator_requested (creator); });
            contents = new Gtk.Box (Gtk.Orientation.VERTICAL, 2); contents.append (card);
            append (contents);
        }

        public void add_suffix (Gtk.Widget widget) { card.append (widget); }
    }

    // Horizontal scrolling allocates the row at its natural width. Measure its
    // height at that same width so expanding square covers leave enough space
    // for the title, metadata, and actions below them.
    private class CarouselContent : Gtk.Widget {
        private Gtk.Box row;
        public CarouselContent (Gtk.Box row) { this.row = row; row.set_parent (this); }

        public override Gtk.SizeRequestMode get_request_mode () { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            if (orientation == Gtk.Orientation.VERTICAL) {
                int minimum_width, natural_width, minimum_width_baseline, natural_width_baseline;
                row.measure (Gtk.Orientation.HORIZONTAL, -1, out minimum_width, out natural_width,
                    out minimum_width_baseline, out natural_width_baseline);
                for_size = natural_width;
            }
            row.measure (orientation, for_size, out minimum, out natural, out minimum_baseline, out natural_baseline);
            if (orientation == Gtk.Orientation.HORIZONTAL) minimum = natural;
        }

        public override void size_allocate (int width, int height, int baseline) {
            if (row.halign == Gtk.Align.START) {
                int minimum, natural, minimum_baseline, natural_baseline;
                row.measure (Gtk.Orientation.HORIZONTAL, -1, out minimum, out natural, out minimum_baseline, out natural_baseline);
                width = int.min (width, natural);
            }
            row.allocate (width, height, baseline, null);
        }
        public override void snapshot (Gtk.Snapshot snapshot) { snapshot_child (row, snapshot); }
        public override void dispose () {
            if (row != null) { row.unparent (); row = null; }
            base.dispose ();
        }
    }

    // A single scrollable row keeps uploads close to the subscription heading.
    public class CreatorCarousel : Gtk.Box {
        private Gtk.Box cards;
        private PageScroller paging;
        private int tile_width;
        private Gtk.ScrolledWindow scroll;
        private Gtk.Box controls;
        private Gtk.Button previous;
        private Gtk.Button next;
        private uint visibility_source;
        public signal void activated (MediaItem item);
        public signal void details_requested (MediaItem item);

        public CreatorCarousel (Gtk.Box? controls_host = null, bool uniform = true, int tile_width = 224) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 6);
            this.tile_width = tile_width;
            add_css_class ("creator-carousel");
            margin_start = margin_end = 18;
            scroll = new Gtk.ScrolledWindow ();
            // The header arrows provide scrolling controls without a scrollbar
            // covering the bottom edges of the cards. Touchpad scrolling and
            // scrolling focused cards into view remain available.
            scroll.hscrollbar_policy = Gtk.PolicyType.EXTERNAL;
            scroll.vscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.propagate_natural_height = true;
            cards = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 16);
            cards.homogeneous = uniform;
            cards.halign = uniform ? Gtk.Align.START : Gtk.Align.FILL;
            cards.margin_start = cards.margin_end = 6;
            cards.margin_top = 8; cards.margin_bottom = 14;
            scroll.child = new CarouselContent (cards);
            controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            controls.halign = Gtk.Align.END;
            previous = BrowsePane.icon_button ("go-previous-symbolic", _("Previous Creators"));
            next = BrowsePane.icon_button ("go-next-symbolic", _("Next Creators"));
            paging = new PageScroller (scroll);
            previous.clicked.connect (() => { paging.page (-1); });
            next.clicked.connect (() => { paging.page (1); });
            scroll.hadjustment.changed.connect (bounds_changed);
            scroll.hadjustment.value_changed.connect (update_buttons);
            controls.append (previous); controls.append (next);
            if (controls_host != null) {
                controls_host.append (controls);
                controls.bind_property ("visible", controls_host, "visible", BindingFlags.SYNC_CREATE);
            } else append (controls);
            append (scroll);
        }

        private void bounds_changed () {
            // The adjustment changes during allocation. Defer heading changes
            // so they cannot invalidate the current frame.
            var adjustment = scroll.hadjustment;
            if (visibility_source == 0 && controls.visible != (adjustment.upper > adjustment.page_size))
                visibility_source = Idle.add (update_visibility);
            update_buttons ();
        }

        private bool update_visibility () {
            visibility_source = 0;
            controls.visible = scroll.hadjustment.upper > scroll.hadjustment.page_size;
            return Source.REMOVE;
        }

        private void update_buttons () {
            var adjustment = scroll.hadjustment;
            previous.sensitive = adjustment.value > 0;
            next.sensitive = adjustment.value < adjustment.upper - adjustment.page_size;
        }

        private void activate_card (MediaCard card) { activated (card.item); }
        private void show_details (MediaCard card) { details_requested (card.item); }

        public MediaCard add_item (MediaItem item) {
            var card = new MediaCard (item);
            card.hexpand = false; card.vexpand = false;
            card.width_request = int.min (200, tile_width);
            card.activated.connect (activate_card);
            card.details_requested.connect (show_details);
            card.creator_requested.connect ((creator) => { details_requested (creator); });
            cards.append (item.kind == "video" || item.kind == "live" ? (Gtk.Widget) card : new MediaCardTile (card, tile_width));
            return card;
        }
    }

    private class MediaGroup : Gtk.Box {
        public string kind;
        public Gtk.FlowBox grid;
        public Gtk.Box rows;
        public Gtk.Label heading;

        public MediaGroup (string kind, string title) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 8);
            this.kind = kind;
            heading = new Gtk.Label (title);
            heading.xalign = 0; heading.add_css_class ("title-3");
            heading.margin_start = 4; heading.visible = false;
            append (heading);
            grid = new Gtk.FlowBox ();
            grid.selection_mode = Gtk.SelectionMode.NONE;
            grid.homogeneous = true;
            grid.min_children_per_line = 1;
            grid.max_children_per_line = 20;
            grid.halign = Gtk.Align.START;
            grid.column_spacing = 12; grid.row_spacing = 16;
            grid.add_css_class ("media-grid"); grid.visible = false;
            append (grid);
            rows = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            rows.visible = false; append (rows);
        }
    }

    public class MediaCollection : Gtk.Box {
        private MediaGroup[] groups = {};
        private bool compact;
        private bool song_cards;
        private bool video_rows;
        private int video_thumbnail_width = 144;
        private Storage.Library? activity_library;
        private string activity_mode = "video";
        private ulong activity_handler;
        private bool activity_loading;
        private bool activity_dirty;
        private uint64 generation;
        private MediaCard[] cards = {};
        public uint count { get; private set; }
        public signal void activated (MediaItem item);
        public signal void enqueue_requested (MediaItem item);
        public signal void details_requested (MediaItem item);
        public signal void radio_requested (MediaItem item);
        public signal void watch_state_requested (MediaItem item, string action);
        public signal void card_added (MediaCard card);

        public MediaCollection (bool compact = false, bool song_cards = false) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 20);
            this.compact = compact; this.song_cards = song_cards;
            margin_start = margin_end = 18;
            margin_top = margin_bottom = 12;
            valign = Gtk.Align.START;
            map.connect (() => {
                if (activity_library == null) return;
                activity_handler = activity_library.activity_changed.connect ((id, mode) => {
                    if (mode != activity_mode) return;
                    foreach (var card in cards) if (id == "*" || card.item.id == id) { refresh_activity.begin (); break; }
                });
                refresh_activity.begin ();
            });
            unmap.connect (() => {
                if (activity_library != null && activity_handler != 0) activity_library.disconnect (activity_handler);
                activity_handler = 0;
            });
        }

        private MediaGroup group_for (string kind) {
            string key = kind == "live" ? "video" : kind;
            foreach (var group in groups) if (group.kind == key) return group;
            string title;
            switch (key) {
                case "video": title = _("Videos"); break;
                case "song": title = _("Songs"); break;
                case "channel": title = _("Channels"); break;
                case "artist": title = _("Artists"); break;
                case "album": title = _("Albums"); break;
                default: title = _("Playlists"); break;
            }
            var group = new MediaGroup (key, title);
            groups += group; append (group);
            foreach (var section in groups) section.heading.visible = groups.length > 1;
            return group;
        }

        public MediaCard add_item (MediaItem item, string subtitle = "") {
            bool video_row = video_rows && (item.kind == "video" || item.kind == "live");
            bool as_row = video_row || compact || (!song_cards && item.kind == "song");
            var card = new MediaCard (item, as_row, subtitle, 0, video_row);
            if (video_row) card.set_video_thumbnail_width (video_thumbnail_width);
            card.activated.connect (() => { activated (item); });
            card.enqueue_requested.connect (() => { enqueue_requested (item); });
            card.details_requested.connect (() => { details_requested (item); });
            card.creator_requested.connect ((creator) => { details_requested (creator); });
            card.radio_requested.connect (() => { radio_requested (item); });
            card.watch_state_requested.connect ((action) => { watch_state_requested (item, action); });
            var group = group_for (item.kind);
            if (as_row) { group.rows.append (card); group.rows.visible = true; }
            else {
                // A 312px tile fits three across the default Home window and
                // one at the minimum width, including grid and page margins.
                group.grid.insert (new MediaCardTile (card, group.kind == "video" ? 312 : 224), -1);
                group.grid.visible = true;
            }
            count++; cards += card;
            card_added (card);
            if (get_mapped ()) refresh_activity.begin ();
            return card;
        }

        public void set_video_rows (bool enabled) {
            if (video_rows == enabled) return;
            video_rows = enabled;
            // Rebuild only the presentation; keep item identities, order and
            // pagination intact, and reapply the caller's card actions.
            var previous = cards;
            clear ();
            foreach (var card in previous) add_item (card.item, card.subtitle);
        }

        public void set_video_thumbnail_width (int width) {
            width = int.max (1, width);
            if (video_thumbnail_width == width) return;
            video_thumbnail_width = width;
            foreach (var card in cards) card.set_video_thumbnail_width (width);
        }

        public void bind_activity (Storage.Library library, string mode = "video") {
            activity_library = library; activity_mode = mode;
        }

        private async void refresh_activity () {
            if (activity_library == null || !get_mapped ()) return;
            if (activity_loading) { activity_dirty = true; return; }
            activity_loading = true;
            do {
                activity_dirty = false;
                uint64 serial = generation;
                MediaCard[] targets = {};
                string[] ids = {};
                foreach (var card in cards) if (card.item.kind == "video" || card.item.kind == "live") {
                    targets += card; ids += card.item.id;
                }
                Storage.WatchState[] states = {};
                try {
                    if (ids.length > 0) yield activity_library.run_read ((r) => {
                        foreach (string id in ids) states += r.activity.watch_state (id, activity_mode);
                    });
                    if (get_mapped () && serial == generation)
                        for (int i = 0; i < targets.length; i++) targets[i].set_watch_state (states[i]);
                } catch (Error e) { PlaybackCoordinator.diagnostic (e); }
            } while (activity_dirty && get_mapped ());
            activity_loading = false;
        }

        public void clear () {
            generation++; cards = {};
            foreach (var group in groups) remove (group);
            groups = {}; count = 0;
        }
    }
}
