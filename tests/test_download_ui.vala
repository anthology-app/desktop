using Anthology;

[CCode (cname = "anthology_test_folder_launches")]
private extern int folder_launches ();

private class UiDownloads : DownloadRunner {
    public bool hold;
    public bool deny;
    public bool missing_dependency;
    public Bytes? covered_song;
    public void send_progress (int64 bytes) {
        var event = new Json.Object ();
        event.set_int_member ("downloaded_bytes", bytes); event.set_int_member ("total_bytes", 1000);
        progress (event);
    }
    public override async string run (Storage.Job job, string identity, string directory, Cancellable cancel) throws Error {
        while (hold) { cancel.set_error_if_cancelled (); yield delay (); }
        if (missing_dependency) throw new HelperError.MISSING_DEPENDENCY ("Synthetic dependency failure");
        if (deny) throw new IOError.PERMISSION_DENIED ("Private fixture path");
        if (identity == "aaaaaaaaaaa" && covered_song != null) {
            string audio = Path.build_filename (directory, "media.m4a");
            FileUtils.set_data (audio, covered_song.get_data ());
            return audio;
        }
        string output = Path.build_filename (directory, "media.webm");
        FileUtils.set_contents (output, "fixture"); return output;
    }
}

private async void delay () { Timeout.add (10, () => { delay.callback (); return Source.REMOVE; }); yield; }
private async void capture (Gtk.Widget window, string name) {
    string? directory = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS");
    if (directory == null) return;
    var paintable = new Gtk.WidgetPaintable (window);
    for (int frame = 0; frame < 50; frame++) {
        window.queue_draw ();
        yield delay ();
        var snapshot = new Gtk.Snapshot ();
        paintable.snapshot (snapshot, window.get_width (), window.get_height ());
        var node = snapshot.to_node ();
        if (node == null) continue;
        assert (window.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (directory, name + ".png")));
        return;
    }
    assert_not_reached ();
}
private async void wait_idle (DownloadManager manager) { while (manager.working) yield delay (); }
private bool label_present (Gtk.Widget widget, string text) {
    if (widget is Gtk.Label && ((Gtk.Label) widget).label == text) return true;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ())
        if (label_present (child, text)) return true;
    return false;
}
private DownloadItem? download_item (Gtk.Widget widget, string title) {
    if (widget is DownloadItem && label_present (widget, title)) return widget as DownloadItem;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = download_item (child, title); if (found != null) return found;
    }
    return null;
}
private Gtk.Widget? widget_type (Gtk.Widget widget, Type type) {
    if (widget.get_type ().is_a (type)) return widget;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = widget_type (child, type); if (found != null) return found;
    }
    return null;
}
private Gtk.Button? button_with_tooltip (Gtk.Widget widget, string title) {
    if (widget is Gtk.Button && widget.tooltip_text == title && widget.visible) return widget as Gtk.Button;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = button_with_tooltip (child, title); if (found != null) return found;
    }
    return null;
}
private Adw.SwitchRow? switch_with_title (Gtk.Widget widget, string title) {
    if (widget is Adw.SwitchRow && ((Adw.SwitchRow) widget).title == title) return widget as Adw.SwitchRow;
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = switch_with_title (child, title); if (found != null) return found;
    }
    return null;
}

private async void check_folder_after_cancelled_move () throws Error {
    string root = DirUtils.make_tmp ("anthology-download-folder-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    string old_folder = Path.build_filename (root, "before");
    string new_folder = Path.build_filename (root, "after");
    assert (DirUtils.create (old_folder, 0700) == 0 && DirUtils.create (new_folder, 0700) == 0);
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => { r.state.set_setting ("download_video_directory", old_folder); });
    var manager = new DownloadManager (library, new UiDownloads ());
    yield manager.start (); yield wait_idle (manager);
    yield manager.add (new MediaItem ("aaaaaaaaaaa", "video", "Folder fixture"), "video", "video", 720, manager.directory);
    yield wait_idle (manager);
    string id = manager.rows[0].job.id;

    var cancel = new Cancellable ();
    manager.operation_progress.connect ((operation, completed) => {
        if (operation == "move" && completed == 1) cancel.cancel ();
    });
    try { yield manager.change_destination ("video", new_folder, cancel); assert_not_reached (); }
    catch (IOError.CANCELLED expected) {}
    yield wait_idle (manager);
    var row = manager.row (id);
    assert (row.job.state == "completed" && row.job.destination == old_folder);
    var item = new DownloadItem (row);
    string? opened = null;
    item.open_folder.connect ((folder) => { opened = folder; });
    assert (item.activate_action_variant ("download.open", null) && opened == new_folder);

    yield manager.close ();
    yield library.run_read ((r) => {
        var file = r.downloads.file (row.job.file_id);
        assert (Path.get_dirname (file.path) == opened && FileUtils.unlink (file.path) == 0);
    });
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (old_folder); DirUtils.remove (new_folder); DirUtils.remove (root);
}

