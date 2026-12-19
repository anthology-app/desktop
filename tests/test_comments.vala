using Anthology;

private class CommentsProvider : Provider {
    public int comment_calls;
    public int invalidations;
    public bool fail;
    public bool empty;
    public bool delay_next;
    public bool cancelled;
    public bool repeat_cursor;
    public string? last_cursor;

    public override void invalidate_browsing (string mode, string operation, string value) {
        assert (mode == "video" && operation == "comments"); invalidations++;
    }

    public override async Json.Object request_page (string mode, string operation, string value,
                                                   Json.Object? options = null, Cancellable? cancel = null) throws Error {
        if (operation == "comments") assert (options.get_int_member ("limit") == 5);
        string? cursor = options != null && options.has_member ("continuation") ? options.get_string_member ("continuation") : null;
        var result = new Json.Object ();
        if (operation != "comments") {
            result.set_array_member ("items", new Json.Array ());
            result.set_null_member ("continuation"); result.set_boolean_member ("complete", true); return result;
        }
        assert (mode == "video"); comment_calls++;
        last_cursor = cursor;
        bool failed = fail, no_comments = empty;
        if (delay_next) {
            delay_next = false;
            Timeout.add (250, () => { request_page.callback (); return Source.REMOVE; }); yield;
            // Deliberately return a late result as well as observing cancellation.
            // The view must guard against providers which finish after a switch.
            cancelled = cancel != null && cancel.is_cancelled ();
        }
        if (failed) throw new HelperError.NETWORK ("Sanitized comment fixture failure");
        var comments = new Json.Array ();
        for (int i = cursor == null ? 0 : 4; !no_comments && i < (cursor == null ? 5 : 9); i++) {
            var comment = new Json.Object ();
            comment.set_string_member ("id", "fixture-%d".printf (i));
            comment.set_string_member ("author", i == 0 ? "@anthology-studio" : "@viewer-%d".printf (i));
            comment.set_string_member ("text", i == 0 ? "Top comment for " + value +
                "\nA clear explanation of the video.\nPlain <b>text</b> & Unicode 🎵.\nFourth line.\nFifth line.\nLast line." :
                "A helpful public comment about the video, number %d.".printf (i + 1));
            comment.set_string_member ("published_text", "2 days ago");
            comment.set_string_member ("like_count_text", i == 1 ? "1" : "42");
            comment.set_boolean_member ("pinned", i == 0);
            comment.set_boolean_member ("channel_owner", i == 0); comments.add_object_element (comment);
        }
        result.set_array_member ("comments", comments);
        if (no_comments || (cursor != null && !repeat_cursor)) result.set_null_member ("continuation");
        else result.set_string_member ("continuation", "fixture-more");
        result.set_boolean_member ("complete", no_comments || (cursor != null && !repeat_cursor));
        return result;
    }

    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        var options = new Json.Object (); options.set_int_member ("limit", 5);
        return yield request_page (mode, operation, value, options, cancel);
    }
}

private async void delay (uint milliseconds = 350) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private Gtk.Widget? find_css (Gtk.Widget widget, string css) {
    if (widget.has_css_class (css)) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_css (child, css); if (found != null) return found;
    }
    return null;
}

private Gtk.Button? find_button (Gtk.Widget widget, string label) {
    if (widget is Gtk.Button && ((Gtk.Button) widget).label == label) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_button (child, label); if (found != null) return found;
    }
    return null;
}

private bool has_text (Gtk.Widget widget, string text) {
    if (widget is Gtk.Label && ((Gtk.Label) widget).get_text ().contains (text)) return true;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        if (has_text (child, text)) return true;
    return false;
}

private int row_count (Gtk.Widget widget) {
    assert (!(widget is Gtk.Image) && !(widget is Artwork));
    int count = widget.has_css_class ("watch-comment") ? 1 : 0;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) count += row_count (child);
    return count;
}

private async void capture (Gtk.Widget widget, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
    if (directory == null) return;
    yield delay ();
    var paintable = new Gtk.WidgetPaintable (widget);
    var snapshot = new Gtk.Snapshot ();
    paintable.snapshot (snapshot, widget.get_width (), widget.get_height ());
    var node = snapshot.to_node (); assert (node != null);
    assert (widget.get_native ().get_renderer ().render_texture (node, null)
        .save_to_png (Path.build_filename (directory, name + ".png")));
}

