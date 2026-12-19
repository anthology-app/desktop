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
        var theme = new Gtk.IconTheme ();
        theme.theme_name = "Adwaita";
        theme.add_resource_path ("/com/vysp3r/Anthology/icons");
        var names = new Regex ("[a-z0-9-]+-symbolic\\b");
        check_icons (Path.build_filename (args[1], "src"), theme, names);
        check_icons (Path.build_filename (args[1], "data"), theme, names);
    } catch (Error e) {
        error ("%s", e.message);
    }
    return 0;
}
