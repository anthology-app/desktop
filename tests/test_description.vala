using Anthology;

private class DescriptionProvider : Provider {
    public int calls;
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        calls++;
        var result = new Json.Object (); result.set_array_member ("items", new Json.Array ());
        result.set_null_member ("continuation"); result.set_boolean_member ("complete", true); return result;
    }
}
private async void settle () {
    for (int frame = 0; frame < 10; frame++) {
        Timeout.add (20, () => { settle.callback (); return Source.REMOVE; }); yield;
    }
}
private async void capture (Gtk.Widget widget, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
    if (directory == null) return;
    var paintable = new Gtk.WidgetPaintable (widget);
    yield settle ();
    var snapshot = new Gtk.Snapshot ();
    paintable.snapshot (snapshot, widget.get_width (), widget.get_height ());
    var node = snapshot.to_node ();
    assert (node != null);
    assert (widget.get_native ().get_renderer ().render_texture (node, null)
        .save_to_png (Path.build_filename (directory, name + ".png")));
}
private Gtk.Label? description_label (Gtk.Widget widget) {
    if (widget is Gtk.Label && widget.has_css_class ("video-description")) return widget as Gtk.Label;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = description_label (child); if (found != null) return found;
    }
    return null;
}
private Gtk.Button? toggle_button (Gtk.Widget widget) {
    if (widget is Gtk.Button && (((Gtk.Button) widget).label == "Show More" || ((Gtk.Button) widget).label == "Show Less")) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = toggle_button (child); if (found != null) return found;
    }
    return null;
}
private async void exercise () throws Error {
    ArtworkCache.network_enabled = false;
    var provider = new DescriptionProvider (); var source = new BrowsePane ("video", provider);
    var details = new WatchDetails (source, provider, null);
    var scroll = new Gtk.ScrolledWindow (); scroll.hscrollbar_policy = Gtk.PolicyType.NEVER; scroll.child = details;
    var window = new Adw.Window (); window.resizable = false;
    window.default_width = 960; window.default_height = 640; window.content = scroll;
    var item = new MediaItem ("aaaaaaaaaaa", "video", "Description fixture");
    string line = string.nfill (90, 'i');
    item.description = line + "\n" + line + "\n" + line;
    details.set_item (item); window.present (); yield settle ();
    var label = description_label (details); var toggle = toggle_button (details);
    assert (label != null && toggle != null && label.get_width () > 0);
    assert (!toggle.visible); // Over 240 characters, but exactly three rendered lines.
    item.description = "https://example.com/first?a=1&b=2\nhttps://example.com/second?a=1&b=2\nhttps://example.com/third?a=1&b=2";
    details.set_item (item); yield settle ();
    assert (label.label.contains ("<a href=") && !toggle.visible); // Link markup is not visible text.
    item.description = "First fixture line\nSecond fixture line\nThird fixture line\nFourth fixture line\nFifth fixture line\nSixth fixture line";
    details.set_item (item); yield settle ();
    assert (toggle.visible && toggle.label == "Show More" && label.lines == 4);
    assert (label.get_layout ().get_line_count () <= 4);
    assert (!label.get_text ().contains ("Fifth fixture line"));
    assert (toggle.grab_focus ()); toggle.clicked (); yield settle ();
    assert (toggle.visible && toggle.label == "Show Less" && label.lines < 0);
    assert (label.get_text () == item.description);
    toggle.clicked (); yield settle ();
    assert (toggle.visible && toggle.label == "Show More" && label.lines == 4);
    var paragraph = new StringBuilder (); for (int i = 0; i < 12; i++) paragraph.append ("A readable fixture paragraph. ");
    item.description = paragraph.str; details.set_item (item); yield settle ();
    assert (!toggle.visible);
    int calls = provider.calls;
    window.set_default_size (360, 640); yield settle ();
    assert (window.get_width () == 360 && label.get_width () < 360);
    assert (toggle.visible && toggle.label == "Show More");
    toggle.clicked (); yield settle (); assert (toggle.visible && toggle.label == "Show Less");
    window.set_default_size (960, 640); yield settle ();
    assert (!toggle.visible && label.lines < 0); // Expanded content fits; no redundant Showless.
    window.set_default_size (360, 640); yield settle ();
    assert (toggle.visible && toggle.label == "Show Less");
    toggle.clicked (); yield settle (); assert (toggle.visible && label.lines == 4);
    assert (provider.calls == calls); // Layout work never makes provider requests.
    string url = "https://example.com/" + string.nfill (180, 'a') + "?a=1&b=2";
    string links = "Thanks for watching!\n\nMerchandise ▶ " + url + "\nTwitter ▶ https://example.com/social\nInstagram ▶ https://example.com/photos\nFacebook ▶ https://example.com/community";
    var style = Adw.StyleManager.get_for_display (window.get_display ());
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        style.color_scheme = theme;
        foreach (int width in new int[] {960, 360}) {
            window.set_default_size (width, 640);
            item.description = links.replace ("\n", "\r\n");
            details.set_item (item); yield settle ();
            assert (style.dark == (theme == Adw.ColorScheme.FORCE_DARK));
            // Newlines and blank lines survive; later paragraphs are absent.
            assert (toggle.visible && toggle.label == "Show More");
            assert (label.get_text ().has_prefix ("Thanks for watching!\n\nMerchandise ▶ "));
            assert (!label.get_text ().contains ("Instagram"));
            assert (label.get_layout ().get_line_count () <= 4);
            // A link cut off by the preview still opens its complete URL.
            assert (label.label.contains ("href=\"" + Markup.escape_text (url) + "\""));
            if (width == 360) assert (!label.get_text ().contains (url));
            string view = "%d-%s".printf (width, theme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark");
            yield capture (window, "description-collapsed-" + view);
            assert (toggle.grab_focus () && window.get_focus () == toggle); toggle.clicked (); yield settle ();
            // GtkWidget.has_focus also depends on the compositor activating the surface.
            assert (window.get_focus () == toggle && label.get_text () == links);
            if (window.is_active) assert (toggle.has_focus);
            assert (toggle.label == "Show Less" && label.get_layout ().get_line_count () > 4);
            yield capture (window, "description-expanded-" + view);
            toggle.clicked (); yield settle ();
            assert (window.get_focus () == toggle && !label.get_text ().contains ("Instagram"));
            if (window.is_active) assert (toggle.has_focus);
        }
    }
    item.description = "Café 🎵 — أهلاً\n\n" + string.nfill (90, 'x') + " émoji 👩‍💻\nHidden fifth line\nHidden sixth line";
    details.set_item (item); yield settle ();
    assert (label.get_text ().validate () && !label.get_text ().contains ("Hidden sixth line"));
    assert (label.get_layout ().get_line_count () <= 4);
    toggle.clicked (); yield settle ();
    assert (label.get_text () == item.description);
    item.description = "A short description.\n\n\n\n\n";
    details.set_item (item); yield settle ();
    assert (!toggle.visible && label.get_text () == "A short description.");
    details.stop (); source.cancel (); window.destroy ();
    yield settle ();
}
int main (string[] args) {
    Test.init (ref args); Adw.init ();
    var css = new Gtk.CssProvider ();
    css.load_from_resource ("/com/vysp3r/Anthology/style.css");
    Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
    Test.add_func ("/description/rendered-lines-expansion-and-resize", () => {
        var loop = new MainLoop ();
        exercise.begin ((source, result) => {
            try { exercise.end (result); } catch (Error e) { error ("Description fixture failed (code=%d)", e.code); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
