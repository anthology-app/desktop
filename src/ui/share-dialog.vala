namespace Anthology {
    public class ShareDialog : Adw.Dialog {
        private string identity;
        private string mode;
        private string canonical;
        private double? position;
        private Adw.SwitchRow timestamp;
        private Gtk.Entry link_entry;
        private Gtk.Button copy_button;
        public string link { owned get { return link_entry.text; } }
        public bool timestamp_available { get { return position != null; } }
        public bool include_timestamp {
            get { return timestamp.active; }
            set { timestamp.active = value && timestamp_available; }
        }

        public static ShareDialog create (MediaItem item, double? seconds = null, string mode = "video") throws LinkError {
            if (item.unavailable || item.local_playlist) throw new LinkError.INVALID ("Only public items can be shared.");
            string canonical = LinkTarget.public_url (item.id, item.kind, mode);
            return new ShareDialog (item, canonical, seconds, mode);
        }

        private ShareDialog (MediaItem item, string canonical, double? seconds, string mode) {
            identity = item.id; this.canonical = canonical;
            this.mode = mode;
            if (item.kind == "video" && !item.live && seconds != null && seconds.is_finite ())
                position = double.max (0, double.min (604800, seconds));
            title = _("Share"); content_width = 480; content_height = timestamp_available ? 300 : 240;
            var toolbar = new Adw.ToolbarView (); toolbar.add_top_bar (new Adw.HeaderBar ());
            var body = new Gtk.Box (Gtk.Orientation.VERTICAL, 16);
            body.margin_start = body.margin_end = 24; body.margin_top = 12; body.margin_bottom = 24;
            var title_label = new Gtk.Label (item.title); title_label.wrap = true;
            title_label.wrap_mode = Pango.WrapMode.WORD_CHAR; title_label.lines = 2; title_label.ellipsize = Pango.EllipsizeMode.END;
            title_label.xalign = 0; title_label.add_css_class ("title-3"); body.append (title_label);
            link_entry = new Gtk.Entry (); link_entry.editable = false; link_entry.text = canonical;
            link_entry.update_property (Gtk.AccessibleProperty.LABEL, _("YouTube link"), -1);
            body.append (link_entry);
            var options = new Adw.PreferencesGroup ();
            options.visible = timestamp_available;
            timestamp = new Adw.SwitchRow (); timestamp.title = _("Include Timestamp");
            timestamp.sensitive = timestamp_available;
            if (position != null) timestamp.subtitle = _("Start at %s").printf (PlaybackControls.clock (position));
            timestamp.notify["active"].connect (update_link); options.add (timestamp); body.append (options);
            copy_button = new Gtk.Button.with_label (_("Copy Link")); copy_button.add_css_class ("suggested-action");
            copy_button.clicked.connect (() => {
                get_clipboard ().set_text (link_entry.text);
                copy_button.label = _("Copied");
            }); body.append (copy_button);
            toolbar.content = body; child = toolbar;
        }

        private void update_link () {
            try { link_entry.text = timestamp.active && timestamp_available ? LinkTarget.share_url (identity, position, mode) : canonical; }
            catch (LinkError ignored) { return; }
            copy_button.label = _("Copy Link");
        }
    }
}
