private void check_icons (string path, Gtk.IconTheme theme, Regex names) throws Error {
    var directory = Dir.open (path);
    string? name;
    while ((name = directory.read_name ()) != null) {
        string file = Path.build_filename (path, name);
        if (FileUtils.test (file, FileTest.IS_DIR)) {
            check_icons (file, theme, names);
            continue;
        }
        if (!name.has_suffix (".vala") && !name.has_suffix (".ui")) continue;
        string contents;
        FileUtils.get_contents (file, out contents);
        MatchInfo match;
        if (!names.match (contents, 0, out match)) continue;
        do {
            string icon = match.fetch (0);
            if (!theme.has_icon (icon) || !theme.lookup_icon (icon, null, 16, 1, Gtk.TextDirection.LTR, 0).is_symbolic)
                error ("Missing symbolic icon %s in %s", icon, file);
        } while (match.next ());
    }
}

int main (string[] args) {
    Adw.init ();
    try {
        // Start with a desktop theme that uses a cross for list-remove.
        Gtk.Settings.get_default ().gtk_icon_theme_name = "breeze";
        var theme = Gtk.IconTheme.get_for_display (Gdk.Display.get_default ());
        Anthology.configure_icons ();
        assert (theme.theme_name == "Adwaita");
        var volume = Anthology.PlaybackControls.volume_button ();
        assert (volume.get_minus_button ().icon_name == "value-decrease-symbolic");
        assert (volume.get_plus_button ().icon_name == "value-increase-symbolic");
        var names = new Regex ("[a-z0-9-]+-symbolic\\b");
        check_icons (Path.build_filename (args[1], "src"), theme, names);
        check_icons (Path.build_filename (args[1], "data"), theme, names);
    } catch (Error e) {
        error ("%s", e.message);
    }
    return 0;
}