private async void exercise () throws Error {
    ArtworkCache.network_enabled = false;
    var provider = new CommentsProvider ();
    var source = new BrowsePane ("video", provider);
    var details = new WatchDetails (source, provider, null);
    var scroll = new Gtk.ScrolledWindow (); scroll.hscrollbar_policy = Gtk.PolicyType.NEVER; scroll.child = details;
    var window = new Adw.Window (); window.resizable = false;
    window.default_width = 880; window.default_height = 760; window.content = scroll;
    var item = new MediaItem ("aaaaaaaaaaa", "video", "A video with top comments");
    item.description = "The video description appears above the top comments.";
    details.set_item (item); assert (provider.comment_calls == 0);
    window.present (); yield delay ();
    var comments = find_css (details, "watch-comments") as WatchComments;
    assert (comments != null && !details.working && provider.comment_calls == 0);
    var description = find_css (details, "video-description");
    assert (description != null);
    Graphene.Rect description_bounds, comment_bounds;
    assert (description.compute_bounds (details, out description_bounds));
    assert (comments.compute_bounds (details, out comment_bounds));
    assert (description_bounds.origin.y + description_bounds.size.height <= comment_bounds.origin.y);
    var section = comments.get_first_child () as Gtk.Expander;
    assert (section != null && !section.expanded && section.grab_focus ());
    section.activate (); yield delay ();
    assert (section.expanded && provider.comment_calls == 1);
    assert (row_count (comments) == 5 && has_text (comments, "@anthology-studio"));
    assert (has_text (comments, "Pinned · Creator · 42 likes"));
    assert (has_text (comments, "1 like"));
    assert (!has_text (comments, "Fifth line."));
    var expand = find_button (comments, "Show More"); assert (expand != null && expand.visible && expand.grab_focus ());
    expand.clicked (); yield delay ();
    assert (has_text (comments, "Fifth line.") && has_text (comments, "Plain <b>text</b> & Unicode 🎵."));
    expand.clicked (); yield delay ();
    var style = Adw.StyleManager.get_default ();
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        style.color_scheme = theme; yield delay ();
        assert (style.dark == (theme == Adw.ColorScheme.FORCE_DARK));
        yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "top-comments-light" : "top-comments-dark");
    }
    window.set_default_size (360, 760); yield delay ();
    assert (window.get_width () == 360 && comments.get_width () <= 360 && row_count (comments) == 5);
    yield capture (window, "top-comments-narrow-dark");
    assert (provider.comment_calls == 1);
    item.description = "Updated description for the same video."; details.set_item (item); yield delay ();
    assert (provider.comment_calls == 1);
    section.expanded = false; section.expanded = true; yield delay ();
    assert (provider.comment_calls == 1 && row_count (comments) == 5);

    var more = find_button (comments, "Load More");
    assert (more != null && more.visible && more.grab_focus ());
    scroll.vadjustment.value = scroll.vadjustment.upper - scroll.vadjustment.page_size; yield delay ();
    yield capture (window, "top-comments-load-more");
    provider.fail = true; provider.delay_next = true;
    more.clicked (); more.clicked ();
    assert (comments.working && !more.sensitive && provider.comment_calls == 2);
    yield delay ();
    assert (row_count (comments) == 5 && has_text (comments, "Could not load more comments"));
    var retry = find_button (comments, "Try Again");
    assert (retry.visible && !more.visible && provider.last_cursor == "fixture-more");
    provider.fail = false; retry.clicked (); yield delay ();
    assert (provider.last_cursor == "fixture-more" && row_count (comments) == 9);
    assert (!retry.visible && !more.visible && provider.invalidations == 1);
    assert (has_text (comments, "Top comment for aaaaaaaaaaa") && has_text (comments, "number 9."));

    provider.repeat_cursor = true;
    details.set_item (new MediaItem ("jjjjjjjjjjj", "video", "Repeated comment cursor"));
    assert (!section.expanded && provider.comment_calls == 3);
    section.expanded = true; yield delay ();
    assert (more.visible && row_count (comments) == 5);
    more.clicked (); yield delay ();
    assert (!more.visible && row_count (comments) == 9);
    provider.repeat_cursor = false;

    provider.empty = true;
    details.set_item (new MediaItem ("bbbbbbbbbbb", "video", "Empty comments"));
    section.expanded = true; yield delay ();
    assert (row_count (comments) == 0 && has_text (comments, "No comments"));
    provider.empty = false; provider.fail = true;
    details.set_item (new MediaItem ("ccccccccccc", "video", "Unavailable comments"));
    section.expanded = true; yield delay ();
    assert (row_count (comments) == 0 && has_text (comments, "Could not load comments"));
    assert (retry.visible && retry.grab_focus ());
    provider.fail = false; retry.clicked (); yield delay ();
    assert (!retry.visible && row_count (comments) == 5 && provider.invalidations == 2);

    provider.delay_next = true;
    details.set_item (new MediaItem ("ddddddddddd", "video", "Old video"));
    section.expanded = true;
    assert (comments.working && row_count (comments) == 0);
    details.set_item (new MediaItem ("eeeeeeeeeee", "video", "Current video"));
    assert (!section.expanded && !comments.working);
    section.expanded = true; yield delay ();
    assert (provider.cancelled && !comments.working && row_count (comments) == 5);
    assert (has_text (comments, "Top comment for eeeeeeeeeee") && !has_text (comments, "Top comment for ddddddddddd"));

    provider.delay_next = true; more.clicked ();
    assert (comments.working && row_count (comments) == 5);
    window.content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); yield delay ();
    assert (!comments.working && provider.cancelled && row_count (comments) == 5);
    int calls = provider.comment_calls;
    window.content = scroll; yield delay ();
    assert (provider.comment_calls == calls && more.visible);
    more.clicked (); yield delay ();
    assert (row_count (comments) == 9 && !more.visible);

    details.set_item (new MediaItem ("kkkkkkkkkkk", "video", "Previous comment pages"));
    section.expanded = true; yield delay ();
    provider.delay_next = true; more.clicked ();
    details.set_item (new MediaItem ("lllllllllll", "video", "New comment pages"));
    section.expanded = true; yield delay ();
    assert (provider.cancelled && row_count (comments) == 5);
    assert (has_text (comments, "Top comment for lllllllllll") && !has_text (comments, "number 9."));

    provider.delay_next = true;
    details.set_item (new MediaItem ("fffffffffff", "video", "Hidden video"));
    section.expanded = true;
    window.content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); yield delay ();
    assert (!comments.working && provider.cancelled);
    calls = provider.comment_calls;
    window.content = scroll; yield delay ();
    assert (provider.comment_calls == calls + 1 && row_count (comments) == 5);
    calls = provider.comment_calls;
    var live = new MediaItem ("ggggggggggg", "live", "Live video"); live.live = true;
    details.set_item (live); yield delay ();
    assert (!comments.visible && provider.comment_calls == calls);
    details.set_item (null); assert (!comments.visible && row_count (comments) == 0);

    var music_source = new BrowsePane ("music", provider);
    var music = new WatchDetails (music_source, provider, null);
    music.set_item (new MediaItem ("hhhhhhhhhhh", "song", "A song"));
    window.content = music; yield delay ();
    assert (!find_css (music, "watch-comments").visible && provider.comment_calls == calls);
    music.stop (); music_source.cancel ();
    window.content = scroll; provider.delay_next = true;
    details.set_item (new MediaItem ("iiiiiiiiiii", "video", "Closing video"));
    section.expanded = true;
    assert (comments.working); details.stop (); yield delay ();
    assert (!comments.working && provider.cancelled && row_count (comments) == 0);
    source.cancel (); window.destroy ();
}

int main (string[] args) {
    Adw.init (); Gtk.Settings.get_default ().gtk_enable_animations = false;
    var css = new Gtk.CssProvider (); css.load_from_resource ("/com/vysp3r/Anthology/style.css");
    Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
    var loop = new MainLoop (); int result = 0;
    exercise.begin ((source, response) => {
        try { exercise.end (response); }
        catch (Error e) { stderr.printf ("Comment fixture failed (code=%d).\n", e.code); result = 1; }
        loop.quit ();
    });
    loop.run (); return result;
}
