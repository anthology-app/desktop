using Anthology;

[CCode (cname = "anthology_test_reset_counters", cheader_filename = "performance-counters.h")]
private extern void reset_counters ();
[CCode (cname = "anthology_test_sql_prepares", cheader_filename = "performance-counters.h")]
private extern int sql_prepares ();

class CandidateProvider : Provider {
    public int calls;
    public int artist_calls;
    public int active;
    public int peak;
    public bool fail;
    public bool slow;
    public bool invalid;
    public bool cancelled;
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        calls++; active++; peak = int.max (peak, active);
        if (operation == "artist") artist_calls++;
        try {
            assert (operation in new string[] {"related", "channel", "artist"});
            assert (!value.contains ("://"));
            if (slow) {
                Timeout.add (50, () => { request.callback (); return Source.REMOVE; }); yield;
            }
            if (cancel != null && cancel.is_cancelled ()) { cancelled = true; cancel.set_error_if_cancelled (); }
            if (fail) throw new HelperError.NETWORK ("fixture offline");
            var parser = new Json.Parser ();
            parser.load_from_data ("""{"items":[
                {"id":"aaaaaaaaaaa","kind":"video","title":"First fixture","is_live":false,"shorts_status":"regular","creators":[{"id":"UCalpha","name":"Alpha"}]},
                {"id":"bbbbbbbbbbb","kind":"video","title":"Second fixture","is_live":false,"shorts_status":"regular","creators":[{"id":"UCalpha","name":"Alpha"}]},
                {"id":"ccccccccccc","kind":"song","title":"Third fixture","is_live":false,"shorts_status":"unknown","creators":[{"id":"UCbeta","name":"Beta"}]},
                {"id":"aaaaaaaaaaa","kind":"video","title":"First fixture","is_live":false,"shorts_status":"regular","creators":[{"id":"UCalpha","name":"Alpha"}]}
            ],"continuation":null,"complete":true}""");
            var result = parser.get_root ().get_object ();
            if (invalid) result.get_array_member ("items").get_object_element (0).set_string_member ("shorts_status", "short");
            return result;
        } finally { active--; }
    }
}

class BatchProvider : Provider {
    public bool gated;
    public bool released;
    public bool started;
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        assert (operation == "related");
        started = true;
        while (gated && !released) {
            if (cancel != null) cancel.set_error_if_cancelled ();
            Timeout.add (5, () => { request.callback (); return Source.REMOVE; }); yield;
        }
        var items = new Json.Array ();
        for (int i = 1; i <= 30; i++) {
            var item = new Json.Object ();
            item.set_string_member ("id", "%011d".printf (i));
            item.set_string_member ("kind", mode == "music" ? "song" : "video");
            item.set_string_member ("title", "Batch fixture %d".printf (i));
            item.set_boolean_member ("is_live", false);
            item.set_string_member ("shorts_status", "unknown");
            var creators = new Json.Array ();
            var creator = new Json.Object ();
            creator.set_string_member ("id", "UCfixture%d".printf (i % 5));
            creator.set_string_member ("name", "Fixture artist"); creators.add_object_element (creator);
            item.set_array_member ("creators", creators); items.add_object_element (item);
        }
        var result = new Json.Object ();
        result.set_array_member ("items", items); result.set_null_member ("continuation");
        result.set_boolean_member ("complete", true);
        return result;
    }
}

private bool contains (HomeFeed feed, string id) {
    foreach (var card in feed.cards) if (card.item.id == id) return true;
    return false;
}

private async void wait_suggestions (PlaybackCoordinator c) {
    while (c.loading_suggestions || c.busy) {
        Timeout.add (1, () => { wait_suggestions.callback (); return Source.REMOVE; }); yield;
    }
}

private async void wait_provider (BatchProvider provider) {
    while (!provider.started) {
        Timeout.add (1, () => { wait_provider.callback (); return Source.REMOVE; }); yield;
    }
}

