using Anthology;

[DBus (name = "org.kde.StatusNotifierWatcher")]
class FakeWatcher : Object {
    public bool is_status_notifier_host_registered { get; set; default = true; }
    public string[] registered_status_notifier_items { get; set; default = {}; }
    public int protocol_version { get { return 0; } }
    [DBus (visible = false)] public int registrations;
    public void register_status_notifier_item (string service) throws DBusError, IOError {
        registrations++;
        registered_status_notifier_items = {service + "/StatusNotifierItem"};
        status_notifier_item_registered (service + "/StatusNotifierItem");
    }
    public signal void status_notifier_item_registered (string item);
    public signal void status_notifier_host_registered ();
    public signal void status_notifier_host_unregistered ();
}

private class FixtureArtwork : ArtworkTransport {
    public int calls;

    public override async ArtworkResponse fetch (string uri, string? etag, string? modified, Cancellable cancel) throws Error {
        calls++;
        var image = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 16, 9);
        image.fill (0x3584e4ff);
        uint8[] data;
        image.save_to_buffer (out data, "png");
        var response = new ArtworkResponse ();
        response.bytes = new Bytes (data);
        return response;
    }
}

private class DownloadPlayer : FakePlayer {
    public string? local_path;
    public override async void prepare_network (Json.Object? resolution, Cancellable? cancel = null) throws Error {
        yield delay (100);
        if (cancel != null) cancel.set_error_if_cancelled ();
    }
    public override void load_local (string path, bool paused = false) throws Error {
        local_path = path;
        load (new Json.Object (), paused);
    }
}

private async void delay (uint ms = 20) {
    Timeout.add (ms, () => { delay.callback (); return Source.REMOVE; }); yield;
}
private async Variant call (DBusConnection bus, string path, string iface, string method, Variant? args = null) throws Error {
    return yield bus.call (bus.get_unique_name (), path, iface, method, args, null, DBusCallFlags.NONE, 2000);
}
private async Variant properties (DBusConnection bus) throws Error {
    var result = yield call (bus, DesktopIntegration.MPRIS_PATH, "org.freedesktop.DBus.Properties", "GetAll",
                            new Variant ("(s)", "org.mpris.MediaPlayer2.Player"));
    return result.get_child_value (0);
}
private async void command (DBusConnection bus, string method, Variant? args = null) throws Error {
    yield call (bus, DesktopIntegration.MPRIS_PATH, "org.mpris.MediaPlayer2.Player", method, args);
}
private async void wait_tray (DesktopIntegration desktop, bool available) {
    for (int i = 0; i < 150 && desktop.tray_available != available; i++) yield delay ();
    assert (desktop.tray_available == available);
}

private async string? artwork_uri (DBusConnection bus) throws Error {
    return (yield properties (bus)).lookup_value ("Metadata", null).lookup_value ("mpris:artUrl", null)?.dup_string ();
}

