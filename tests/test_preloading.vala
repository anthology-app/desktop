using Anthology;

private string test_executable;

private class WarmProvider : HelperProvider {
    public int calls;
    public int cancelled;
    public int active;
    public bool fail;
    public bool wrong_identity;
    public uint delay_ms = 80;
    public string expiry = "";

    protected override async Json.Object call_helper (string mode, string operation, string value,
                                                     Json.Object? options, Cancellable? cancel) throws Error {
        calls++; active++;
        if (delay_ms > 0) { Timeout.add (delay_ms, () => { call_helper.callback (); return Source.REMOVE; }); yield; }
        active--;
        if (cancel != null && cancel.is_cancelled ()) { cancelled++; cancel.set_error_if_cancelled (); }
        if (fail) throw new HelperError.NETWORK ("fixture");
        var parser = new Json.Parser ();
        parser.load_from_data ("""{"id":"aaaaaaaaaaa","kind":"song","is_live":false,
            "streams":[{"url":"https://example.invalid/audio","audio_codec":"opus","video_codec":"none","headers":{}}],"subtitles":[]}""");
        var result = parser.get_root ().get_object ();
        result.set_string_member ("id", wrong_identity ? "zzzzzzzzzzz" : value);
        result.set_string_member ("kind", operation == "resolve_music" ? "song" : operation == "resolve_live" ? "live" : "video");
        result.set_boolean_member ("is_live", operation == "resolve_live");
        if (expiry != "") result.get_array_member ("streams").get_object_element (0).set_string_member ("url", "https://example.invalid/audio?expire=" + expiry);
        return result;
    }
}

private class ResolutionWaiter : Object {
    public bool done;
    public Error? failure;
    public Json.Object? result;
    public async void run (Provider provider, string id, Cancellable cancel) {
        try { result = yield provider.request ("music", "resolve_music", id, cancel); }
        catch (Error error) { failure = error; }
        done = true;
    }
}

private class BrowsingProvider : HelperProvider {
    public int calls;
    public int active;
    public int peak;
    public int cancelled;
    public int resolutions;
    public bool fail;
    public bool large;
    public bool hold;
    public uint delay_ms = 60;
    public int64[] starts = {};
    public string[] tabs = {};

    protected override async Json.Object call_helper (string mode, string operation, string value,
                                                     Json.Object? options, Cancellable? cancel) throws Error {
        var parser = new Json.Parser ();
        if (operation.has_prefix ("resolve_")) {
            resolutions++;
            parser.load_from_data ("""{"id":"aaaaaaaaaaa","kind":"video","is_live":false,
                "streams":[{"url":"https://example.invalid/video","audio_codec":"opus","video_codec":"vp9","headers":{}}],"subtitles":[]}""");
            return parser.get_root ().get_object ();
        }
        calls++; active++; peak = int.max (peak, active); starts += get_monotonic_time ();
        tabs += options != null && options.has_member ("channel_tab") ? options.get_string_member ("channel_tab") : "";
        try {
            if (delay_ms > 0) { Timeout.add (delay_ms, () => { call_helper.callback (); return Source.REMOVE; }); yield; }
            while (hold && (cancel == null || !cancel.is_cancelled ())) {
                Timeout.add (10, () => { call_helper.callback (); return Source.REMOVE; }); yield;
            }
            if (cancel != null && cancel.is_cancelled ()) { cancelled++; cancel.set_error_if_cancelled (); }
            if (fail) throw new HelperError.NETWORK ("fixture browsing failure");
            parser.load_from_data ("""{"items":[{"id":"aaaaaaaaaaa","kind":"video","title":"Cached fixture",
                "is_live":false,"shorts_status":"regular","creators":[]}],"continuation":null,"complete":true}""");
            var result = parser.get_root ().get_object ();
            if (large) {
                var item = result.get_array_member ("items").get_object_element (0);
                item.set_string_member ("description", string.nfill (32768, 'x'));
                var items = new Json.Array ();
                for (int i = 0; i < 50; i++) items.add_object_element (item);
                result.set_array_member ("items", items);
            }
            return result;
        } finally { active--; }
    }
}

