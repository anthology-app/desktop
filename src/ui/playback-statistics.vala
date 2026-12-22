namespace Anthology {
    public class PlaybackStatistics : Adw.Dialog {
        private PlaybackBackend backend;
        private Adw.ActionRow decoder;
        private Adw.ActionRow renderer;
        private Adw.ActionRow video;
        private Adw.ActionRow audio;
        private Adw.ActionRow drops;
        private Adw.ActionRow buffer;
        private Adw.SwitchRow compatibility;
        private uint refresh_source;

        public PlaybackStatistics (PlaybackBackend backend) {
            this.backend = backend;
            title = _("Playback Statistics");
            content_width = 420;
            content_height = 560;
            var toolbar = new Adw.ToolbarView ();
            toolbar.add_top_bar (new Adw.HeaderBar ());
            var scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            var group = new Adw.PreferencesGroup ();
            group.margin_top = group.margin_bottom = 18;
            group.margin_start = group.margin_end = 18;
            decoder = add_row (group, _("Video Decoder"));
            renderer = add_row (group, _("Renderer"));
            video = add_row (group, _("Video"));
            audio = add_row (group, _("Audio"));
            drops = add_row (group, _("Dropped Frames"));
            buffer = add_row (group, _("Buffered Time"));
            compatibility = new Adw.SwitchRow ();
            compatibility.title = _("Use Copy-Based Decoding");
            compatibility.subtitle = _("Try this for graphics issues. Applies until Anthology closes.");
            compatibility.update_property (Gtk.AccessibleProperty.DESCRIPTION, compatibility.subtitle, -1);
            compatibility.active = backend is MpvBackend && ((MpvBackend) backend).copy_only;
            compatibility.notify["active"].connect (() => {
                if (this.backend is MpvBackend) ((MpvBackend) this.backend).copy_only = compatibility.active;
            });
            group.add (compatibility);
            scroll.child = group;
            toolbar.content = scroll;
            child = toolbar;
            map.connect (() => {
                refresh ();
                refresh_source = Timeout.add_seconds (1, () => { refresh (); return Source.CONTINUE; });
            });
            unmap.connect (() => {
                if (refresh_source != 0) Source.remove (refresh_source);
                refresh_source = 0;
            });
        }

        private static Adw.ActionRow add_row (Adw.PreferencesGroup group, string title) {
            var row = new Adw.ActionRow ();
            row.use_markup = false;
            row.title = title;
            row.focusable = true;
            row.notify["subtitle"].connect ((obj, pspec) => {
                var entry = (Adw.ActionRow) obj;
                entry.update_property (Gtk.AccessibleProperty.DESCRIPTION, entry.subtitle, -1);
            });
            group.add (row);
            return row;
        }

        private static string track (Json.Object data, string key, string rate) {
            if (!data.has_member (key)) return "—";
            string value = data.get_string_member (key);
            if (data.has_member (rate))
                value += " · " + _("%.0f kb/s").printf (data.get_double_member (rate) / 1000);
            return value;
        }

        private void refresh () {
            var data = backend.statistics ();
            string method = data.has_member ("decoder") ? data.get_string_member ("decoder") : "—";
            if (method == "software") method = _("Software");
            if (data.get_boolean_member_with_default ("hardware_fallback", false))
                method = _("%s (fallback)").printf (method);
            decoder.subtitle = method;
            renderer.subtitle = data.get_string_member_with_default ("renderer", "—");
            audio.subtitle = track (data, "audio_codec", "audio_bitrate");
            string format = track (data, "video_codec", "video_bitrate");
            if (data.has_member ("width"))
                format += " · %d × %d".printf ((int) data.get_int_member ("width"), (int) data.get_int_member ("height"));
            if (data.has_member ("fps")) format += " · " + _("%.2f fps").printf (data.get_double_member ("fps"));
            video.subtitle = format;
            drops.subtitle = data.has_member ("renderer_dropped_frames") ?
                _("Renderer %d · Decoder %d").printf ((int) data.get_int_member ("renderer_dropped_frames"),
                    (int) data.get_int_member ("decoder_dropped_frames")) : "—";
            buffer.subtitle = data.has_member ("buffered_seconds") ?
                _("%.1f s").printf (data.get_double_member ("buffered_seconds")) : "—";
            compatibility.visible = backend is MpvBackend && data.get_boolean_member_with_default ("hardware_enabled", false);
        }
    }
}
