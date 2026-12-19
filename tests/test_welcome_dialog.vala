using Anthology;

private async void delay () {
    Timeout.add (20, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private class FixtureWelcome : WelcomeDialog {
    public bool started;
    public bool fail;
    public bool finish;
    public bool cancelled;

    protected override async void provision (Cancellable cancel) throws Error {
        started = true;
        yield delay ();
        if (fail) throw new HelperError.NETWORK ("Synthetic error");
        while (!finish && !cancel.is_cancelled ()) yield delay ();
        if (finish) return;
        cancelled = true;
        cancel.set_error_if_cancelled ();
    }
}

private Gtk.Button? find_button (Gtk.Widget widget, string label) {
    var button = widget as Gtk.Button;
    if (button != null && button.get_mapped () && (button.label == label || button.tooltip_text == label)) return button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_button (child, label);
        if (found != null) return found;
    }
    return null;
}

private Adw.Carousel? find_carousel (Gtk.Widget widget) {
    if (widget is Adw.Carousel) return (Adw.Carousel) widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_carousel (child);
        if (found != null) return found;
    }
    return null;
}

private async void exercise () {
    var window = new Adw.Window ();
    window.set_default_size (560, 520);
    window.present ();
    yield delay ();
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = scheme;
        var dialog = new FixtureWelcome ();
        dialog.present (window);
        for (int i = 0; i < 70 && !dialog.get_mapped (); i++) yield delay ();
        assert (dialog.get_mapped () && dialog.can_close);
        assert (Adw.StyleManager.get_default ().dark == (scheme == Adw.ColorScheme.FORCE_DARK));
        assert (find_carousel (dialog) == null);
        for (int wait = 0; wait < 70 && find_button (dialog, "Set Up Playback") == null; wait++) yield delay ();
        assert (find_button (dialog, "Set Up Playback") == dialog.default_widget);
        assert (find_button (dialog, "Next Page") == null);
        if (scheme == Adw.ColorScheme.FORCE_LIGHT) {
            var close = find_button (dialog, "Do This Later");
            assert (close != null && close.grab_focus ());
            close.clicked ();
            for (int i = 0; i < 70 && window.get_visible_dialog () != null; i++) yield delay ();
            assert (!dialog.started && window.get_visible_dialog () == null);
        } else {
            assert (dialog.default_widget.grab_focus ());
            ((Gtk.Button) dialog.default_widget).clicked ();
            for (int i = 0; i < 70 && !dialog.started; i++) yield delay ();
            var cancel = find_button (dialog, "Cancel");
            assert (dialog.started && cancel != null && cancel.grab_focus ());
            cancel.clicked ();
            for (int i = 0; i < 70 && !dialog.cancelled; i++) yield delay ();
            assert (dialog.cancelled && dialog.get_mapped ());
            Gtk.Button? setup = null;
            for (int i = 0; i < 70; i++) {
                setup = find_button (dialog, "Set Up Playback");
                if (setup != null && setup.sensitive) break;
                yield delay ();
            }
            assert (setup != null && setup.sensitive && setup.grab_focus ());
            dialog.fail = true;
            setup.clicked ();
            for (int i = 0; i < 70 && find_button (dialog, "Try Again") == null; i++) yield delay ();
            var retry = find_button (dialog, "Try Again");
            if (retry == null || !retry.grab_focus ())
                error ("Retry unavailable after failed setup (default button: %s)", ((Gtk.Button) dialog.default_widget).label);
            dialog.fail = false; dialog.finish = true;
            retry.clicked ();
            for (int i = 0; i < 70 && find_button (dialog, "Done") == null; i++) yield delay ();
            var done = find_button (dialog, "Done");
            assert (done != null);
            done.clicked ();
        }
    }
    window.destroy ();
}

int main (string[] args) {
    Environment.set_variable ("GTK_A11Y", "none", true);
    Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    Test.init (ref args);
    Adw.init ();
    Gtk.Settings.get_default ().gtk_enable_animations = false;
    var loop = new MainLoop ();
    exercise.begin ((object, result) => { exercise.end (result); loop.quit (); });
    loop.run ();
    return 0;
}
