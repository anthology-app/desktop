// Exercise GTK's animated entry icons and popup frame clock without Anthology.
int main (string[] args) {
    var app = new Gtk.Application (null, ApplicationFlags.NON_UNIQUE);
    app.activate.connect (() => {
        var window = new Gtk.ApplicationWindow (app);
        window.set_default_size (480, 320);
        var menu = new Gtk.MenuButton ();
        menu.halign = Gtk.Align.CENTER;
        var popover = new Gtk.Popover ();
        popover.child = new Gtk.Button.with_label ("Action");
        menu.popover = popover;
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
        var spinner = new Gtk.Spinner ();
        spinner.start ();
        box.append (spinner);
        box.append (menu);
        var search = new Gtk.SearchEntry ();
        box.append (search);
        window.child = box;
        int actions = 0;
        Timeout.add (30, () => {
            if (!menu.get_mapped ()) return Source.CONTINUE;
            if (actions % 2 == 0) {
                search.text = "Test";
                window.present ();
                menu.grab_focus ();
                menu.popup ();
            } else {
                menu.popdown ();
                search.visible = !search.visible;
                search.text = "";
                if (search.visible) search.grab_focus ();
            }
            if (++actions < 200) return Source.CONTINUE;
            window.destroy ();
            return Source.REMOVE;
        });
        window.present ();
    });
    return app.run (args);
}
