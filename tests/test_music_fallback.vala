using Anthology;

private const string ORIGINAL = "aaaaaaaaaaa";
private const string FIRST = "bbbbbbbbbbb";
private const string SECOND = "ccccccccccc";

private async void tick (uint milliseconds = 5) {
    Timeout.add (milliseconds, () => { tick.callback (); return Source.REMOVE; }); yield;
}

private Json.Object song_json (string id, string title = "Song") {
    var item = new Json.Object ();
    item.set_string_member ("id", id); item.set_string_member ("kind", "song"); item.set_string_member ("title", title);
    item.set_boolean_member ("is_live", false); item.set_string_member ("shorts_status", "unknown");
    item.set_int_member ("duration_seconds", 120);
    item.set_string_member ("artwork_uri", "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg");
    var artists = new Json.Array (); var artist = new Json.Object ();
    artist.set_string_member ("id", "UCfixture"); artist.set_string_member ("name", "Fixture artist");
    artists.add_object_element (artist); item.set_array_member ("creators", artists);
    return item;
}

private class FallbackUpstream : HelperProvider {
    public HashTable<string, int> resolutions = new HashTable<string, int> (str_hash, str_equal);
    public int searches;
    public bool original_works;
    public bool network_failure;
    public bool block_candidates;
    public bool block_first;
    public bool wrong_identity;
    public bool wrong_duration;
    public bool video_restricted;
    public string hold_operation = "";
    public bool holding;
    public bool release;
    public bool cancelled;
    public bool last_direct;

    protected override async Json.Object call_helper (string mode, string operation, string value,
                                                     Json.Object? options, Cancellable? cancel) throws Error {
        if (operation == "music_alternatives") searches++;
        else resolutions[value] = resolutions[value] + 1;
        while (operation == hold_operation && !release) {
            holding = true;
            if (cancel != null && cancel.is_cancelled ()) { cancelled = true; cancel.set_error_if_cancelled (); }
            yield tick ();
        }
        if (cancel != null && cancel.is_cancelled ()) { cancelled = true; cancel.set_error_if_cancelled (); }
        if (operation == "music_alternatives") {
            var result = new Json.Object (); var items = new Json.Array ();
            // Even an over-generous helper cannot make playback try more than two.
            foreach (string id in new string[] {FIRST, SECOND, "ddddddddddd"}) items.add_object_element (song_json (id));
            result.set_object_member ("metadata", song_json (value)); result.set_array_member ("items", items);
            result.set_boolean_member ("complete", true); result.set_null_member ("continuation");
            return result;
        }
        if (value == ORIGINAL && (operation == "resolve_music" || video_restricted) && !original_works) {
            if (network_failure) throw new HelperError.NETWORK ("PRIVATE_PROVIDER_TEXT");
            throw new HelperError.AGE_RESTRICTED ("PRIVATE_PROVIDER_TEXT");
        }
        if (block_candidates || (block_first && value == FIRST)) throw new HelperError.UNAVAILABLE ("PRIVATE_PROVIDER_TEXT");
        last_direct = options != null && options.has_member ("direct_audio") && options.get_boolean_member ("direct_audio");
        var result = new Json.Object ();
        result.set_string_member ("id", wrong_identity && value == FIRST ? "zzzzzzzzzzz" : value);
        result.set_string_member ("kind", operation == "resolve_music" ? "song" : "video");
        result.set_boolean_member ("is_live", false);
        result.set_int_member ("duration_seconds", wrong_duration && value == FIRST ? 180 : 120);
        var streams = new Json.Array (); var stream = new Json.Object ();
        stream.set_string_member ("url", "https://fixture.invalid/EPHEMERAL_STREAM_SECRET");
        stream.set_string_member ("audio_codec", "opus"); stream.set_string_member ("video_codec", "none");
        stream.set_object_member ("headers", new Json.Object ()); streams.add_object_element (stream);
        result.set_array_member ("streams", streams); result.set_array_member ("subtitles", new Json.Array ());
        var item = song_json (value, "Extracted title"); item.set_string_member ("kind", result.get_string_member ("kind"));
        result.set_object_member ("item", item);
        return result;
    }
}

private class Fixture : Object {
    public string root;
    public string path;
    public Storage.Library library;
    public FallbackUpstream raw;
    public MusicFallbackProvider provider;
    public MediaItem source = new MediaItem.from_json (song_json (ORIGINAL, "Catalogue title"));

