using Anthology;

private async void delay (uint milliseconds = 100) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private bool has_text (Gtk.Widget widget, string text) {
    if (widget is Gtk.Label && ((Gtk.Label) widget).label.contains (text)) return true;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        if (has_text (child, text)) return true;
    return false;
}

private Adw.ExpanderRow? find_topic (Gtk.Widget widget, string title) {
    var row = widget as Adw.ExpanderRow;
    if (row != null && row.title == title) return row;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_topic (child, title);
        if (found != null) return found;
    }
    return null;
}

private bool menu_has_help (Gtk.Widget widget) {
    if (widget is Gtk.MenuButton) {
        var model = ((Gtk.MenuButton) widget).menu_model;
        if (model != null) for (int i = 0; i < model.get_n_items (); i++) {
            var action = model.get_item_attribute_value (i, Menu.ATTRIBUTE_ACTION, VariantType.STRING);
            if (action != null && action.get_string () == "win.help") return true;
        }
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        if (menu_has_help (child)) return true;
    return false;
}

private Adw.ActionRow? find_action (Gtk.Widget widget, string title) {
    var row = widget as Adw.ActionRow;
    if (row != null && row.title == title) return row;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_action (child, title); if (found != null) return found;
    }
    return null;
}

private Gtk.ScrolledWindow? find_scroll (Gtk.Widget widget) {
    if (widget is Gtk.ScrolledWindow) return widget as Gtk.ScrolledWindow;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_scroll (child); if (found != null) return found;
    }
    return null;
}

private async void capture (Gtk.Widget host, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
    if (directory == null) return;
    var paintable = new Gtk.WidgetPaintable (host); host.queue_draw (); yield delay (250);
    var snapshot = new Gtk.Snapshot (); paintable.snapshot (snapshot, host.get_width (), host.get_height ());
    var node = snapshot.to_node (); assert (node != null);
    assert (host.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (directory, name + ".png")));
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-help-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var coordinator = new PlaybackCoordinator (library, provider, new FakePlayer ());
    yield coordinator.restore ();
    var app = new Adw.Application ("com.vysp3r.Anthology.HelpFixture", ApplicationFlags.NON_UNIQUE); app.register ();
    var window = new Anthology.Window (app, coordinator, provider, new Gtk.Box (Gtk.Orientation.VERTICAL, 0));
    window.resizable = false; window.set_default_size (900, 700);
    window.present (); yield delay ();
    assert (menu_has_help (window) && window.lookup_action ("help") != null);
    string[] accelerators = app.get_accels_for_action ("win.help");
    assert (accelerators.length == 1 && accelerators[0] == "F1");
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = scheme;
        window.resizable = true; yield delay (250);
        window.lookup_action ("help").activate (null); yield delay (250);
        var dialog = window.get_visible_dialog () as HelpDialog;
        assert (dialog != null && dialog.title == "Anthology Help");
        // Repeated activation reuses the same dialog rather than stacking it.
        window.lookup_action ("help").activate (null); yield delay ();
        assert (window.get_visible_dialog () == dialog && window.get_dialogs ().get_n_items () == 1);
        // Constrain the parent after presentation to keep the dialog embedded
        // and make tiling compositors honor the requested narrow width.
        int width = scheme == Adw.ColorScheme.FORCE_LIGHT ? 900 : 390;
        window.resizable = false; window.set_default_size (width, 700);
        for (int i = 0; i < 50 && window.get_width () != width; i++) yield delay (20);
        assert (window.get_width () == width);
        assert (Adw.StyleManager.get_default ().dark == (scheme == Adw.ColorScheme.FORCE_DARK));
        yield delay (250);
        assert (dialog.get_width () <= width);
        foreach (string title in new string[] {"Playback Setup", "Search and Browsing", "Playback and Queues", "Library and Downloads",
                "History and Privacy", "Community Services", "Sync With Android", "Connect an MCP Client"}) {
            var topic = find_topic (dialog, title);
            assert (topic != null && !topic.expanded);
        }
        assert (has_text (dialog, "Keyboard Shortcuts") && has_text (dialog, "Up Next"));
        string view = scheme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark-narrow";
        yield capture ((Gtk.Widget) dialog.get_native (), "help-" + view);
        var setup = find_topic (dialog, "Playback Setup");
        setup.expanded = true;
        assert (has_text (setup, "Set Up Playback") && has_text (setup, "Public Playback Check"));
        setup.expanded = false;
        var privacy = find_topic (dialog, "History and Privacy");
        privacy.expanded = true;
        assert (has_text (privacy, "off by default"));
        yield capture ((Gtk.Widget) dialog.get_native (), "help-privacy-" + view);
        privacy.expanded = false;
        var scroll = find_scroll (dialog); assert (scroll != null);
        scroll.vadjustment.value = scroll.vadjustment.upper - scroll.vadjustment.page_size;
        yield capture ((Gtk.Widget) dialog.get_native (), "help-shortcuts-" + view);
        var tour_action = find_action (dialog, "Take the Tour");
        assert (tour_action != null && tour_action.grab_focus ());
        tour_action.activate ();
        yield delay (250);
        var navigation = dialog.child as Adw.NavigationView;
        assert (navigation != null && navigation.visible_page.title == "Anthology Tour");
        assert (has_text (navigation.visible_page, "Welcome to Anthology"));
        assert (navigation.pop ());
        yield delay (250);
        assert (window.get_visible_dialog () == dialog && dialog.close ());
        yield delay (250);
    }
    yield window.prepare_close (); window.destroy (); yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    Environment.set_variable ("GTK_A11Y", "none", true);
    Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    Test.init (ref args); Adw.init (); ArtworkCache.network_enabled = false;
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    var loop = new MainLoop (); int result = 0;
    exercise.begin ((o, r) => {
        try { exercise.end (r); } catch (Error e) { stderr.printf ("Help fixture failed: %s\n", e.message); result = 1; }
        loop.quit ();
    }); loop.run (); return result;
}
