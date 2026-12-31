using Anthology;

private Gtk.Window? shared_window;

private class UiSuggestionProvider : Provider {
    public int calls;
    public bool fail;
    public bool empty;
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        assert (operation == "search_suggestions"); calls++;
        Timeout.add (80, () => { request.callback (); return Source.REMOVE; }); yield;
        if (cancel != null) cancel.set_error_if_cancelled ();
        if (fail) throw new HelperError.NETWORK ("Suggestion fixture unavailable");
        var values = new Json.Array (); if (!empty) values.add_string_element (value + " live");
        var result = new Json.Object (); result.set_array_member ("suggestions", values); return result;
    }
}

private Gtk.Widget? descendant (Gtk.Widget root, Type type) {
    if (root.get_type ().is_a (type)) return root;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = descendant (child, type); if (found != null) return found;
    }
    return null;
}

private async void delay (uint milliseconds) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private async void wait_window (Gtk.Window window, Gtk.SearchEntry entry) {
    int64 deadline = get_monotonic_time () + 5000000;
    while ((!window.get_mapped () || !window.is_active || !entry.get_mapped () || entry.get_width () == 0) && get_monotonic_time () < deadline)
        yield delay (10);
    assert (window.get_mapped () && window.is_active && entry.get_mapped () && entry.get_width () > 0);
    entry.grab_focus ();
    while ((window.get_focus () == null || !(window.get_focus () == entry || window.get_focus ().is_ancestor (entry))) && get_monotonic_time () < deadline)
        yield delay (10);
    assert (window.get_focus () != null && (window.get_focus () == entry || window.get_focus ().is_ancestor (entry)));
}

private async void wait_popup (Gtk.Popover popup, string stage, bool visible = true) {
    int64 deadline = get_monotonic_time () + 5000000;
    while ((popup.visible != visible || popup.get_mapped () != visible) && get_monotonic_time () < deadline) yield delay (10);
    if (popup.visible != visible || popup.get_mapped () != visible) {
        var root = popup.get_root ();
        var focused = root == null ? null : root.get_focus ();
        var window = root as Gtk.Window;
        Test.message ("Popup stage=%s expected=%s visible=%s mapped=%s active=%s focus=%s", stage, visible.to_string (),
            popup.visible.to_string (), popup.get_mapped ().to_string (), (window != null && window.is_active).to_string (),
            focused == null ? "none" : focused.get_type ().name ());
    }
    assert (popup.visible == visible);
    assert (popup.get_mapped () == visible);
    // Exercise each mapped popup after its first frame, rather than opening
    // and destroying native popup surfaces in a single main-loop iteration.
    yield delay (40);
}

private async void wait_query (Gtk.ListBox list, string text, Gtk.SearchEntry entry, UiSuggestionProvider provider,
                              SearchSuggestions suggestions) {
    int64 deadline = get_monotonic_time () + 5000000;
    while (get_monotonic_time () < deadline) {
        var first = list.get_row_at_index (0);
        var label = first == null ? null : descendant (first, typeof (Gtk.Label)) as Gtk.Label;
        if (label != null && label.label == text) return;
        yield delay (10);
    }
    var row = list.get_row_at_index (0);
    var label = row == null ? null : descendant (row, typeof (Gtk.Label)) as Gtk.Label;
    var window = entry.get_root () as Gtk.Window;
    var focused = window == null ? null : window.get_focus ();
    Test.message ("Query expected=%s actual=%s entry=%s calls=%d working=%s active=%s focus=%s", text,
        label == null ? "none" : label.label, entry.text, provider.calls, suggestions.working.to_string (),
        (window != null && window.is_active).to_string (), focused == null ? "none" : focused.get_type ().name ());
    assert_not_reached ();
}

private bool contains_text (Gtk.Widget widget, string text) {
    if (widget is Gtk.Label && ((Gtk.Label) widget).label == text) return true;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        if (contains_text (child, text)) return true;
    return false;
}

private async void wait_text (Gtk.Widget widget, string text) {
    int64 deadline = get_monotonic_time () + 5000000;
    while (!contains_text (widget, text) && get_monotonic_time () < deadline) yield delay (10);
    assert (contains_text (widget, text));
}

