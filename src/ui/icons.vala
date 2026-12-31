namespace Anthology {
    internal void configure_icons () {
        // Keep GTK's built-in controls and our own buttons on the same icon set.
        Gtk.Settings.get_default ().gtk_icon_theme_name = "Adwaita";
        Gtk.IconTheme.get_for_display (Gdk.Display.get_default ()).add_resource_path ("/com/vysp3r/Anthology/icons");
    }
}
