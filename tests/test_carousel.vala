using Anthology;

int main () {
    Adw.init ();
    foreach (bool external in new bool[] {false, true}) {
        var host = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
        CreatorCarousel? shelf = new CreatorCarousel (external ? host : null);
        var observed = WeakRef (shelf);
        var item = new MediaItem ("album", "album", "Album");
        MediaCard? card = shelf.add_item (item);
        var observed_card = WeakRef (card);
        int calls = 0;
        shelf.activated.connect ((selected) => { assert (selected == item); calls++; });
        shelf.details_requested.connect ((selected) => { assert (selected == item); calls++; });
        card.activated ();
        card.details_requested ();
        assert (calls == 2);
        var scroll = (Gtk.ScrolledWindow) shelf.get_last_child ();
        scroll.hadjustment.configure (0, 0, 100, 1, 10, 100);
        scroll = null;
        card = null;
        shelf = null;
        while (MainContext.default ().iteration (false)) {}
        assert (observed.get () == null);
        assert (observed_card.get () == null);
    }
    return 0;
}
