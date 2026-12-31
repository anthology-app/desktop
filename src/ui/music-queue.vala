namespace Anthology {
    // A presentation of the coordinator's queue; it never owns another queue.
    public class MusicQueue : Gtk.Box {
        private PlaybackCoordinator coordinator;
        private QueueView upcoming;
        private Gtk.Label summary;
        private Gtk.Label title;
        private Gtk.Button stop_radio;
        private Gtk.Label empty;
        private Gtk.Label radio_label;
        private Adw.SwitchRow autoplay;
        private Gtk.ScrolledWindow scroll;
        private double? scroll_position;
        private WeakRef previous_focus = WeakRef (null);
        private uint restore_tick;
        private bool updating;
        private bool show_full_queue;
        public signal void selected (MediaItem item);
        public signal void creator_requested (MediaItem creator);
        public signal void details_requested (MediaItem item);
        public signal void save_requested (MediaItem item);

        public MusicQueue (PlaybackCoordinator coordinator, LibraryService? service = null) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.coordinator = coordinator; focusable = true;
            update_property (Gtk.AccessibleProperty.LABEL, _("Up Next"), -1); add_css_class ("queue-pane");
            var heading = new Gtk.Box (Gtk.Orientation.VERTICAL, 8); heading.add_css_class ("music-queue-heading");
            var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            title = new Gtk.Label (_("Up Next")); title.xalign = 0; title.hexpand = true; title.add_css_class ("title-2");
            header.append (title);
            summary = new Gtk.Label ("");
            summary.ellipsize = Pango.EllipsizeMode.END;
            summary.add_css_class ("dim-label"); summary.add_css_class ("caption");
            header.append (summary);
            var menu = new Menu ();
            menu.append (_("Show Full Queue"), "music-queue.show-full");
            var actions = new SimpleActionGroup ();
            var show_full = new SimpleAction.stateful ("show-full", null, new Variant.boolean (false));
            show_full.change_state.connect ((state) => {
                show_full_queue = state.get_boolean ();
                show_full.set_state (state);
                refresh ();
            });
            actions.add_action (show_full);
            insert_action_group ("music-queue", actions);
            var options = BrowsePane.menu_button ("view-more-symbolic", _("Queue Options"));
            options.add_css_class ("flat");
            options.menu_model = menu;
            header.append (options);
            heading.append (header);
            radio_label = new Gtk.Label (""); radio_label.xalign = 0; radio_label.wrap = true;
            radio_label.wrap_mode = Pango.WrapMode.WORD_CHAR;
            radio_label.add_css_class ("dim-label"); heading.append (radio_label);
            stop_radio = new Gtk.Button.with_label (_("Stop Radio"));
            stop_radio.halign = Gtk.Align.START;
            stop_radio.clicked.connect (() => { coordinator.stop_radio (); });
            heading.append (stop_radio);
            append (heading);
            upcoming = new QueueView (coordinator, false, service);
            upcoming.widget.add_css_class ("queue-list");
            upcoming.widget.update_property (Gtk.AccessibleProperty.LABEL, _("Up Next"), -1);
            upcoming.selected.connect ((mode, item) => { selected (item); });
            upcoming.widget.margin_start = upcoming.widget.margin_end = upcoming.widget.margin_bottom = 8;
            upcoming.details_requested.connect ((mode, item) => { details_requested (item); });
            upcoming.save_requested.connect ((mode, item) => { save_requested (item); });
            upcoming.message.connect ((text) => { coordinator.message (text); });
            upcoming.creator_requested.connect ((creator) => { creator_requested (creator); });
            scroll = new Gtk.ScrolledWindow (); scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.child = upcoming.widget; scroll.vexpand = true; append (scroll);
            scroll.map.connect (() => {
                if ((scroll_position == null && previous_focus.get () == null) || restore_tick != 0) return;
                bool laid_out = false;
                restore_tick = scroll.add_tick_callback (() => {
                    if (!scroll.get_mapped () || scroll.get_height () < 1) return Source.CONTINUE;
                    if (!laid_out) { laid_out = true; return Source.CONTINUE; }
                    var focus = previous_focus.get () as Gtk.Widget;
                    if (focus != null) {
                        if (focus == this || !focus.get_mapped () || !focus.grab_focus ()) focus_queue ();
                    }
                    previous_focus.set (null);
                    if (scroll_position != null) scroll.vadjustment.value = scroll_position;
                    scroll_position = null;
                    restore_tick = 0;
                    return Source.REMOVE;
                });
            });
            empty = new Gtk.Label (_("Queue Empty")); empty.xalign = 0; empty.wrap = true; empty.add_css_class ("dim-label");
            empty.margin_start = empty.margin_end = 12; empty.margin_top = empty.margin_bottom = 16; append (empty);
            autoplay = new Adw.SwitchRow ();
            autoplay.title = _("Autoplay");
            autoplay.subtitle = _("Keep related songs in queue");
            autoplay.notify["active"].connect (() => { if (!updating) coordinator.set_autoplay.begin ("music", autoplay.active); });
            var footer = BrowsePane.list ();
            footer.margin_start = footer.margin_end = 12;
            footer.append (autoplay);
            append (footer);
        }

        public void refresh () {
            var q = coordinator.music;
            updating = true; autoplay.active = coordinator.autoplay_music;
            autoplay.sensitive = !coordinator.busy && coordinator.radio_seed == null;
            autoplay.subtitle = coordinator.radio_seed == null ? _("Keep related songs in queue") : _("Radio is adding related songs");
            updating = false;
            upcoming.refresh ("music", !show_full_queue);
            uint count = upcoming.count;
            summary.label = (show_full_queue ? ngettext ("%u queued song", "%u queued songs", count) :
                ngettext ("%u upcoming song", "%u upcoming songs", count)).printf (count);
            empty.visible = count == 0;
            empty.label = q.repeat_mode == "one" && q.current != null ? _("Repeating the current song") : _("Queue Empty");
            radio_label.visible = stop_radio.visible = coordinator.radio_seed != null;
            stop_radio.sensitive = !coordinator.busy;
            radio_label.label = coordinator.radio_seed == null ? "" : _("Radio based on %s").printf (coordinator.radio_seed.title);
            radio_label.tooltip_text = radio_label.label;
        }

        public void set_dedicated (bool dedicated) {
            title.visible = !dedicated;
            summary.hexpand = dedicated;
            summary.xalign = dedicated ? 0 : 1;
            // The header sits outside the scrolling list. Long radio seeds
            // must leave space for the songs and Stop Radio on small screens.
            radio_label.lines = dedicated ? 2 : -1;
            radio_label.ellipsize = dedicated ? Pango.EllipsizeMode.END : Pango.EllipsizeMode.NONE;
        }

        public void preserve_position (bool keep_focus) {
            if (scroll.get_mapped () && scroll_position == null) scroll_position = scroll.vadjustment.value;
            if (!keep_focus) return;
            var focus = get_root ()?.get_focus ();
            previous_focus.set (focus != null && focus.is_ancestor (this) ? focus : this);
        }

        public void stop () {
            if (restore_tick != 0) scroll.remove_tick_callback (restore_tick);
            upcoming.stop ();
        }

        public void focus_queue () { BrowsePane.focus_exact (this); }
    }
}
