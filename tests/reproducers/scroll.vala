// Show how a requested offset can differ from the next GtkListView allocation.
int main () {
    Gtk.init ();
    var items = new Gtk.StringList (null);
    for (int i = 0; i < 20; i++) items.append ("Row");
    var factory = new Gtk.SignalListItemFactory ();
    factory.setup.connect ((object) => {
        var child = new Gtk.Label ("Row");
        child.height_request = 312;
        ((Gtk.ListItem) object).child = child;
    });
    var view = new Gtk.ListView (new Gtk.NoSelection (items), factory);
    var css = new Gtk.CssProvider ();
    css.load_from_string ("listview row { padding: 0; margin: 0; border: none; }");
    Gtk.StyleContext.add_provider_for_display (view.get_display (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
    var scroll = new Gtk.ScrolledWindow ();
    scroll.child = view;
    var window = new Gtk.Window ();
    window.decorated = false;
    window.set_default_size (420, 523);
    window.child = scroll;
    var loop = new MainLoop ();
    bool requested = false;
    view.add_tick_callback (() => {
        var adjustment = scroll.vadjustment;
        if (adjustment.page_size <= 0 || adjustment.upper <= adjustment.page_size) return Source.CONTINUE;
        if (!requested) {
            adjustment.value = 160;
            stdout.printf ("Page %.0f, row %.0f, requested %.0f\n",
                adjustment.page_size, adjustment.upper / 20, adjustment.value);
            requested = true;
            return Source.CONTINUE;
        }
        stdout.printf ("Allocated %.0f\n", adjustment.value);
        loop.quit ();
        return Source.REMOVE;
    });
    window.present ();
    loop.run ();
    window.destroy ();
    return 0;
}
