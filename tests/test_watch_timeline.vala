using Anthology;

private async void delay (uint ms = 20) {
    Timeout.add (ms, () => { delay.callback (); return Source.REMOVE; });
    yield;
}

private class TimelineProvider : FakeProvider {
    public int details_requests;
    public bool hold_details;
    public bool cancelled_details;
    public bool fail_details;

    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        if (operation == "media_details") {
            details_requests++;
            if (fail_details) throw new HelperError.NETWORK ("Temporary fixture failure");
            while (hold_details && !cancel.is_cancelled ()) yield delay ();
            if (cancel.is_cancelled ()) cancelled_details = true;
            var result = yield base.request (mode, operation, value, cancel);
            if (value == "ddddddddddd") result.set_array_member ("chapters", new Json.Array ());
            return result;
        }
        var resolution = yield base.request (mode, operation, value, cancel);
        if (operation == "resolve_video" && value == "aaaaaaaaaaa") {
            var chapters = new Json.Array ();
            string[] titles = {"Introduction", "Demonstration with a chapter title that wraps across multiple lines",
                "Materials", "Preparation", "Assembly", "Calibration", "Testing", "Troubleshooting",
                "Results", "Comparison", "Cleanup", "Summary"};
            for (int i = 0; i < titles.length; i++) {
                var chapter = new Json.Object ();
                chapter.set_string_member ("title", titles[i]);
                chapter.set_double_member ("start_seconds", i * 10);
                chapter.set_double_member ("end_seconds", (i + 1) * 10);
                chapters.add_object_element (chapter);
            }
            resolution.set_array_member ("chapters", chapters);
        } else if (operation == "resolve_video" && value == "bbbbbbbbbbb") {
            resolution.set_array_member ("chapters", new Json.Array ());
        }
        return resolution;
    }
}

private Gtk.Widget? find_class (Gtk.Widget widget, string css) {
    if (widget.has_css_class (css)) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_class (child, css);
        if (found != null) return found;
    }
    return null;
}

private async void capture (Gtk.Window window, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
    if (directory == null) return;
    var widget = new Gtk.WidgetPaintable (window);
    var clock = window.get_frame_clock ();
    ulong handler = clock.after_paint.connect (() => { capture.callback (); });
    window.queue_draw ();
    clock.request_phase (Gdk.FrameClockPhase.PAINT);
    yield;
    clock.disconnect (handler);
    var snapshot = new Gtk.Snapshot ();
    widget.snapshot (snapshot, window.get_width (), window.get_height ());
    var node = snapshot.to_node ();
    assert (node != null && window.get_renderer ().render_texture (node, null)
        .save_to_png (Path.build_filename (directory, name + ".png")));
}

