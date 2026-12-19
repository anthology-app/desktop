namespace Anthology {
    public struct TrayPixmap {
        public int width;
        public int height;
        public uint8[] data;
    }
    public struct TrayTooltip {
        public string icon_name;
        public TrayPixmap[] icon_pixmap;
        public string title;
        public string description;
    }
    [DBus (name = "org.kde.StatusNotifierItem")]
    public class StatusItem : Object {
        private TrayPixmap[] pixmaps;
        public StatusItem () throws Error {
            var texture = Gdk.Texture.from_bytes (resources_lookup_data ("/com/vysp3r/Anthology/tray.png", ResourceLookupFlags.NONE));
            var downloader = new Gdk.TextureDownloader (texture);
            downloader.set_format (Gdk.MemoryFormat.A8R8G8B8);
            var data = new uint8[texture.get_width () * texture.get_height () * 4];
            downloader.download_into (data, texture.get_width () * 4);
            pixmaps = {TrayPixmap () {width = texture.get_width (), height = texture.get_height (), data = data}};
        }
        [DBus (visible = false)] public signal void show_requested ();
        [DBus (visible = false)] public signal void pause_requested ();
        public string category { owned get { return "ApplicationStatus"; } }
        public string id { owned get { return "com.vysp3r.Anthology"; } }
        public string title { owned get { return "Anthology"; } }
        public string status { owned get { return "Active"; } }
        public uint window_id { get { return 0; } }
        public string icon_name { owned get { return "com.vysp3r.Anthology"; } }
        public TrayPixmap[] icon_pixmap { owned get { return pixmaps; } }
        public TrayPixmap[] overlay_icon_pixmap { owned get { return {}; } }
        public TrayPixmap[] attention_icon_pixmap { owned get { return {}; } }
        public TrayTooltip tool_tip { owned get {
            return TrayTooltip () {icon_name = icon_name, icon_pixmap = pixmaps, title = "Anthology", description = ""};
        } }
        public string overlay_icon_name { owned get { return ""; } }
        public string attention_icon_name { owned get { return ""; } }
        public string attention_movie_name { owned get { return ""; } }
        public bool item_is_menu { get { return false; } }
        public ObjectPath menu { owned get { return new ObjectPath ("/MenuBar"); } }
        public void activate (int x, int y) throws DBusError, IOError { show_requested (); }
        public void secondary_activate (int x, int y) throws DBusError, IOError { pause_requested (); }
        public void context_menu (int x, int y) throws DBusError, IOError { show_requested (); }
        public void scroll (int delta, string orientation) throws DBusError, IOError {}
        public signal void new_status (string status);
        public signal void new_icon ();
        public signal void new_title ();
    }

    // The small, static DBusMenu is understood by Quickshell and other SNI hosts.
    [DBus (name = "com.canonical.dbusmenu")]
    public class TrayMenu : Object {
        [DBus (visible = false)] public signal void selected (int id);
        public uint version { get { return 3; } }
        public string text_direction { owned get { return "ltr"; } }
        public string status { owned get { return "normal"; } }
        public string[] icon_theme_path { owned get { return {}; } }
        private HashTable<string, Variant> properties_for (int id, string[] names) {
            var values = new HashTable<string, Variant> (str_hash, str_equal);
            if (id < 0 || id > 3) return values;
            if (id == 0) values["children-display"] = new Variant.string ("submenu");
            else {
                values["label"] = new Variant.string (id == 1 ? _("Show Anthology") : id == 2 ? _("Play or Pause") : _("Quit"));
                values["enabled"] = new Variant.boolean (true);
                values["visible"] = new Variant.boolean (true);
            }
            if (names.length > 0) {
                foreach (string key in values.get_keys ()) if (!(key in names)) values.remove (key);
            }
            return values;
        }
        private Variant node (int id, int depth, string[] names) {
            var children = new VariantBuilder (new VariantType ("av"));
            if (id == 0 && depth != 0) for (int i = 1; i <= 3; i++) children.add ("v", node (i, 0, names));
            return new Variant ("(i@a{sv}@av)", id, DesktopIntegration.variant_map (properties_for (id, names)), children.end ());
        }
        public void get_layout (int parent_id, int recursion_depth, string[] property_names,
                                out uint revision, [DBus (signature = "(ia{sv}av)")] out Variant layout) throws DBusError, IOError {
            if (parent_id < 0 || parent_id > 3) throw new DBusError.INVALID_ARGS ("Unknown menu item");
            revision = 1; layout = node (parent_id, recursion_depth, property_names);
        }
        [DBus (signature = "a(ia{sv})")]
        public Variant get_group_properties (int[] ids, string[] property_names) throws DBusError, IOError {
            var result = new VariantBuilder (new VariantType ("a(ia{sv})"));
            foreach (int id in ids) if (id >= 0 && id <= 3)
                result.add ("(i@a{sv})", id, DesktopIntegration.variant_map (properties_for (id, property_names)));
            return result.end ();
        }
        public new Variant get_property (int id, string name) throws DBusError, IOError {
            var values = properties_for (id, {});
            if (!values.contains (name)) throw new DBusError.INVALID_ARGS ("Unknown menu property");
            return values[name];
        }
        public void event (int id, string event_id, Variant data, uint timestamp) throws DBusError, IOError {
            if (event_id == "clicked" && id >= 1 && id <= 3) selected (id);
        }
        public int[] event_group ([DBus (signature = "a(isvu)")] Variant events) throws DBusError, IOError {
            int[] errors = {};
            for (size_t i = 0; i < events.n_children (); i++) {
                var row = events.get_child_value (i);
                int id = row.get_child_value (0).get_int32 ();
                if (id < 1 || id > 3) errors += id;
                else event (id, row.get_child_value (1).get_string (), row.get_child_value (2).get_variant (), row.get_child_value (3).get_uint32 ());
            }
            return errors;
        }
        public bool about_to_show (int id) throws DBusError, IOError { return false; }
        public void about_to_show_group (int[] ids, out int[] updates_needed, out int[] id_errors) throws DBusError, IOError {
            int[] errors = {};
            foreach (int id in ids) if (id < 0 || id > 3) errors += id;
            updates_needed = {}; id_errors = errors;
        }
    }
}
