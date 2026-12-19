namespace Anthology {
    public class NavigationPane : Gtk.Box {
        public signal void mode_requested (string mode);
        public signal void destination_requested (string destination);
        public signal void pin_requested (Storage.SidebarPin pin);
        public signal void unpin_requested (Storage.SidebarPin pin);
        private Gtk.ToggleButton video;
        private Gtk.ToggleButton music;
        private Gtk.Label[] labels = {};
        private Gtk.ListBox destinations;
        private Gtk.Box pinned_section;
        private Gtk.Box pinned_rows;
        private Storage.SidebarPin[] pins = {};
        private Gtk.ListBoxRow[] rows = {};
        private Gtk.ListBoxRow? pending_activation;
        private uint selection_reset;
        private const string[] DESTINATIONS = {"home", "following", "likes", "history", "library", "offline"};
        private bool updating;
        private bool has_downloads;

        public NavigationPane (bool has_downloads) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 12);
            this.has_downloads = has_downloads;
            add_css_class ("navigation-pane");
            var modes = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            modes.homogeneous = true;
            modes.add_css_class ("navigation-modes");
            modes.add_css_class ("linked");
            video = mode_button (_("Video"), "video-display-symbolic", "video");
            music = mode_button (_("Music"), "audio-x-generic-symbolic", "music");
            music.group = video; video.active = true;
            modes.append (video); modes.append (music); append (modes);
            append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            destinations = new Gtk.ListBox (); destinations.add_css_class ("navigation-destinations");
            destinations.selection_mode = Gtk.SelectionMode.SINGLE;
            string[] icons = {"go-home-symbolic", "system-users-symbolic", "thumbs-up-symbolic", "document-open-recent-symbolic", "view-list-symbolic", "drive-harddisk-symbolic"};
            for (int i = 0; i < DESTINATIONS.length; i++) {
                var row = new Gtk.ListBoxRow ();
                var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12); box.margin_start = 8;
                var icon = i == 2 ? new Gtk.Image.from_resource ("/com/vysp3r/Anthology/icons/scalable/actions/thumbs-up-symbolic.svg") : new Gtk.Image.from_icon_name (icons[i]);
                icon.pixel_size = 20; box.append (icon);
                var label = new Gtk.Label (destination_title ("video", DESTINATIONS[i])); label.xalign = 0; label.ellipsize = Pango.EllipsizeMode.END;
                box.append (label); row.child = box;
                labels += label; rows += row; destinations.append (row);
            }
            var library_heading = section_heading (_("Library"));
            library_heading.margin_top = 12;
            destinations.set_header_func ((row, previous) => {
                row.set_header (row == rows[1] ? library_heading : null);
            });
            destinations.row_selected.connect ((row) => {
                if (updating || row == null) return;
                // GTK can select without activating on subsequent rapid clicks
                // and keyboard moves. Both must change the displayed page.
                pending_activation = row;
                if (selection_reset == 0) selection_reset = Idle.add (() => {
                    selection_reset = 0; pending_activation = null; return Source.REMOVE;
                });
                destination_requested (DESTINATIONS[row.get_index ()]);
            });
            destinations.row_activated.connect ((row) => {
                // A normal click selects and activates in the same event.
                if (!updating && row != pending_activation) destination_requested (DESTINATIONS[row.get_index ()]);
                pending_activation = null;
            });
            var sections = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            sections.append (destinations);
            pinned_section = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            pinned_section.append (section_heading (_("Pinned")));
            pinned_rows = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            pinned_section.append (pinned_rows);
            sections.append (pinned_section);
            var scroll = new Gtk.ScrolledWindow (); scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.vexpand = true; scroll.child = sections; append (scroll);
            pinned_section.visible = false;
            update ("video", "home");
        }

        private Gtk.Label section_heading (string title) {
            var heading = new Gtk.Label (title);
            heading.xalign = 0;
            heading.add_css_class ("navigation-heading");
            heading.accessible_role = Gtk.AccessibleRole.HEADING;
            return heading;
        }

        private Gtk.ToggleButton mode_button (string title, string icon_name, string target) {
            var button = new Gtk.ToggleButton ();
            button.tooltip_text = title; button.update_property (Gtk.AccessibleProperty.LABEL, title, -1);
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            box.halign = Gtk.Align.CENTER;
            var icon = new Gtk.Image.from_icon_name (icon_name);
            box.append (icon);
            var label = new Gtk.Label (title); label.ellipsize = Pango.EllipsizeMode.END;
            box.append (label);
            button.child = box;
            button.clicked.connect (() => { if (!updating) mode_requested (target); });
            return button;
        }

        public void set_pins (Storage.SidebarPin[] items) {
            bool identical = items.length == pins.length;
            for (int i = 0; identical && i < items.length; i++) {
                identical = items[i].kind == pins[i].kind && items[i].target == pins[i].target &&
                    items[i].title == pins[i].title;
            }
            if (identical) return;
            pins = items;
            var focus = (get_root () as Gtk.Window)?.get_focus ();
            bool restore_focus = focus != null && focus.is_ancestor (pinned_rows);
            populate_pins ();
            pinned_section.visible = pins.length > 0;
            if (restore_focus) {
                if (pins.length == 0) rows[4].grab_focus ();
                else pinned_rows.get_first_child ().get_first_child ().grab_focus ();
            }
        }

        private void populate_pins () {
            while (pinned_rows.get_first_child () != null) pinned_rows.remove (pinned_rows.get_first_child ());
            foreach (var pin in pins) {
                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2);
                row.add_css_class ("navigation-pin");
                var open = new Gtk.Button ();
                open.add_css_class ("flat");
                open.hexpand = true;
                open.tooltip_text = pin.title;
                open.update_property (Gtk.AccessibleProperty.LABEL, pin.title, -1);
                var content = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
                var icon = new Gtk.Image.from_icon_name (pin.kind == "playlist" ? "view-list-symbolic" : "system-users-symbolic");
                content.append (icon);
                var title = new Gtk.Label (pin.title);
                title.xalign = 0;
                title.ellipsize = Pango.EllipsizeMode.END;
                content.append (title);
                open.child = content;
                open.clicked.connect (() => { pin_requested (pin); });
                row.append (open);
                var unpin = BrowsePane.icon_button ("list-remove-symbolic", _("Unpin %s").printf (pin.title));
                unpin.add_css_class ("navigation-unpin");
                unpin.clicked.connect (() => { unpin_requested (pin); });
                row.append (unpin);
                pinned_rows.append (row);
            }
        }

        public void update (string mode, string destination) {
            updating = true;
            video.active = mode == "video"; music.active = mode == "music";
            rows[5].visible = has_downloads;
            Gtk.ListBoxRow? selected = null;
            for (int i = 0; i < rows.length; i++) {
                labels[i].label = destination_title (mode, DESTINATIONS[i]);
                rows[i].tooltip_text = labels[i].label;
                rows[i].update_property (Gtk.AccessibleProperty.LABEL, labels[i].label, -1);
                if (DESTINATIONS[i] == destination) selected = rows[i];
            }
            if (destinations.get_selected_row () != selected) destinations.select_row (selected);
            updating = false;
        }

        public static string destination_title (string mode, string destination) {
            switch (destination) {
                case "home": return _("Home");
                case "following": return mode == "music" ? _("Followed Artists") : _("Subscriptions");
                case "likes": return mode == "music" ? _("Liked Songs") : _("Liked Videos");
                case "history": return _("History");
                case "library": return _("Playlists");
                case "offline": return _("Offline");
                case "cached": return _("Cached Songs");
                default: return _("Library");
            }
        }
    }
}