private async void manual_autoplay () throws Error {
    string directory = DirUtils.make_tmp ("anthology-manual-autoplay-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    foreach (string section in new string[] {"music", "video"}) {
        var provider = new BatchProvider ();
        var player = new FakePlayer ();
        var c = new PlaybackCoordinator (library, new FakeProvider (), player);
        yield c.restore (); yield c.configure_music_preload (0);
        yield c.set_autoplay (section, true);
        var seed = new MediaItem ("aaaaaaaaaaa", section == "music" ? "song" : "video", "Seed");
        yield c.play_collection ({seed}, section);
        // Attach recommendations after starting, so Next must fetch its own batch.
        c.recommendations = new RecommendationService (library, provider);
        var desktop = new MprisPlayer (c);
        assert (desktop.can_go_next);
        player.seconds = 27;
        if (section == "music") yield c.advance ();
        else { c.set_paused (true); yield desktop.next (); }
        assert (c.loaded && c.current_item.id != seed.id && c.queue (section).index () == (section == "video" ? 0 : 1));
        assert (c.queue (section).tracks.length == (section == "video" ? 1 : PlaybackCoordinator.AUTOPLAY_BATCH + 1));
        assert (player.paused == (section == "video"));
        yield library.run ((r) => {
            var position = r.activity.position (r.catalog.find_media (seed.id).id, section);
            assert (position != null && position.seconds == 27 && !position.completed);
        });
        // An explicit queued item still wins over generated suggestions.
        var chosen = new MediaItem ("zzzzzzzzzzz", seed.kind, "Chosen next");
        yield c.add (chosen, section);
        yield c.advance ();
        assert (c.current_item == chosen);
        yield c.set_autoplay (section, false);
        yield wait_suggestions (c);
        yield c.play_collection ({seed}, section);
        assert (!desktop.can_go_next);
        yield c.advance ();
        assert (!c.loaded && c.queue (section).tracks.length == 1);
        yield c.close ();
    }
    yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void autoplay_selection () throws Error {
    string directory = DirUtils.make_tmp ("anthology-autoplay-selection-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new BatchProvider (); provider.gated = true;
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield c.restore (); yield c.configure_music_preload (0);
    yield c.set_autoplay ("music", true);
    yield c.add (new MediaItem ("aaaaaaaaaaa", "song", "Seed"), "music", true);
    c.recommendations = new RecommendationService (library, provider);
    bool done = false;
    c.advance.begin (false, false, false, () => { done = true; });
    yield wait_provider (provider);
    assert (!c.busy && c.loading_suggestions && !done);
    var chosen = new MediaItem ("zzzzzzzzzzz", "song", "Single click selection");
    yield c.add (chosen, "music", true);
    // Selecting a song can finish cancellation of the obsolete request before
    // its queue writes complete. Playback must succeed regardless of that order.
    assert (c.loaded && c.current_item == chosen);
    provider.released = true;
    while (!done) {
        Timeout.add (1, () => { autoplay_selection.callback (); return Source.REMOVE; }); yield;
    }
    yield wait_suggestions (c);
    assert (c.loaded && c.current_item == chosen && c.music.index () == 1);
    yield c.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void autoplay_batches () throws Error {
    string directory = DirUtils.make_tmp ("anthology-autoplay-batches-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new BatchProvider ();
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, new FakeProvider (), player);
    c.recommendations = new RecommendationService (library, provider);
    yield c.restore (); yield c.configure_music_preload (0);
    yield c.set_autoplay ("music", true);
    provider.gated = true;
    yield c.add (new MediaItem ("aaaaaaaaaaa", "song", "Seed"), "music", true);
    yield wait_provider (provider);
    bool skipped = false;
    c.advance.begin (false, false, false, () => { skipped = true; });
    assert (!skipped && c.loaded);
    provider.released = true;
    while (!skipped) {
        Timeout.add (1, () => { autoplay_batches.callback (); return Source.REMOVE; }); yield;
    }
    yield wait_suggestions (c);
    assert (c.loaded && c.music.tracks.length == PlaybackCoordinator.AUTOPLAY_BATCH + 1);
    assert (c.music.index () == 1);
    string original = c.music.tracks[0].entry.id;
    yield c.select ("music", 0);
    yield c.add (new MediaItem ("zzzzzzzzzzz", "song", "Manual choice"), "music");
    assert (c.music.tracks[1].item.id == "zzzzzzzzzzz" && !c.music.tracks[1].suggested);
    yield c.advance (true);
    assert (c.current_item.id == "zzzzzzzzzzz");
    yield wait_suggestions (c);
    // Refill starts with two remaining, while the current song keeps playing.
    provider.gated = true; provider.started = false; provider.released = false;
    yield c.select ("music", c.music.tracks.length - 3);
    yield wait_provider (provider);
    assert (c.loaded && !c.busy && c.loading_suggestions);
    int previous_length = c.music.tracks.length;
    string previous_item = c.current_item.id;
    // A natural finish during the background request must still advance.
    player.ended ();
    provider.released = true;
    yield wait_suggestions (c);
    assert (c.loaded && c.current_item.id != previous_item && c.music.tracks.length == previous_length + PlaybackCoordinator.AUTOPLAY_BATCH);
    assert (c.music.tracks[0].entry.id == original);
    var ids = new HashTable<string, bool> (str_hash, str_equal);
    foreach (var track in c.music.tracks) { assert (!ids.contains (track.item.id)); ids[track.item.id] = true; }
    // Disabling autoplay and choosing something else discards an in-flight batch.
    provider.started = false; provider.released = false;
    yield c.select ("music", c.music.tracks.length - 1);
    yield wait_provider (provider);
    previous_length = c.music.tracks.length;
    yield c.set_autoplay ("music", false);
    yield c.add (new MediaItem ("yyyyyyyyyyy", "song", "New selection"), "music", true);
    provider.released = true;
    yield wait_suggestions (c);
    assert (c.current_item.id == "yyyyyyyyyyy" && c.music.tracks.length == previous_length + 1);
    // Shutdown cancels pending recommendation work and drains its callbacks.
    provider.started = false; provider.released = false;
    yield c.set_autoplay ("music", true);
    yield wait_provider (provider);
    yield c.close ();
    assert (!c.loading_suggestions && !c.busy && player.closed);
    yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void first_feed_serialization_and_restart () throws Error {
    string directory = DirUtils.make_tmp ("anthology-home-freshness-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        var video = r.catalog.save_media ("zzzzzzzzzzz", "video", "Video seed");
        var song = r.catalog.save_media ("yyyyyyyyyyy", "song", "Music seed");
        r.catalog.like (video.id, "video"); r.catalog.like (song.id, "music");
    });
    var provider = new CandidateProvider (); provider.slow = true;
    var service = new RecommendationService (library, provider);
    bool video_done = false;
    Error? video_error = null;
    // Both requests start before either persisted freshness read can return.
    service.feed.begin ("video", false, {}, null, (source, result) => {
        try { service.feed.end (result); }
        catch (Error error) { video_error = error; }
        video_done = true;
    });
    yield service.feed ("music");
    assert (video_done && video_error == null && provider.calls > 0 && provider.peak == 1);
    int calls = provider.calls;
    yield library.run ((r) => {
        foreach (string mode in new string[] {"video", "music"}) {
            var state = r.state.refresh_check ("home." + mode);
            assert (state.checked_at > 0 && state.next_attempt > get_real_time ());
        }
    });
    yield service.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    service = new RecommendationService (library, provider);
    // Each mode independently restores its freshness without provider requests.
    yield service.feed ("video"); yield service.feed ("music");
    assert (provider.calls == calls);

    provider.fail = true;
    var feed = yield service.feed ("video", true);
    assert (feed.offline && feed.cards.length > 0);
    calls = provider.calls;
    yield library.run ((r) => { assert (r.state.refresh_check ("home.video").failures == 1); });
    yield service.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    service = new RecommendationService (library, provider);
    feed = yield service.feed ("video");
    assert (feed.offline && feed.cards.length > 0 && provider.calls == calls);
    feed = yield service.feed ("music");
    assert (!feed.offline && provider.calls == calls);
    provider.fail = false;
    feed = yield service.feed ("video", true);
    assert (!feed.offline && provider.calls > calls);
    yield library.run ((r) => { assert (r.state.refresh_check ("home.video").failures == 0); });

    yield service.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void retry_followed_artist () throws Error {
    string directory = DirUtils.make_tmp ("anthology-home-artist-retry-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => { r.catalog.follow (r.catalog.save_creator ("UCfixture", "artist", "Fixture artist").id); });
    var provider = new CandidateProvider (); provider.fail = true;
    var subscriptions = new LibraryService (library, provider);
    var service = new RecommendationService (library, provider);
    service.subscriptions = subscriptions;
    var feed = yield service.feed ("music", true);
    assert (provider.artist_calls == 1 && feed.offline && feed.cards.length == 0);
    feed = yield service.feed ("music");
    assert (provider.artist_calls == 1 && feed.offline);
    feed = yield service.local_feed ("video");
    assert (!feed.offline);
    feed = yield service.feed ("music", true);
    assert (provider.artist_calls == 2 && feed.offline);
    provider.fail = false;
    feed = yield service.feed ("music", true);
    assert (provider.artist_calls == 3 && !feed.offline && feed.cards.length > 0);
    yield service.close (); yield subscriptions.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-recommendations-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new CandidateProvider ();
    var service = new RecommendationService (library, provider);
    var empty = yield service.feed ("video");
    assert (empty.cards.length == 0 && provider.calls == 0);
    // Saved playlists alone bootstrap a new library without follows/history.
    yield library.run ((r) => {
        var saved = r.catalog.save_media ("ddddddddddd", "song", "Saved fixture");
        var playlist = r.playlists.create ("Saved fixture playlist", "music");
        r.playlists.append (playlist.id, saved.id);
        var ranked = r.recommendations.rank ("music");
        assert (ranked.length == 1 && ranked[0].media.id == saved.id && ranked[0].reason == "saved");
        r.playlists.delete_playlist (playlist.id);
    });
    string first_id = "";
    yield library.run ((r) => {
        var a = r.catalog.save_media ("aaaaaaaaaaa", "video", "First fixture"); first_id = a.id;
        var b = r.catalog.save_media ("bbbbbbbbbbb", "video", "Second fixture");
        var c = r.catalog.save_media ("ccccccccccc", "song", "Third fixture");
        var alpha = r.catalog.save_creator ("UCalpha", "channel", "Alpha");
        var beta = r.catalog.save_creator ("UCbeta", "channel", "Beta");
        r.catalog.link_creator (a.id, alpha.id); r.catalog.link_creator (b.id, alpha.id); r.catalog.link_creator (c.id, beta.id);
        r.catalog.like (a.id, "video");
        r.state.cache ("home.video.aaaaaaaaaaa", a.id, get_real_time () + RecommendationService.CACHE_AGE);
        r.state.cache ("home.video.bbbbbbbbbbb", b.id, get_real_time () + RecommendationService.CACHE_AGE);
        r.state.cache ("home.video.ccccccccccc", c.id, get_real_time () + RecommendationService.CACHE_AGE);
        var ranked = r.recommendations.rank ("video");
        assert (ranked.length == 3 && ranked[0].media.id == a.id && ranked[1].media.id == c.id);
        assert (r.recommendations.rank ("music").length == 0);
        r.catalog.like (b.id, "video");
        ranked = r.recommendations.rank ("video");
        assert (ranked[1].media.id == c.id); // Greedy creator penalty beats another liked Alpha item.
        r.catalog.like (b.id, "video", false);
        r.catalog.follow (beta.id);
        assert (r.recommendations.rank ("video")[0].media.id == c.id);
        r.catalog.follow (beta.id, false);
        r.activity.record_play (a.id, "video");
        assert (r.recommendations.rank ("video")[0].score < ranked[0].score);
    });
    var feed = yield service.feed ("video", true);
    assert (feed.cards.length == 3 && provider.calls <= RecommendationService.REQUEST_LIMIT);
    int calls = provider.calls;
    yield service.feed ("video");
    assert (provider.calls == calls); // TTL bounds automatic requests.
    yield service.feedback (feed.cards[0].item, "video");
    string dismissed = feed.cards[0].item.id;
    feed = yield service.feed ("video", true);
    assert (!contains (feed, dismissed));
    var alpha_item = new MediaItem ("bbbbbbbbbbb", "video", "Second fixture");
    alpha_item.creators = {new MediaItem ("UCalpha", "channel", "Alpha")};
    yield service.feedback (alpha_item, "video", true);
    feed = yield service.feed ("video", true);
    assert (!contains (feed, "aaaaaaaaaaa") && !contains (feed, "bbbbbbbbbbb"));
    // Stored feedback survives service/library restarts, including fresh candidates.
    yield service.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    service = new RecommendationService (library, provider);
    feed = yield service.feed ("video", true);
    assert (!contains (feed, "aaaaaaaaaaa") && !contains (feed, "bbbbbbbbbbb") && !contains (feed, dismissed));
    yield service.reset ();
    feed = yield service.feed ("video", true);
    assert (contains (feed, "aaaaaaaaaaa") && contains (feed, "bbbbbbbbbbb"));
    yield library.run ((r) => { assert (r.catalog.likes ("video").length == 1 && r.activity.history ("video").length == 1); });
    provider.fail = true;
    feed = yield service.feed ("video", true);
    assert (feed.offline && feed.cards.length == 3);
    feed = yield service.feed ("video"); assert (feed.offline);
    provider.fail = false; provider.invalid = true;
    feed = yield service.feed ("video", true);
    assert (feed.offline && feed.cards.length == 3); // Malformed/Shorts page cannot replace cached data.
    provider.invalid = false;
    // Cold Music library: follows yield candidates, with a distinct feedback namespace.
    yield library.run ((r) => { r.catalog.follow (r.catalog.save_creator ("UCmusic", "artist", "Music fixture").id); });
    calls = provider.calls;
    feed = yield service.feed ("music", true);
    assert (feed.cards.length == 3 && provider.calls - calls <= RecommendationService.REQUEST_LIMIT);
    yield service.feedback (alpha_item, "music", true);
    feed = yield service.feed ("music");
    assert (!contains (feed, "aaaaaaaaaaa") && !contains (feed, "bbbbbbbbbbb"));
    feed = yield service.feed ("video"); assert (contains (feed, "aaaaaaaaaaa"));
    // Reset while a provider is active discards its response and permits a fresh fetch.
    provider.slow = true;
    bool reset_fetch_done = false;
    HomeFeed? reset_feed = null;
    service.feed.begin ("video", true, {}, null, (o, result) => {
        try { reset_feed = service.feed.end (result); reset_fetch_done = true; }
        catch (Error e) { error ("Unexpected reset fixture error"); }
    });
    while (provider.active == 0) {
        Timeout.add (1, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    yield service.reset ();
    while (!reset_fetch_done) {
        Timeout.add (1, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    assert (reset_feed.cards.length == 1);
    calls = provider.calls;
    feed = yield service.feed ("video");
    assert (provider.calls > calls && feed.cards.length == 3);
    provider.slow = false;
    // Cache stays bounded even under repeated unique candidate requests.
    yield library.run ((r) => {
        for (int i = 0; i < Storage.StateRepository.CACHE_LIMIT + 10; i++)
            r.state.cache ("home.video.extra" + i.to_string (), first_id, get_real_time () + RecommendationService.CACHE_AGE);
        assert (r.recommendations.rank ("video").length <= 3);
        assert (r.state.cached_media ("home.video.extra0") == null);
        assert (r.state.cached_media ("home.video.extra521") != null);
    });
    provider.slow = true;
    bool video_done = false;
    service.feed.begin ("video", true, {}, null, (o, result) => {
        try { service.feed.end (result); video_done = true; } catch (Error e) { error ("Unexpected fixture error"); }
    });
    yield service.feed ("music", true);
    assert (video_done && provider.peak == 1);
    bool cancelled = false;
    service.feed.begin ("video", true, {}, null, (o, result) => {
        try { service.feed.end (result); } catch (IOError.CANCELLED e) { cancelled = true; } catch (Error e) { error ("Unexpected error"); }
    });
    while (provider.active == 0) {
        Timeout.add (1, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    yield service.close ();
    assert (cancelled && provider.cancelled);
    yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void creator_feedback () throws Error {
    string directory = DirUtils.make_tmp ("anthology-creator-feedback-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var service = new RecommendationService (library, new CandidateProvider ());
    var video = new MediaItem ("aaaaaaaaaaa", "video", "Collaboration fixture");
    video.byline = "Zulu uploader and Alpha guest";
    video.creators = {new MediaItem ("UCuploader", "channel", "Zulu uploader"), new MediaItem ("UCguest", "channel", "Alpha guest")};
    MediaItem? stored = null;
    string uploader_channel = "", guest_channel = "", uploader_artist = "", guest_artist = "";
    yield library.run ((r) => {
        var media = LibraryService.save_item (r, video, "video");
        var creators = r.catalog.creators_for_media (media.id);
        assert (creators.length == 2 && creators[0].service_id == "UCguest");
        stored = LibraryService.load_item (r, media, "video");
        uploader_channel = r.catalog.save_creator ("UCuploader", "channel", "Zulu uploader").id;
        guest_channel = r.catalog.save_creator ("UCguest", "channel", "Alpha guest").id;
        uploader_artist = r.catalog.save_creator ("UCuploader", "artist", "Zulu uploader").id;
        guest_artist = r.catalog.save_creator ("UCguest", "artist", "Alpha guest").id;
    });
    assert (stored.creators[0].id == "UCguest" && stored.primary_creator.id == "UCuploader");
    yield service.feedback (stored, "video", true);
    yield library.run ((r) => {
        assert (r.activity.is_hidden (uploader_channel, "video"));
        assert (!r.activity.is_hidden (guest_channel, "video"));
        assert (!r.activity.is_hidden (uploader_artist, "music") && !r.activity.is_hidden (guest_artist, "music"));
    });
    // Music feedback intentionally applies to every credited artist, with its
    // own namespace; it must not hide the guest's video channel.
    var song = new MediaItem ("bbbbbbbbbbb", "song", "Duet fixture");
    song.byline = video.byline;
    song.creators = {new MediaItem ("UCuploader", "artist", "Zulu uploader"), new MediaItem ("UCguest", "artist", "Alpha guest")};
    yield service.feedback (song, "music", true);
    yield library.run ((r) => {
        assert (r.activity.is_hidden (uploader_artist, "music") && r.activity.is_hidden (guest_artist, "music"));
        assert (!r.activity.is_hidden (guest_channel, "video"));
    });
    yield service.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void autoplay () throws Error {
    string directory = DirUtils.make_tmp ("anthology-autoplay-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var candidates = new CandidateProvider ();
    var service = new RecommendationService (library, candidates);
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, new FakeProvider (), player);
    c.recommendations = service;
    yield c.restore ();
    assert (!c.autoplay_video && !c.autoplay_music);
    yield c.set_autoplay ("video", true);
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "First"), "video", true);
    yield c.add (new MediaItem ("bbbbbbbbbbb", "video", "Explicit next"), "video");
    yield wait_suggestions (c);
    yield c.advance (true);
    yield wait_suggestions (c);
    assert (c.current_item.id == "bbbbbbbbbbb" && candidates.calls > 0 && c.video.tracks.length == 2);
    yield c.advance (true);
    assert (!c.loaded && c.autoplay_countdown == 5 && c.video.tracks.length == 2);
    yield c.play_video_next ();
    assert (c.current_item.id == "ccccccccccc" && c.video.tracks.length == 1 && c.loaded);
    yield c.advance (true);
    assert (!c.loaded && player.stopped && c.video.tracks.length == 1); // No repeats, no candidates left.
    yield c.add (new MediaItem ("ddddddddddd", "song", "Music explicit"), "music", true);
    int calls = candidates.calls;
    yield c.advance (true);
    assert (!c.loaded && candidates.calls == calls && c.music.tracks.length == 1);
    yield c.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    c = new PlaybackCoordinator (library, new FakeProvider (), new FakePlayer ());
    c.recommendations = new RecommendationService (library, candidates);
    yield c.restore ();
    assert (c.autoplay_video && !c.autoplay_music && !c.loaded && c.video.tracks.length == 1);
    yield c.set_autoplay ("music", true);
    // Hidden creators are excluded from autoplay, while an explicit choice remains playable.
    var hidden = new MediaItem ("bbbbbbbbbbb", "song", "Hidden");
    hidden.creators = {new MediaItem ("UCalpha", "artist", "Alpha")};
    yield c.recommendations.feedback (hidden, "music", true);
    var dismissed = new MediaItem ("ccccccccccc", "song", "Dismissed");
    yield c.recommendations.feedback (dismissed, "music");
    yield c.select ("music", 0);
    yield c.advance (true);
    assert (c.loaded && c.current_item.id == "ddddddddddd" && c.music.tracks.length == 2);
    yield c.set_autoplay ("video", false);
    yield c.select ("video", 0);
    yield wait_suggestions (c);
    calls = candidates.calls;
    yield c.advance (true);
    assert (!c.loaded && candidates.calls == calls);
    yield c.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private double score_for (Storage.Suggestion[] items, string id) {
    foreach (var item in items) if (item.media.service_id == id) return item.score;
    assert_not_reached ();
}

private async void ranking_signals () throws Error {
    string directory = DirUtils.make_tmp ("anthology-ranking-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        for (int i = 0; i < 8; i++) {
            var media = r.catalog.save_media ("%011d".printf (i), "song", "Ranking fixture", 120);
            var creator = r.catalog.save_creator (i < 3 ? "UCalpha" : "UC%d".printf (i), "artist", "Fixture artist");
            r.catalog.link_creator (media.id, creator.id);
            r.state.cache ("home.music." + media.service_id, media.id, get_real_time () + RecommendationService.CACHE_AGE);
            if (i < 6) r.catalog.like (media.id, "music");
        }
        var first = r.catalog.find_media ("00000000000");
        r.activity.record_play (first.id, "music");
        double once = score_for (r.recommendations.rank ("music"), first.service_id);
        for (int i = 0; i < 4; i++) r.activity.record_play (first.id, "music");
        double replayed = score_for (r.recommendations.rank ("music"), first.service_id);
        assert (replayed > once + 25);
        r.activity.save_position (first.id, "music", 120, true, true);
        double finished = score_for (r.recommendations.rank ("music"), first.service_id);
        assert (finished > replayed + 17);
        for (int i = 0; i < 20; i++) r.activity.record_play (first.id, "music");
        assert (Math.fabs (score_for (r.recommendations.rank ("music"), first.service_id) - finished) < 0.01);
        // Popularity saturates; discovery still receives a slot among favorites.
        var ranked = r.recommendations.rank ("music");
        assert (ranked.length == 8 && ranked[2].discovery && ranked[5].discovery);
        for (int i = 1; i < 6; i++) foreach (string creator in ranked[i].creators)
            assert (!(creator in ranked[i - 1].creators));
        assert (r.recommendations.rank ("video").length == 0);
        // A recent first play has less priority than an equivalent unseen pick.
        var discovery = r.catalog.find_media ("00000000006");
        double unseen = score_for (r.recommendations.rank ("music"), discovery.service_id);
        r.activity.record_play (discovery.id, "music");
        assert (score_for (r.recommendations.rank ("music"), discovery.service_id) < unseen);
        // Completion and repeat affinity stay within their Music/Video context.
        r.activity.record_play (first.id, "video");
        assert (score_for (r.recommendations.rank ("video"), first.service_id) < finished);
        assert (Math.fabs (score_for (r.recommendations.rank ("music"), first.service_id) - finished) < 0.01);
    });
    yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void video_discovery_and_replays () throws Error {
    string directory = DirUtils.make_tmp ("anthology-video-home-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        for (int i = 0; i < 40; i++) {
            var media = r.catalog.save_media ("%011d".printf (i), "video", "Home fixture", 120);
            r.state.cache ("home.video." + media.service_id, media.id, get_real_time () + RecommendationService.CACHE_AGE);
            if (i < 30) r.activity.record_play (media.id, "video");
            if (i < 15) r.activity.save_position (media.id, "video", 120, true, true);
            else if (i < 29) r.activity.save_position (media.id, "video", 20, false, true);
            else if (i == 29) r.activity.save_position (media.id, "video", 0, false, true);
        }
        // Partial playback while history is paused and manual watched marks both count.
        r.activity.save_position (r.catalog.find_media ("00000000030").id, "video", 20, false, true);
        r.activity.edit_watch_state (r.catalog.find_media ("00000000031").id, "video", "watched");
        r.activity.record_play (r.catalog.find_media ("00000000032").id, "music");
        r.activity.save_position (r.catalog.find_media ("00000000032").id, "music", 30, false, true);
        var picks = r.recommendations.rank ("video", {}, 30, true);
        assert (picks.length == 8);
        foreach (var pick in picks) assert (!r.activity.watch_state (pick.media.service_id, "video").watched);
        var playlist = r.playlists.create ("Saved video playlist", "video", "PLfixture");
        var watched = r.catalog.find_media ("00000000001");
        r.playlists.apply_snapshot (playlist.id, new Storage.MirrorSnapshot (playlist.title,
            {new Storage.Entry (watched.id, "known-entry")}, true));
        assert (r.recommendations.rank ("video", {}, 30, true).length == 9);
        r.playlists.apply_snapshot (playlist.id, new Storage.MirrorSnapshot (playlist.title,
            {new Storage.Entry (null, "known-entry", true)}, true));
        assert (r.playlists.entries (playlist.id)[0].media_id == watched.id);
        assert (r.recommendations.rank ("video", {}, 30, true).length == 8);
        var channel = r.catalog.save_creator ("UCsubscribed", "channel", "Subscribed channel");
        r.catalog.follow (channel.id);
        r.catalog.link_creator (r.catalog.find_media ("00000000000").id, channel.id);
        r.catalog.link_creator (r.catalog.find_media ("00000000039").id, channel.id);
        var subscription_picks = r.recommendations.rank ("video", {}, 30, true);
        assert (subscription_picks.length == 8);
        bool followed_unseen = false;
        foreach (var pick in subscription_picks) {
            assert (!r.activity.watch_state (pick.media.service_id, "video").watched);
            if (pick.media.service_id == "00000000039") { assert (pick.reason == "followed"); followed_unseen = true; }
        }
        assert (followed_unseen);
        assert (r.recommendations.watch_again ().length == 12);
        assert (r.recommendations.continue_watching ().length == 12);
        var replays = r.recommendations.watch_again (50); assert (replays.length == 16);
        foreach (var media in replays) assert (r.activity.watch_state (media.service_id, "video").completed);
        assert (replays[0].service_id == "00000000031");
        var unfinished = r.recommendations.continue_watching (50); assert (unfinished.length == 15);
        assert (unfinished[0].service_id == "00000000030");
        foreach (var media in unfinished) {
            var state = r.activity.watch_state (media.service_id, "video");
            assert (state.seconds > 0 && !state.completed);
        }
        r.activity.hide_creator (channel.id, "video");
        assert (r.recommendations.watch_again (50).length == 15);
        assert (r.recommendations.watch_again ().length == 12);
        r.activity.hide_creator (channel.id, "video", false);
        var dismissed = r.catalog.find_media ("00000000031"); r.activity.dismiss_media (dismissed.id, "video");
        assert (r.recommendations.watch_again (50).length == 15);
        r.activity.dismiss_media (r.catalog.find_media ("00000000015").id, "video");
        assert (r.recommendations.continue_watching (50).length == 14);
        r.activity.dismiss_media (r.catalog.find_media ("00000000015").id, "video", false);
        r.activity.edit_watch_state (r.catalog.find_media ("00000000030").id, "video", "unwatched");
        assert (r.recommendations.rank ("video", {}, 30, true).length == 9);
        assert (r.recommendations.watch_again (50).length == 15);
        assert (r.recommendations.continue_watching (50).length == 14);
        var finishing = r.catalog.find_media ("00000000028");
        r.activity.save_position (finishing.id, "video", 120, true, true);
        assert (r.recommendations.watch_again (50).length == 16);
        assert (r.recommendations.continue_watching (50).length == 13);
        // Restarting a completed video moves it back to Continue watching.
        r.activity.save_position (finishing.id, "video", 5, false, true);
        assert (r.recommendations.watch_again (50).length == 15);
        assert (r.recommendations.continue_watching (50)[0].id == finishing.id);
        r.activity.edit_watch_state (finishing.id, "video", "reset");
        assert (r.recommendations.continue_watching (50).length == 13);
        r.activity.clear_history ();
        assert (r.recommendations.watch_again ().length == 0);
        assert (r.recommendations.continue_watching ().length == 0);
    });
    yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void batched_ranking () throws Error {
    string directory = DirUtils.make_tmp ("anthology-ranking-batch-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        Storage.Creator[] creators = {};
        for (int i = 0; i < 16; i++) {
            var creator = r.catalog.save_creator ("UCbatch%d".printf (i), "channel", "Creator %d".printf (i));
            r.catalog.follow (creator.id); creators += creator;
        }
        for (int i = 0; i < 512; i++) {
            string id = "%011d".printf (i);
            r.catalog.save_media (id, "video", "Batch item %d".printf (i), 180, false,
                "https://i.ytimg.com/vi/%s/hqdefault.jpg".printf (id), "42 views", "2026-11-01", 1793491200000000,
                "Video byline", "video");
            var media = r.catalog.save_media (id, "song", "Batch item %d".printf (i), 180, false,
                null, null, null, 0, "Music byline", "music");
            r.catalog.like (media.id, "video");
            r.catalog.link_creator (media.id, creators[i % creators.length].id);
            if (i % 8 == 0) r.catalog.link_creator (media.id, creators[(i + 1) % creators.length].id);
        }
        reset_counters ();
        var ranked = r.recommendations.rank ("video", {"00000000000"}, 30, true);
        int prepares = sql_prepares ();
        assert (ranked.length == 30 && prepares > 0 && prepares <= 4);
        foreach (var candidate in ranked) {
            assert (candidate.media.service_id != "00000000000" && candidate.reason == "followed");
            assert (candidate.media.music_kind == "song" && candidate.media.video_kind == "video");
            assert (candidate.media.music_byline == "Music byline" && candidate.media.video_byline == "Video byline");
            assert (candidate.media.view_count_text == "42 views" && candidate.media.artwork_uri != null);
            assert (candidate.creators.length >= 1 && candidate.creators.length <= 2);
        }
    });
    yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/recommendations/batched-signals-and-metadata", () => {
        var loop = new MainLoop ();
        batched_ranking.begin ((o, result) => {
            try { batched_ranking.end (result); } catch (Error e) { error ("Batch ranking fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/recommendations/first-feed-serialization-and-restart", () => {
        var loop = new MainLoop ();
        first_feed_serialization_and_restart.begin ((o, result) => {
            try { first_feed_serialization_and_restart.end (result); }
            catch (Error e) { error ("Home freshness fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/recommendations/refresh-home-retries-followed-artist", () => {
        var loop = new MainLoop ();
        retry_followed_artist.begin ((o, result) => {
            try { retry_followed_artist.end (result); }
            catch (Error e) { error ("Home followed artist fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/recommendations/manual-autoplay", () => {
        var loop = new MainLoop ();
        manual_autoplay.begin ((o, result) => {
            try { manual_autoplay.end (result); } catch (Error e) { error ("Manual autoplay fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/recommendations/autoplay-selection", () => {
        var loop = new MainLoop ();
        autoplay_selection.begin ((o, result) => {
            try { autoplay_selection.end (result); } catch (Error e) { error ("Autoplay selection fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/recommendations/video-unwatched-and-replays", () => {
        var loop = new MainLoop ();
        video_discovery_and_replays.begin ((o, result) => {
            try { video_discovery_and_replays.end (result); } catch (Error e) { error ("Video Home fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/recommendations/autoplay-batches", () => {
        var loop = new MainLoop ();
        autoplay_batches.begin ((o, result) => {
            try { autoplay_batches.end (result); } catch (Error e) { error ("Autoplay batch fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/recommendations/listening-signals-and-discovery", () => {
        var loop = new MainLoop ();
        ranking_signals.begin ((o, result) => {
            try { ranking_signals.end (result); } catch (Error e) { error ("Ranking fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/recommendations/ranking-feedback-cache", () => {
        var loop = new MainLoop ();
        exercise.begin ((o, result) => {
            try { exercise.end (result); } catch (Error e) { error ("Recommendation fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/recommendations/primary-channel-feedback", () => {
        var loop = new MainLoop ();
        creator_feedback.begin ((o, result) => {
            try { creator_feedback.end (result); } catch (Error e) { error ("Creator feedback fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/recommendations/autoplay", () => {
        var loop = new MainLoop ();
        autoplay.begin ((o, result) => {
            try { autoplay.end (result); } catch (Error e) { error ("Autoplay fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
