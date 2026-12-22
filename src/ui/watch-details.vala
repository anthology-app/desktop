namespace Anthology {
    // Keep creator credits and wrapping actions responsive without nesting two
    // GtkFlowBoxes, whose height probes can ask inner children for width zero.
    internal class WatchActionLayout : Gtk.Widget {
        private Gtk.Box creators;
        private Gtk.FlowBox actions;
        public WatchActionLayout (Gtk.Box creators, Gtk.FlowBox actions) {
            this.creators = creators; this.actions = actions;
            creators.set_parent (this); actions.set_parent (this);
        }
        private void sizes (int width, out int action_width, out int creator_width, out int creator_height,
                            out int action_height, out bool stacked) {
            int minimum, natural, creator_minimum;
            actions.measure (Gtk.Orientation.HORIZONTAL, -1, out minimum, out natural, null, null);
            action_width = int.max (minimum, int.min (width, natural));
            bool has_creators = creators.visible;
            stacked = has_creators && width - action_width < 180;
            creators.measure (Gtk.Orientation.HORIZONTAL, -1, out creator_minimum, out natural, null, null);
            creator_width = int.max (creator_minimum, stacked ? width : width - action_width - 12);
            creator_height = 0;
            if (has_creators) creators.measure (Gtk.Orientation.VERTICAL, creator_width, out minimum, out creator_height, null, null);
            actions.measure (Gtk.Orientation.VERTICAL, action_width, out minimum, out action_height, null, null);
        }
        public override Gtk.SizeRequestMode get_request_mode () { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }
        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            minimum_baseline = natural_baseline = -1;
            if (orientation == Gtk.Orientation.HORIZONTAL) {
                int creator_minimum, creator_natural;
                actions.measure (orientation, -1, out minimum, out natural, null, null);
                creators.measure (orientation, -1, out creator_minimum, out creator_natural, null, null);
                minimum = int.max (minimum, creator_minimum);
                natural += creators.visible ? creator_natural + 12 : 0;
            } else {
                int action_width, creator_width, creator_height, action_height; bool stacked;
                sizes (for_size < 0 ? 600 : for_size, out action_width, out creator_width, out creator_height, out action_height, out stacked);
                minimum = natural = stacked ? creator_height + 8 + action_height : int.max (creator_height, action_height);
            }
        }
        public override void size_allocate (int width, int height, int baseline) {
            int action_width, creator_width, creator_height, action_height; bool stacked;
            sizes (width, out action_width, out creator_width, out creator_height, out action_height, out stacked);
            bool rtl = get_direction () == Gtk.TextDirection.RTL;
            if (creators.visible) {
                var creator_position = Graphene.Point ().init (rtl && !stacked ? width - creator_width : 0,
                    stacked ? 0 : int.max (0, (height - creator_height) / 2));
                creators.allocate (creator_width, creator_height, -1, new Gsk.Transform ().translate (creator_position));
            }
            var action_position = Graphene.Point ().init (rtl ? 0 : width - action_width,
                stacked ? creator_height + 8 : int.max (0, (height - action_height) / 2));
            actions.allocate (action_width, action_height, -1, new Gsk.Transform ().translate (action_position));
        }
        public override void snapshot (Gtk.Snapshot snapshot) {
            if (creators.visible) snapshot_child (creators, snapshot);
            snapshot_child (actions, snapshot);
        }
        public override void dispose () {
            if (creators != null) { creators.unparent (); creators = null; }
            if (actions != null) { actions.unparent (); actions = null; }
            base.dispose ();
        }
    }

    // Pango's line limit applies per paragraph, so build a preview from the
    // first rendered lines instead of relying on Gtk.Label.lines to hide text.
    internal class DescriptionLayout : Gtk.Widget {
        private const int PREVIEW_LINES = 4;
        private Gtk.Box content;
        private Gtk.Label label;
        private Gtk.Button toggle;
        private string full_text = "";
        private bool expanded;
        private uint check_idle;
        private bool stopping;

        public DescriptionLayout (Gtk.Box content, Gtk.Label label, Gtk.Button toggle) {
            this.content = content; this.label = label; this.toggle = toggle;
            content.set_parent (this);
            map.connect (queue_check);
            toggle.clicked.connect (() => {
                expanded = !expanded;
                update_description (label.get_width ());
            });
        }

        public void set_text (string text) {
            full_text = text.replace ("\r\n", "\n").replace ("\r", "\n")
                .replace ("\u2028", "\n").replace ("\u2029", "\n").chomp ();
            expanded = false;
            update_description (label.get_width ());
        }

        private void update_description (int width) {
            var layout = label.create_pango_layout (full_text);
            layout.set_width ((width > 0 ? width : 600) * Pango.SCALE);
            layout.set_wrap (label.wrap_mode);
            bool needed = layout.get_line_count () > PREVIEW_LINES;
            string markup;
            if (!expanded && needed) {
                var last = layout.get_line_readonly (PREVIEW_LINES - 1);
                int end = last.start_index + last.length;
                // Leave room for the ellipsis without adding another line.
                // Pango indices and UTF-8 cursor movement both use byte offsets.
                while (true) {
                    string preview = full_text.substring (0, end).chomp ();
                    end = preview.length;
                    layout.set_text (preview + "…", -1);
                    if (layout.get_line_count () <= PREVIEW_LINES || end == 0) break;
                    unichar previous;
                    full_text.get_prev_char (ref end, out previous);
                }
                markup = WatchDetails.description_markup (full_text, end) + "…";
            } else markup = WatchDetails.description_markup (full_text);
            if (label.label != markup) label.set_markup (markup);
            label.lines = expanded ? -1 : PREVIEW_LINES;
            label.ellipsize = expanded ? Pango.EllipsizeMode.NONE : Pango.EllipsizeMode.END;
            toggle.visible = needed;
            toggle.label = expanded ? _("Show Less") : _("Show More");
            toggle.update_state (Gtk.AccessibleState.EXPANDED, expanded, -1);
        }

        private void queue_check () {
            if (stopping || check_idle != 0) return;
            check_idle = Idle.add (() => {
                check_idle = 0;
                if (!get_mapped () || label.get_width () <= 0) return Source.REMOVE;
                update_description (label.get_width ());
                return Source.REMOVE;
            });
        }

        public override Gtk.SizeRequestMode get_request_mode () { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }
        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            content.measure (orientation, for_size, out minimum, out natural, out minimum_baseline, out natural_baseline);
        }
        public override void size_allocate (int width, int height, int baseline) {
            content.allocate (width, height, baseline, null); queue_check ();
        }
        public override void snapshot (Gtk.Snapshot snapshot) { snapshot_child (content, snapshot); }
        public void stop () {
            stopping = true;
            if (check_idle != 0) { Source.remove (check_idle); check_idle = 0; }
        }
        public override void dispose () {
            stop ();
            if (content != null) { content.unparent (); content = null; }
            base.dispose ();
        }
    }

    // Metadata and a separate suggestions widget share one request lifecycle.
    // The player places them in the same scrolling page or beside the video.
    public class WatchDetails : Gtk.Box {
        public bool working { get { return requests > 0 || comments.working || timeline.working; } }
        public Gtk.Box suggestions { get; private set; }
        public PlaybackCoordinator? playback { get; set; }
        private Gtk.Button highlight;
        private ulong highlight_handler;
        private ulong suggestion_handler;
        private PlaybackCoordinator? highlight_source;
        public signal void browse_requested ();
        private BrowsePane source;
        private Provider provider;
        private LibraryService? service;
        private MediaItem? current;
        private string current_signature = "";
        private Gtk.Label heading;
        private CommunityPresentation? community_presentation;
        private Gtk.Label description;
        private DescriptionLayout description_box;
        private Gtk.Button expand_description;
        private WatchTimeline timeline;
        private WatchComments comments;
        private Gtk.Box creators;
        private Gtk.FlowBox actions;
        private Gtk.Label status;
        private Gtk.Button retry;
        private VirtualRelatedView related;
        private MediaLikeButton? like;
        private Gtk.MenuButton dislikes;
        private Gtk.Label estimate;
        private Gtk.ProgressBar ratio;
        private Gtk.Label dislike_label;
        private ulong community_handler;
        private ulong playback_handler;
        private ulong activity_handler;
        private SimpleAction? enqueue_action;
        private SimpleAction? watch_action;
        private Menu? history_menu;
        private uint64 dislike_generation;
        private string? related_continuation;
        private GenericSet<string> related_cursors = new GenericSet<string> (str_hash, str_equal);
        private uint related_pages;
        private bool related_loading;
        private LoadingIndicator paging;
        private MediaSkeletons placeholders;
        private Gtk.ScrolledWindow? scroll;
        private ulong scroll_value_handler;
        private ulong scroll_size_handler;
        private Cancellable cancel = new Cancellable ();
        private int requests;
        private uint64 generation;
        private bool closing;

        public WatchDetails (BrowsePane source, Provider provider, LibraryService? service) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 16);
            this.source = source; this.provider = provider; this.service = service;
            playback_handler = source.notify["playback-busy"].connect (update_playback_actions);
            if (service != null) activity_handler = service.library.activity_changed.connect ((id, mode) => {
                if (current != null && mode == source.section && (id == "*" || id == current.id)) load_watch_state.begin ();
            });
            add_css_class ("watch-details");
            valign = Gtk.Align.START;
            margin_top = margin_bottom = 18;
            heading = new Gtk.Label (""); heading.xalign = 0; heading.wrap = true;
            heading.wrap_mode = Pango.WrapMode.WORD_CHAR;
            heading.add_css_class ("title-2");
            append (heading);
            creators = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            creators.hexpand = true;
            actions = new Gtk.FlowBox ();
            actions.selection_mode = Gtk.SelectionMode.NONE;
            actions.min_children_per_line = actions.max_children_per_line = 1;
            actions.halign = Gtk.Align.END; actions.valign = Gtk.Align.CENTER;
            actions.add_css_class ("watch-actions");
            actions.column_spacing = actions.row_spacing = 8;
            var channel_actions = new WatchActionLayout (creators, actions);
            channel_actions.add_css_class ("watch-actions"); append (channel_actions);
            highlight = BrowsePane.labeled_button (_("Jump to Highlight"), "go-next-symbolic");
            highlight.halign = Gtk.Align.START;
            highlight.visible = false; append (highlight);
            highlight.clicked.connect (() => {
                if (playback != null && highlight.visible) playback.jump_highlight ();
            });
            notify["playback"].connect (() => {
                if (highlight_source != null && highlight_handler != 0) highlight_source.disconnect (highlight_handler);
                if (highlight_source != null && suggestion_handler != 0) highlight_source.disconnect (suggestion_handler);
                highlight_source = playback; highlight_handler = suggestion_handler = 0;
                timeline.set_playback (playback);
                if (highlight_source != null) {
                    highlight_handler = highlight_source.notify["highlight-position"].connect (update_highlight);
                    suggestion_handler = highlight_source.notify["video-suggestion"].connect (update_related_suggestion);
                }
                update_highlight ();
                update_related_suggestion ();
            });
            var description_content = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            description = new Gtk.Label (""); description.xalign = 0;
            description.wrap = true; description.wrap_mode = Pango.WrapMode.WORD_CHAR;
            description.selectable = true; description.lines = 4; description.ellipsize = Pango.EllipsizeMode.END;
            description.add_css_class ("video-description");
            description_content.append (description);
            expand_description = new Gtk.Button.with_label (_("Show More"));
            expand_description.visible = false;
            expand_description.halign = Gtk.Align.START; expand_description.add_css_class ("flat");
            description_content.append (expand_description);
            description_box = new DescriptionLayout (description_content, description, expand_description);
            append (description_box);
            timeline = new WatchTimeline (new PublicMedia (provider)); append (timeline);
            comments = new WatchComments (provider); append (comments);
            dislikes = new Gtk.MenuButton ();
            dislikes.child = action_content ("thumbs-down-symbolic", _("Dislike"), out dislike_label);
            var details = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            details.margin_top = details.margin_bottom = details.margin_start = details.margin_end = 8;
            estimate = new Gtk.Label (""); estimate.wrap = true; estimate.max_width_chars = 28;
            ratio = new Gtk.ProgressBar (); ratio.show_text = true;
            details.append (estimate); details.append (ratio);
            var popover = new Gtk.Popover (); popover.child = details;
            dislikes.popover = popover;
            dislikes.tooltip_text = _("Estimated dislikes from Return YouTube Dislike");
            dislikes.visible = false;
            dislikes.notify["visible"].connect (update_action_columns);
            if (source.community != null) community_handler = source.community.dislikes_changed.connect (() => { load_dislikes.begin (); });
            suggestions = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            suggestions.add_css_class ("watch-suggestions");
            suggestions.valign = Gtk.Align.START;
            var divider = new Gtk.Separator (Gtk.Orientation.HORIZONTAL);
            divider.add_css_class ("watch-section-divider"); divider.margin_start = divider.margin_end = 24;
            suggestions.append (divider);
            var suggestions_heading = BrowsePane.section_label (_("Suggestions"));
            suggestions_heading.margin_top = 12; suggestions.append (suggestions_heading);
            status = BrowsePane.status_label (); suggestions.append (status);
            retry = new Gtk.Button.with_label (_("Try Again"));
            retry.halign = Gtk.Align.START; retry.margin_start = 24;
            retry.visible = false; retry.clicked.connect (() => { load_related.begin (related_continuation != null, true); }); suggestions.append (retry);
            placeholders = new MediaSkeletons (true, 3); placeholders.visible = false; suggestions.append (placeholders);
            related = new VirtualRelatedView (service == null ? null : service.library, source.section);
            related.card_bound.connect ((card) => {
                var item = card.item;
                source.configure_media_card (card);
                card.watch_state_requested.connect ((action) => { source.watch_state_requested (item, action); });
                card.activated.connect (() => {
                    source.activate_item (item);
                    if (!item.playable) browse_requested ();
                });
                card.enqueue_requested.connect (() => { source.play_requested (item, true); });
                card.radio_requested.connect (() => { source.radio_requested (item); });
                card.details_requested.connect (() => { open_details (item); });
                card.creator_requested.connect (open_details);
            });
            suggestions.append (related);
            paging = new LoadingIndicator (_("Loading suggestions…")); paging.halign = Gtk.Align.CENTER;
            suggestions.append (paging);
            map.connect (() => {
                timeline.set_watch_mapped (true);
                for (var parent = get_parent (); parent != null; parent = parent.get_parent ()) {
                    if (!(parent is Gtk.ScrolledWindow)) continue;
                    scroll = (Gtk.ScrolledWindow) parent;
                    scroll_value_handler = scroll.vadjustment.value_changed.connect (check_pagination);
                    scroll_size_handler = scroll.vadjustment.changed.connect (check_pagination);
                    break;
                }
                check_pagination ();
            });
            unmap.connect (() => {
                timeline.set_watch_mapped (false);
                if (scroll != null) {
                    scroll.vadjustment.disconnect (scroll_value_handler);
                    scroll.vadjustment.disconnect (scroll_size_handler);
                    scroll = null;
                }
            });
            suggestions.visible = visible = false;
        }

        public void set_suggestions_thumbnail_width (int thumbnail_width) {
            related.set_thumbnail_width (thumbnail_width);
        }

        public void set_item (MediaItem? item) {
            if (closing) return;
            timeline.set_item (item);
            string next_signature = item == null ? "" : item.display_signature ();
            if (current == item && current_signature == next_signature) {
                update_highlight ();
                if (item != null && community_presentation == null) heading.label = item.title;
                return;
            }
            ContextMenu.bind (this, null);
            generation++;
            cancel.cancel (); cancel = new Cancellable ();
            current = item; current_signature = next_signature; related.clear ();
            update_highlight ();
            enqueue_action = watch_action = null; history_menu = null;
            related_continuation = null; related_pages = 0; related_loading = false; retry.visible = false;
            related_cursors.remove_all ();
            paging.loading = false; placeholders.visible = false;
            suggestions.update_state (Gtk.AccessibleState.BUSY, false, -1);
            suggestions.visible = visible = item != null;
            comments.set_item (source.section == "video" ? item : null);
            if (item == null) return;
            heading.label = item.title;
            if (source.section == "video" && source.community != null) {
                if (community_presentation == null)
                    community_presentation = new CommunityPresentation (this, heading, null, item, source.community);
                else community_presentation.set_item (item);
            }
            description_box.set_text (item.description ?? "");
            description_box.visible = source.section == "video" && (item.description ?? "").strip () != "";
            while (creators.get_first_child () != null) creators.remove (creators.get_first_child ());
            bool primary_only = source.section == "video" || item.kind == "video" || item.kind == "live" || item.live;
            var primary = item.primary_creator;
            foreach (var creator in item.creators) {
                if (primary_only && creator != primary) continue;
                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
                var avatar = new Artwork (creator.artwork_uri, true, 40);
                avatar.set_item (creator); avatar.add_css_class ("avatar-artwork"); row.append (avatar);
                if (creator.artwork_uri == null) load_creator_artwork.begin (creator, avatar, generation);
                var name = new Gtk.Button.with_label (creator.title); name.add_css_class ("flat");
                name.halign = Gtk.Align.START; name.hexpand = true;
                var label = name.child as Gtk.Label;
                label.ellipsize = Pango.EllipsizeMode.END;
                name.clicked.connect (() => {
                    var target = new MediaItem (creator.id, source.section == "music" ? "artist" : "channel", creator.title);
                    target.artwork_uri = creator.artwork_uri;
                    open_details (target);
                });
                row.append (name); creators.append (row);
            }
            if (item.creators.length == 0 && item.byline != "") {
                var byline = new Gtk.Label (item.byline); byline.xalign = 0;
                byline.ellipsize = Pango.EllipsizeMode.END; byline.add_css_class ("dim-label");
                creators.append (byline);
            }
            creators.visible = creators.get_first_child () != null;
            if (dislikes.get_parent () is Gtk.FlowBoxChild)
                actions.remove (dislikes.get_parent ());
            while (actions.get_first_child () != null) actions.remove (actions.get_first_child ());
            like = null;
            var menu = new Menu ();
            var group = new SimpleActionGroup ();
            enqueue_action = new SimpleAction ("enqueue", null);
            enqueue_action.activate.connect (() => { source.play_requested (item, true); });
            group.add_action (enqueue_action); menu.append (_("Add to Queue"), "watch.enqueue");
            var share = new SimpleAction ("share", null);
            share.set_enabled ((item.kind in new string[] {"video", "song", "live"}) && Regex.match_simple ("^[A-Za-z0-9_-]{11}$", item.id));
            share.activate.connect (() => { show_share (item); });
            group.add_action (share); menu.append (_("Share…"), "watch.share");
            var copy = new SimpleAction ("copy-link", null);
            copy.set_enabled (share.get_enabled ());
            copy.activate.connect (() => {
                try { get_clipboard ().set_text (LinkTarget.share_url (item.id, null, source.section)); source.message (_("Link copied")); }
                catch (LinkError e) { source.message (_("Could not copy this link")); }
            });
            group.add_action (copy); menu.append (_("Copy Link"), "watch.copy-link");
            if (service != null) {
                like = new MediaLikeButton (service, item, source.section);
                like.halign = Gtk.Align.START;
                like.operation_started.connect (() => { requests++; });
                like.operation_finished.connect (() => { requests--; });
                like.message.connect ((text) => { source.message (text); });
                actions.insert (like, -1);
                if (item.kind == "video" && !item.live) {
                    watch_action = new SimpleAction ("watch-state", VariantType.STRING);
                    watch_action.activate.connect ((value) => { source.watch_state_requested (item, value.get_string ()); });
                    group.add_action (watch_action);
                    history_menu = new Menu ();
                    history_menu.append (_("Mark Watched"), "watch.watch-state::watched");
                    menu.append_section (null, history_menu);
                }
            }
            insert_action_group ("watch", group);
            var more = BrowsePane.menu_button ("view-more-symbolic", _("More Media Actions"));
            more.insert_action_group ("watch", group);
            if (service != null) {
                var library_actions = new MediaLibraryActions (more, service, item, source.section, () => {
                    if (source.library_pane != null) source.library_pane.choose_playlist.begin (item);
                });
                library_actions.message.connect ((text) => { source.message (text); });
                menu.append_section (null, library_actions.menu);
                more.set_data<MediaLibraryActions> ("library-actions", library_actions);
            }
            if (community_presentation != null) community_presentation.bind_menu (menu);
            more.menu_model = menu; more.halign = Gtk.Align.END;
            actions.insert (more, -1);
            ContextMenu.bind (this, more);
            if (dislikes.get_parent () != null) {
                var parent = dislikes.get_parent () as Gtk.FlowBoxChild;
                if (parent != null) actions.remove (parent);
            }
            actions.insert (dislikes, like != null ? 1 : 0);
            dislikes.bind_property ("visible", dislikes.get_parent (), "visible", BindingFlags.SYNC_CREATE);
            update_action_columns ();
            update_playback_actions ();
            load_watch_state.begin ();
            load_dislikes.begin ();
            load_related.begin ();
        }

        private void update_action_columns () {
            // GtkFlowBox reserves spacing up to its configured maximum.
            actions.max_children_per_line = 1 + (like != null ? 1U : 0U) + (dislikes.visible ? 1U : 0U);
        }

        private void show_share (MediaItem item) {
            if (closing) return;
            double? position = null;
            if (!item.live && item.kind == "video" && playback != null && playback.mode == source.section &&
                playback.loaded && !playback.busy && playback.current_item != null && playback.current_item.id == item.id && playback.backend.seekable) {
                double current_position = playback.backend.position;
                if (current_position.is_finite ()) {
                    current_position = double.max (0, current_position);
                    double duration = playback.backend.duration;
                    if (duration.is_finite () && duration > 0) current_position = double.min (current_position, duration);
                    position = current_position;
                }
            }
            try { ShareDialog.create (item, position, source.section).present (this); }
            catch (LinkError e) { PlaybackCoordinator.diagnostic (e); }
        }

        private void update_highlight () {
            highlight.visible = !closing && source.section == "video" && current != null && playback != null &&
                playback.loaded && !playback.busy && playback.mode == "video" && playback.current_item != null &&
                playback.current_item.id == current.id && playback.highlight_position >= 0;
        }

        private static Gtk.Box action_content (string icon, string text, out Gtk.Label label) {
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            box.halign = Gtk.Align.CENTER;
            box.append (icon.has_prefix ("thumbs-") ? new Gtk.Image.from_resource ("/com/vysp3r/Anthology/icons/scalable/actions/" + icon + ".svg") : new Gtk.Image.from_icon_name (icon));
            label = new Gtk.Label (text); box.append (label);
            return box;
        }

        public static string description_markup (string text, int limit = -1) {
            if (limit < 0 || limit > text.length) limit = text.length;
            var result = new StringBuilder ();
            try {
                var urls = new Regex ("https?://[^\\s<>\"']+", RegexCompileFlags.CASELESS);
                MatchInfo match;
                int end = 0;
                urls.match (text, 0, out match);
                while (match.matches ()) {
                    int start, stop;
                    match.fetch_pos (0, out start, out stop);
                    if (start >= limit) break;
                    string url = text.substring (start, stop - start);
                    while (url.length > 0 && ".,;:!?".index_of_char (url[url.length - 1]) >= 0)
                        url = url.substring (0, url.length - 1);
                    while (url.has_suffix (")") && url.split (")").length > url.split ("(").length)
                        url = url.substring (0, url.length - 1);
                    result.append (Markup.escape_text (text.substring (end, start - end)));
                    string escaped = Markup.escape_text (url);
                    string caption = Markup.escape_text (url.substring (0, int.min (url.length, limit - start)));
                    var uri = Uri.parse (url, UriFlags.NONE);
                    if (uri.get_host () != null && uri.get_host () != "")
                        result.append ("<a href=\"" + escaped + "\">" + caption + "</a>");
                    else result.append (caption);
                    end = int.min (limit, start + url.length);
                    if (end == limit) break;
                    match.next ();
                }
                result.append (Markup.escape_text (text.substring (end, limit - end)));
                return result.str;
            } catch (Error ignored) { return Markup.escape_text (text.substring (0, limit)); }
        }

        private void show_estimate (string caption, string description, double fraction = -1) {
            dislike_label.label = caption;
            estimate.label = description + "\n" + _("Source: Return YouTube Dislike");
            dislikes.update_property (Gtk.AccessibleProperty.LABEL, description, -1);
            ratio.visible = fraction >= 0;
            if (ratio.visible) {
                ratio.fraction = fraction;
                ratio.text = _("%.1f%% likes").printf (fraction * 100);
                ratio.update_property (Gtk.AccessibleProperty.LABEL, ratio.text, -1);
            }
            dislikes.visible = true;
        }

        private async void load_dislikes () {
            uint64 request = ++dislike_generation;
            dislikes.visible = false;
            if (like != null) like.set_count (-1);
            if (closing || current == null || source.section != "video" || source.community == null || !source.community.dislikes) return;
            var item = current;
            uint64 serial = generation;
            show_estimate ("…", _("Loading dislike estimate…"));
            requests++;
            try {
                var counts = yield source.community.vote_counts (item.id, cancel);
                if (!closing && serial == generation && request == dislike_generation && source.community.dislikes) {
                    string count = counts.dislikes.to_string ();
                    double total = (double) counts.likes + counts.dislikes;
                    double fraction = counts.likes >= 0 && total > 0 ? counts.likes / total : -1;
                    show_estimate (_("≈ %s").printf (count), _("Estimated dislikes: %s").printf (count), fraction);
                    if (like != null && counts.likes >= 0) like.set_count (counts.likes);
                }
            } catch (Error ignored) {
                if (!closing && serial == generation && request == dislike_generation && source.community.dislikes)
                    show_estimate (_("Unavailable"), _("Dislike estimate unavailable"));
            } finally { requests--; }
        }

        private async void load_creator_artwork (MediaItem creator, Artwork avatar, uint64 serial) {
            if (!creator.id.has_prefix ("UC")) return;
            requests++;
            try {
                var profile = yield provider.request (source.section, source.section == "music" ? "artist" : "channel_profile", creator.id, cancel);
                if (closing || serial != generation || !profile.has_member ("artwork_uri") || profile.get_null_member ("artwork_uri")) return;
                string uri = profile.get_string_member ("artwork_uri");
                if (!MediaItem.valid_artwork_uri (uri)) return;
                creator.artwork_uri = uri;
                avatar.set_item (creator);
                if (current != null) current_signature = current.display_signature ();
                // Persist only public display metadata so the next play can use
                // the channel image without another profile lookup.
                if (service != null && current != null) {
                    var item = current;
                    yield service.library.run_browsing ((r) => { LibraryService.save_item (r, item, source.section); }, cancel);
                }
            } catch (Error ignored) {
            } finally { requests--; }
        }

        private void open_details (MediaItem item) {
            source.show_item (item); browse_requested ();
        }

        private void update_playback_actions () {
            update_highlight ();
            if (enqueue_action != null) enqueue_action.set_enabled (current != null && current.playable && !source.playback_busy);
            if (watch_action != null) watch_action.set_enabled (current != null && !source.playback_busy);
        }

        private async void load_watch_state () {
            if (closing || service == null || current == null || history_menu == null) return;
            var item = current;
            uint64 serial = generation;
            requests++;
            try {
                Storage.WatchState? state = null;
                yield service.library.run_read ((r) => { state = r.activity.watch_state (item.id, source.section); }, cancel);
                if (closing || serial != generation || history_menu == null) return;
                history_menu.remove_all ();
                history_menu.append (state.completed ? _("Mark Unwatched") : _("Mark Watched"),
                    state.completed ? "watch.watch-state::unwatched" : "watch.watch-state::watched");
                if (state.seconds > 0) history_menu.append (_("Reset Progress"), "watch.watch-state::reset");
            } catch (Error e) { if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e); }
            finally { requests--; }
        }

        private void update_related_status () {
            status.label = related.visible_count > 0 ? "" : _("No suggestions");
        }

        private void update_related_suggestion () {
            related.hide_item (source.section == "video" && playback != null && playback.video_suggestion != null ?
                playback.video_suggestion.id : null);
            if (current != null && !related_loading && !retry.visible) update_related_status ();
        }

        private void check_pagination () {
            if (closing || !get_mapped () || !suggestions.get_mapped () || scroll == null || related_loading || retry.visible ||
                related_continuation == null || related_pages >= 100) return;
            var adjustment = scroll.vadjustment;
            Gtk.Widget? content = scroll.child;
            if (content is Gtk.Viewport) content = ((Gtk.Viewport) content).child;
            Graphene.Rect bounds;
            // Mapping after fullscreen can precede the new scroll bounds.
            // Use the suggestions' actual bottom in content coordinates so a
            // temporarily empty viewport cannot fetch an extra page.
            if (content == null || suggestions.get_height () <= 0) return;
            if (!suggestions.compute_bounds (content, out bounds)) return;
            if (adjustment.page_size > 0 && bounds.origin.y + bounds.size.height - adjustment.value - adjustment.page_size < 320)
                load_related.begin (true);
        }

        private async void load_related (bool more = false, bool explicit_retry = false) {
            if (closing || current == null || related_loading || (more && (related_continuation == null || related_pages >= 100))) return;
            var item = current;
            var token = cancel;
            uint64 serial = generation;
            requests++; related_loading = true; retry.visible = false;
            paging.text = more ? _("Loading more…") : _("Loading suggestions…"); paging.loading = true;
            placeholders.visible = !more && related.count == 0;
            suggestions.update_state (Gtk.AccessibleState.BUSY, true, -1);
            status.label = "";
            try {
                var options = new Json.Object ();
                if (more) options.set_string_member ("continuation", related_continuation);
                var response = explicit_retry
                    ? yield provider.retry_page (source.section, "related", item.id, options, token)
                    : yield provider.request_page (source.section, "related", item.id, options, token);
                if (closing || token.is_cancelled () || serial != generation) return;
                if (!more) related.clear ();
                uint visible_before = related.visible_count;
                foreach (var node in response.get_array_member ("items").get_elements ()) {
                    var candidate = new MediaItem.from_json (node.get_object ());
                    if (!candidate.unavailable && candidate.id != item.id) related.append_item (candidate);
                }
                string? next = response.get_null_member ("continuation") ? null : response.get_string_member ("continuation");
                related_continuation = next != null && next != "" && related_cursors.add (next) ? next : null;
                related_pages++;
                update_related_status ();
                // A page with no new visible rows can advance without changing the scroll bounds.
                if (related_continuation != null && related.visible_count == visible_before) Idle.add (() => {
                    if (serial == generation) check_pagination ();
                    return Source.REMOVE;
                });
            } catch (Error ignored) {
                if (!closing && !token.is_cancelled () && serial == generation) {
                    status.label = BrowsePane.provider_error_description (ignored, provider, source.section); retry.visible = true;
                }
            } finally {
                requests--;
                if (serial == generation) {
                    related_loading = false; paging.loading = false; placeholders.visible = false;
                    suggestions.update_state (Gtk.AccessibleState.BUSY, false, -1);
                }
            }
        }

        public void stop () {
            if (highlight_source != null && highlight_handler != 0) highlight_source.disconnect (highlight_handler);
            if (highlight_source != null && suggestion_handler != 0) highlight_source.disconnect (suggestion_handler);
            highlight_source = null; highlight_handler = suggestion_handler = 0;
            if (playback_handler != 0) { source.disconnect (playback_handler); playback_handler = 0; }
            if (activity_handler != 0 && service != null) { service.library.disconnect (activity_handler); activity_handler = 0; }
            if (community_handler != 0 && source.community != null) source.community.disconnect (community_handler);
            community_handler = 0;
            description_box.stop ();
            timeline.stop ();
            comments.stop ();
            related.stop ();
            paging.loading = false; placeholders.visible = false;
            suggestions.update_state (Gtk.AccessibleState.BUSY, false, -1);
            closing = true; generation++; cancel.cancel ();
        }
    }
}
