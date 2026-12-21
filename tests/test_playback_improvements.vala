using Anthology;

private class PreparedPlayer : SavedPlayer {
    public string? next_uri;
    public bool accelerated;
    public int hardware_changes;
    public bool seek_supported = true;
    public override bool seekable { get { return seek_supported; } }
    public override bool prepare_next (string uri) { next_uri = uri; return true; }
    public override void clear_next () { next_uri = null; }
    public override void hardware_decoding (bool enabled) { accelerated = enabled; hardware_changes++; }
    public void finish_prepared () {
        assert (next_uri != null);
        next_uri = null; seconds = 0;
        handoff (); loaded (); restarted ();
    }
}

private class PreparedPreloader : SongPreloader {
    private string root;
    public PreparedPreloader (Provider provider, string root) { base (provider); this.root = root; }
    public override async PreloadedSong fetch (MediaItem item, Cancellable cancel) throws Error {
        cancel.set_error_if_cancelled ();
        string path = Path.build_filename (root, item.id);
        FileUtils.set_contents (path, "generated audio fixture");
        var resolution = new Json.Object ();
        resolution.set_array_member ("streams", new Json.Array ());
        resolution.set_array_member ("subtitles", new Json.Array ());
        return new PreloadedSong (resolution, path);
    }
}

private class SavedPlayer : FakePlayer {
    public string? local_path;
    public string? caption_url;
    public string? rejected_open_path;
    public override void load_local (string path, bool paused = false) throws Error {
        local_path = path;
        if (path == rejected_open_path) throw new IOError.FAILED ("Fixture could not open the saved video");
        load (new Json.Object (), paused);
    }
    public override void subtitle (string? url) { caption_url = url; }
}

private class CaptionProvider : FakeProvider {
    public bool prefer_combined;
    public bool unavailable_language;
    public bool automatic_only;
    public bool missing_helper;
    public bool age_restricted;
    public int unavailable_height = -1;
    public override async Json.Object request_page (string mode, string operation, string value,
                                                  Json.Object? options = null, Cancellable? cancel = null) throws Error {
        prefer_combined = options != null && options.has_member ("prefer_combined") && options.get_boolean_member ("prefer_combined");
        if (missing_helper) throw new HelperError.MISSING_DEPENDENCY ("private provider response");
        if (age_restricted) throw new HelperError.AGE_RESTRICTED ("private provider response");
        if (operation == "resolve_video" && options != null && options.get_int_member ("height") == unavailable_height) {
            calls++;
            throw new HelperError.UNAVAILABLE ("fixture has no matching format");
        }
        var result = yield base.request_page (mode, operation, value, options, cancel);
        if (operation == "resolve_video") {
            var stream = new Json.Object ();
            stream.set_string_member ("url", "https://fixture.invalid/stream/%d".printf (calls));
            result.get_array_member ("streams").add_object_element (stream);
        }
        if (operation.has_prefix ("resolve_")) {
            var tracks = new Json.Array ();
            foreach (bool automatic in new bool[] {true, false}) {
                if (!automatic && automatic_only) continue;
                var track = new Json.Object ();
                track.set_string_member ("language", unavailable_language ? "fr" : "en");
                track.set_string_member ("format", "vtt"); track.set_boolean_member ("automatic", automatic);
                track.set_string_member ("url", automatic ? "https://fixture.invalid/auto" : "https://fixture.invalid/manual");
                tracks.add_object_element (track);
            }
            result.set_array_member ("subtitles", tracks);
        }
        return result;
    }
}

private class AdaptivePlayer : SavedPlayer {
    public string? stream_url;
    public bool metered;
    public bool stalled;
    public int height = 1080;
    public override bool network_metered { get { return metered; } }
    public override bool buffering { get { return stalled; } }
    public override int video_pixel_height { get { return height; } }
    public override void load (Json.Object resolution, bool paused = false) {
        var streams = resolution.get_array_member ("streams");
        stream_url = streams.get_length () > 0 ? streams.get_object_element (0).get_string_member ("url") : null;
        base.load (resolution, paused);
    }
}

private async void wait_ms (uint milliseconds = 10) {
    Timeout.add (milliseconds, () => { wait_ms.callback (); return Source.REMOVE; }); yield;
}