    public async void open () throws Error {
        root = DirUtils.make_tmp ("anthology-music-fallback-XXXXXX"); path = Path.build_filename (root, "library.sqlite3");
        library = yield Storage.Library.open (path);
        yield library.run ((r) => { r.catalog.like (LibraryService.save_item (r, source, "music").id, "music"); });
        reset ();
    }
    public void reset () { raw = new FallbackUpstream (); provider = new MusicFallbackProvider (library, raw); }
    public async void clear () throws Error {
        provider.clear_browsing_cache ();
        yield library.run ((r) => { r.state.clear_cache (); });
    }
    public async void uncached () throws Error {
        yield library.run ((r) => { assert (r.state.cached_media ("music-fallback." + ORIGINAL) == null); });
    }
    public async void close () throws Error {
        yield library.close ();
        foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
        DirUtils.remove (root);
    }
}

private async void cache_checks () throws Error {
    var f = new Fixture (); yield f.open ();
    var result = yield f.provider.request ("music", "resolve_music", ORIGINAL);
    ResultValidator.validate (result, "resolve_music");
    assert (result.get_string_member ("id") == ORIGINAL && result.get_string_member ("source_id") == FIRST);
    var item = result.get_object_member ("item");
    assert (item.get_string_member ("title") == "Catalogue title");
    assert (item.get_string_member ("artwork_uri").contains (ORIGINAL));
    assert (f.raw.resolutions[ORIGINAL] == 1 && f.raw.searches == 1 && f.raw.resolutions[FIRST] == 1);
    var upstream = yield f.raw.request ("music", "resolve_music", FIRST);
    assert (upstream.get_string_member ("id") == FIRST && !upstream.has_member ("source_id"));
    assert (upstream.get_object_member ("item").get_string_member ("title") == "Extracted title");
    yield f.library.run ((r) => {
        var cached = r.catalog.get_media (r.state.cached_media ("music-fallback." + ORIGINAL));
        assert (cached.service_id == FIRST && r.state.cache_count () == 1);
        assert (r.catalog.find_media (ORIGINAL).title == "Catalogue title" && r.activity.history ("music").length == 0);
    });
    // A fresh provider reuses persisted IDs, but always obtains fresh streams.
    f.reset ();
    var direct = new Json.Object (); direct.set_boolean_member ("direct_audio", true);
    result = yield f.provider.request_page ("music", "resolve_music", ORIGINAL, direct);
    assert (result.get_string_member ("source_id") == FIRST && f.raw.resolutions[ORIGINAL] == 0 && f.raw.searches == 0);
    assert (f.raw.last_direct && f.raw.resolutions[FIRST] == 1);
    f.provider.invalidate_resolution ("resolve_music", ORIGINAL);
    yield f.provider.request_page ("music", "resolve_music", ORIGINAL, direct);
    assert (f.raw.resolutions[FIRST] == 2);
    // If a remembered source disappears, one remaining candidate can replace it.
    f.reset (); f.raw.block_first = true;
    result = yield f.provider.request ("music", "resolve_music", ORIGINAL);
    assert (result.get_string_member ("source_id") == SECOND);
    assert (f.raw.resolutions[ORIGINAL] == 0 && f.raw.resolutions[FIRST] == 1 && f.raw.resolutions[SECOND] == 1);
    yield f.clear (); yield f.uncached ();
    f.reset ();
    yield f.provider.request ("music", "resolve_music", ORIGINAL);
    assert (f.raw.resolutions[ORIGINAL] == 1 && f.raw.searches == 1);
    var player = new FakePlayer (); var coordinator = new PlaybackCoordinator (f.library, f.provider, player);
    yield coordinator.restore ();
    yield coordinator.add (f.source, "music", true);
    assert (coordinator.loaded && coordinator.current_item.id == ORIGINAL && player.loaded_title == "Catalogue title");
    assert (coordinator.current_item.artwork_uri.contains (ORIGINAL));
    yield coordinator.checkpoint (true);
    yield f.library.run ((r) => {
        var queue = r.state.queue ("music");
        assert (queue.entries.length == 1 && r.catalog.get_media (queue.entries[0].media_id).service_id == ORIGINAL);
        var history = r.activity.history ("music");
        assert (history.length == 1 && r.catalog.get_media (history[0].media_id).service_id == ORIGINAL);
    });
    yield coordinator.close ();
    yield f.close ();
}

