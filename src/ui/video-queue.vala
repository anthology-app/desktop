namespace Anthology {
    // The watch page shares the coordinator's queue and existing row actions.
    public class VideoQueue : Gtk.Box {
        private PlaybackCoordinator coordinator;
        private LibraryService? service;
        private QueueView queue_view;
        private Gtk.Label summary;
        private Gtk.Label title;
        private Gtk.Box queue_card;
        private Gtk.Box queue_heading;
        private Gtk.Box up_next;
        private Gtk.Box next_heading;
        private Gtk.Box autoplay_controls;
        private Gtk.Box preview;
        private MediaCard? preview_card;
        private QueueWatch? preview_watch;
        private Gtk.Label status;
        private Gtk.Switch autoplay;
        private int thumbnail_width = 144;
        private string preview_key = "";
        private bool updating;
        private Gtk.ScrolledWindow scroll;
        private string current = "";
        private uint scroll_idle;
        private bool stopping;
        public signal void creator_requested (MediaItem creator);
        public signal void details_requested (string mode, MediaItem item);
        public signal void save_requested (MediaItem item);

        public VideoQueue (PlaybackCoordinator coordinator, LibraryService? service = null) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.coordinator = coordinator; this.service = service;
            add_css_class ("video-next-panel"); spacing = 16;
            queue_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            queue_card.add_css_class ("card"); queue_card.add_css_class ("video-queue");
            queue_card.overflow = Gtk.Overflow.HIDDEN; append (queue_card);
            queue_heading = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12); queue_heading.add_css_class ("video-queue-heading");
            title = new Gtk.Label (_("Queue")); title.xalign = 0; title.hexpand = true; title.valign = Gtk.Align.CENTER; title.add_css_class ("title-2");
            queue_heading.append (title);
            summary = new Gtk.Label (""); summary.add_css_class ("dim-label"); summary.add_css_class ("caption");
            queue_heading.append (summary); queue_card.append (queue_heading);
            queue_card.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            queue_view = new QueueView (coordinator, true, service);
            queue_view.widget.add_css_class ("queue-list");
            queue_view.widget.update_property (Gtk.AccessibleProperty.LABEL, _("Video Queue"), -1);
            queue_view.creator_requested.connect ((creator) => { creator_requested (creator); });
            queue_view.details_requested.connect ((mode, item) => { details_requested (mode, item); });
            queue_view.save_requested.connect ((mode, item) => { save_requested (item); });
            queue_view.message.connect ((text) => { coordinator.message (text); });
            scroll = new Gtk.ScrolledWindow (); scroll.add_css_class ("video-queue-scroll");
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.vscrollbar_policy = Gtk.PolicyType.AUTOMATIC; scroll.overlay_scrolling = false;
            scroll.min_content_height = 96; scroll.max_content_height = 320; scroll.propagate_natural_height = true;
            scroll.child = queue_view.widget; queue_card.append (scroll);
            up_next = new Gtk.Box (Gtk.Orientation.VERTICAL, 8); up_next.add_css_class ("video-up-next"); append (up_next);
            next_heading = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            var next_title = new Gtk.Label (_("Up Next")); next_title.xalign = 0; next_title.hexpand = true; next_title.valign = Gtk.Align.CENTER;
            next_title.add_css_class ("title-2"); next_heading.append (next_title);
            autoplay_controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            var autoplay_label = new Gtk.Label (_("Autoplay")); autoplay_label.add_css_class ("caption");
            autoplay_controls.append (autoplay_label);
            autoplay = new Gtk.Switch (); autoplay.valign = Gtk.Align.CENTER;
            autoplay.update_property (Gtk.AccessibleProperty.LABEL, _("Autoplay Related Videos"), -1);
            autoplay.notify["active"].connect (() => { if (!updating) coordinator.set_autoplay.begin ("video", autoplay.active); });
            autoplay_controls.append (autoplay); next_heading.append (autoplay_controls); up_next.append (next_heading);
            preview = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); up_next.append (preview);
            status = new Gtk.Label (""); status.xalign = 0; status.wrap = true; status.add_css_class ("dim-label");
            up_next.append (status);
            map.connect (() => { current = ""; refresh (); });
        }

        public void refresh () {
            if (stopping) return;
            string mode = coordinator.mode;
            queue_view.refresh (mode);
            uint count = queue_view.count;
            var q = coordinator.queue (mode);
            queue_card.visible = count > 0 && (mode != "video" || q.context != "single");
            title.label = q.context == "playlist" ? (q.title == "" ? _("Playlist") : q.title) : _("Queue");
            title.ellipsize = Pango.EllipsizeMode.END;
            title.tooltip_text = title.label;
            updating = true; autoplay.active = coordinator.autoplay_video; autoplay.sensitive = !coordinator.busy; updating = false;
            var suggestion = coordinator.video_suggestion;
            up_next.visible = mode == "video" && (suggestion != null || coordinator.loading_suggestions || !queue_card.visible);
            // Keep autoplay available beside the explicit queue without an
            // empty recommendation heading below it.
            var controls_heading = queue_card.visible ? queue_heading : next_heading;
            if (autoplay_controls.get_parent () != controls_heading) {
                ((Gtk.Box) autoplay_controls.get_parent ()).remove (autoplay_controls);
                controls_heading.append (autoplay_controls);
            }
            autoplay_controls.visible = mode == "video";
            string key = suggestion == null ? "" : suggestion.display_signature ();
            if (preview_key != key) {
                preview_key = key;
                preview_watch?.stop (); preview_watch = null;
                while (preview.get_first_child () != null) preview.remove (preview.get_first_child ());
                preview_card = null;
                if (suggestion != null) {
                    var card = new MediaCard (suggestion, true, "", 2, true);
                    card.set_video_thumbnail_width (thumbnail_width); card.bind_community (coordinator.community);
                    card.activated.connect (() => { coordinator.play_video_next.begin (); });
                    card.enqueue_requested.connect (() => { coordinator.add.begin (suggestion, "video"); });
                    card.play_next_requested.connect (() => { coordinator.enqueue_next.begin (suggestion, "video"); });
                    card.creator_requested.connect ((creator) => { creator_requested (creator); });
                    card.details_requested.connect (() => { details_requested ("video", suggestion); });
                    if (service != null) card.bind_library_actions (service, "video", () => { save_requested (suggestion); });
                    if (suggestion.kind == "video" && !suggestion.live) preview_watch = new QueueWatch (card, coordinator, "video");
                    preview.append (card);
                    preview_card = card;
                }
            }
            if (preview_card != null) preview_card.playback_busy = coordinator.busy;
            preview.visible = preview_card != null;
            status.label = suggestion == null ? (coordinator.loading_suggestions ? _("Finding suggestions…") : _("No suggestions")) :
                q.upcoming (1).length > 0 ? _("Queued videos play first") : "";
            status.visible = status.label != "";
            scroll.min_content_height = int.max (96, int.min (320, (int) count * 80));
            summary.label = q.index () >= 0 ? _("%u / %u").printf ((uint) q.index () + 1, count) : count.to_string ();
            visible = count > 0;
            string identity = mode + (coordinator.queue (mode).current ?? "");
            if (identity == current) return;
            current = identity;
            if (scroll_idle != 0) Source.remove (scroll_idle);
            scroll_idle = Idle.add (() => {
                scroll_idle = 0;
                if (!stopping && queue_view.widget.get_mapped () && queue_view.current_position >= 0)
                    queue_view.widget.scroll_to ((uint) queue_view.current_position, Gtk.ListScrollFlags.NONE, null);
                return Source.REMOVE;
            });
        }

        public void set_video_thumbnail_width (int width) {
            thumbnail_width = width;
            queue_view.set_video_thumbnail_width (width);
            if (preview_card != null) preview_card.set_video_thumbnail_width (width);
        }

        public void stop () {
            stopping = true;
            if (scroll_idle != 0) { Source.remove (scroll_idle); scroll_idle = 0; }
            preview_watch?.stop (); preview_watch = null;
            queue_view.stop ();
        }
    }
}