private async void handoff_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-prepared-transition-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var player = new PreparedPlayer ();
    var preloader = new PreparedPreloader (provider, root);
    var c = new PlaybackCoordinator (library, provider, player, preloader);
    yield c.restore ();
    assert (c.hardware_acceleration && player.accelerated);
    yield c.configure_hardware (false);
    assert (!c.hardware_acceleration && !player.accelerated);
    var first = new MediaItem ("aaaaaaaaaaa", "song", "First"); first.duration = 120;
    var second = new MediaItem ("bbbbbbbbbbb", "song", "Second"); second.duration = 120;
    var third = new MediaItem ("ccccccccccc", "song", "Third"); third.duration = 120;
    yield c.play_collection ({first, second, third}, "music");
    for (int i = 0; i < 100 && player.next_uri == null; i++) yield wait_ms ();
    assert (player.next_uri != null && c.current_item == first);
    assert (player.media_title == first.title);
    int stops = player.stops, calls = provider.calls;
    player.finish_prepared ();
    assert (c.current_item == second && c.loaded && player.stops == stops && provider.calls == calls);
    assert (player.media_title == second.title);
    yield wait_ms ();
    yield library.run ((r) => {
        var media = r.catalog.find_media (first.id);
        assert (r.activity.watch_state (first.id, "music").completed);
        assert (r.state.queue ("music").current_entry == c.music.current);
        assert (r.activity.history ("music").length == 2);
        assert (r.state.setting ("hardware_decoding") == "false");
    });
    for (int i = 0; i < 100 && player.next_uri == null; i++) yield wait_ms ();
    assert (player.next_uri != null);
    yield c.options ("music", false, "one");
    assert (player.next_uri == null);
    yield c.options ("music", false, "off");
    for (int i = 0; i < 100 && player.next_uri == null; i++) yield wait_ms ();
    assert (player.next_uri != null);
    yield c.edit ("music", 2, 0, true);
    assert (player.next_uri == null && c.current_item == second);
    yield c.play_collection ({first, second}, "music");
    for (int i = 0; i < 100 && player.next_uri == null; i++) yield wait_ms ();
    yield c.clear_history ();
    assert (player.next_uri != null);
    player.finish_prepared ();
    yield wait_ms ();
    yield library.run ((r) => { assert (r.activity.position (r.catalog.find_media (first.id).id, "music") == null); });
    // EOF arriving during a queue preference write must still advance normally.
    yield c.play_collection ({first, second}, "music");
    for (int i = 0; i < 100 && player.next_uri == null; i++) yield wait_ms ();
    bool options_done = false;
    c.options.begin ("music", false, "off", () => { options_done = true; });
    player.handoff ();
    for (int i = 0; i < 100 && (!options_done || c.busy || c.current_item != second); i++) yield wait_ms ();
    assert (c.loaded && c.current_item == second);
    // Some transports announce seekability after FILE_LOADED. Keep the resume
    // target until that notification rather than silently starting at zero.
    player.seek_supported = false;
    yield c.select ("music", 0, false, false, 35);
    assert (c.loaded && player.seconds == 0);
    yield c.checkpoint (true);
    yield library.run ((r) => {
        assert (r.state.queue ("music").seconds == 35);
        assert (r.activity.position (r.catalog.find_media (first.id).id, "music").seconds == 35);
    });
    yield c.retry ();
    assert (c.loaded && player.seconds == 0);
    player.seek_supported = true; player.buffer_changed ();
    assert (player.seconds == 35);
    yield c.close (); yield library.close ();
    preloader = null; c = null;
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

private async void interruption_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-interrupted-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new CaptionProvider ();
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    var video = new MediaItem ("aaaaaaaaaaa", "video", "Video");
    video.duration = 180;
    yield c.add (video, "video", true);
    assert (!provider.prefer_combined);
    c.seek (61);
    player.ended ();
    for (int i = 0; i < 200 && !c.loaded; i++) yield wait_ms ();
    assert (c.loaded && player.loads == 2 && player.position == 61 && provider.prefer_combined);
    assert (c.current_item == video);
    player.seconds = 87;
    player.failed ();
    assert (!c.loaded && !c.busy);
    yield c.play_pause ();
    assert (c.loaded && player.loads == 3 && player.position == 87 && provider.prefer_combined);
    player.seconds = 179;
    player.ended ();
    for (int i = 0; i < 200 && c.busy; i++) yield wait_ms ();
    assert (!c.loaded && player.loads == 3);
    var song = new MediaItem ("bbbbbbbbbbb", "song", "Song");
    yield c.add (song, "music", true);
    c.seek (35);
    int loads = player.loads;
    // No buffering flag, failure or EOF is emitted by a frozen player.
    for (int i = 0; i < 450 && player.loads == loads; i++) yield wait_ms (100);
    assert (c.loaded && player.loads == loads + 1 && c.current_item == song && player.position == 35);
    yield c.play_pause ();
    assert (player.paused);
    yield c.play_pause ();
    assert (!player.paused);
    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

private async void recovery_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-bounded-retry-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "Fixture"), "video", true);
    player.seconds = 43; player.failed ();
    for (int i = 0; i < 100 && c.busy; i++) yield wait_ms ();
    assert (c.loaded && player.seconds == 43);
    int calls = provider.calls;
    player.failed ();
    assert (!c.loaded && !c.busy && provider.calls == calls);
    // Stop cancels a delayed retry; it must never restart audio afterwards.
    yield c.stop ();
    yield wait_ms (1150);
    assert (provider.calls == calls && !c.loaded);
    // Desktop Next while stopped cancels backoff and keeps the new item stopped.
    yield c.retry ();
    assert (c.loaded);
    yield c.add (new MediaItem ("bbbbbbbbbbb", "video", "Next fixture"), "video");
    player.failed ();
    for (int i = 0; i < 100 && c.busy; i++) yield wait_ms ();
    player.failed (); calls = provider.calls;
    yield c.skip (false);
    yield wait_ms (1150);
    assert (!c.loaded && provider.calls == calls && c.current_item.id == "bbbbbbbbbbb");
    yield c.retry ();
    assert (c.loaded);
    player.defer_load = true;
    player.failed ();
    for (int i = 0; i < 100 && c.busy; i++) yield wait_ms ();
    assert (!c.loaded);
    calls = provider.calls;
    yield c.play_pause ();
    assert (!c.loaded && provider.calls == calls);
    // A provider call can precede the deferred backend load. Wait for each
    // retry to reach the player before simulating another interruption.
    for (int attempt = 1; attempt <= 2; attempt++) {
        int loads = player.loads;
        int64 started = get_monotonic_time ();
        player.failed ();
        for (int i = 0; i < 500 && (player.loads == loads || c.busy); i++) yield wait_ms ();
        assert (player.loads == loads + 1 && !c.busy && provider.calls == calls + attempt);
        assert (get_monotonic_time () - started >= (attempt == 1 ? 1 : 3) * TimeSpan.SECOND);
    }
    player.failed ();
    yield wait_ms (1100);
    assert (provider.calls == calls + 2); // Three automatic attempts per interruption.
    assert (c.playback_error != "");
    string final_failure = c.playback_error;
    yield wait_ms (30);
    assert (c.playback_error == final_failure);
    // The last failed attempt must preserve its current position and pause
    // state, including when no periodic checkpoint has run since it loaded.
    player.defer_load = false;
    yield c.retry ();
    for (int attempt = 0; attempt < 3; attempt++) {
        calls = provider.calls;
        player.failed ();
        for (int i = 0; i < 500 && (provider.calls == calls || c.busy || !c.loaded); i++) yield wait_ms ();
        assert (c.loaded && provider.calls == calls + 1);
    }
    player.seconds = 79; player.is_paused = true;
    player.failed ();
    assert (!c.loaded && !c.busy);
    yield c.retry ();
    assert (c.loaded && player.seconds == 79 && player.is_paused);
    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

