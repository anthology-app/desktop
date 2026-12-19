using Anthology;

private async void delay (uint milliseconds = 20) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}
private async void capture (Gtk.Widget window, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
    if (directory == null) return;
    var paintable = new Gtk.WidgetPaintable (window); window.queue_draw ();
    for (int frame = 0; frame < 5; frame++) yield delay ();
    var snapshot = new Gtk.Snapshot (); paintable.snapshot (snapshot, window.get_width (), window.get_height ());
    var node = snapshot.to_node (); assert (node != null);
    assert (window.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (directory, name + ".png")));
}
private Adw.PreferencesRow? row (Gtk.Widget widget, string title) {
    if (widget is Adw.PreferencesRow && ((Adw.PreferencesRow) widget).title == title) return widget as Adw.PreferencesRow;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = row (child, title); if (found != null) return found;
    }
    return null;
}
private Gtk.ProgressBar? progress_bar (Gtk.Widget widget) {
    if (widget is Gtk.ProgressBar) return (Gtk.ProgressBar) widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = progress_bar (child); if (found != null) return found;
    }
    return null;
}
private async Json.Object exchange (string address, string pin, string token, int64 cursor, bool upload_complete = false) throws Error {
    var client = new Soup.Session ();
    var message = new Soup.Message ("POST", address + "/sync/v1/exchange");
    message.accept_certificate.connect ((certificate, errors) => {
        try { return SyncCrypto.fingerprint (certificate.certificate_pem) == pin; } catch (Error ignored) { return false; }
    });
    message.get_request_headers ().replace ("Authorization", "Bearer " + token);
    string body = "{\"version\":1,\"changes\":[],\"cursor\":%s,\"ack\":%s,\"upload_complete\":%s}"
        .printf (cursor.to_string (), cursor.to_string (), upload_complete ? "true" : "false");
    message.set_request_body_from_bytes ("application/json", new Bytes (body.data));
    var bytes = yield client.send_and_read_async (message, Priority.DEFAULT, null);
    assert (message.get_status () == 200);
    var parser = new Json.Parser (); parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
    return parser.get_root ().get_object ();
}
private Gtk.Button? button (Gtk.Widget widget, string label) {
    if (widget is Gtk.Button && (((Gtk.Button) widget).label == label || widget.tooltip_text == label)) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = button (child, label); if (found != null) return found;
    }
    return null;
}
private string? pairing_code (Gtk.Widget widget) {
    var copy = button (widget, "Copy Pairing Code");
    if (copy == null || !copy.visible) return null;
    copy.clicked ();
    var content = widget.get_clipboard ().get_content (); assert (content != null);
    var copied = Value (typeof (string)); assert (content.get_value (ref copied));
    string code = copied.get_string ();
    assert (code.has_prefix ("anthology-sync://pair?"));
    return code;
}
private Adw.Dialog? find_pairing_dialog (Gtk.Widget widget) {
    if (widget is Adw.Dialog && ((Adw.Dialog) widget).title == "Pair With Anthology Android")
        return widget as Adw.Dialog;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_pairing_dialog (child); if (found != null) return found;
    }
    return null;
}
private Adw.Dialog? visible_pairing_dialog () {
    var windows = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        var dialog = find_pairing_dialog ((Gtk.Widget) windows.get_item (i));
        if (dialog != null) return dialog;
    }
    return null;
}
private async Adw.Dialog wait_pairing () {
    Adw.Dialog? dialog = null;
    for (int i = 0; i < 100; i++) {
        dialog = visible_pairing_dialog ();
        if (dialog != null && dialog.get_mapped ()) return dialog;
        yield delay ();
    }
    assert_not_reached ();
}
private async void close_pairing (Adw.Dialog dialog) {
    bool closed = false;
    ulong handler = dialog.closed.connect (() => { closed = true; });
    assert (dialog.close ());
    for (int i = 0; i < 100 && !closed; i++) yield delay ();
    dialog.disconnect (handler);
    assert (closed);
}
private async void check_pairing_actions (Gtk.Window window, Adw.Dialog dialog) {
    var copy = button (dialog, "Copy Pairing Code");
    var generate = button (dialog, "New Pairing Code");
    assert (copy != null && generate != null && copy.get_parent ().get_parent () == generate.get_parent ().get_parent ());
    assert (copy.grab_focus () && generate.grab_focus ());
    foreach (int width in new int[] {720, 360}) {
        dialog.content_width = width == 720 ? 460 : 360;
        window.set_default_size (width, 700);
        for (int attempt = 0; attempt < 50 && window.get_width () != width; attempt++) yield delay ();
        yield delay (400);
        Graphene.Rect copy_bounds, generate_bounds;
        assert (copy.compute_bounds (dialog, out copy_bounds));
        assert (generate.compute_bounds (dialog, out generate_bounds));
        Test.message ("Pairing layout: host %d, dialog %d, copy %.0f,%.0f %.0fx%.0f, new %.0f,%.0f %.0fx%.0f",
            window.get_width (), dialog.get_width (), copy_bounds.origin.x, copy_bounds.origin.y, copy_bounds.size.width, copy_bounds.size.height,
            generate_bounds.origin.x, generate_bounds.origin.y, generate_bounds.size.width, generate_bounds.size.height);
        yield capture ((Gtk.Widget) dialog.get_native (), "sync-pairing-actions-%d".printf (width));
        if (width == 720) {
            assert (Math.fabs (copy_bounds.origin.y - generate_bounds.origin.y) < 1);
            assert (copy_bounds.origin.x + copy_bounds.size.width <= generate_bounds.origin.x);
        } else {
            assert (copy_bounds.origin.y + copy_bounds.size.height <= generate_bounds.origin.y);
            assert (Math.fabs (copy_bounds.origin.x - generate_bounds.origin.x) < 1);
        }
    }
}
private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-sync-ui-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path); var host = new SyncHost (library); yield host.refresh ();
    var app = new Adw.Application ("com.vysp3r.Anthology.SyncPreferencesFixture", ApplicationFlags.NON_UNIQUE); app.register ();
    var window = new Adw.ApplicationWindow (app); window.title = "Anthology Sync"; window.resizable = false; window.set_default_size (720, 700);
    var toolbar = new Adw.ToolbarView (); toolbar.add_top_bar (new Adw.HeaderBar ());
    string[] addresses = {"https://192.168.50.10:47831", "https://100.64.0.10:47831"};
    var page = new SyncPreferencesPage (host, addresses); toolbar.content = page; window.content = toolbar; window.present (); yield delay (100);
    assert (row (page, "Computer HTTPS address") == null);
    var sharing = (Adw.ExpanderRow) row (page, "Sharing Options");
    assert (!sharing.expanded);
    var advanced = (Adw.ExpanderRow) row (page, "Advanced"); assert (!advanced.expanded);
    var detected = (Adw.EntryRow) row (page, "Computer address");
    assert (!detected.editable && detected.text == addresses[0]);
    assert (row (page, "Custom computer address") == null);
    assert (!detected.get_mapped ());
    assert (!host.available && !host.enabled);
    assert (row (page, "Enable Sync") is Adw.SwitchRow);
    assert (!((Adw.SwitchRow) row (page, "Enable Sync")).active);
    assert (row (page, "Pair Device…") != null && !row (page, "Pair Device…").sensitive);
    assert (!((Adw.SwitchRow) row (page, "Share Playback History")).active);
    assert (!((Adw.SwitchRow) row (page, "Share Playback Progress")).active);
    // Keyboard activation uses the switch row's normal focusable child.
    assert (row (page, "Enable Sync").grab_focus ());
    yield library.run ((r) => { r.sync.set_enabled (true, false, false); }); yield host.refresh ();
    host.start_test_host (SyncCrypto.new_identity ());
    assert (row (page, "Pair Device…").sensitive);
    foreach (int width in new int[] {720, 360}) {
        window.set_default_size (width, 700);
        for (int attempt = 0; attempt < 50 && window.get_width () != width; attempt++) yield delay ();
        assert (window.get_width () == width);
        foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = scheme;
            assert (Adw.StyleManager.get_for_display (window.get_display ()).dark == (scheme == Adw.ColorScheme.FORCE_DARK));
            yield delay (400);
            assert (row (page, "Pair Device…").grab_focus ());
            yield capture (window, "sync-%d-%s".printf (width, scheme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
        }
    }
    sharing.expanded = true; yield delay (300);
    assert (row (page, "Share Playback History").grab_focus ());
    assert (row (page, "Share Playback Progress").grab_focus ());
    sharing.expanded = false;
    // Read the pairing payload through the real copy action.
    ((Adw.ActionRow) row (page, "Pair Device…")).activated ();
    yield delay (100);
    var dialog = yield wait_pairing ();
    assert (row (dialog, "Text pairing code") == null);
    assert (row (dialog, "Computer HTTPS address") == null && row (dialog, "Computer address") == null);
    assert (row (dialog, "Network address") == null && row (dialog, "Custom computer address") == null);
    string? code = pairing_code (dialog); assert (code != null);
    var query = Uri.parse_params (Uri.parse (code, UriFlags.NONE).get_query ());
    assert (query.lookup ("address") == addresses[0]);
    yield capture ((Gtk.Widget) dialog.get_native (), "sync-pairing-simple");
    yield check_pairing_actions (window, dialog);
    yield close_pairing (dialog);
    advanced.expanded = true; yield delay (250);
    var choices = (Adw.ComboRow) row (page, "Network address");
    var manual = (Adw.SwitchRow) row (page, "Use a Different Address");
    var address = (Adw.EntryRow) row (page, "Computer address");
    assert (!manual.active && !address.editable && address.visible && choices.grab_focus ());
    choices.selected = 1;
    assert (detected.text == addresses[1]);
    ((Adw.ActionRow) row (page, "Pair Device…")).activated (); yield delay (100);
    dialog = yield wait_pairing ();
    code = pairing_code (dialog); assert (code != null);
    query = Uri.parse_params (Uri.parse (code, UriFlags.NONE).get_query ());
    assert (query.lookup ("address") == addresses[1]);
    yield close_pairing (dialog);
    // Automatic and custom modes use one stable row with the same copy action.
    Graphene.Rect automatic_bounds;
    assert (address.compute_bounds (page, out automatic_bounds));
    var copy = button (page, "Copy Computer Address"); assert (copy != null && copy.sensitive);
    yield capture (window, "sync-address-automatic");
    manual.active = true; yield delay (250);
    Test.message ("Custom address uses the same visible entry");
    assert (address == detected && address.editable && address.visible && !choices.visible);
    assert (row (page, "Custom computer address") == null && address.grab_focus ());
    Graphene.Rect manual_bounds;
    assert (address.compute_bounds (page, out manual_bounds));
    assert (Math.fabs (manual_bounds.origin.y - automatic_bounds.origin.y) < 1);
    assert (Math.fabs (manual_bounds.origin.x - automatic_bounds.origin.x) < 1);
    assert (Math.fabs (manual_bounds.size.width - automatic_bounds.size.width) < 1);
    // Manual VPN addresses remain editable, including IPv6.
    address.text = "https://[fd12:3456::10]:47831";
    Test.message ("Custom IPv6 address entered");
    assert (button (page, "Copy Computer Address") == copy);
    copy.clicked ();
    var copied = Value (typeof (string));
    var clipboard_content = page.get_clipboard ().get_content (); assert (clipboard_content != null);
    assert (clipboard_content.get_value (ref copied) && copied.get_string () == address.text);
    yield capture (window, "sync-address-custom");
    ((Adw.ActionRow) row (page, "Pair Device…")).activated (); yield delay (100);
    dialog = yield wait_pairing ();
    code = pairing_code (dialog); assert (code != null);
    query = Uri.parse_params (Uri.parse (code, UriFlags.NONE).get_query ());
    assert (query.lookup ("address") == address.text);
    yield close_pairing (dialog);
    manual.active = false; assert (!address.editable && address.text == addresses[1] && choices.visible);
    manual.active = true; assert (address.editable && address.text == "https://[fd12:3456::10]:47831");
    // Invalid overrides offer a route back to settings without an address field.
    address.text = "http://192.168.50.10:47831";
    ((Adw.ActionRow) row (page, "Pair Device…")).activated (); yield delay (100);
    dialog = yield wait_pairing (); assert (pairing_code (dialog) == null);
    button (dialog, "Connection Settings").clicked (); yield delay (250);
    assert (visible_pairing_dialog () == null && advanced.expanded);
    manual.active = false; choices.selected = 0;
    ((Adw.ActionRow) row (page, "Pair Device…")).activated (); yield delay (100);
    dialog = yield wait_pairing (); assert (pairing_code (dialog) != null);
    // Used or expired codes disappear; the dialog remains available to retry.
    host.create_pairing (addresses[0], 1); yield delay (1200); yield host.refresh ();
    assert (pairing_code (dialog) == null && visible_pairing_dialog () == dialog);
    button (dialog, "Create Pairing Code").clicked (); assert (pairing_code (dialog) != null);
    // Turning sync off closes pairing without removing remembered devices.
    yield host.configure (false, false, false); yield delay (400);
    assert (visible_pairing_dialog () == null && !row (page, "Pair Device…").sensitive);
    page.stop ();
    // Camera-free setup works even when there are no interface candidates.
    yield library.run ((r) => { r.sync.set_enabled (true, false, false); }); yield host.refresh ();
    host.start_test_host (SyncCrypto.new_identity ());
    var no_network = new SyncPreferencesPage (host, {}); toolbar.content = no_network;
    ((Adw.ActionRow) row (no_network, "Pair Device…")).activated (); yield delay (100);
    dialog = yield wait_pairing ();
    assert (row (dialog, "Computer HTTPS address") == null && pairing_code (dialog) == null);
    button (dialog, "Connection Settings").clicked (); yield delay (250);
    advanced = (Adw.ExpanderRow) row (no_network, "Advanced"); assert (advanced.expanded);
    manual = (Adw.SwitchRow) row (no_network, "Use a Different Address"); manual.active = true;
    address = (Adw.EntryRow) row (no_network, "Computer address");
    assert (address.grab_focus ()); address.text = addresses[1];
    ((Adw.ActionRow) row (no_network, "Pair Device…")).activated (); yield delay (100);
    dialog = yield wait_pairing ();
    assert (pairing_code (dialog) != null);
    yield close_pairing (dialog);
    advanced.expanded = false;
    string token = SyncCrypto.random_secret ();
    yield library.run ((r) => {
        r.host.register_device (string.nfill (32, 'a'), "Synthetic Android",
            Checksum.compute_for_string (ChecksumType.SHA256, token));
        for (int i = 0; i < 150; i++) r.playlists.create ("Transfer fixture", "video");
    });
    yield host.refresh ();
    string endpoint = "https://127.0.0.1:" + host.port.to_string ();
    var first = yield exchange (endpoint, host.fingerprint, token, 0);
    var last = yield exchange (endpoint, host.fingerprint, token, first.get_int_member ("cursor"));
    var device = (Adw.ActionRow) row (no_network, "Synthetic Android");
    var bar = progress_bar (device);
    assert (device.subtitle == "Sending · 128 of 150 updates" && bar.visible && bar.fraction == 128.0 / 150);
    foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = scheme;
        yield delay (300);
        assert (bar.get_mapped () && button (device, "Disconnect").grab_focus ());
        yield capture (window, scheme == Adw.ColorScheme.FORCE_LIGHT ? "sync-progress-light" : "sync-progress-dark");
    }
    yield exchange (endpoint, host.fingerprint, token, last.get_int_member ("cursor"));
    yield host.refresh ();
    assert (!bar.visible && device.subtitle.has_prefix ("Last connected:"));
    assert (device.subtitle.contains ("No completed sync recorded"));
    yield exchange (endpoint, host.fingerprint, token, last.get_int_member ("cursor"), true);
    yield host.refresh ();
    assert (device.subtitle.contains ("Last sync completed:"));
    no_network.stop (); window.destroy (); yield host.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}
int main (string[] args) {
    Test.init (ref args); Gtk.init (); Adw.init (); var loop = new MainLoop (); int result = 0;
    exercise.begin ((source, response) => { try { exercise.end (response); } catch (Error e) { stderr.printf ("Sync UI fixture failed: %s\n", e.message); result = 1; } loop.quit (); });
    loop.run (); return result;
}
