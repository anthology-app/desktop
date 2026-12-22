using Anthology;

private class PreferenceProxySecrets : ProxySecrets {
    private HashTable<string, string> values = new HashTable<string, string> (str_hash, str_equal);
    public int stores;
    public bool gated;
    public bool started;
    public bool cancelled;
    public override async string? load (string endpoint, Cancellable? cancel = null) throws Error {
        started = true;
        try {
            while (gated) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                Timeout.add (5, () => { load.callback (); return Source.REMOVE; }); yield;
            }
            if (cancel != null) cancel.set_error_if_cancelled ();
            return values[endpoint];
        } catch (IOError.CANCELLED e) { cancelled = true; throw e; }
    }
    public override async void save (string endpoint, string? secret, Cancellable? cancel = null) throws Error {
        if (cancel != null) cancel.set_error_if_cancelled ();
        stores++; if (secret == null) values.remove (endpoint); else values[endpoint] = secret;
    }
}

private Gtk.Widget? descendant (Gtk.Widget widget, Type type, string? title = null) {
    if (widget.get_type ().is_a (type)) {
        var row = widget as Adw.PreferencesRow;
        var button = widget as Gtk.Button;
        if (title == null || (row != null && row.title == title) || (button != null && button.label == title)) return widget;
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = descendant (child, type, title); if (found != null) return found;
    }
    return null;
}

private bool contains_label (Gtk.Widget widget, string text) {
    var label = widget as Gtk.Label;
    if (label != null && label.label.contains (text)) return true;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        if (contains_label (child, text)) return true;
    return false;
}