private async void automatic_quality_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-automatic-video-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new CaptionProvider ();
    var player = new AdaptivePlayer ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    yield c.configure_video_quality (0);
    var first = new MediaItem ("aaaaaaaaaaa", "video", "Automatic fixture");
    yield c.add (first, "video", true);
    assert (c.loaded && provider.last_height == 0);
    c.subtitle (1);
    c.seek (42);
    c.set_paused (true);
    player.failed ();
    for (int i = 0; i < 100 && !c.loaded; i++) yield wait_ms ();
    assert (c.loaded && provider.last_height == 0);
    player.failed ();
    for (int i = 0; i < 200 && !c.loaded; i++) yield wait_ms ();
    assert (c.loaded && provider.last_height == 720 && c.video_height == 0);
    assert (player.paused && player.position == 42 && player.caption_url == "https://fixture.invalid/manual");

    provider.unavailable_height = 480;
    int calls = provider.calls;
    string? expired = player.stream_url;
    string? occurrence = c.video.current;
    int previous_loads = player.loads;
    player.failure_reason = PlaybackFailure.EXPIRED_STREAM;
    player.failed ();
    for (int i = 0; i < 400 && !c.loaded; i++) yield wait_ms ();
    assert (c.loaded && provider.calls == calls + 2 && provider.last_height == 720);
    assert (expired != null && player.stream_url != expired && player.stream_url != null);
    assert (c.video.current == occurrence && player.loads == previous_loads + 1);
    assert (player.caption_url == "https://fixture.invalid/manual");
    assert (player.paused && player.position == 42);
    provider.unavailable_height = -1;

    player.metered = true;
    var second = new MediaItem ("bbbbbbbbbbb", "video", "Metered fixture");
    yield c.add (second, "video", true);
    assert (c.loaded && provider.last_height == 720);
    c.seek (38);
    // A delayed lower-quality lookup must not discard a recovering stream.
    int loads = player.loads;
    int stops = player.stops;
    provider.slow = true;
    provider.response_delay_ms = 350;
    player.stalled = true;
    player.buffer_changed ();
    calls = provider.calls;
    yield wait_ms (100);
    assert (provider.calls == calls);
    for (int i = 0; i < 900 && !provider.resolving; i++) yield wait_ms ();
    assert (provider.resolving && provider.last_height == 480 && c.loaded && !c.busy);
    player.stalled = false;
    player.buffer_changed ();
    for (int i = 0; i < 100 && provider.resolving; i++) yield wait_ms ();
    assert (provider.cancelled && c.loaded && player.loads == loads && player.stops == stops);

    // If the stall persists, reuse the prepared result and the latest position.
    player.seconds = 51;
    player.stalled = true;
    player.buffer_changed ();
    for (int i = 0; i < 1000 && player.loads == loads; i++) yield wait_ms ();
    player.stalled = false;
    player.buffer_changed ();
    provider.slow = false;
    assert (provider.calls == calls + 2 && player.loads == loads + 1);
    assert (c.loaded && provider.last_height == 480 && player.position == 51 && !player.paused);
    assert (player.caption_url == "https://fixture.invalid/manual");

    // No available lower format is not a reason to reload the same stream.
    provider.unavailable_height = 360;
    stops = player.stops;
    calls = provider.calls;
    player.stalled = true;
    player.buffer_changed ();
    for (int i = 0; i < 900 && provider.calls == calls; i++) yield wait_ms ();
    player.stalled = false;
    player.buffer_changed ();
    assert (provider.calls == calls + 1 && player.stops == stops && c.loaded && c.playback_error == "");
    provider.unavailable_height = -1;

    // Live resolution has no adaptive ceiling. A switch cancels queued recovery.
    var live = new MediaItem ("ccccccccccc", "live", "Live fixture"); live.live = true;
    yield c.add (live, "video", true);
    assert (c.loaded && provider.last_operation == "resolve_live" && provider.last_height == 0);
    player.failure_reason = PlaybackFailure.NETWORK;
    player.failed ();
    for (int i = 0; i < 100 && !c.loaded; i++) yield wait_ms ();
    assert (c.loaded && provider.last_height == 0);
    player.failed ();
    yield c.add (second, "video", true);
    calls = provider.calls;
    yield wait_ms (1150);
    assert (c.loaded && c.current_item == second && provider.last_height == 720 && provider.calls == calls);
    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