private async void failure_checks () throws Error {
    var f = new Fixture (); yield f.open ();
    f.raw.block_candidates = true;
    try { yield f.provider.request ("music", "resolve_music", ORIGINAL); assert_not_reached (); }
    catch (HelperError.AGE_RESTRICTED expected) { assert (!expected.message.contains ("PRIVATE")); }
    assert (f.raw.resolutions[FIRST] == 1 && f.raw.resolutions[SECOND] == 1 && f.raw.resolutions["ddddddddddd"] == 0);
    try { yield f.provider.request ("music", "resolve_music", ORIGINAL); assert_not_reached (); }
    catch (HelperError.AGE_RESTRICTED expected) {}
    assert (f.raw.resolutions[ORIGINAL] == 1 && f.raw.searches == 1);
    f.reset ();
    try { yield f.provider.request ("music", "resolve_music", ORIGINAL); assert_not_reached (); }
    catch (HelperError.AGE_RESTRICTED expected) {}
    assert (f.raw.resolutions[ORIGINAL] == 0 && f.raw.searches == 0);
    // Explicit Retry bypasses a negative cache and searches again.
    f.provider.invalidate_resolution ("resolve_music", ORIGINAL);
    var result = yield f.provider.request ("music", "resolve_music", ORIGINAL);
    assert (result.get_string_member ("source_id") == FIRST);
    yield f.library.run ((r) => {
        var original = r.catalog.find_media (ORIGINAL);
        r.state.cache ("music-fallback." + ORIGINAL, original.id, get_real_time () + 50000);
    });
    yield tick (100); f.reset ();
    yield f.provider.request ("music", "resolve_music", ORIGINAL);
    assert (f.raw.resolutions[ORIGINAL] == 1);
    yield f.clear (); f.reset (); f.raw.network_failure = true;
    try { yield f.provider.request ("music", "resolve_music", ORIGINAL); assert_not_reached (); }
    catch (HelperError.NETWORK expected) {}
    assert (f.raw.searches == 0); yield f.uncached ();
    f.reset (); f.raw.video_restricted = true;
    try { yield f.provider.request ("video", "resolve_video", ORIGINAL); assert_not_reached (); }
    catch (HelperError.AGE_RESTRICTED expected) {}
    assert (f.raw.searches == 0); yield f.uncached ();
    f.reset (); f.raw.original_works = true;
    result = yield f.provider.request ("music", "resolve_music", ORIGINAL);
    assert (!result.has_member ("source_id") && f.raw.searches == 0); yield f.uncached ();
    f.reset (); f.raw.wrong_identity = true;
    try { yield f.provider.request ("music", "resolve_music", ORIGINAL); assert_not_reached (); }
    catch (HelperError.PROTOCOL expected) {}
    assert (f.raw.resolutions[SECOND] == 0); yield f.uncached ();
    f.reset (); f.raw.wrong_duration = true;
    result = yield f.provider.request ("music", "resolve_music", ORIGINAL);
    assert (result.get_string_member ("source_id") == SECOND);
    yield f.close ();
}

private async void cancellation_checks () throws Error {
    var f = new Fixture (); yield f.open ();
    f.raw.hold_operation = "music_alternatives";
    var cancel = new Cancellable (); bool done = false; Error? failure = null;
    f.provider.request.begin ("music", "resolve_music", ORIGINAL, cancel, (source, result) => {
        try { f.provider.request.end (result); } catch (Error e) { failure = e; } done = true;
    });
    for (int i = 0; i < 200 && !f.raw.holding; i++) yield tick ();
    assert (f.raw.holding); cancel.cancel ();
    for (int i = 0; i < 200 && !done; i++) yield tick ();
    assert (done && failure is IOError.CANCELLED);
    for (int i = 0; i < 200 && !f.raw.cancelled; i++) yield tick ();
    assert (f.raw.cancelled); yield f.uncached ();
    f.reset (); f.raw.hold_operation = "music_alternatives"; f.provider.fallback_timeout_ms = 30;
    try { yield f.provider.request ("music", "resolve_music", ORIGINAL); assert_not_reached (); }
    catch (HelperError.AGE_RESTRICTED expected) {}
    yield f.uncached ();
    // Cache clearing must not repopulate durable or in-memory mappings from an older lookup.
    f.reset (); f.raw.hold_operation = "music_alternatives"; done = false; failure = null;
    f.provider.request.begin ("music", "resolve_music", ORIGINAL, null, (source, result) => {
        try { f.provider.request.end (result); } catch (Error e) { failure = e; } done = true;
    });
    for (int i = 0; i < 200 && !f.raw.holding; i++) yield tick ();
    assert (f.raw.holding); yield f.clear (); f.raw.release = true;
    for (int i = 0; i < 200 && !done; i++) yield tick ();
    assert (done && failure == null); yield f.uncached ();
    yield f.provider.request ("music", "resolve_music", ORIGINAL);
    assert (f.raw.resolutions[ORIGINAL] == 2 && f.raw.searches == 2);
    yield f.clear (); f.reset (); f.raw.hold_operation = "music_alternatives";
    var player = new FakePlayer (); var coordinator = new PlaybackCoordinator (f.library, f.provider, player);
    yield coordinator.restore ();
    bool song_done = false, video_done = false;
    coordinator.add.begin (f.source, "music", true, null, () => { song_done = true; });
    for (int i = 0; i < 200 && !f.raw.holding; i++) yield tick ();
    assert (f.raw.holding);
    var video = new MediaItem ("eeeeeeeeeee", "video", "Video");
    coordinator.add.begin (video, "video", true, null, () => { video_done = true; });
    for (int i = 0; i < 300 && (!song_done || !video_done); i++) yield tick ();
    assert (song_done && video_done && coordinator.loaded && coordinator.current_item == video && player.loads == 1);
    yield f.uncached (); yield coordinator.close (); yield f.close ();
}