private async void wait_request (UiSuggestionProvider provider, SearchSuggestions suggestions, Gtk.SearchEntry entry,
                                Gtk.Popover popup, int calls, string stage) {
    int64 deadline = get_monotonic_time () + 5000000;
    while ((provider.calls < calls || suggestions.working) && get_monotonic_time () < deadline) yield delay (10);
    if (provider.calls != calls || suggestions.working) {
        var window = entry.get_root () as Gtk.Window;
        var focused = window == null ? null : window.get_focus ();
        bool contains_focus = false;
        var controllers = entry.observe_controllers ();
        for (uint i = 0; i < controllers.get_n_items (); i++) {
            var controller = controllers.get_item (i) as Gtk.EventControllerFocus;
            if (controller != null) contains_focus = controller.contains_focus;
        }
        Test.message ("Live stage=%s expected=%d actual=%d working=%s active=%s focus=%s contains=%s popup=%s mapped=%s", stage,
            calls, provider.calls, suggestions.working.to_string (), (window != null && window.is_active).to_string (),
            focused == null ? "none" : focused.get_type ().name (), contains_focus.to_string (), popup.visible.to_string (),
            popup.get_mapped ().to_string ());
    }
    assert (provider.calls == calls && !suggestions.working);
}

private bool key (Gtk.Widget widget, uint keyval) {
    var controllers = widget.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var keys = controllers.get_item (i) as Gtk.EventControllerKey;
        if (keys != null && keys.key_pressed (keyval, 0, 0)) return true;
    }
    return false;
}