private async void stopped_reconnect_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-stopped-reconnect-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    var first = new MediaItem ("aaaaaaaaaaa", "video", "First");
    var second = new MediaItem ("bbbbbbbbbbb", "video", "Second");
    yield c.play_collection ({first, second}, "video");
    player.seconds = 43;
    yield c.checkpoint (true);
    // A failed extraction arms both delayed and connectivity-driven recovery.
    provider.fail = true;
    yield c.retry ();
    assert (!c.loaded && !c.busy);
    yield c.skip (false);
    assert (c.current_item == second && !c.loaded);
    int calls = provider.calls;
    provider.fail = false;
    c.network_changed (true);
    yield wait_ms (1150);
    assert (!c.loaded && !c.busy && player.stopped && provider.calls == calls);
    // Even an unavailable stopped Next must cancel recovery for the old item.
    yield c.retry ();
    assert (c.loaded && player.seconds == 0);
    provider.fail = true;
    yield c.retry ();
    yield c.skip (false);
    calls = provider.calls;
    provider.fail = false;
    c.network_changed (true);
    yield wait_ms (1150);
    assert (!c.loaded && !c.busy && player.stopped && provider.calls == calls);
    // Next during an asynchronous backend load keeps the new occurrence
    // stopped, and a late loaded event for the old occurrence is ignored.
    player.defer_load = true;
    yield c.select ("video", 0, true);
    assert (!c.loaded && !player.stopped);
    yield c.skip (false);
    player.loaded ();
    assert (c.current_item == second && !c.loaded && player.stopped);
    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

private async void repeated_selection_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-repeated-selection-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); provider.slow = true; provider.response_delay_ms = 200;
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    var song = new MediaItem ("aaaaaaaaaaa", "song", "Song");
    int completed = 0;
    c.add.begin (song, "music", true, null, () => { completed++; });
    // Repeated presses during both queue persistence and extraction share work.
    for (int i = 0; i < 5; i++)
        c.add.begin (new MediaItem (song.id, "song", song.title), "music", true, null, () => { completed++; });
    for (int i = 0; i < 200 && !provider.resolving; i++) yield wait_ms ();
    assert (provider.resolving && c.busy);
    for (int i = 0; i < 5; i++) {
        c.add.begin (song, "music", true, null, () => { completed++; });
        c.select.begin ("music", 0, false, false, null, () => { completed++; });
    }
    for (int i = 0; i < 200 && (completed < 16 || c.busy); i++) yield wait_ms ();
    assert (completed == 16 && !c.busy && c.loaded && c.current_item.id == song.id);
    assert (!provider.cancelled && provider.calls == 1 && player.loads == 1 && c.music.tracks.length == 1);
    // Returning to the resolving song after choosing a different queue entry
    // is a newer selection, not a duplicate of the cancelled Play request.
    var second = new MediaItem ("bbbbbbbbbbb", "song", "Second");
    completed = 0;
    c.add.begin (second, "music", true, null, () => { completed++; });
    for (int i = 0; i < 200 && !provider.resolving; i++) yield wait_ms ();
    assert (provider.resolving && c.busy);
    c.select.begin ("music", 0, false, false, null, () => { completed++; });
    c.add.begin (second, "music", true, null, () => { completed++; });
    for (int i = 0; i < 200 && (completed < 3 || c.busy); i++) yield wait_ms ();
    assert (completed == 3 && c.loaded && c.current_item.id == second.id && player.loads == 2);
    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

private async void selection_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-latest-selection-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider (); provider.slow = true; provider.response_delay_ms = 200;
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    var first = new MediaItem ("aaaaaaaaaaa", "song", "First");
    var second = new MediaItem ("bbbbbbbbbbb", "song", "Second");
    var video = new MediaItem ("ccccccccccc", "video", "Video");
    bool first_done = false, second_done = false, video_done = false;
    c.add.begin (first, "music", true, null, () => { first_done = true; });
    for (int i = 0; i < 200 && !provider.resolving; i++) yield wait_ms ();
    assert (provider.resolving && c.busy);
    c.add.begin (second, "music", true, null, () => { second_done = true; });
    c.add.begin (video, "video", true, null, () => { video_done = true; });
    for (int i = 0; i < 200 && (!first_done || !second_done || !video_done); i++) yield wait_ms ();
    assert (first_done && second_done && video_done && provider.cancelled);
    assert (!c.busy && c.loaded && c.current_item == video && player.loads == 1);
    // A new collection selection also survives an in-flight queue selection.
    first_done = second_done = false;
    c.select.begin ("music", 0, false, false, null, () => { first_done = true; });
    for (int i = 0; i < 200 && !provider.resolving; i++) yield wait_ms ();
    c.play_collection.begin ({second}, "music", false, null, () => { second_done = true; });
    for (int i = 0; i < 200 && (!first_done || !second_done); i++) yield wait_ms ();
    assert (first_done && second_done && c.loaded && c.current_item == second && player.loads == 2);
    // Stop cancels extraction and invalidates earlier waiting selections.
    first_done = video_done = false;
    c.add.begin (first, "music", true, null, () => { first_done = true; });
    for (int i = 0; i < 200 && !provider.resolving; i++) yield wait_ms ();
    c.add.begin (video, "video", true, null, () => { video_done = true; });
    yield c.stop ();
    for (int i = 0; i < 200 && (!first_done || !video_done); i++) yield wait_ms ();
    assert (first_done && video_done && !c.loaded && !c.busy && player.loads == 2);
    assert (!c.can_cancel_opening && c.status_text == "");
    // A choice made during persistence must supersede it before extraction.
    first_done = second_done = false;
    c.add.begin (first, "music", true, null, () => { first_done = true; });
    c.add.begin (second, "music", true, null, () => { second_done = true; });
    for (int i = 0; i < 200 && (!first_done || !second_done); i++) yield wait_ms ();
    assert (first_done && second_done && c.current_item == second && c.loaded && player.loads == 3);
    // A retry still checkpointing must not load after a newer selection arrives.
    first_done = video_done = false;
    c.retry.begin (false, null, () => { first_done = true; });
    c.add.begin (video, "video", true, null, () => { video_done = true; });
    for (int i = 0; i < 200 && (!first_done || !video_done); i++) yield wait_ms ();
    assert (first_done && video_done && c.loaded && c.current_item == video && player.loads == 4);
    // A deferred EOF cannot supersede a newer choice waiting for a queue write.
    yield c.play_collection ({first, second}, "music");
    first_done = video_done = false;
    c.options.begin ("music", false, "off", () => { first_done = true; });
    player.ended ();
    c.add.begin (video, "video", true, null, () => { video_done = true; });
    for (int i = 0; i < 200 && (!first_done || !video_done); i++) yield wait_ms ();
    assert (first_done && video_done && c.loaded && c.current_item == video && player.loads == 6);
    // An EOF already checkpointing also yields to the newer explicit choice.
    yield c.play_collection ({first, second}, "music");
    first_done = video_done = false;
    c.advance.begin (true, false, false, () => { first_done = true; });
    c.add.begin (video, "video", true, null, () => { video_done = true; });
    for (int i = 0; i < 200 && (!first_done || !video_done); i++) yield wait_ms ();
    assert (first_done && video_done && c.loaded && c.current_item == video && player.loads == 8);
    // Closing drains the current operation and rejects waiting selections.
    first_done = video_done = false;
    c.add.begin (first, "music", true, null, () => { first_done = true; });
    for (int i = 0; i < 200 && !provider.resolving; i++) yield wait_ms ();
    c.add.begin (video, "video", true, null, () => { video_done = true; });
    yield c.close ();
    for (int i = 0; i < 200 && (!first_done || !video_done); i++) yield wait_ms ();
    assert (first_done && video_done && player.closed && player.loads == 8);
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