private async void suite () throws Error {
    yield cache_checks ();
    yield failure_checks ();
    yield cancellation_checks ();
}

// Explicit public-network check. Provider responses and expiring stream URLs
// never reach stdout or fixtures; the sample uses no audio or video output.
private async void live_check (string id) throws Error {
    string root = DirUtils.make_tmp ("anthology-live-music-fallback-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var cancel = new Cancellable ();
    uint interrupt = Unix.signal_add (Posix.Signal.INT, () => { cancel.cancel (); return Source.CONTINUE; });
    uint terminate = Unix.signal_add (Posix.Signal.TERM, () => { cancel.cancel (); return Source.CONTINUE; });
    uint timer = 0;
    timer = Timeout.add_seconds (70, () => { timer = 0; cancel.cancel (); return Source.REMOVE; });
    Error? failure = null;
    try {
        yield library.run ((r) => {
            r.catalog.like (r.catalog.save_media (id, "song", id).id, "music");
        }, cancel);
        var provider = new MusicFallbackProvider (library, new HelperProvider ());
        var result = yield provider.request ("music", "resolve_music", id, cancel);
        ResultValidator.validate (result, "resolve_music");
        assert (result.get_string_member ("id") == id);
        stdout.printf ("Music resolution succeeded (alternative=%s).\n", result.has_member ("source_id").to_string ());
        var stream = result.get_array_member ("streams").get_object_element (0);
        string[] argv = {"mpv", "--no-config", "--load-scripts=no", "--ytdl=no", "--vo=null", "--ao=null",
            "--no-video", "--length=3", "--msg-level=all=no", "--input-terminal=no"};
        string[] headers = {};
        var fields = stream.get_object_member ("headers");
        foreach (string name in fields.get_members ())
            headers += (name + ": " + fields.get_string_member (name)).replace ("\\", "\\\\").replace (",", "\\,");
        if (headers.length > 0) argv += "--http-header-fields=" + string.joinv (",", headers);
        argv += "--"; argv += stream.get_string_member ("url");
        var process = new Subprocess.newv (argv, SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
        try { yield process.wait_check_async (cancel); }
        catch (Error e) { process.force_exit (); yield process.wait_async (null); throw e; }
        stdout.printf ("Three-second silent playback succeeded.\n");
    } catch (Error e) { failure = e; }
    finally {
        if (timer != 0) Source.remove (timer);
        Source.remove (interrupt); Source.remove (terminate);
    }
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
    if (failure != null) throw failure;
}

int main (string[] args) {
    if (args.length == 3 && args[1] == "--live") {
        var loop = new MainLoop (); int status = 0;
        live_check.begin (args[2], (source, result) => {
            try { live_check.end (result); }
            catch (Error e) { stderr.printf ("Live music fallback failed (domain=%u, code=%d).\n", e.domain, e.code); status = 1; }
            loop.quit ();
        }); loop.run (); return status;
    }
    Test.init (ref args);
    Test.add_func ("/music-fallback/matching-cache-failures-and-cancellation", () => {
        var loop = new MainLoop ();
        suite.begin ((source, result) => {
            try { suite.end (result); } catch (Error e) { error ("Music fallback fixture failed (code=%d)", e.code); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