private async void exercise (Adw.ColorScheme scheme) throws Error {
    string directory = DirUtils.make_tmp ("anthology-search-ui-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    string recent = "Fixture recent search with a long title and a distinctive ending on the next line";
    yield library.run ((r) => { r.search.remember ("video", recent); });
    var provider = new UiSuggestionProvider ();
    var entry = new Gtk.SearchEntry ();
    var suggestions = new SearchSuggestions (entry, "video", library, provider);
    var outside = new Gtk.Button.with_label ("Outside search");
    var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 12); content.append (entry); content.append (outside);
    Adw.StyleManager.get_default ().color_scheme = scheme;
    if (shared_window == null) { shared_window = new Gtk.Window (); shared_window.default_width = 480; }
    var window = shared_window; window.child = content; window.present ();
    yield wait_window (window, entry);
    var popup = descendant (entry, typeof (Gtk.Popover)) as Gtk.Popover;
    var list = descendant (popup, typeof (Gtk.ListBox)) as Gtk.ListBox;
    yield wait_popup (popup, "initial recent searches");
    assert (popup != null && popup.visible && list != null && list.get_row_at_index (0) != null);
    var query_label = descendant (list.get_row_at_index (0), typeof (Gtk.Label)) as Gtk.Label;
    assert (query_label != null && query_label.wrap && query_label.lines == 2);
    var focused = window.get_focus ();
    assert (focused != null && !focused.is_ancestor (list)); // Showing suggestions preserves typing focus.
    assert (provider.calls == 0);
    assert (key (entry, Gdk.Key.Down));
    assert (window.get_focus ().is_ancestor (list));
    assert (key (entry, Gdk.Key.Up));
    assert (!window.get_focus ().is_ancestor (list));
    assert (key (entry, Gdk.Key.Escape) && !popup.visible);
    yield wait_popup (popup, "Escape dismissal", false);
    entry.text = "Fixture"; yield wait_popup (popup, "edit after Escape");
    string activated = "";
    suggestions.activated.connect (() => { activated = entry.text; });
    list.row_activated (list.get_row_at_index (0));
    assert (activated == recent && !popup.visible);
    assert (window.get_focus () != null && (window.get_focus () == entry || window.get_focus ().is_ancestor (entry)) && !window.get_focus ().is_ancestor (list));
    yield wait_popup (popup, "activated search dismissal", false);
    entry.text = "fixture";
    yield wait_popup (popup, "edit after activation");
    assert (popup.visible && provider.calls == 0);
    var remove = descendant (list.get_row_at_index (0), typeof (Gtk.Button)) as Gtk.Button;
    assert (remove != null && remove.width_request >= 44 && remove.height_request >= 44); remove.clicked ();
    yield wait_popup (popup, "removed last recent search", false);
    yield library.run ((r) => { assert (r.search.suggestions ("video", "").length == 0); r.state.set_setting ("live_search_suggestions", "true"); });
    // Only the final settled text reaches the optional live provider.
    entry.text = "fi"; yield delay (50); entry.text = "fix"; yield delay (50); entry.text = "fixture";
    yield wait_query (list, "fixture live", entry, provider, suggestions); yield wait_popup (popup, "live suggestions");
    assert (provider.calls == 1 && popup.visible);
    var label = descendant (list.get_row_at_index (0), typeof (Gtk.Label)) as Gtk.Label;
    assert (label != null && label.label == "fixture live");
    entry.text = "https://private.invalid/secret";
    yield delay (450);
    assert (provider.calls == 1 && !popup.visible);
    yield library.run ((r) => {
        for (int i = 0; i < Storage.SearchRepository.SUGGESTION_LIMIT; i++) r.search.remember ("video", "Full query %d".printf (i));
        r.search.remember ("video", "Stay focused");
    });
    entry.text = "Full query"; yield wait_text (list, "Full query live");
    assert (popup.visible && provider.calls == 2 && list.get_row_at_index (7) != null && list.get_row_at_index (8) == null);
    assert (contains_text (list, "Recent search") && contains_text (list, "YouTube suggestion"));
    // Optional remote failures or empty responses keep all eight local matches.
    provider.fail = true; entry.text = "Full"; yield wait_request (provider, suggestions, entry, popup, 3, "provider failure fallback");
    assert (popup.visible && list.get_row_at_index (7) != null && !contains_text (list, "YouTube suggestion"));
    provider.fail = false; provider.empty = true; entry.text = "Full q"; yield wait_request (provider, suggestions, entry, popup, 4, "empty provider fallback");
    assert (popup.visible && list.get_row_at_index (7) != null && !contains_text (list, "YouTube suggestion"));
    provider.empty = false;
    entry.text = "Stay"; yield wait_query (list, "Stay focused", entry, provider, suggestions);
    remove = descendant (list.get_row_at_index (0), typeof (Gtk.Button)) as Gtk.Button;
    assert (remove != null);
    var gate = new AsyncQueue<string> ();
    bool gate_done = false;
    library.run.begin ((r) => { gate.pop (); }, null, (o, r) => {
        try { library.run.end (r); } catch (Error e) { error ("Search focus gate failed: %s", e.message); }
        gate_done = true;
    });
    remove.clicked (); outside.grab_focus (); gate.push ("continue");
    while (!gate_done || suggestions.working) yield delay (10);
    assert (window.get_focus () == outside && !popup.visible);
    yield library.run ((r) => { assert (r.search.suggestions ("video", "Stay").length == 0); });
    yield wait_popup (popup, "final focus dismissal", false);
    suggestions.stop ();
    while (suggestions.working) yield delay (10);
    // Keep one native toplevel while switching themes. Destroying one window
    // and immediately presenting another races compositor focus restoration.
    window.child = null; yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private void run_case (Adw.ColorScheme scheme) {
    var loop = new MainLoop ();
    exercise.begin (scheme, (o, r) => {
        try { exercise.end (r); } catch (Error e) { error ("Search UI fixture failed: %s", e.message); }
        loop.quit ();
    }); loop.run ();
}

int main (string[] args) {
    Environment.set_variable ("GTK_A11Y", "none", true); Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    Test.init (ref args); Adw.init ();
    // Keep the parent surface idle while mapping the native popup. GTK
    // shares their frame clock and can report two presentation times for
    // one frame if the entry is still animating when the popup appears.
    var settings = Gtk.Settings.get_default ();
    settings.gtk_enable_animations = false;
    settings.gtk_cursor_blink = false;
    Test.add_func ("/search/suggestions-light", () => { run_case (Adw.ColorScheme.FORCE_LIGHT); });
    Test.add_func ("/search/suggestions-dark", () => { run_case (Adw.ColorScheme.FORCE_DARK); });
    int result = Test.run ();
    if (shared_window != null) shared_window.destroy ();
    return result;
}