private string[] upcoming_entries (PlaybackQueue queue) {
    string[] result = {};
    foreach (int index in queue.upcoming (queue.tracks.length, true)) result += queue.tracks[index].entry.id;
    return result;
}

private void assert_upcoming_order (PlaybackQueue queue, string[] expected) {
    string[] actual = upcoming_entries (queue);
    assert (actual.length == expected.length);
    for (int i = 0; i < expected.length; i++) assert (actual[i] == expected[i]);
}

private async void queue_menu_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-queue-menu-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore (); yield c.configure_music_preload (0);
    var first = new MediaItem ("aaaaaaaaaaa", "song", "Duplicate fixture song");
    var second = new MediaItem ("bbbbbbbbbbb", "song", "Second fixture song");
    var third = new MediaItem ("ccccccccccc", "song", "Third fixture song");
    yield c.play_collection ({first, first, second, third}, "music");
    string current = c.music.current;
    string duplicate = c.music.tracks[1].entry.id;
    assert (duplicate != current && c.music.tracks[1].item.id == c.current_item.id);
    int loads = player.loads;
    string[] order = upcoming_entries (c.music);
    // First upcoming cannot be moved above current; last cannot move beyond end.
    yield c.edit_entry ("music", order[0], -1, false, true);
    yield c.edit_entry ("music", order[2], 1, false, true);
    assert_upcoming_order (c.music, order);
    yield c.edit_entry ("music", order[1], -1, false, true);
    assert_upcoming_order (c.music, {order[1], order[0], order[2]});
    assert (c.music.current == current && c.loaded && player.loads == loads);
    yield library.run ((r) => {
        var saved = r.state.queue ("music");
        assert (saved.current_entry == current && saved.entries.length == c.music.tracks.length);
        for (int i = 0; i < saved.entries.length; i++) assert (saved.entries[i].id == c.music.tracks[i].entry.id);
    });
    // Shuffle edits follow the displayed plan, even after a short preload read.
    yield c.options ("music", true, "off");
    order = upcoming_entries (c.music);
    c.music.upcoming (1); assert_upcoming_order (c.music, order);
    yield c.edit_entry ("music", order[1], -1, false, true);
    assert_upcoming_order (c.music, {order[1], order[0], order[2]});
    assert (c.music.tracks[c.music.next ()].entry.id == order[1] && c.music.current == current);
    yield library.run ((r) => {
        var saved = r.state.queue ("music");
        for (int i = 0; i < saved.entries.length; i++) assert (saved.entries[i].id == c.music.tracks[i].entry.id);
    });
    // Operations use occurrence identity, so removing a duplicate keeps current.
    yield c.edit_entry ("music", duplicate, 0, true, true);
    yield c.edit_entry ("music", duplicate, 0, true, true);
    assert (c.music.tracks.length == 3 && c.music.entry_index (duplicate) < 0 && c.music.current == current);
    assert (c.loaded && player.loads == loads);
    // Repeat-all neighbors may wrap across physical indices without crossing current.
    var wrapped = new PlaybackQueue (); wrapped.tracks = c.music.tracks.copy (); wrapped.repeat_mode = "all"; wrapped.select (1);
    string wrapped_current = wrapped.current;
    order = upcoming_entries (wrapped);
    assert (!wrapped.move_upcoming (order[0], -1) && !wrapped.move_upcoming (order[1], 1));
    assert (wrapped.move_upcoming (order[1], -1));
    assert_upcoming_order (wrapped, {order[1], order[0]});
    assert (wrapped.current == wrapped_current && wrapped.tracks[wrapped.next ()].entry.id == order[1]);
    // The planned order also survives the end of a complete shuffle cycle.
    var cycle = new PlaybackQueue (); cycle.tracks = c.music.tracks.copy (); cycle.shuffle = true; cycle.repeat_mode = "all";
    for (int i = 0; i < cycle.tracks.length; i++) cycle.select (i);
    order = upcoming_entries (cycle); cycle.upcoming (1); assert_upcoming_order (cycle, order);
    assert (cycle.move_upcoming (order[1], -1));
    assert_upcoming_order (cycle, {order[1], order[0]});
    assert (cycle.tracks[cycle.next ()].entry.id == order[1]);
    // Queues with no selected occurrence can still be reordered and selected.
    var unselected = new PlaybackQueue (); unselected.tracks = c.music.tracks.copy (); unselected.shuffle = true;
    order = upcoming_entries (unselected);
    assert (!unselected.move_upcoming (order[0], -1) && unselected.move_upcoming (order[1], -1));
    assert_upcoming_order (unselected, {order[1], order[0], order[2]});
    unselected.select (0); assert_upcoming_order (unselected, {order[0], order[2]});
    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