private async void wait_done (WatchTimeline timeline) {
    for (int i = 0; i < 150 && timeline.working; i++) yield delay ();
    assert (!timeline.working);
    yield delay (60);
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-watch-timeline-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new TimelineProvider ();
    var backend = new FakePlayer ();
    var coordinator = new PlaybackCoordinator (library, provider, backend);
    yield coordinator.restore ();
    var timeline = new WatchTimeline (new PublicMedia (provider));
    timeline.set_playback (coordinator);
    var window = new Gtk.Window ();
    window.title = "Fixture watch page";
    window.resizable = false;
    window.set_default_size (480, 490);
    window.child = timeline;
    window.map.connect (() => timeline.set_watch_mapped (true));
    window.unmap.connect (() => timeline.set_watch_mapped (false));
    window.present ();
    var first = new MediaItem ("aaaaaaaaaaa", "video", "Fixture video");
    yield coordinator.add (first, "video", true);
    timeline.set_item (first);
    yield wait_done (timeline);
    var chapters = (Gtk.Expander) timeline.get_first_child ();
    assert (chapters.get_mapped () && chapters.get_next_sibling () == null);
    chapters.expanded = true;
    var chapter_list = (Gtk.ListView) find_class (chapters, "chapter-timestamps");
    assert (chapter_list != null && chapter_list.model.get_n_items () == 12);
    assert (chapter_list.orientation == Gtk.Orientation.HORIZONTAL);
    var scroll = (Gtk.ScrolledWindow) chapter_list.get_parent ();
    var bar = scroll.get_next_sibling () as Gtk.Scrollbar;
    assert (bar != null);
    for (int i = 0; i < 150 && (!bar.get_mapped () || bar.get_height () <= 0); i++) yield delay ();
    assert (chapter_list.get_mapped () && bar.get_mapped () && bar.get_width () > 0 && bar.get_height () > 0);
    Graphene.Rect list_bounds, bar_bounds;
    assert (bar.compute_bounds (scroll, out bar_bounds));
    assert (chapter_list.compute_bounds (scroll, out list_bounds));
    assert (bar_bounds.origin.y >= list_bounds.origin.y + list_bounds.size.height);
    assert (scroll.hadjustment.upper > scroll.hadjustment.page_size);
    assert (scroll.vadjustment.upper <= scroll.vadjustment.page_size);
    assert (provider.details_requests == 0);
    assert (chapter_list.grab_focus ());
    chapter_list.activate (1);
    assert (backend.position == 10);
    foreach (var theme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
        Adw.StyleManager.get_default ().color_scheme = theme;
        yield delay (80);
        yield capture (window, theme == Adw.ColorScheme.FORCE_LIGHT ? "watch-chapters-light" : "watch-chapters-dark");
    }
    chapter_list.scroll_to (11, Gtk.ListScrollFlags.FOCUS, null);
    for (int i = 0; i < 150 && scroll.hadjustment.value <= 0; i++) yield delay ();
    assert (scroll.hadjustment.value > 0 && window.get_focus ().is_ancestor (chapter_list));
    chapter_list.activate (11);
    assert (backend.position == 110);

    var empty = new MediaItem ("bbbbbbbbbbb", "video", "Video with no chapters");
    yield coordinator.add (empty, "video", true);
    timeline.set_item (empty);
    yield wait_done (timeline);
    assert (!timeline.visible && !chapters.expanded && chapter_list.model.get_n_items () == 0);
    assert (provider.details_requests == 0);

    var fallback = new MediaItem ("ccccccccccc", "video", "Video without playback chapter metadata");
    provider.hold_details = true;
    yield coordinator.add (fallback, "video", true);
    timeline.set_item (fallback);
    assert (provider.details_requests == 1 && timeline.working && !timeline.visible);
    window.hide ();
    yield wait_done (timeline);
    assert (provider.cancelled_details && !timeline.visible);
    provider.hold_details = false;
    window.present ();
    yield wait_done (timeline);
    assert (provider.details_requests == 2 && chapters.get_mapped () && !chapters.expanded);
    assert (chapter_list.model.get_n_items () == 1);
    chapters.expanded = true;
    for (int i = 0; i < 150 && (!chapter_list.get_mapped () || bar.visible); i++) yield delay ();
    assert (chapter_list.get_mapped () && !bar.visible);

    var empty_fallback = new MediaItem ("ddddddddddd", "video", "Video with no public chapters");
    yield coordinator.add (empty_fallback, "video", true);
    timeline.set_item (empty_fallback);
    yield wait_done (timeline);
    assert (provider.details_requests == 3 && !timeline.visible && chapter_list.model.get_n_items () == 0);
    window.hide ();
    yield wait_done (timeline);
    window.present ();
    yield wait_done (timeline);
    assert (provider.details_requests == 3 && !timeline.visible);

    var retry = new MediaItem ("eeeeeeeeeee", "video", "Video with temporarily unavailable chapters");
    provider.fail_details = true;
    yield coordinator.add (retry, "video", true);
    timeline.set_item (retry);
    yield wait_done (timeline);
    assert (provider.details_requests == 4 && !timeline.visible);
    provider.fail_details = false;
    window.hide ();
    yield wait_done (timeline);
    window.present ();
    yield wait_done (timeline);
    assert (provider.details_requests == 5 && timeline.visible && chapter_list.model.get_n_items () == 1);

    timeline.stop ();
    window.destroy ();
    yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    Environment.set_variable ("GTK_A11Y", "none", true);
    Test.init (ref args);
    Adw.init ();
    var css = new Gtk.CssProvider ();
    css.load_from_resource ("/com/vysp3r/Anthology/style.css");
    Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
    Test.add_func ("/watch/available-chapters", () => {
        var loop = new MainLoop ();
        exercise.begin ((source, result) => {
            try { exercise.end (result); } catch (Error e) { error ("Timeline fixture: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    return Test.run ();
}