private async void exercise (Adw.Application app) throws Error {
    yield check_folder_after_cancelled_move ();
    ArtworkCache.network_enabled = false;
    string folder = DirUtils.make_tmp ("anthology-download-ui-XXXXXX");
    var selection = Storage.FileSafety.local_file (folder);
    var lookup = new Cancellable ();
    assert ((yield Storage.FileSafety.path_async (selection, lookup)) == folder);
    selection.set_data ("cancel-during-lookup", lookup);
    try { yield Storage.FileSafety.path_async (selection, lookup); assert_not_reached (); }
    catch (IOError.CANCELLED expected) {}
    string path = Path.build_filename (folder, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var runner = new UiDownloads ();
    if (Environment.find_program_in_path ("ffmpeg") != null) {
        string audio = Path.build_filename (folder, "covered.m4a");
        var encoder = new Subprocess.newv ({"ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=duration=0.3",
            "-f", "lavfi", "-i", "color=c=green:s=32x32:d=0.1", "-c:a", "aac", "-c:v", "mjpeg", "-threads:v", "1",
            "-frames:v", "1", "-disposition:v", "attached_pic", audio}, SubprocessFlags.NONE);
        yield encoder.wait_check_async ();
        uint8[] bytes; FileUtils.get_data (audio, out bytes);
        runner.covered_song = new Bytes (bytes);
        FileUtils.unlink (audio);
    }
    var manager = new DownloadManager (library, runner);
    yield manager.start (); yield wait_idle (manager);
    yield manager.add (new MediaItem ("aaaaaaaaaaa", "song", "Completed fixture"), "music", "audio", 0, folder);
    yield wait_idle (manager);
    string completed_job = manager.rows[0].job.id;
    runner.hold = true;
    yield manager.add (new MediaItem ("bbbbbbbbbbb", "song", "Running fixture"), "music", "audio", 0, folder);
    for (int attempt = 0; attempt < 200; attempt++) {
        bool active = false;
        foreach (var record in manager.rows) if (record.title == "Running fixture" && record.job.state == "running") active = true;
        if (active) break;
        yield delay ();
    }
    var pane = new DownloadPane (manager);
    var window = new Adw.ApplicationWindow (app); window.resizable = false;
    window.set_default_size (720, 640); window.content = pane; window.present ();
    for (int attempt = 0; attempt < 20; attempt++) yield delay ();
    var completed = download_item (pane, "Completed fixture");
    var running = download_item (pane, "Running fixture");
    assert (completed != null && running != null);
    assert (completed.activate_action_variant ("download.open", null));
    for (int i = 0; i < 200 && folder_launches () == 0; i++) yield delay ();
    assert (folder_launches () == 1);
    if (runner.covered_song != null) {
        for (int i = 0; i < 200 && completed.thumbnail.texture == null; i++) yield delay ();
        assert (completed.thumbnail.texture != null && !running.thumbnail.visible);
    }
    var play = button_with_tooltip (completed, "Play Downloaded Media"); assert (play != null);
    assert (button_with_tooltip (running, "Play Downloaded Media") == null);
    int plays = 0;
    pane.play_requested.connect ((item, mode, job) => {
        assert (item.id == "aaaaaaaaaaa" && mode == "music" && job == completed_job);
        plays++;
    });
    var list = completed.get_ancestor (typeof (Gtk.ListView));
    Gtk.Widget wrapper = completed;
    while (wrapper.get_parent () != list) wrapper = wrapper.get_parent ();
    assert (wrapper.grab_focus () && window.get_focus () == wrapper);
    bool opened = false;
    var controllers = list.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var keys = controllers.get_item (i) as Gtk.EventControllerKey;
        if (keys != null && keys.key_pressed (Gdk.Key.F10, 0, Gdk.ModifierType.SHIFT_MASK)) opened = true;
    }
    assert (opened); yield delay ();
    assert (completed.options.popover.visible && label_present (completed.options.popover, "Play Downloaded Media"));
    assert (label_present (completed.options.popover, "Open Download Folder"));
    assert (!label_present (completed.options.popover, "Cancel Download")); completed.options.popdown ();
    assert (running.get_data<ContextMenu> ("context-menu").popup ()); yield delay ();
    assert (label_present (running.options.popover, "Cancel Download") && !label_present (running.options.popover, "Play Downloaded Media"));
    running.options.popdown ();
    assert (completed.activate_action_variant ("download.cancel", null)); yield delay ();
    assert (button_with_tooltip (completed, "Play Downloaded Media") == play);
    assert (completed.activate_action_variant ("download.play", null));
    for (int attempt = 0; attempt < 200 && plays == 0; attempt++) yield delay ();
    assert (plays == 1);
    var open = button_with_tooltip (completed, "Open Download Folder"); assert (open != null);
    open.grab_focus (); yield delay (); var focused = window.get_focus ();
    assert (focused != null && (focused == open || focused.is_ancestor (open)));
    var bar = widget_type (running, typeof (Gtk.ProgressBar)) as Gtk.ProgressBar; assert (bar != null);
    for (int64 bytes = 1; bytes <= 500; bytes++) runner.send_progress (bytes);
    for (int attempt = 0; attempt < 200 && bar.fraction < 0.5; attempt++) yield delay ();
    assert (bar.fraction == 0.5);
    assert (download_item (pane, "Completed fixture") == completed && download_item (pane, "Running fixture") == running);
    assert (window.get_focus () == focused && widget_type (running, typeof (Gtk.ProgressBar)) == bar);
    foreach (int width in new int[] {720, 360}) {
        window.set_default_size (width, 640);
        pane.compact = width == 360;
        for (int frame = 0; frame < 100 && window.get_width () != width; frame++) yield delay ();
        assert (window.get_width () == width);
        foreach (var scheme in new Adw.ColorScheme[] {Adw.ColorScheme.FORCE_LIGHT, Adw.ColorScheme.FORCE_DARK}) {
            Adw.StyleManager.get_default ().color_scheme = scheme;
            for (int frame = 0; frame < 5; frame++) yield delay ();
            assert (completed.get_width () <= window.get_width () && running.get_width () <= window.get_width ());
            assert ((button_with_tooltip (completed, "Open Download Folder") != null) == (width > 360));
            assert ((button_with_tooltip (completed, "Remove Download") != null) == (width > 360));
            assert (button_with_tooltip (completed, "Play Downloaded Media") == play);
            yield capture (window, "downloads-%d-%s".printf (width, scheme == Adw.ColorScheme.FORCE_LIGHT ? "light" : "dark"));
        }
    }
    window.set_default_size (720, 640);
    pane.compact = false;
    assert (open.grab_focus ());
    focused = window.get_focus ();
    // A structural refresh and completion preserve every unrelated row and focus.
    manager.refresh (); yield delay ();
    assert (download_item (pane, "Completed fixture") == completed && window.get_focus () == focused);
    runner.hold = false; yield wait_idle (manager); yield delay ();
    assert (download_item (pane, "Running fixture") == running && !bar.visible && window.get_focus () == focused);
    assert (running.get_data<ContextMenu> ("context-menu").popup ()); yield delay ();
    assert (label_present (running.options.popover, "Play Downloaded Media") && !label_present (running.options.popover, "Cancel Download"));
    running.options.popdown ();
    yield delay ();
    assert (open.grab_focus ());
    focused = window.get_focus ();
    assert (focused == open || (focused != null && focused.is_ancestor (open)));

    runner.deny = true;
    yield manager.add (new MediaItem ("ddddddddddd", "song", "Failed fixture"), "music", "audio", 0, folder);
    yield wait_idle (manager); yield delay ();
    var failed = download_item (pane, "Failed fixture"); assert (failed != null);
    assert (label_present (failed, "Audio · Cannot write to the download folder. Check permissions or choose a different folder in Preferences."));
    assert (button_with_tooltip (failed, "Retry Download") != null);
    assert (window.get_focus () == focused);
    yield capture (window, "downloads-permission-dark");

    var filter = widget_type (pane, typeof (Gtk.DropDown)) as Gtk.DropDown;
    assert (filter != null && filter.grab_focus () && filter.model.get_n_items () == 4);
    yield library.run ((r) => {
        for (int i = 0; i < 52; i++) {
            var item = new MediaItem ("%011d".printf (i), "song", "Past download %d".printf (i));
            var media = LibraryService.save_item (r, item, "music");
            var job = r.downloads.request (media.id, "audio", 0, folder, null, true);
            r.downloads.transition (job.id, "cancelled");
        }
    });
    runner.missing_dependency = true;
    yield manager.add (new MediaItem ("eeeeeeeeeee", "video", "Dependency fixture"), "video", "video", 720, folder);
    yield wait_idle (manager); yield delay ();
    assert (download_item (pane, "Dependency fixture") == null); // Beyond the unfiltered page.
    int troubleshooting = 0;
    pane.troubleshooting_requested.connect (() => { troubleshooting++; });
    assert (label_present (pane, "Open Troubleshooting"));
    filter.selected = (uint) Storage.DownloadFilter.READY;
    for (int i = 0; i < 150 && download_item (pane, "Completed fixture") == null; i++) yield delay ();
    assert (download_item (pane, "Completed fixture") != null && download_item (pane, "Failed fixture") == null);
    filter.selected = (uint) Storage.DownloadFilter.ACTIVE;
    for (int i = 0; i < 150 && !label_present (pane, "No Downloads Match"); i++) yield delay ();
    assert (download_item (pane, "Completed fixture") == null && label_present (pane, "No Downloads Match"));
    var filtered_list = list as Gtk.ListView;
    assert (filtered_list != null);
    filter.selected = (uint) Storage.DownloadFilter.ATTENTION;
    for (int i = 0; i < 150 && filtered_list.model.get_n_items () != 50; i++) yield delay ();
    assert (filtered_list.model.get_n_items () == 50);
    var load_more = pane.get_last_child () as Gtk.Button;
    assert (load_more != null && load_more.visible);
    load_more.clicked ();
    for (int i = 0; i < 150 && filtered_list.model.get_n_items () == 50; i++) yield delay ();
    assert (filtered_list.model.get_n_items () == 54 && !load_more.visible);
    var scroll = filtered_list.get_ancestor (typeof (Gtk.ScrolledWindow)) as Gtk.ScrolledWindow;
    scroll.vadjustment.value = scroll.vadjustment.upper;
    DownloadItem? dependency = null;
    for (int i = 0; i < 150 && dependency == null; i++) {
        scroll.vadjustment.value = scroll.vadjustment.upper;
        yield delay ();
        dependency = download_item (pane, "Dependency fixture");
    }
    assert (dependency != null);
    assert (dependency.activate_action_variant ("download.troubleshoot", null) && troubleshooting == 1);

    // A search hit can be hidden by both the current filter and pagination.
    string target_id = dependency.id;
    filter.selected = (uint) Storage.DownloadFilter.READY;
    for (int i = 0; i < 150 && download_item (pane, "Completed fixture") == null; i++) yield delay ();
    int shown = 0;
    pane.show_requested.connect (() => { shown++; });
    yield pane.open_search_result (completed_job);
    assert (plays == 2 && shown == 0 && filter.selected == Storage.DownloadFilter.READY);
    assert (manager.row (target_id) == null);
    yield pane.open_search_result (target_id);
    for (int i = 0; i < 150; i++) {
        dependency = download_item (pane, "Dependency fixture");
        if (dependency != null && dependency.get_mapped () && window.get_focus () != null &&
            window.get_focus ().is_ancestor (dependency)) break;
        yield delay ();
    }
    assert (shown == 1 && filter.selected == Storage.DownloadFilter.ALL);
    assert (dependency != null && dependency.id == target_id && dependency.get_mapped ());
    assert (scroll.vadjustment.value > 0 && manager.row (target_id) != null);
    assert (window.get_focus () != null && window.get_focus ().is_ancestor (dependency));
    Graphene.Rect bounds = Graphene.Rect ();
    for (int i = 0; i < 150; i++) {
        assert (dependency.compute_bounds (scroll, out bounds));
        if (bounds.origin.y >= 0 && bounds.origin.y + bounds.size.height <= scroll.get_height () + 1) break;
        yield delay ();
    }
    assert (bounds.origin.y >= 0 && bounds.origin.y + bounds.size.height <= scroll.get_height () + 1);

    int toast_feedback = 0;
    pane.message.connect ((text, diagnostic) => {
        if (text == "Fixture download feedback" && !diagnostic) toast_feedback++;
    });
    pane.inline_feedback = false;
    manager.message ("Fixture download feedback");
    assert (toast_feedback == 1 && !label_present (pane, "Fixture download feedback"));
    pane.inline_feedback = true;

    var coordinator = new PlaybackCoordinator (library, new FakeProvider (), new FakePlayer ());
    yield coordinator.restore ();
    var preferences = new PreferencesDialog (app, coordinator, manager); preferences.present (window);
    for (int attempt = 0; attempt < 200 && preferences.working; attempt++) yield delay ();
    var hardware = switch_with_title (preferences, "Hardware Decoding"); assert (hardware != null && hardware.active);
    preferences.visible_page_name = "playback";
    for (int attempt = 0; attempt < 200 && (!hardware.get_mapped () || !hardware.is_sensitive ()); attempt++)
        yield delay ();
    assert (hardware.get_mapped () && hardware.grab_focus ());
    assert (hardware.get_accessible_role () == Gtk.AccessibleRole.SWITCH);
    assert (Gtk.test_accessible_has_relation (hardware, Gtk.AccessibleRelation.DESCRIBED_BY));
    assert (hardware.subtitle == "Use the graphics processor when available");
    hardware.activate ();
    for (int attempt = 0; attempt < 200 && (hardware.active || preferences.working); attempt++) yield delay ();
    assert (!hardware.active && !coordinator.hardware_acceleration);
    yield library.run ((r) => { assert (r.state.setting ("hardware_decoding") == "false"); });

    yield capture (window, "hardware-preferences-dark");
    preferences.visible_page_name = "general";
    for (int frame = 0; frame < 5; frame++) yield delay ();
    yield capture (window, "helper-preferences-dark");
    preferences.stop (); preferences.force_close ();
    pane.disconnect_manager (); pane.disconnect_manager (); window.destroy ();
    yield coordinator.close (); yield manager.close ();
    yield library.run ((r) => { foreach (var file in r.downloads.files ()) FileUtils.unlink (file.path); });
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (folder);
}

int main (string[] args) {
    if (Environment.get_variable ("GTK_A11Y") == "none") Environment.set_variable ("GTK_A11Y", "test", true);
    string state;
    try { state = DirUtils.make_tmp ("anthology-download-ui-data-XXXXXX"); }
    catch (Error e) { return 1; }
    Environment.set_variable ("XDG_DATA_HOME", state, true);
    Environment.set_variable ("XDG_CACHE_HOME", state, true);
    Environment.set_variable ("XDG_CONFIG_HOME", Path.build_filename (state, "config"), true);
    int status = 0;
    var app = new Adw.Application ("com.vysp3r.Anthology.DownloadUiTest", ApplicationFlags.NON_UNIQUE);
    app.activate.connect (() => {
        app.hold ();
        exercise.begin (app, (source, result) => {
            try { exercise.end (result); }
            catch (Error e) { stderr.printf ("Download UI fixture failed (code=%d).\n", e.code); status = 1; }
            app.release (); app.quit ();
        });
    });
    app.run (args);
    return status;
}