private async void delay () { Timeout.add (5, () => { delay.callback (); return Source.REMOVE; }); yield; }
private async void saved (Gtk.Button apply) {
    int64 deadline = get_monotonic_time () + 3000000;
    do { yield delay (); } while (!apply.sensitive && get_monotonic_time () < deadline);
    assert (apply.sensitive);
}
private void narrow (Gtk.Widget widget) {
    int minimum, natural, minimum_baseline, natural_baseline;
    widget.measure (Gtk.Orientation.HORIZONTAL, -1, out minimum, out natural, out minimum_baseline, out natural_baseline);
    Test.message ("Network preferences width %dpx; minimum %dpx", widget.get_width (), minimum);
    assert (minimum <= 360 && widget.get_width () <= 360);
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-network-preferences-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var secrets = new PreferenceProxySecrets ();
    var network = NetworkProxy.get_default (); network.secrets = secrets;
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = scheme;
        yield network.configure (library, "custom", "http://127.0.0.1:3128", "", "", false);
        yield network.configure (library, "direct", "");
        int stored = secrets.stores;
        var group = new NetworkPreferencesGroup (library);
        var page = new Adw.PreferencesPage (); page.add (group);
        // A compositor may tile the outer window wider than its requested size.
        // Clamp the actual preferences content to exercise a real narrow page.
        var clamp = new Adw.Clamp (); clamp.unit = Adw.LengthUnit.PX;
        clamp.maximum_size = 360; clamp.tightening_threshold = 360; clamp.child = page;
        var window = new Gtk.Window (); window.default_width = 360; window.default_height = 700;
        window.child = clamp; window.present ();
        int64 deadline = get_monotonic_time () + 3000000;
        while (!group.sensitive && get_monotonic_time () < deadline) yield delay ();
        assert (group.sensitive);
        while (page.get_width () == 0 && get_monotonic_time () < deadline) yield delay ();
        narrow (page);
        var mode = descendant (group, typeof (Adw.ComboRow), "Proxy mode") as Adw.ComboRow;
        var endpoint = descendant (group, typeof (Adw.EntryRow), "HTTP proxy address") as Adw.EntryRow;
        var auth = descendant (group, typeof (Adw.SwitchRow), "Proxy Authentication") as Adw.SwitchRow;
        var username = descendant (group, typeof (Adw.EntryRow), "Proxy username") as Adw.EntryRow;
        var password = descendant (group, typeof (Adw.PasswordEntryRow), "Proxy password") as Adw.PasswordEntryRow;
        var apply = descendant (group, typeof (Gtk.Button), "Apply") as Gtk.Button;
        assert (mode != null && endpoint != null && auth != null && username != null && password != null && apply != null);
        assert (mode.selected == 1 && !endpoint.visible && !auth.visible && !username.visible && !password.visible);
        mode.selected = 2;
        assert (endpoint.visible && auth.visible && !username.visible && !password.visible);
        auth.active = true;
        assert (username.visible && password.visible);
        narrow (page);
        endpoint.text = "socks5://unsupported.invalid:1080"; username.text = "fixture-private-user"; password.text = "fixture-private-secret";
        apply.clicked (); yield saved (apply);
        assert (contains_label (group, "fixed HTTP") && !contains_label (group, "fixture-private"));
        yield library.run ((r) => { assert (r.state.setting ("proxy_mode") == "direct"); });
        mode.selected = 1;
        apply.clicked (); yield saved (apply);
        assert (!endpoint.visible && !username.visible && !password.visible && secrets.stores == stored);
        assert (contains_label (group, "Restart active downloads"));
        mode.selected = 2; endpoint.text = "http://127.0.0.1:3128"; auth.active = true;
        username.text = "fixture-private-user"; password.text = "fixture-private-secret";
        apply.clicked (); yield saved (apply);
        assert (secrets.stores == stored + 1 && username.text == "" && password.text == "");
        assert (!contains_label (group, "fixture-private"));
        yield library.run ((r) => {
            assert (r.state.setting ("proxy_mode") == "custom" && r.state.setting ("proxy_auth") == "true");
            assert (r.state.setting ("proxy_endpoint") == "http://127.0.0.1:3128");
        });
        auth.active = false; assert (!username.visible && !password.visible);
        mode.selected = 0; assert (!endpoint.visible && !auth.visible);
        mode.selected = 1; apply.clicked (); yield saved (apply);

        // Hiding a retained page cancels pending keyring work; showing it again
        // restores a fresh lifetime and the last saved public settings.
        mode.selected = 2; auth.active = true;
        username.text = "fixture-private-user"; password.text = "fixture-private-secret";
        secrets.gated = true; secrets.started = secrets.cancelled = false;
        apply.clicked ();
        deadline = get_monotonic_time () + 3000000;
        while (!secrets.started && get_monotonic_time () < deadline) yield delay ();
        assert (secrets.started && !apply.sensitive);
        group.visible = false;
        deadline = get_monotonic_time () + 3000000;
        while (!secrets.cancelled && get_monotonic_time () < deadline) yield delay ();
        assert (secrets.cancelled); secrets.gated = false;
        yield saved (apply);
        group.visible = true;
        deadline = get_monotonic_time () + 3000000;
        while ((!group.sensitive || !group.get_mapped ()) && get_monotonic_time () < deadline) yield delay ();
        assert (group.sensitive && group.get_mapped () && mode.selected == 1);

        // Closing a window can retain its rooted children, so cancellation
        // must also follow unmapping. No public connection test is run.
        mode.selected = 2; auth.active = true;
        username.text = "fixture-private-user"; password.text = "fixture-private-secret";
        secrets.gated = true; secrets.started = secrets.cancelled = false;
        apply.clicked ();
        deadline = get_monotonic_time () + 3000000;
        while (!secrets.started && get_monotonic_time () < deadline) yield delay ();
        assert (secrets.started && !apply.sensitive);
        window.destroy ();
        deadline = get_monotonic_time () + 3000000;
        while (!secrets.cancelled && get_monotonic_time () < deadline) yield delay ();
        assert (secrets.cancelled); secrets.gated = false;
        yield library.run ((r) => { assert (r.state.setting ("proxy_mode") == "direct"); });
        assert (!contains_label (group, "fixture-private"));
    }
    yield library.close ();
    var unavailable = new NetworkPreferencesGroup (library);
    yield delay ();
    assert (!unavailable.sensitive && contains_label (unavailable, "Network settings could not be loaded"));
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    assert (DirUtils.remove (directory) == 0);
}

int main (string[] args) {
    Environment.set_variable ("GTK_A11Y", "none", true);
    Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    NetworkProxy.capture_environment ();
    Test.init (ref args); Gtk.init (); Adw.init ();
    Test.add_func ("/network/preferences/narrow-themes-validation-privacy-and-close", () => {
        var loop = new MainLoop ();
        exercise.begin ((o, r) => {
            try { exercise.end (r); } catch (Error e) { error ("Network preferences fixture failed (%s, %d)", e.domain.to_string (), e.code); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
