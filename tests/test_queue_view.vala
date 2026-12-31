using Anthology;

private async void delay () { Timeout.add (100, () => { delay.callback (); return Source.REMOVE; }); yield; }

private Gtk.MenuButton? first_menu (Gtk.Widget widget) {
    if (widget is Gtk.MenuButton) return widget as Gtk.MenuButton;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var menu = first_menu (child); if (menu != null) return menu;
    }
    return null;
}

private Artwork? thumbnail (Gtk.Widget widget) {
    if (widget is Artwork) return widget as Artwork;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var image = thumbnail (child); if (image != null) return image;
    }
    return null;
}

private Gtk.Widget? menu_label (Gtk.Widget widget, string title) {
    if (widget is Gtk.Label && ((Gtk.Label) widget).label == title) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = menu_label (child, title); if (found != null) return found;
    }
    return null;
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-queue-view-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var c = new PlaybackCoordinator (library, new FakeProvider (), new FakePlayer ());
    yield c.restore ();
    QueueTrack[] tracks = new QueueTrack[10000];
    for (int i = 0; i < tracks.length; i++) {
        var entry = new Storage.Entry ("fixture-media"); entry.id = Uuid.string_random ();
        tracks[i] = new QueueTrack (entry, new MediaItem ("%011d".printf (i), "video", "Queue fixture %d".printf (i)));
    }
    c.video.tracks = tracks;
    var view = new QueueView (c); view.refresh ("video");
    var scroll = new Gtk.ScrolledWindow (); scroll.child = view.widget;
    var window = new Adw.Window (); window.resizable = false;
    window.set_default_size (460, 600); window.content = scroll;
    window.present (); yield delay ();
    assert (view.count == 10000 && view.bound_count > 0 && view.bound_count < 1000);
    stdout.printf ("Queue fixture: %u model entries, %u bound rows.\n", view.count, view.bound_count);
    var item = view.model.get_item (0);
    var menu = first_menu (view.widget); assert (menu != null); menu.grab_focus ();
    var focused = window.get_focus (); assert (focused != null);
    int changes = 0;
    view.model.items_changed.connect (() => { changes++; });
    ulong handler = c.changed.connect (() => { view.refresh ("video"); });
    yield c.set_autoplay ("video", false); yield delay ();
    assert (view.model.get_item (0) == item && changes == 0);
    assert (window.get_focus () == focused && first_menu (view.widget) == menu);
    var row = menu.get_ancestor (typeof (MediaCard)) as MediaCard; assert (row != null);
    // A narrow watch page shrinks the artwork without rebinding a focused row.
    var image = thumbnail (row);
    assert (image != null && image.display_size == 112);
    view.set_video_thumbnail_width (96);
    assert (image.display_size == 96 && image.height_request == 54);
    view.set_video_thumbnail_width (200);
    assert (image.display_size == 112 && image.height_request == 63);
    assert (changes == 0 && window.get_focus () == focused);
    foreach (string action in new string[] {"Play", "Share…", "Copy Link", "Move Up", "Move Down", "Remove From Queue"}) {
        bool found = false;
        for (int i = 0; i < row.menu.get_n_items (); i++) {
            var label = row.menu.get_item_attribute_value (i, Menu.ATTRIBUTE_LABEL, VariantType.STRING);
            if (label != null && label.get_string () == action) found = true;
            var section = row.menu.get_item_link (i, Menu.LINK_SECTION);
            if (section != null) for (int j = 0; j < section.get_n_items (); j++) {
                label = section.get_item_attribute_value (j, Menu.ATTRIBUTE_LABEL, VariantType.STRING);
                if (label != null && label.get_string () == action) found = true;
            }
        }
        assert (found);
    }
    assert (row.open_context_menu ()); yield delay (); assert (menu.popover.visible); menu.popdown ();
    assert (!menu_label (menu.popover, "Move Up").is_sensitive () && menu_label (menu.popover, "Move Down").is_sensitive ());
    Gtk.Widget wrapper = row;
    while (wrapper.get_parent () != view.widget) wrapper = wrapper.get_parent ();
    assert (wrapper.grab_focus ());
    bool opened = false;
    var controllers = view.widget.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var keys = controllers.get_item (i) as Gtk.EventControllerKey;
        if (keys != null && keys.key_pressed (Gdk.Key.Menu, 0, 0)) opened = true;
    }
    assert (opened && menu.popover.visible); menu.popdown ();
    int details = 0;
    view.details_requested.connect ((mode, media) => { assert (mode == "video" && media == row.item); details++; });
    row.activate_action_variant ("mediacard.details", null); assert (details == 1);
    // Appending an occurrence keeps already bound controls and model objects.
    var extra = new Storage.Entry ("fixture-media"); extra.id = Uuid.string_random ();
    var extended = c.video.tracks;
    extended += new QueueTrack (extra, new MediaItem ("aaaaaaaaaaa", "video", "Appended fixture"));
    c.video.tracks = extended;
    view.refresh ("video"); yield delay ();
    assert (view.count == 10001 && view.model.get_item (0) == item && changes == 1);
    assert (first_menu (view.widget) == menu && view.bound_count < 1000);
    var second = view.model.get_item (1);
    var last = view.model.get_item (view.count - 1);
    int[] order = c.video.upcoming ((int) view.count, true);
    int64 started = get_monotonic_time ();
    c.video.move_upcoming_to (order, 1, order.length - 1);
    view.refresh ("video");
    stdout.printf ("Queue fixture: moved one of %u entries in %.1f ms.\n", view.count,
        (get_monotonic_time () - started) / 1000.0);
    assert (view.model.get_item (0) == item && view.model.get_item (view.count - 2) == last);
    assert (view.model.get_item (view.count - 1) == second && changes == 3);
    assert (first_menu (view.widget) == menu && view.bound_count < 1000);
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = scheme; yield delay ();
        assert (view.widget.child_focus (Gtk.DirectionType.TAB_FORWARD));
        assert (Adw.StyleManager.get_default ().dark == (scheme == Adw.ColorScheme.FORCE_DARK));
    }
    c.disconnect (handler);
    // A bound song needs the full action model, but only the selected row
    // needs a popover. Exercise both routes to creating it for the first time.
    WeakRef previous_menu = WeakRef (null);
    foreach (bool context in new bool[] {false, true}) {
        var entry = new Storage.Entry ("fixture-song"); entry.id = Uuid.string_random ();
        c.music.tracks = {new QueueTrack (entry, new MediaItem ("bbbbbbbbbbb", "song", "Queued song"))};
        view.refresh ("music"); yield delay ();
        assert (previous_menu.get () == null);
        var options = first_menu (view.widget);
        assert (options != null && options.get_mapped () && options.popover == null);
        var card = options.get_ancestor (typeof (MediaCard)) as MediaCard;
        previous_menu.set (card.menu);
        if (context) assert (card.get_data<ContextMenu> ("context-menu").popup (10, 15));
        else options.popup ();
        yield delay ();
        var popover = options.popover;
        assert (popover != null && popover.get_mapped ());
        if (context) assert (!popover.has_arrow);
        assert (menu_label (popover, "Remove From Queue") != null);
        options.popdown (); yield delay ();
        assert (card.open_context_menu () && options.popover == popover && popover.has_arrow);
        options.popdown (); yield delay ();
    }
    c.music.tracks = {};
    view.refresh ("music"); yield delay ();
    assert (previous_menu.get () == null);
    view.stop (); window.destroy ();
    // These detached scale fixtures deliberately have no persistent queue rows.
    c.video.tracks = {}; yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    Adw.init ();
    ArtworkCache.network_enabled = false; HoverPreviews.get_default ().network_enabled = false;
    var loop = new MainLoop (); int status = 0;
    exercise.begin ((source, result) => {
        try { exercise.end (result); } catch (Error e) { stderr.printf ("Queue fixture failed: %s\n", e.message); status = 1; }
        loop.quit ();
    }); loop.run ();
    return status;
}