private class BrowsingWaiter : Object {
    public bool done;
    public Error? failure;
    public Json.Object? result;
    public async void run (Provider provider, string id, Cancellable? cancel = null, Json.Object? options = null) {
        try { result = yield provider.request_page ("video", "channel", id, options, cancel); }
        catch (Error error) { failure = error; }
        done = true;
    }
}

private async void exercise_shared_browsing () throws Error {
    assert (MediaItem.publication_time ("2026-11-07T14:30:00Z", 0) == 1794061800);
    assert (MediaItem.publication_time ("2026-11-07T09:30:00-05:00", 0) == 1794061800);
    assert (MediaItem.publication_time ("2026-11-07T14:30:00.123456+00:00", 0) == 1794061800);
    assert (MediaItem.publication_time ("2026-11-07T14:30:00", 0) == 0);
    assert (MediaItem.publication_time ("2026-13-07T14:30:00Z", 0) == 0);
    var provider = new BrowsingProvider ();
    var first = new BrowsingWaiter (); var second = new BrowsingWaiter ();
    var token = new Cancellable ();
    first.run.begin (provider, "UCfixture", token);
    second.run.begin (provider, "UCfixture");
    token.cancel ();
    while (!first.done || !second.done) yield delay ();
    assert (provider.calls == 1 && provider.cancelled == 0);
    assert (first.failure is IOError.CANCELLED && second.failure == null);
    second.result.get_array_member ("items").get_object_element (0).set_string_member ("title", "Changed by consumer");
    var cached = yield provider.request ("video", "channel", "UCfixture");
    assert (provider.calls == 1 && cached.get_array_member ("items").get_object_element (0).get_string_member ("title") == "Cached fixture");

    // Options are keyed independently of insertion order, while different tabs,
    // continuations, operations, and sections retain independent snapshots.
    var options = new Json.Object (); options.set_string_member ("channel_tab", "videos"); options.set_string_member ("channel_sort", "newest");
    yield provider.request_page ("video", "channel", "UCfixture", options);
    var reordered = new Json.Object (); reordered.set_string_member ("channel_sort", "newest"); reordered.set_string_member ("channel_tab", "videos");
    yield provider.request_page ("video", "channel", "UCfixture", reordered);
    assert (provider.calls == 2);
    options.set_string_member ("channel_tab", "live");
    yield provider.request_page ("video", "channel", "UCfixture", options);
    options.set_string_member ("continuation", "fixture-cursor");
    yield provider.request_page ("video", "channel", "UCfixture", options);
    yield provider.request ("video", "channel_profile", "UCfixture");
    yield provider.request ("music", "artist", "UCfixture");
    assert (provider.calls == 6);
    provider.invalidate_browsing ("video", "channel", "UCfixture");
    yield provider.request ("video", "channel", "UCfixture"); assert (provider.calls == 7);
    yield provider.request ("video", "channel_profile", "UCfixture"); assert (provider.calls == 7);

    provider = new BrowsingProvider (); provider.delay_ms = 600;
    first = new BrowsingWaiter (); second = new BrowsingWaiter (); var third = new BrowsingWaiter ();
    var abandoned = new BrowsingWaiter (); token = new Cancellable ();
    first.run.begin (provider, "UCfirst"); second.run.begin (provider, "UCsecond");
    var mutable = new Json.Object (); mutable.set_string_member ("channel_tab", "videos");
    third.run.begin (provider, "UCthird", null, mutable);
    mutable.set_string_member ("channel_tab", "live");
    abandoned.run.begin (provider, "UCabandoned", token); token.cancel ();
    // Playback resolution begins immediately while all browsing slots are busy.
    while (provider.calls < 2) yield delay ();
    assert (provider.active == 2);
    yield provider.request ("video", "resolve_video", "aaaaaaaaaaa");
    assert (provider.resolutions == 1 && provider.active == 2);
    while (!first.done || !second.done || !third.done || !abandoned.done) yield delay ();
    assert (provider.calls == 3 && provider.peak == 2 && provider.cancelled == 0);
    assert (first.failure == null && second.failure == null && third.failure == null && abandoned.failure is IOError.CANCELLED);
    assert (provider.tabs[2] == "videos");
    for (int i = 1; i < provider.starts.length; i++) assert (provider.starts[i] - provider.starts[i - 1] >= 250000);

    // Invalidation during a fetch must keep that response out of the cache.
    provider = new BrowsingProvider ();
    first = new BrowsingWaiter (); first.run.begin (provider, "UCinvalidated");
    provider.invalidate_browsing ("video", "channel", "UCinvalidated");
    while (!first.done) yield delay ();
    yield provider.request ("video", "channel", "UCinvalidated"); assert (provider.calls == 2);

    // Failures have a cooldown without automatic retries. Explicit invalidation
    // provides a deliberate retry path without affecting unrelated metadata.
    provider.fail = true;
    try { yield provider.request ("video", "channel", "UCfailure"); assert_not_reached (); }
    catch (HelperError.NETWORK expected) {}
    int calls = provider.calls;
    provider.fail = false;
    try { yield provider.request ("video", "channel", "UCfailure"); assert_not_reached (); }
    catch (HelperError.NETWORK expected) {}
    assert (provider.calls == calls);
    provider.invalidate_browsing ("video", "channel", "UCfailure");
    yield provider.request ("video", "channel", "UCfailure"); assert (provider.calls == calls + 1);

    // Large detail pages obey the byte budget before the entry-count limit.
    provider = new BrowsingProvider (); provider.large = true; provider.delay_ms = 0;
    yield provider.request ("video", "channel", "UClargeA");
    yield provider.request ("video", "channel", "UClargeB");
    yield provider.request ("video", "channel", "UClargeC");
    yield provider.request ("video", "channel", "UClargeB"); assert (provider.calls == 3);
    yield provider.request ("video", "channel", "UClargeA"); assert (provider.calls == 4);
}