private async File wait_artwork (DBusConnection bus) throws Error {
    for (int i = 0; i < 100; i++) {
        string? uri = yield artwork_uri (bus);
        if (uri != null) {
            assert (uri.has_prefix ("file:///"));
            var file = File.new_for_uri (uri);
            assert (file.is_native () && file.query_exists ());
            var image = new Gdk.Pixbuf.from_file (file.get_path ());
            assert (image.width > 0 && image.height > 0 && image.width <= 512 && image.height <= 512);
            assert (((double) image.width / image.height - 16.0 / 9.0).abs () < 0.01);
            return file;
        }
        yield delay ();
    }
    throw new IOError.TIMED_OUT ("Local desktop artwork not published");
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-desktop-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var backend = new FakePlayer ();
    var provider = new FakeProvider ();
    var c = new PlaybackCoordinator (library, provider, backend);
    yield c.restore ();
    var bus = yield Bus.get (BusType.SESSION);
    var desktop = new DesktopIntegration (library, c, bus);
    yield desktop.restore ();
    assert (!desktop.close_to_tray && !desktop.should_hide ());
    yield desktop.save_close_to_tray (true);
    assert (desktop.close_to_tray && !desktop.should_hide ());
    var host = new FakeWatcher ();
    uint host_object = bus.register_object<FakeWatcher> ("/StatusNotifierWatcher", host);
    uint owner = Bus.own_name_on_connection (bus, "org.kde.StatusNotifierWatcher", BusNameOwnerFlags.NONE, null, null);
    yield wait_tray (desktop, true);
    assert (desktop.should_hide () && host.registrations == 1);
    int restored = 0;
    desktop.tray_changed.connect ((available) => { if (!available) restored++; });
    host.is_status_notifier_host_registered = false;
    host.status_notifier_host_unregistered ();
    yield wait_tray (desktop, false);
    assert (!desktop.should_hide () && restored == 1);
    host.is_status_notifier_host_registered = true;
    host.status_notifier_host_registered ();
    yield wait_tray (desktop, true);
    Bus.unown_name (owner);
    yield wait_tray (desktop, false);
    owner = Bus.own_name_on_connection (bus, "org.kde.StatusNotifierWatcher", BusNameOwnerFlags.NONE, null, null);
    yield wait_tray (desktop, true);
    assert (host.registrations == 2);

    bool shown = false, quitting = false;
    desktop.show_requested.connect (() => { shown = true; });
    desktop.quit_requested.connect (() => { quitting = true; });
    yield call (bus, "/StatusNotifierItem", "org.kde.StatusNotifierItem", "Activate", new Variant ("(ii)", 0, 0));
    assert (shown); shown = false;
    var tray_properties = yield call (bus, "/StatusNotifierItem", "org.freedesktop.DBus.Properties", "GetAll",
                                     new Variant ("(s)", "org.kde.StatusNotifierItem"));
    var pixmaps = tray_properties.get_child_value (0).lookup_value ("IconPixmap", null);
    assert (pixmaps.get_type_string () == "a(iiay)" && pixmaps.n_children () == 1);
    assert (pixmaps.get_child_value (0).get_child_value (2).n_children () == 4096);
    var layout = yield call (bus, "/MenuBar", "com.canonical.dbusmenu", "GetLayout", new Variant ("(ii^as)", 0, -1, new string[] {}));
    assert (layout.get_type_string () == "(u(ia{sv}av))");
    var children = layout.get_child_value (1).get_child_value (2);
    assert (children.n_children () == 3);
    assert (children.get_child_value (1).get_variant ().get_child_value (1).lookup_value ("label", null).get_string () == "Play or Pause");
    var ids = new VariantBuilder (new VariantType ("ai"));
    for (int i = 1; i <= 3; i++) ids.add ("i", i);
    var group = yield call (bus, "/MenuBar", "com.canonical.dbusmenu", "GetGroupProperties", new Variant ("(@ai^as)", ids.end (), new string[] {}));
    assert (group.get_type_string () == "(a(ia{sv}))");
    yield call (bus, "/MenuBar", "com.canonical.dbusmenu", "Event", new Variant ("(isvu)", 1, "clicked", new Variant.int32 (0), 0));
    assert (shown);
    yield call (bus, "/MenuBar", "com.canonical.dbusmenu", "Event", new Variant ("(isvu)", 3, "clicked", new Variant.int32 (0), 0));
    assert (quitting);

    var initial = yield properties (bus);
    assert (initial.lookup_value ("PlaybackStatus", null).get_string () == "Stopped");
    assert (!initial.lookup_value ("CanPlay", null).get_boolean ());
    var first = new MediaItem ("aaaaaaaaaaa", "video", "Fixture media");
    first.byline = "Fixture artist"; first.duration = 120;
    string cover = "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg";
    first.artwork_uri = cover;
    var artwork = new FixtureArtwork ();
    ArtworkCache.transport = artwork;
    yield ArtworkCache.configure (1);
    yield c.add (first, "video", true);
    yield c.options ("video", true, "off");
    assert (!(yield properties (bus)).lookup_value ("CanGoNext", null).get_boolean ());
    yield command (bus, "Next");
    assert (c.loaded && !backend.stopped && backend.loads == 1);
    yield c.options ("video", false, "off");
    yield c.add (first, "video");
    var playing = yield properties (bus);
    assert (playing.lookup_value ("PlaybackStatus", null).get_string () == "Playing");
    var metadata = playing.lookup_value ("Metadata", null);
    assert (metadata.lookup_value ("xesam:title", null).get_string () == "Fixture media");
    assert (metadata.lookup_value ("mpris:length", null).get_int64 () == 120000000);
    // Without a window or any UI artwork request, MPRIS loads the current cover.
    var snapshot = yield wait_artwork (bus);
    assert (artwork.calls == 1);
    yield ArtworkCache.load ("https://i.ytimg.com/vi/bbbbbbbbbbb/hqdefault.jpg");
    yield ArtworkCache.prune ();
    string original = Checksum.compute_for_string (ChecksumType.SHA256, cover) + ".image";
    assert (!FileUtils.test (Path.build_filename (ArtworkCache.directory (), original), FileTest.EXISTS));
    assert (snapshot.query_exists () && (yield artwork_uri (bus)) == snapshot.get_uri () && artwork.calls == 2);
    yield ArtworkCache.configure (0);
    assert ((yield artwork_uri (bus)) == null && !snapshot.query_exists ());
    yield ArtworkCache.clear ();
    yield ArtworkCache.configure (1);
    yield ArtworkCache.load (cover);
    snapshot = yield wait_artwork (bus);
    yield ArtworkCache.clear ();
    assert ((yield artwork_uri (bus)) == null && !snapshot.query_exists ());
    yield ArtworkCache.load (cover);
    snapshot = yield wait_artwork (bus);
    string track_path = metadata.lookup_value ("mpris:trackid", null).get_string ();
    bool sought = false;
    uint subscription = bus.signal_subscribe (null, "org.mpris.MediaPlayer2.Player", "Seeked", DesktopIntegration.MPRIS_PATH,
        null, DBusSignalFlags.NONE, () => { sought = true; });
    yield command (bus, "SetPosition", new Variant ("(ox)", "/stale", (int64) 17000000));
    assert (backend.position == 0);
    yield command (bus, "SetPosition", new Variant ("(ox)", track_path, (int64) 17000000));
    yield delay ();
    assert (backend.position == 17 && sought);
    yield command (bus, "Seek", new Variant ("(x)", (int64) (-20000000)));
    assert (backend.position == 0);
    yield command (bus, "Pause"); yield command (bus, "Pause");
    assert (backend.paused);
    backend.defer_load = true;
    yield command (bus, "Next");
    backend.loaded ();
    assert (backend.paused && c.video.index () == 1);
    backend.defer_load = false;
    var duplicate = yield properties (bus);
    assert (duplicate.lookup_value ("Metadata", null).lookup_value ("mpris:trackid", null).get_string () != track_path);
    yield command (bus, "Play"); yield command (bus, "Play");
    assert (!backend.paused);
    yield call (bus, DesktopIntegration.MPRIS_PATH, "org.freedesktop.DBus.Properties", "Set",
                new Variant ("(ssv)", "org.mpris.MediaPlayer2.Player", "Rate", new Variant.double (1.5)));
    assert (backend.rate == 1.5);
    yield call (bus, DesktopIntegration.MPRIS_PATH, "org.freedesktop.DBus.Properties", "Set",
                new Variant ("(ssv)", "org.mpris.MediaPlayer2.Player", "Volume", new Variant.double (0.3)));
    assert (backend.volume == 0.3);
    yield call (bus, DesktopIntegration.MPRIS_PATH, "org.freedesktop.DBus.Properties", "Set",
                new Variant ("(ssv)", "org.mpris.MediaPlayer2.Player", "Shuffle", new Variant.boolean (true)));
    while (c.busy) yield delay ();
    assert (c.video.shuffle);
    yield call (bus, DesktopIntegration.MPRIS_PATH, "org.freedesktop.DBus.Properties", "Set",
                new Variant ("(ssv)", "org.mpris.MediaPlayer2.Player", "LoopStatus", new Variant.string ("Playlist")));
    while (c.busy) yield delay ();
    assert (c.video.repeat_mode == "all");
    backend.seconds = 23;
    yield c.prepare_for_sleep (true);
    assert (backend.paused && c.video.seconds == 23);
    int loads = backend.loads;
    yield c.prepare_for_sleep (false);
    assert (backend.loads == loads + 1 && !backend.paused && backend.position == 23);
    c.pause ();
    loads = backend.loads;
    yield c.prepare_for_sleep (true); yield c.prepare_for_sleep (false);
    assert (backend.paused && backend.loads == loads);
    c.pause ();
    backend.defer_load = true;
    yield c.prepare_for_sleep (true); yield c.prepare_for_sleep (false);
    assert (!c.loaded);
    backend.loaded ();
    assert (c.loaded && !backend.paused);
    // A native open can finish after suspend is requested, even when the
    // coordinator has already returned from its extraction operation.
    yield c.select ("video", 1, true);
    assert (!c.loaded && !c.busy && !backend.paused);
    yield c.prepare_for_sleep (true);
    backend.loaded ();
    assert (c.loaded && backend.paused);
    backend.defer_load = false;
    yield c.prepare_for_sleep (false);
    assert (c.loaded && !backend.paused);
    loads = backend.loads;
    // One stale URL refresh; failed network resolution waits for connectivity.
    backend.failed ();
    while (c.busy) yield delay ();
    assert (c.loaded && backend.loads == loads + 1);
    backend.failed ();
    assert (!c.loaded);
    provider.fail = true;
    yield c.retry ();
    assert (!c.loaded);
    provider.fail = false;
    c.network_changed (true);
    while (c.busy) yield delay ();
    assert (c.loaded);
    // A native failure before load completion is processed after extraction drains.
    backend.failing_loads = 1;
    yield c.select ("video", 1);
    while (c.busy) yield delay ();
    assert (c.loaded && backend.failing_loads == 0);
    yield command (bus, "Stop");
    assert (!c.loaded && backend.stopped);
    yield command (bus, "Play");
    assert (c.loaded && backend.position == 0);
    yield command (bus, "Stop");
    loads = backend.loads;
    yield command (bus, "Previous");
    assert (backend.loads == loads && !c.loaded && c.video.index () == 0);
    // Pending extraction is cancelled, services drain, and the setting survives restart.
    bus.signal_unsubscribe (subscription);
    yield desktop.close ();
    assert (!snapshot.query_exists () && artwork.calls == 4);
    yield ArtworkCache.clear ();
    ArtworkCache.transport = null;
    provider.slow = true;
    bool done = false;
    c.select.begin ("video", 0, false, false, null, () => { done = true; });
    while (!provider.resolving) yield delay ();
    yield c.close ();
    assert (done && provider.cancelled && backend.closed);
    yield library.close ();
    library = yield Storage.Library.open (path);
    yield library.run ((r) => { assert (r.state.setting ("close_to_tray") == "true"); });
    yield library.close ();
    Bus.unown_name (owner); bus.unregister_object (host_object);
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void downloaded_artwork_checks () throws Error {
    string directory = DirUtils.make_tmp ("anthology-desktop-download-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    string video_path = Path.build_filename (directory, "video.mp4");
    var encoder = new Subprocess.newv ({"ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi",
        "-i", "color=c=blue:s=64x36:d=0.3", "-c:v", "mpeg4", "-threads", "1", video_path}, SubprocessFlags.NONE);
    yield encoder.wait_check_async ();
    string fingerprint = Storage.FileSafety.fingerprint (video_path);
    var library = yield Storage.Library.open (path);
    var item = new MediaItem ("ddddddddddd", "video", "Downloaded video");
    string job_id = "";
    yield library.run ((r) => {
        var media = LibraryService.save_item (r, item, "video");
        var file = r.downloads.register_file (media.id, "video", 720, video_path, 100, true);
        r.downloads.set_fingerprint (file.id, fingerprint);
        var job = r.downloads.request (media.id, "video", 720, directory);
        job_id = job.id;
        r.downloads.transition (job_id, "running");
        r.downloads.finish_job (job_id, file.id);
        r.downloads.attach_owners (job_id, file.id);
    });
    var provider = new FakeProvider ();
    var backend = new DownloadPlayer ();
    var coordinator = new PlaybackCoordinator (library, provider, backend);
    yield coordinator.restore ();
    var bus = yield Bus.get (BusType.SESSION);
    var desktop = new DesktopIntegration (library, coordinator, bus);
    yield ArtworkCache.configure (1);
    var artwork = new FixtureArtwork ();
    ArtworkCache.transport = artwork;
    yield coordinator.play_download (item, "video", job_id);
    assert (coordinator.loaded && backend.local_path == video_path && provider.calls == 0);
    var snapshot = yield wait_artwork (bus);
    assert (artwork.calls == 0);
    ArtworkCache.network_enabled = false;
    assert ((yield ArtworkCache.usage ()).images == 1);
    yield ArtworkCache.clear ();
    assert ((yield artwork_uri (bus)) == null && !snapshot.query_exists ());
    yield ArtworkCache.load_download (coordinator.download_artwork);
    snapshot = yield wait_artwork (bus);
    yield desktop.close ();
    assert (!snapshot.query_exists ());
    yield coordinator.close ();
    yield library.close ();
    yield ArtworkCache.clear ();
    ArtworkCache.network_enabled = true;
    ArtworkCache.transport = null;
    FileUtils.unlink (video_path);
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    string runtime;
    try { runtime = DirUtils.make_tmp ("anthology-desktop-cache-XXXXXX"); }
    catch (Error e) { error ("Desktop fixture setup failed: %s", e.message); }
    Environment.set_variable ("XDG_CACHE_HOME", runtime, true);
    Environment.set_variable ("XDG_RUNTIME_DIR", runtime, true);
    Test.init (ref args);
    Test.add_func ("/desktop/protocols-and-recovery", () => {
        var loop = new MainLoop ();
        exercise.begin ((obj, result) => {
            try { exercise.end (result); } catch (Error e) { error ("Desktop check failed: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/desktop/downloaded-artwork-offline", () => {
        if (Environment.find_program_in_path ("ffmpeg") == null) { Test.skip ("ffmpeg unavailable"); return; }
        var loop = new MainLoop ();
        downloaded_artwork_checks.begin ((source, result) => {
            try { downloaded_artwork_checks.end (result); } catch (Error e) { error ("Desktop download fixture failed: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    int result = Test.run ();
    DirUtils.remove (ArtworkCache.directory ());
    DirUtils.remove (Path.build_filename (runtime, "anthology"));
    assert (DirUtils.remove (runtime) == 0);
    return result;
}