private async void checkpoint_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-position-checkpoint-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield c.restore ();
    yield c.play_collection ({new MediaItem ("aaaaaaaaaaa", "video", "First"),
        new MediaItem ("bbbbbbbbbbb", "video", "Second"), new MediaItem ("ccccccccccc", "video", "Third")}, "video");
    Storage.QueueSnapshot? before = null;
    yield library.run ((r) => { before = r.state.queue ("video"); });
    player.seconds = 42;
    yield c.checkpoint (true);
    yield library.run ((r) => {
        var after = r.state.queue ("video");
        assert (after.seconds == 42 && after.current_entry == before.current_entry);
        assert (after.entries.length == before.entries.length);
        for (int i = 0; i < after.entries.length; i++) {
            assert (after.entries[i].id == before.entries[i].id);
            assert (after.entries[i].revision == before.entries[i].revision);
            assert (after.entries[i].modified_at == before.entries[i].modified_at);
        }
        // Saving an unchanged structure is also a no-op for occurrences.
        r.state.save_queue ("video", after);
        var unchanged = r.state.queue ("video");
        for (int i = 0; i < unchanged.entries.length; i++) assert (unchanged.entries[i].revision == before.entries[i].revision);
    });
    // Swapping later occurrences revises only those whose order changes.
    yield c.edit ("video", 2, -1);
    yield library.run ((r) => {
        var edited = r.state.queue ("video");
        assert (edited.entries[0].revision == before.entries[0].revision);
        assert (edited.entries[1].id == before.entries[2].id && edited.entries[1].revision > before.entries[2].revision);
    });
    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

private async void saved_playback_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-saved-playback-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    string video_path = Path.build_filename (root, "video.webm");
    string high_video_path = Path.build_filename (root, "video-1080.webm");
    string audio_path = Path.build_filename (root, "audio.webm");
    FileUtils.set_contents (video_path, "saved video fixture"); FileUtils.set_contents (audio_path, "saved audio fixture");
    FileUtils.set_contents (high_video_path, "saved high-quality fixture");
    string video_fingerprint = Storage.FileSafety.fingerprint (video_path);
    string high_fingerprint = Storage.FileSafety.fingerprint (high_video_path);
    string audio_fingerprint = Storage.FileSafety.fingerprint (audio_path);
    string high_job = "", audio_job = "";
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        var video = r.catalog.save_media ("aaaaaaaaaaa", "video", "Saved video");
        var song = r.catalog.save_media ("bbbbbbbbbbb", "song", "Saved song");
        var file = r.downloads.register_file (video.id, "video", 720, video_path, 19, true);
        r.downloads.set_fingerprint (file.id, video_fingerprint);
        file = r.downloads.register_file (video.id, "video", 1080, high_video_path, 26, true);
        r.downloads.set_fingerprint (file.id, high_fingerprint);
        high_job = r.downloads.request (video.id, "video", 1080, root, null, true).id;
        r.downloads.transition (high_job, "running");
        r.downloads.finish_job (high_job, file.id);
        file = r.downloads.register_file (song.id, "audio", 0, audio_path, 19, true);
        r.downloads.set_fingerprint (file.id, audio_fingerprint);
        audio_job = r.downloads.request (song.id, "audio", 0, root, null, true).id;
        r.downloads.transition (audio_job, "running");
        r.downloads.finish_job (audio_job, file.id);
    });
    var provider = new FakeProvider (); provider.fail = true;
    var player = new SavedPlayer ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore (); yield c.configure_music_preload (0);
    var video_item = new MediaItem ("aaaaaaaaaaa", "video", "Saved video");
    var song_item = new MediaItem ("bbbbbbbbbbb", "song", "Saved song");
    yield c.configure_video_quality (720);
    yield c.add (video_item, "video", true);
    assert (c.loaded && player.local_path == video_path && provider.calls == 0);
    assert (player.loaded_title == "Saved video");
    yield c.play_download (video_item, "video", high_job);
    assert (c.loaded && player.local_path == high_video_path && provider.calls == 0);
    yield c.retry ();
    assert (c.loaded && player.local_path == high_video_path && provider.calls == 0);
    c.seek (31);
    yield c.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    var prepared_player = new PreparedPlayer ();
    player = prepared_player;
    c = new PlaybackCoordinator (library, provider, player, new PreparedPreloader (provider, root));
    yield c.restore ();
    assert (!c.loaded && c.video.seconds == 31);
    yield c.play_pause ();
    assert (c.loaded && player.local_path == high_video_path && player.position == 31 && provider.calls == 0);
    yield c.play_download (song_item, "music", audio_job);
    assert (c.loaded && player.local_path == audio_path && provider.calls == 0);
    assert (player.loaded_title == "Saved song");
    // A prepared song following a download must not inherit the previous
    // file's local source flag or skip recovery when it ends prematurely.
    provider.fail = false;
    yield c.configure_music_preload (1);
    var prepared = new MediaItem ("ccccccccccc", "song", "Prepared song");
    prepared.duration = 120;
    yield c.play_collection ({song_item, prepared}, "music");
    for (int i = 0; i < 200 && prepared_player.next_uri == null; i++) yield wait_ms ();
    assert (prepared_player.next_uri != null && provider.calls == 0);
    prepared_player.finish_prepared ();
    assert (c.current_item == prepared && c.loaded);
    player.seconds = 47;
    player.ended ();
    for (int i = 0; i < 200 && (c.busy || !c.loaded); i++) yield wait_ms ();
    assert (c.current_item == prepared && c.loaded && player.seconds == 47 && provider.calls == 1);
    yield c.configure_music_preload (0);
    // A video download cannot satisfy a stricter video quality policy.
    yield c.configure_video_quality (360);
    yield c.add (video_item, "video", true);
    assert (c.loaded && provider.calls > 0 && provider.last_height == 360);
    int calls = provider.calls;
    // Modified files are retained on disk and rejected for offline playback.
    FileUtils.set_contents (audio_path, "user modified audio");
    yield c.add (song_item, "music", true);
    assert (c.loaded && provider.calls > calls);
    string contents; FileUtils.get_contents (audio_path, out contents); assert (contents == "user modified audio");
    calls = provider.calls;
    if (Posix.geteuid () != 0) {
        assert (FileUtils.chmod (high_video_path, 0000) == 0);
        yield c.configure_video_quality (1080);
        yield c.select ("video", 0);
        assert (c.loaded && player.local_path == video_path && provider.calls == calls);
        assert (FileUtils.chmod (video_path, 0000) == 0);
        yield c.select ("video", 0);
        assert (c.loaded && provider.calls > calls);
        calls = provider.calls;
        yield c.play_download (video_item, "video", high_job);
        assert (!c.loaded && c.playback_error.contains ("downloaded file") && provider.calls == calls);
        yield library.run ((r) => { assert (r.downloads.job (high_job).state == "completed"); });
        assert (FileUtils.chmod (video_path, 0600) == 0);
        assert (FileUtils.chmod (high_video_path, 0600) == 0);
    }
    yield c.configure_video_quality (1080);
    provider.fail = true;
    player.failure_reason = PlaybackFailure.INVALID_MEDIA;
    player.failing_loads = 1;
    yield c.add (video_item, "video", true);
    for (int i = 0; i < 200 && (!c.loaded || c.busy); i++) yield wait_ms ();
    assert (c.loaded && player.local_path == video_path && provider.calls == calls);

    // Explicit playback still attempts the selected download after automatic fallback rejected it.
    player.failing_loads = 1;
    yield c.play_download (video_item, "video", high_job);
    assert (!c.loaded && player.local_path == high_video_path && provider.calls == calls);
    yield c.close ();

    player = new SavedPlayer ();
    player.rejected_open_path = high_video_path;
    c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    yield c.add (video_item, "video", true);
    assert (c.loaded && player.local_path == video_path && provider.calls == calls);

    provider.fail = false;
    FileUtils.unlink (video_path);
    FileUtils.unlink (high_video_path);
    yield c.add (video_item, "video", true);
    assert (c.loaded && provider.calls > calls);
    yield c.close (); yield library.close ();
    FileUtils.unlink (audio_path);
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