private async void exercise_warm_resolutions () throws Error {
    var provider = new WarmProvider ();
    int64 started = get_monotonic_time ();
    yield provider.request ("music", "resolve_music", "aaaaaaaaaaa");
    int64 cold = get_monotonic_time () - started;
    started = get_monotonic_time ();
    yield provider.request ("music", "resolve_music", "aaaaaaaaaaa");
    int64 warm = get_monotonic_time () - started;
    assert (provider.calls == 1);
    stdout.printf ("Controlled resolver: cold %.1f ms, warm %.1f ms; repeated selection uses one extraction.\n", cold / 1000.0, warm / 1000.0);
    var options = new Json.Object (); options.set_int_member ("height", 720);
    yield provider.request_page ("music", "resolve_music", "aaaaaaaaaaa", options);
    options.set_boolean_member ("direct_audio", true);
    yield provider.request_page ("music", "resolve_music", "aaaaaaaaaaa", options);
    yield provider.request_page ("video", "resolve_video", "aaaaaaaaaaa", options);
    assert (provider.calls == 4); // Height, direct audio, and operation have independent keys.
    provider.invalidate_resolution ("resolve_music", "aaaaaaaaaaa");
    yield provider.request_page ("video", "resolve_video", "aaaaaaaaaaa", options);
    assert (provider.calls == 4);
    yield provider.request ("music", "resolve_music", "aaaaaaaaaaa");
    assert (provider.calls == 5);
    provider.fail = true;
    try { yield provider.request ("music", "resolve_music", "bbbbbbbbbbb"); assert_not_reached (); }
    catch (HelperError.NETWORK expected) {}
    provider.fail = false;
    yield provider.request ("music", "resolve_music", "bbbbbbbbbbb"); assert (provider.calls == 7);
    provider.expiry = (get_real_time () / 1000000 + 10).to_string ();
    yield provider.request ("music", "resolve_music", "ccccccccccc");
    yield provider.request ("music", "resolve_music", "ccccccccccc"); assert (provider.calls == 9);
    provider.expiry = "malformed";
    yield provider.request ("music", "resolve_music", "ddddddddddd");
    yield provider.request ("music", "resolve_music", "ddddddddddd"); assert (provider.calls == 11);
    provider.expiry = "";
    yield provider.request ("video", "resolve_live", "eeeeeeeeeee");
    yield provider.request ("video", "resolve_live", "eeeeeeeeeee"); assert (provider.calls == 13);
    provider.wrong_identity = true;
    try { yield provider.request ("music", "resolve_music", "fffffffffff"); assert_not_reached (); }
    catch (HelperError.PROTOCOL expected) {}
    provider.wrong_identity = false;
    yield provider.request ("music", "resolve_music", "fffffffffff"); assert (provider.calls == 15);

    provider = new WarmProvider ();
    var first = new ResolutionWaiter (); var second = new ResolutionWaiter ();
    var first_cancel = new Cancellable (); var second_cancel = new Cancellable ();
    first.run.begin (provider, "aaaaaaaaaaa", first_cancel);
    second.run.begin (provider, "aaaaaaaaaaa", second_cancel);
    first_cancel.cancel ();
    while (!first.done || !second.done) yield delay ();
    assert (provider.calls == 1 && provider.cancelled == 0);
    assert (first.failure is IOError.CANCELLED && second.failure == null && second.result != null);

    first = new ResolutionWaiter (); first_cancel = new Cancellable ();
    first.run.begin (provider, "bbbbbbbbbbb", first_cancel); first_cancel.cancel ();
    while (!first.done || provider.active > 0) yield delay ();
    assert (first.failure is IOError.CANCELLED && provider.cancelled == 1);
    yield provider.request ("music", "resolve_music", "bbbbbbbbbbb"); assert (provider.calls == 3);

    first = new ResolutionWaiter (); second = new ResolutionWaiter ();
    first.run.begin (provider, "ccccccccccc", new Cancellable ());
    provider.invalidate_resolution ("resolve_music", "ccccccccccc");
    second.run.begin (provider, "ccccccccccc", new Cancellable ());
    while (!first.done || !second.done) yield delay ();
    assert (provider.calls == 5 && first.failure is IOError.CANCELLED && second.failure == null);

    provider = new WarmProvider (); provider.delay_ms = 0;
    for (int i = 0; i < 33; i++) yield provider.request ("music", "resolve_music", "%011d".printf (i));
    yield provider.request ("music", "resolve_music", "00000000010");
    assert (provider.calls == 33); // Eviction preserves unrelated resolutions.
    yield provider.request ("music", "resolve_music", "00000000000");
    assert (provider.calls == 34); // The in-memory cache stays bounded.
}