private async void caption_and_failure_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-caption-preferences-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new CaptionProvider ();
    var player = new SavedPlayer ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "Caption fixture"), "video", true);
    assert (!c.subtitles_enabled && c.selected_subtitle == 0);
    c.subtitle (1);
    assert (player.caption_url == "https://fixture.invalid/manual");
    yield c.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    player = new SavedPlayer (); c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    assert (c.subtitles_enabled && c.subtitle_language == "en");
    yield c.select ("video", 0);
    assert (c.selected_subtitle == 1 && player.caption_url == "https://fixture.invalid/manual");
    provider.unavailable_language = true;
    yield c.retry ();
    assert (c.selected_subtitle == 0 && player.caption_url == null && c.subtitles_enabled && c.subtitle_language == "en");
    provider.unavailable_language = false; provider.automatic_only = true;
    yield c.retry ();
    assert (c.selected_subtitle == 1 && player.caption_url == "https://fixture.invalid/auto");
    c.subtitle (0);
    provider.missing_helper = true;
    yield c.retry ();
    assert (!c.loaded && c.playback_error != "" && c.helper_error);
    string failure = c.playback_error;
    yield wait_ms (30); c.changed ();
    assert (c.playback_error == failure && !failure.contains ("private"));
    bool diagnostics_requested = false;
    c.helper_diagnostics_requested.connect (() => { diagnostics_requested = true; });
    c.show_helper_diagnostics (); assert (diagnostics_requested);
    c.dismiss_playback_error (); assert (c.playback_error == "");
    provider.missing_helper = false;
    yield c.retry ();
    assert (c.loaded && c.playback_error == "" && !c.subtitles_enabled && c.selected_subtitle == 0);
    provider.age_restricted = true;
    yield c.retry ();
    assert (!c.loaded && !c.busy && !c.helper_error && c.playback_error.contains ("age confirmation"));
    assert (!c.playback_error.contains ("private"));
    provider.age_restricted = false;
    yield c.add (new MediaItem ("bbbbbbbbbbb", "song", "Unrestricted song"), "music", true);
    assert (c.loaded && c.playback_error == "");
    yield library.run ((r) => {
        assert (r.state.setting ("subtitle_language") == "en" && r.state.setting ("subtitle_enabled") == "false");
        assert (r.state.setting ("window_width") == "1240" && r.state.setting ("window_height") == "820");
        r.state.set_setting ("window_width", "600"); r.state.set_setting ("window_height", "500");
        r.state.set_setting ("window_maximized", "true");
        bool refused = false; try { r.state.set_setting ("subtitle_language", "https://private.invalid"); } catch (Error expected) { refused = true; }
        assert (refused);
    });
    yield c.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        assert (r.state.setting ("window_width") == "600" && r.state.setting ("window_height") == "500" && r.state.setting ("window_maximized") == "true");
    });
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

private void errors () {
    assert (PlaybackCoordinator.error_message (new HelperError.MISSING_DEPENDENCY ("private")).contains ("Update Anthology"));
    assert (PlaybackCoordinator.error_message (new HelperError.TIMEOUT ("private")) !=
        PlaybackCoordinator.error_message (new HelperError.UNAVAILABLE ("private")));
    assert (!PlaybackCoordinator.error_message (new HelperError.PROVIDER ("private")).contains ("private"));
}

private async void first_playback_checks () throws Error {
    string root = DirUtils.make_tmp ("anthology-first-playback-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var player = new FakePlayer (); player.defer_load = true;
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "Fixture"), "video", true);
    assert (!c.loaded && c.can_cancel_opening);
    player.loaded ();
    assert (c.loaded && c.can_cancel_opening && c.status_text != "");
    yield c.checkpoint (true);
    yield library.run ((r) => {
        assert (r.activity.history ("video").length == 0);
        var media = r.catalog.find_media ("aaaaaaaaaaa");
        assert (r.activity.position (media.id, "video") == null);
    });
    player.restarted ();
    player.restarted (); // Seeks and rebuffering can emit this event again.
    assert (c.loaded && !c.can_cancel_opening && c.status_text == "");
    yield library.run ((r) => { assert (r.activity.history ("video")[0].plays == 1); });

    // An initialized but paused item starts counting once the user plays it.
    yield c.select ("video", 0, false, true);
    player.loaded (); player.restarted ();
    yield library.run ((r) => { assert (r.activity.history ("video")[0].plays == 1); });
    c.set_paused (false);
    yield library.run ((r) => { assert (r.activity.history ("video")[0].plays == 2); });

    // Transport retries keep the play count. Device errors reach the UI and
    // never trigger more extraction, even on a network availability change.
    player.defer_load = false;
    yield c.retry ();
    yield library.run ((r) => { assert (r.activity.history ("video")[0].plays == 2); });
    int calls = provider.calls;
    player.failure_reason = PlaybackFailure.AUDIO_OUTPUT;
    player.failed ();
    c.network_changed (true);
    assert (!c.loaded && !c.busy && !c.can_cancel_opening && provider.calls == calls);
    assert (c.playback_error.contains ("audio device"));

    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (root);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/playback/improvements/video-cache-free-space", () => {
        const uint64 MIB = 1024 * 1024;
        assert (MpvBackend.video_cache_budget (0) == 0);
        assert (MpvBackend.video_cache_budget (1088 * MIB - 1) == 0);
        assert (MpvBackend.video_cache_budget (1088 * MIB) == 64 * MIB);
        assert (MpvBackend.video_cache_budget (1152 * MIB) == 128 * MIB);
        assert (MpvBackend.video_cache_budget (uint64.MAX) == 512 * MIB);
    });
    Test.add_func ("/playback/improvements/errors", errors);
    Test.add_func ("/playback/improvements/interruption", () => {
        var loop = new MainLoop ();
        interruption_checks.begin ((source, result) => {
            try { interruption_checks.end (result); } catch (Error e) { error ("Interruption fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/improvements/qualifying-first-playback", () => {
        var loop = new MainLoop ();
        first_playback_checks.begin ((source, result) => {
            try { first_playback_checks.end (result); } catch (Error e) { error ("First playback fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/improvements/position-checkpoint", () => {
        var loop = new MainLoop ();
        checkpoint_checks.begin ((source, result) => {
            try { checkpoint_checks.end (result); } catch (Error e) { error ("Checkpoint fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/improvements/saved-download-playback", () => {
        var loop = new MainLoop ();
        saved_playback_checks.begin ((source, result) => {
            try { saved_playback_checks.end (result); } catch (Error e) { error ("Saved playback fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/improvements/caption-preferences-and-persistent-errors", () => {
        var loop = new MainLoop ();
        caption_and_failure_checks.begin ((source, result) => {
            try { caption_and_failure_checks.end (result); } catch (Error e) { error ("Caption/error fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/improvements/queue-menu-order", () => {
        var loop = new MainLoop ();
        queue_menu_checks.begin ((source, result) => {
            try { queue_menu_checks.end (result); } catch (Error e) { error ("Queue menu fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/improvements/repeated-selection", () => {
        var loop = new MainLoop ();
        repeated_selection_checks.begin ((source, result) => {
            try { repeated_selection_checks.end (result); } catch (Error e) { error ("Repeated selection fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/improvements/latest-selection", () => {
        var loop = new MainLoop ();
        selection_checks.begin ((source, result) => {
            try { selection_checks.end (result); } catch (Error e) { error ("Selection fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/improvements/prepared-transition", () => {
        var loop = new MainLoop ();
        handoff_checks.begin ((source, result) => {
            try { handoff_checks.end (result); } catch (Error e) { error ("Prepared transition fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/improvements/bounded-recovery", () => {
        var loop = new MainLoop ();
        recovery_checks.begin ((source, result) => {
            try { recovery_checks.end (result); } catch (Error e) { error ("Recovery fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/improvements/automatic-video-quality", () => {
        var loop = new MainLoop ();
        automatic_quality_checks.begin ((source, result) => {
            try { automatic_quality_checks.end (result); } catch (Error e) { error ("Automatic quality fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/improvements/stopped-reconnect", () => {
        var loop = new MainLoop ();
        stopped_reconnect_checks.begin ((source, result) => {
            try { stopped_reconnect_checks.end (result); } catch (Error e) { error ("Stopped reconnect fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