private class OpeningPreloader : SongPreloader {
    public int calls;
    public bool copying;
    public bool cancelled;
    public bool offered;
    public OpeningPreloader (Provider provider) { base (provider); }
    public override async PreloadedSong fetch (MediaItem item, Cancellable cancel) throws Error {
        calls++;
        Timeout.add (40, () => { fetch.callback (); return Source.REMOVE; }); yield;
        cancel.set_error_if_cancelled ();
        var resolution = new Json.Object ();
        resolution.set_array_member ("streams", new Json.Array ()); resolution.set_array_member ("subtitles", new Json.Array ());
        var song = new PreloadedSong (resolution, "");
        publish_opening (item.id, song); offered = true; copying = true;
        Timeout.add (120, () => { fetch.callback (); return Source.REMOVE; }); yield;
        copying = false;
        if (cancel.is_cancelled ()) { cancelled = true; cancel.set_error_if_cancelled (); }
        return song;
    }
}

private async void exercise_opening_handoff () throws Error {
    string directory = DirUtils.make_tmp ("anthology-handoff-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); var backend = new FakePlayer ();
    var preloader = new OpeningPreloader (provider);
    var c = new PlaybackCoordinator (library, provider, backend, preloader);
    yield c.restore ();
    var first = new MediaItem ("aaaaaaaaaaa", "song", "First");
    var second = new MediaItem ("bbbbbbbbbbb", "song", "Second");
    yield c.play_collection ({first, second}, "music");
    assert (preloader.working && !preloader.offered);
    int calls = provider.calls;
    yield c.select ("music", 1);
    assert (c.loaded && c.current_item == second && preloader.copying && preloader.offered);
    assert (provider.calls == calls && preloader.calls == 1); // Reuse extraction before the background copy finishes.
    yield idle (preloader); assert (preloader.cancelled);
    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void all_checks () throws Error {
    yield exercise ();
    yield exercise_copy ();
    yield exercise_recovery ();
    yield exercise_warm_resolutions ();
    yield exercise_shared_browsing ();
    yield exercise_opening_handoff ();
}

private async void exercise_recovery () throws Error {
    string root = DirUtils.make_tmp ("anthology-preload-recovery-XXXXXX");
    string unrelated = Path.build_filename (root, "keep.txt");
    FileUtils.set_contents (unrelated, "unrelated");
    PreloadDirectory? live = yield PreloadDirectory.open (root);
    string live_path = live.path;
    string playing = Path.build_filename (live_path, "playing.audio");
    FileUtils.set_contents (playing, "active session");
    var child = new Subprocess.newv ({test_executable, "--orphan-preload", root}, SubprocessFlags.STDOUT_PIPE);
    string? output;
    yield child.communicate_utf8_async (null, null, out output, null);
    assert (child.get_successful ());
    string abandoned = output.strip ();
    assert (FileUtils.test (abandoned, FileTest.IS_DIR));
    // A matching symlink must never cause traversal or deletion of its target.
    string outside = DirUtils.make_tmp ("anthology-preload-outside-XXXXXX");
    string keep = Path.build_filename (outside, "keep.audio"); FileUtils.set_contents (keep, "keep");
    string link = Path.build_filename (root, "session-" + Uuid.string_random ());
    assert (Posix.symlink (outside, link) == 0);
    PreloadDirectory? next = yield PreloadDirectory.open (root);
    string next_path = next.path;
    assert (!FileUtils.test (abandoned, FileTest.EXISTS));
    assert (FileUtils.test (playing, FileTest.EXISTS) && FileUtils.test (keep, FileTest.EXISTS));
    assert (FileUtils.test (unrelated, FileTest.EXISTS) && FileUtils.test (link, FileTest.IS_SYMLINK));
    next = null; live = null;
    yield delay ();
    assert (!FileUtils.test (live_path, FileTest.EXISTS) && !FileUtils.test (next_path, FileTest.EXISTS));
    FileUtils.unlink (link); FileUtils.unlink (unrelated); FileUtils.unlink (keep);
    assert (DirUtils.remove (outside) == 0 && DirUtils.remove (root) == 0);
}

private class FixturePreloader : SongPreloader {
    public int calls;
    public int cancellations;
    public bool fail;
    public uint delay_ms = 5;
    public string[] paths = {};
    public FixturePreloader (Provider provider) { base (provider); }
    public override async PreloadedSong fetch (MediaItem item, Cancellable cancel) throws Error {
        calls++;
        Timeout.add (delay_ms, () => { fetch.callback (); return Source.REMOVE; }); yield;
        if (cancel.is_cancelled ()) { cancellations++; cancel.set_error_if_cancelled (); }
        if (fail) throw new IOError.NETWORK_UNREACHABLE ("fixture");
        FileIOStream stream;
        var file = File.new_tmp ("anthology-preload-test-XXXXXX", out stream);
        yield stream.close_async (Priority.DEFAULT, null);
        paths += file.get_path ();
        var parser = new Json.Parser (); parser.load_from_data ("{\"streams\":[],\"subtitles\":[]}");
        return new PreloadedSong (parser.get_root ().get_object (), file.get_path ());
    }
}

private class CachedPlayer : FakePlayer {
    public string? cached_path;
    public override void load_preloaded (Json.Object resolution, string path, bool paused = false) {
        assert (FileUtils.test (path, FileTest.IS_REGULAR));
        cached_path = path;
        load (resolution, paused);
    }
}

private class ResolutionProvider : FakeProvider {
    public bool wrong_identity = true;
    public bool requested_direct_audio;
    public override async Json.Object request_page (string mode, string operation, string value,
                                                   Json.Object? options = null, Cancellable? cancel = null) throws Error {
        assert (mode == "music" && operation == "resolve_music");
        requested_direct_audio = options != null && options.has_member ("direct_audio") && options.get_boolean_member ("direct_audio");
        return yield request (mode, operation, value, cancel);
    }
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        var parser = new Json.Parser ();
        parser.load_from_data ("""{"id":"bbbbbbbbbbb","kind":"song","is_live":false,
            "streams":[{"url":"https://example.invalid/audio","audio_codec":"opus","video_codec":"none","headers":{}}],"subtitles":[]}""");
        var result = parser.get_root ().get_object ();
        if (!wrong_identity) {
            result.set_string_member ("id", value);
            result.get_array_member ("streams").get_object_element (0).set_string_member ("video_codec", "h264");
        }
        return result;
    }
}

private async void delay (uint milliseconds = 5) { Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield; }
private async void idle (SongPreloader preloader) {
    for (int i = 0; preloader.working && i < 1000; i++) yield delay ();
    assert (!preloader.working);
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-preloading-XXXXXX");
    string database = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (database);
    var provider = new FakeProvider ();
    var player = new CachedPlayer ();
    var preloader = new FixturePreloader (provider);
    var coordinator = new PlaybackCoordinator (library, provider, player, preloader);
    yield coordinator.restore ();
    assert (coordinator.music_preload == 1);
    yield coordinator.configure_music_preload (2);
    var first = new MediaItem ("aaaaaaaaaaa", "song", "First");
    var second = new MediaItem ("bbbbbbbbbbb", "song", "Second");
    var third = new MediaItem ("ccccccccccc", "song", "Third");
    var resolution_provider = new ResolutionProvider ();
    var real_preloader = new SongPreloader (resolution_provider);
    try { yield real_preloader.fetch (first, new Cancellable ()); assert_not_reached (); }
    catch (HelperError.PROTOCOL expected) {}
    assert (resolution_provider.requested_direct_audio);
    resolution_provider.wrong_identity = false;
    try { yield real_preloader.fetch (first, new Cancellable ()); assert_not_reached (); }
    catch (IOError.NOT_SUPPORTED expected) {}
    yield real_preloader.close ();
    yield coordinator.play_collection ({first, second, third}, "music");
    yield idle (preloader);
    assert (preloader.calls == 2 && preloader.lookup (second.id) != null && preloader.lookup (third.id) != null);
    yield coordinator.add (new MediaItem ("vvvvvvvvvvv", "video", "Video"), "video", true);
    yield idle (preloader);
    assert (preloader.calls == 2 && preloader.lookup (second.id) != null && preloader.lookup (third.id) != null);
    int calls = provider.calls;
    yield coordinator.select ("music", 1);
    assert (coordinator.current_item == second && player.cached_path != null && provider.calls == calls);
    string current_path = player.cached_path;
    yield coordinator.configure_music_preload (0);
    yield idle (preloader);
    assert (preloader.lookup (third.id) == null && FileUtils.test (current_path, FileTest.IS_REGULAR));
    // A retry must discard a failed cached file and resolve a fresh stream.
    yield coordinator.retry ();
    assert (provider.calls == calls + 1 && !FileUtils.test (current_path, FileTest.EXISTS));
    try { yield coordinator.configure_music_preload (6); assert_not_reached (); }
    catch (Storage.StorageError.INVALID expected) {}
    assert (coordinator.music_preload == 0);
    yield coordinator.options ("music", true, "off");
    int[] upcoming = coordinator.music.upcoming (2);
    assert (upcoming.length == 2 && upcoming[0] != upcoming[1] && coordinator.music.next () == upcoming[0]);
    // New selections cancel stale background work; failure stays optional.
    yield coordinator.configure_music_preload (1);
    preloader.fail = true;
    yield coordinator.select ("music", 0);
    yield idle (preloader);
    calls = provider.calls;
    yield coordinator.select ("music", 2);
    assert (coordinator.loaded && provider.calls == calls + 1);
    preloader.fail = false; preloader.delay_ms = 100;
    yield coordinator.options ("music", false, "off");
    yield coordinator.select ("music", 0);
    assert (preloader.working);
    yield coordinator.close ();
    assert (!preloader.working && preloader.cancellations > 0);
    foreach (string path in preloader.paths) assert (!FileUtils.test (path, FileTest.EXISTS));
    // The preference persists independently of playback state.
    int count = 0;
    yield library.run ((r) => { count = int.parse (r.state.setting ("music_preload")); });
    assert (count == 1);
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (database + suffix);
    DirUtils.remove (directory);
}

private async void exercise_copy () throws Error {
    var cancel = new Cancellable ();
    var output = new MemoryOutputStream.resizable ();
    var input = new MemoryInputStream.from_data ({1, 2, 3, 4});
    yield SongPreloader.copy_audio (input, output, cancel);
    assert (output.get_data_size () == 4);
    input = new MemoryInputStream.from_data ({1, 2, 3, 4});
    try { yield SongPreloader.copy_audio (input, output, cancel, 5); assert_not_reached (); }
    catch (IOError.PARTIAL_INPUT expected) {}
    try {
        yield SongPreloader.copy_audio (new MemoryInputStream (), output, cancel); assert_not_reached ();
    } catch (IOError.INVALID_DATA expected) {}
    uint8[] large = new uint8[SongPreloader.MAX_SONG_BYTES + 1];
    input = new MemoryInputStream.from_data (large);
    output = new MemoryOutputStream.resizable ();
    try { yield SongPreloader.copy_audio (input, output, cancel); assert_not_reached (); }
    catch (IOError.NO_SPACE expected) {}
    assert (output.get_data_size () <= SongPreloader.MAX_SONG_BYTES);
    cancel.cancel ();
    try { yield SongPreloader.copy_audio (input, output, cancel); assert_not_reached (); }
    catch (IOError.CANCELLED expected) {}
}

int main (string[] args) {
    if (args.length == 3 && args[1] == "--orphan-preload") {
        try {
            string path;
            Storage.FileSafety.preload_open (args[2], out path);
            FileUtils.set_contents (Path.build_filename (path, "abandoned.audio"), "fixture");
            stdout.printf ("%s\n", path); stdout.flush ();
            Posix._exit (0); // Kernel releases the lock without running destructors.
        } catch (Error e) { return 1; }
    }
    test_executable = File.new_for_path (args[0]).get_path ();
    Test.init (ref args);
    var loop = new MainLoop ();
    int result = 1;
    all_checks.begin ((obj, res) => {
        try { all_checks.end (res); result = 0; }
        catch (Error e) { stderr.printf ("Preloading check failed (%d).\n", e.code); }
        loop.quit ();
    });
    loop.run (); return result;
}
