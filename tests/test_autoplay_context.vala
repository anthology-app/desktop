using Anthology;

private class SessionProvider : FakeProvider {
    private HashTable<string, Json.Object> replies = new HashTable<string, Json.Object> (str_hash, str_equal);
    public string[] requests = {};
    public bool gated;
    public bool released;
    public bool cancelled;
    public bool related_offline;
    public string[] unavailable = {};

    public void related (string mode, string seed, MediaItem[] items) {
        var result = new Json.Object ();
        var rows = new Json.Array ();
        foreach (var item in items) {
            var row = new Json.Object ();
            row.set_string_member ("id", item.id); row.set_string_member ("kind", item.kind);
            row.set_string_member ("title", item.title); row.set_boolean_member ("is_live", item.live);
            row.set_string_member ("shorts_status", item.kind == "video" ? "regular" : "unknown");
            if (item.duration != null) row.set_double_member ("duration_seconds", item.duration);
            var creators = new Json.Array ();
            foreach (var artist in item.creators) {
                var creator = new Json.Object ();
                creator.set_string_member ("id", artist.id); creator.set_string_member ("name", artist.title);
                creators.add_object_element (creator);
            }
            row.set_array_member ("creators", creators); rows.add_object_element (row);
        }
        result.set_array_member ("items", rows); result.set_null_member ("continuation"); result.set_boolean_member ("complete", true);
        replies[mode + ":" + seed] = result;
    }

    public bool requested (string mode, string seed) { return mode + ":" + seed in requests; }

    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        if (operation == "resolve_music" && value in unavailable)
            throw new HelperError.UNAVAILABLE ("Fixture song unavailable");
        if (operation != "related") return yield base.request (mode, operation, value, cancel);
        requests += mode + ":" + value;
        try {
            while (gated && !released) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                Timeout.add (5, () => { request.callback (); return Source.REMOVE; }); yield;
            }
            if (cancel != null) cancel.set_error_if_cancelled ();
        } catch (IOError.CANCELLED expected) { cancelled = true; throw expected; }
        if (related_offline) throw new HelperError.NETWORK ("Fixture related results unavailable");
        var reply = replies[mode + ":" + value];
        if (reply != null) return reply;
        var empty = new Json.Object ();
        empty.set_array_member ("items", new Json.Array ()); empty.set_null_member ("continuation"); empty.set_boolean_member ("complete", true);
        return empty;
    }
}

private class SessionFixture : Object {
    public string directory;
    public string path;
    public Storage.Library library;
    public FakePlayer player = new FakePlayer ();
    public SessionProvider provider = new SessionProvider ();
    public PlaybackCoordinator coordinator;

    public static async SessionFixture open () throws Error {
        var fixture = new SessionFixture ();
        fixture.directory = DirUtils.make_tmp ("anthology-autoplay-context-XXXXXX");
        fixture.path = Path.build_filename (fixture.directory, "library.sqlite3");
        fixture.library = yield Storage.Library.open (fixture.path);
        fixture.coordinator = new PlaybackCoordinator (fixture.library, fixture.provider, fixture.player);
        yield fixture.coordinator.restore (); yield fixture.coordinator.configure_music_preload (0);
        yield fixture.library.run ((r) => { r.state.set_setting ("history_paused", "true"); });
        return fixture;
    }

    public void recommendations () { coordinator.recommendations = new RecommendationService (library, provider); }

    public async void close () throws Error {
        yield coordinator.close (); yield library.close ();
        foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
        assert (DirUtils.remove (directory) == 0);
    }
}

private MediaItem media (string id, string mode, string title, string artist = "UCsession", double? duration = 180) {
    var item = new MediaItem (id, mode == "music" ? "song" : "video", title);
    item.duration = duration;
    item.creators = {new MediaItem (artist, mode == "music" ? "artist" : "channel", artist)};
    return item;
}

private async void delay () { Timeout.add (5, () => { delay.callback (); return Source.REMOVE; }); yield; }

private async void settled (SessionFixture fixture, bool requested = true) {
    int64 deadline = get_monotonic_time () + 5000000;
    while ((fixture.coordinator.busy || fixture.coordinator.loading_suggestions || (requested && fixture.provider.requests.length == 0)) &&
        get_monotonic_time () < deadline) yield delay ();
    assert (!fixture.coordinator.busy && !fixture.coordinator.loading_suggestions);
    if (requested) assert (fixture.provider.requests.length > 0);
}

private async void pending (SessionFixture fixture) {
    int64 deadline = get_monotonic_time () + 5000000;
    while (fixture.provider.requests.length == 0 && get_monotonic_time () < deadline) yield delay ();
    assert (fixture.provider.requests.length > 0 && fixture.coordinator.loading_suggestions);
}

private bool queued (PlaybackQueue queue, string id) {
    foreach (var track in queue.tracks) if (track.item.id == id) return true;
    return false;
}

private async void current_and_recent_seeds () throws Error {
    foreach (string mode in new string[] {"video", "music"}) {
        var fixture = yield SessionFixture.open ();
        string other = mode == "video" ? "music" : "video";
        yield fixture.coordinator.play_collection ({media ("zzzzzzzzzzz", other, "Other section")}, other);
        yield fixture.coordinator.play_collection ({media ("aaaaaaaaaaa", mode, "First actual play")}, mode);
        yield fixture.coordinator.play_collection ({media ("bbbbbbbbbbb", mode, "Current actual play")}, mode);
        fixture.recommendations ();
        yield fixture.coordinator.set_autoplay (mode, true); yield settled (fixture);
        assert (fixture.provider.requested (mode, "bbbbbbbbbbb"));
        assert (fixture.provider.requested (mode, "aaaaaaaaaaa") == (mode == "video"));
        assert (!fixture.provider.requested (mode, "zzzzzzzzzzz"));
        assert (fixture.provider.requests.length <= RecommendationService.REQUEST_LIMIT);
        yield fixture.library.run ((r) => {
            assert (r.activity.history ("video").length == 0 && r.activity.history ("music").length == 0);
            assert (r.database.scalar ("SELECT count(*) FROM positions") == 0);
            assert (r.database.scalar ("SELECT count(*) FROM sync_sessions") == 0);
        });
        yield fixture.close ();
    }
}

private async void replaced_video_queue_exclusions () throws Error {
    var fixture = yield SessionFixture.open ();
    var first = media ("aaaaaaaaaaa", "video", "Previously watched video");
    var current = media ("bbbbbbbbbbb", "video", "Current video");
    var fresh = media ("ccccccccccc", "video", "Fresh video");
    yield fixture.coordinator.add (first, "video", true);
    yield fixture.coordinator.add (current, "video", true);
    assert (fixture.coordinator.video.tracks.length == 1 && !queued (fixture.coordinator.video, first.id));
    fixture.provider.related ("video", current.id, {first, fresh});
    fixture.provider.related ("video", first.id, {first, fresh});
    fixture.recommendations ();
    yield fixture.coordinator.set_autoplay ("video", true); yield settled (fixture);
    assert (fixture.coordinator.video_suggestion != null && fixture.coordinator.video_suggestion.id == fresh.id);
    yield fixture.coordinator.play_video_next (); yield settled (fixture);
    assert (fixture.coordinator.current_item.id == fresh.id && fixture.coordinator.video.tracks.length == 1);
    assert (fixture.coordinator.video_suggestion == null || fixture.coordinator.video_suggestion.id != first.id);
    yield fixture.close ();
}

private async void music_recordings_and_explicit_queue () throws Error {
    var fixture = yield SessionFixture.open ();
    var current = media ("aaaaaaaaaaa", "music", "Session Song (Official Audio)");
    var duplicate = media ("bbbbbbbbbbb", "music", "SESSION  SONG [Official Video]", "UCsession", 181);
    var live = media ("ccccccccccc", "music", "Session Song (Live)", "UCsession", 181);
    var remix = media ("ddddddddddd", "music", "Session Song (Remix)", "UCsession", 181);
    var other_artist = media ("eeeeeeeeeee", "music", "Session Song", "UCdifferent", 181);
    var longer = media ("fffffffffff", "music", "Session Song", "UCsession", 300);
    var another = media ("ggggggggggg", "music", "Another Song", "UCsession", 160);
    var another_duplicate = media ("hhhhhhhhhhh", "music", "ANOTHER SONG (Lyrics)", "UCsession", 161);
    var unknown_length = media ("iiiiiiiiiii", "music", "Session Song", "UCsession", null);
    yield fixture.coordinator.add (current, "music", true);
    fixture.provider.related ("music", current.id, {duplicate, live, remix, other_artist, longer, another, another_duplicate, unknown_length});
    fixture.recommendations ();
    yield fixture.coordinator.set_autoplay ("music", true); yield settled (fixture);
    var queue = fixture.coordinator.music;
    assert (!queued (queue, duplicate.id));
    assert (queued (queue, live.id) && queued (queue, remix.id) && queued (queue, other_artist.id));
    assert (queued (queue, longer.id) && queued (queue, unknown_length.id));
    assert (queued (queue, another.id) != queued (queue, another_duplicate.id));
    var chosen = media ("jjjjjjjjjjj", "music", "Explicit queued selection");
    yield fixture.coordinator.add (chosen, "music");
    yield fixture.coordinator.advance ();
    assert (fixture.coordinator.current_item.id == chosen.id && !queue.tracks[queue.index ()].suggested);
    yield fixture.close ();
}

private async void music_autoplay_stays_with_current_song () throws Error {
    foreach (bool collection in new bool[] {false, true}) {
        var fixture = yield SessionFixture.open ();
        var rap = media ("aaaaaaaaaaa", "music", "Previously played French rap", "UCrap");
        var rap_pick = media ("bbbbbbbbbbb", "music", "Liked French rap", "UCrap");
        var metal = media ("ccccccccccc", "music", "Selected metal song", "UCmetal");
        var metal_pick = media ("ddddddddddd", "music", "Related metal song", "UCband");
        fixture.provider.related ("music", rap.id, {rap_pick});
        fixture.provider.related ("music", metal.id, {metal_pick});
        yield fixture.library.run ((r) => {
            var favorite = LibraryService.save_item (r, rap_pick, "music");
            r.catalog.like (favorite.id, "music");
        });
        var c = fixture.coordinator;
        if (collection) {
            fixture.recommendations ();
            yield c.set_autoplay ("music", true);
            yield c.play_collection ({rap, metal}, "music");
            yield settled (fixture, false);
            assert (fixture.provider.requests.length == 0);
            yield c.advance (true);
        } else {
            yield c.add (rap, "music", true);
            yield c.add (metal, "music", true);
            fixture.recommendations ();
            yield c.set_autoplay ("music", true);
        }
        yield settled (fixture);
        assert (c.current_item.id == metal.id && fixture.provider.requests.length == 1);
        assert (fixture.provider.requested ("music", metal.id));
        assert (queued (c.music, metal_pick.id) && !queued (c.music, rap_pick.id));
        fixture.provider.gated = collection;
        yield c.advance (true);
        assert (c.loaded && c.current_item.id == metal_pick.id);
        if (collection) {
            int64 deadline = get_monotonic_time () + 5000000;
            while (!fixture.provider.requested ("music", metal_pick.id) && get_monotonic_time () < deadline) yield delay ();
            assert (fixture.provider.requested ("music", metal_pick.id) && c.loading_suggestions);
            fixture.player.ended ();
            while ((!c.loaded || c.current_item.id != metal.id) && get_monotonic_time () < deadline) yield delay ();
            fixture.provider.released = true;
        } else {
            yield settled (fixture);
            int[] next = c.music.upcoming (1);
            assert (next.length == 1 && c.music.tracks[next[0]].item.id == metal.id);
            yield c.advance (true);
        }
        assert (c.loaded && c.current_item.id == metal.id && !queued (c.music, rap_pick.id));
        var home = yield c.recommendations.local_feed ("music");
        assert (home.cards.length == 1 && home.cards[0].item.id == rap_pick.id);
        yield fixture.close ();
    }
}

private async void manual_switch_replaces_autoplay () throws Error {
    foreach (bool shuffle in new bool[] {false, true}) {
        var fixture = yield SessionFixture.open ();
        var rap = media ("aaaaaaaaaaa", "music", "French rap seed", "UCrap");
        var rap_pick = media ("bbbbbbbbbbb", "music", "French rap suggestion", "UCrap");
        var metal = media ("ccccccccccc", "music", "Manual metal track", "UCmetal");
        var metal_pick = media ("ddddddddddd", "music", "Metal suggestion", "UCmetal");
        fixture.provider.related ("music", rap.id, {rap_pick});
        fixture.provider.related ("music", metal.id, {metal_pick});
        fixture.recommendations ();
        var c = fixture.coordinator;
        yield c.play_collection ({rap}, "music", shuffle);
        yield c.set_autoplay ("music", true);
        yield settled (fixture);
        string rap_entry = c.music.current;
        assert (queued (c.music, rap_pick.id));
        yield c.close ();

        fixture.player = new FakePlayer ();
        c = fixture.coordinator = new PlaybackCoordinator (fixture.library, fixture.provider, fixture.player);
        yield c.restore ();
        yield c.configure_music_preload (0);
        fixture.recommendations ();
        assert (c.music.tracks[1].suggested && c.music.tracks[1].entry.autoplay_origin == rap_entry);
        yield c.select ("music", 0);
        yield c.enqueue_next (metal, "music");
        int[] order = c.music.upcoming (1);
        assert (order.length == 1 && c.music.tracks[order[0]].item.id == metal.id);
        yield c.advance (true);
        yield settled (fixture);
        assert (c.loaded && c.current_item.id == metal.id && c.music.entry_index (rap_entry) >= 0);
        assert (!queued (c.music, rap_pick.id) && queued (c.music, metal_pick.id));
        yield c.advance (true);
        assert (c.current_item.id == metal_pick.id);
        yield fixture.close ();
    }
}

private async void original_anchor_ranks_next_batch () throws Error {
    var fixture = yield SessionFixture.open ();
    var seed = media ("aaaaaaaaaaa", "music", "Original song");
    MediaItem[] originals = {};
    for (int i = 1; i <= PlaybackCoordinator.AUTOPLAY_BATCH + 1; i++)
        originals += media ("%011d".printf (i), "music", "Original related song %d".printf (i));
    var shared = originals[originals.length - 1];
    var discovery = media ("bbbbbbbbbbb", "music", "New branch", "UCother");
    int selected = PlaybackCoordinator.AUTOPLAY_BATCH - 1;
    fixture.provider.related ("music", seed.id, originals);
    fixture.provider.related ("music", originals[selected - 1].id, {discovery, shared});
    fixture.recommendations ();
    var c = fixture.coordinator;
    yield c.play_collection ({seed}, "music");
    yield c.set_autoplay ("music", true);
    yield settled (fixture);
    int count = c.music.tracks.length;
    assert (count == PlaybackCoordinator.AUTOPLAY_BATCH + 1);
    yield c.select ("music", selected);
    yield settled (fixture);
    assert (c.music.tracks.length == count + 2);
    assert (c.music.tracks[count].item.id == shared.id && c.music.tracks[count + 1].item.id == discovery.id);
    yield fixture.close ();
}

private async void unavailable_autoplay_is_skipped () throws Error {
    var fixture = yield SessionFixture.open ();
    var seed = media ("aaaaaaaaaaa", "music", "Seed");
    var removed = media ("bbbbbbbbbbb", "music", "Unavailable extraction");
    var blocked = media ("ccccccccccc", "music", "Unavailable stream");
    var good = media ("ddddddddddd", "music", "Playable suggestion");
    fixture.provider.related ("music", seed.id, {removed, blocked, good});
    fixture.provider.unavailable = {removed.id};
    fixture.recommendations ();
    var c = fixture.coordinator;
    yield c.play_collection ({seed}, "music");
    yield c.set_autoplay ("music", true);
    yield settled (fixture);
    fixture.player.failure_reason = PlaybackFailure.UNAVAILABLE;
    fixture.player.failing_loads = 1;
    fixture.player.ended ();
    int64 deadline = get_monotonic_time () + 5000000;
    while ((!c.loaded || c.current_item.id != good.id) && get_monotonic_time () < deadline) yield delay ();
    assert (c.loaded && c.current_item.id == good.id && c.playback_error == "");
    yield settled (fixture);
    yield c.advance (true);
    assert (c.loaded && c.current_item.id == seed.id);

    // Selecting the failed track directly should still show the error.
    yield c.select ("music", 1);
    yield delay ();
    assert (!c.loaded && c.current_item.id == removed.id && c.playback_error != "");

    var other_seed = media ("eeeeeeeeeee", "music", "Seed with unavailable recommendations");
    MediaItem[] unavailable = {};
    for (int i = 0; i < 7; i++) {
        var item = media ("%011d".printf (i + 1), "music", "Unavailable song %d".printf (i));
        unavailable += item;
        fixture.provider.unavailable += item.id;
    }
    fixture.provider.related ("music", other_seed.id, unavailable);
    yield c.play_collection ({other_seed}, "music");
    yield settled (fixture);
    fixture.player.ended ();
    deadline = get_monotonic_time () + 5000000;
    while ((c.loaded || c.playback_error == "") && get_monotonic_time () < deadline) yield delay ();
    assert (!c.loaded && c.playback_error != "" && c.current_item.id == unavailable[5].id);
    yield fixture.close ();
}

private async void music_autoplay_recycles_and_bounds_queue () throws Error {
    var fixture = yield SessionFixture.open ();
    var c = fixture.coordinator;
    var seed = media ("aaaaaaaaaaa", "music", "Autoplay seed");
    var first = media ("bbbbbbbbbbb", "music", "First related song");
    var second = media ("ccccccccccc", "music", "Fresh related song");
    fixture.provider.related ("music", seed.id, {first});
    fixture.provider.related ("music", first.id, {seed, second});
    fixture.recommendations ();
    yield c.play_collection ({seed}, "music");
    string manual_entry = c.music.current;
    yield c.set_autoplay ("music", true);
    yield settled (fixture);
    yield c.advance (true);
    assert (c.loaded && c.current_item.id == first.id);
    yield c.recommendations.feedback (first, "music");
    yield settled (fixture);
    // The first recycle starts with the provider offline, after both fresh songs were queued.
    fixture.provider.related_offline = true;
    yield c.advance (true);
    assert (c.loaded && c.current_item.id == second.id);
    for (int i = 0; i < 45; i++) {
        yield settled (fixture);
        string expected = i % 2 == 0 ? seed.id : second.id;
        fixture.player.ended ();
        int64 deadline = get_monotonic_time () + 5000000;
        while ((!c.loaded || c.current_item.id != expected) && get_monotonic_time () < deadline)
            yield delay ();
        assert (c.loaded && c.current_item.id == expected);
        assert (c.music.tracks.length <= 35 && c.music.tracks[0].entry.id == manual_entry);
        fixture.provider.related_offline = false;
    }
    yield settled (fixture);
    int retained = c.music.tracks.length;
    yield fixture.library.run ((r) => {
        var saved = r.state.queue ("music");
        assert (saved.entries.length == retained && saved.entries[0].id == manual_entry);
    });

    var lone = media ("ddddddddddd", "music", "Song with no related results");
    yield c.play_collection ({lone}, "music");
    yield fixture.library.run ((r) => { r.state.set_setting ("playback_history_paused", "false"); });
    yield settled (fixture);
    fixture.player.seconds = 48;
    yield c.advance ();
    assert (c.loaded && c.current_item.id == lone.id && fixture.player.seconds == 0);
    yield settled (fixture);
    yield c.set_autoplay ("music", false);
    yield c.advance (true);
    assert (!c.loaded);
    yield fixture.close ();
}

private async void bounded_session_memory () throws Error {
    var fixture = yield SessionFixture.open ();
    for (int i = 0; i < 34; i++)
        yield fixture.coordinator.add (media ("%011d".printf (10000 + i), "video", "Session video %d".printf (i)), "video", true);
    var oldest = media ("00000010000", "video", "Oldest expired session item");
    var retained = media ("00000010002", "video", "Oldest retained session item");
    fixture.provider.related ("video", "00000010033", {retained, oldest});
    fixture.recommendations ();
    yield fixture.coordinator.set_autoplay ("video", true); yield settled (fixture);
    assert (fixture.provider.requests.length == 3);
    assert (fixture.provider.requested ("video", "00000010033") && fixture.provider.requested ("video", "00000010032") &&
        fixture.provider.requested ("video", "00000010031"));
    assert (fixture.coordinator.video_suggestion != null && fixture.coordinator.video_suggestion.id == oldest.id);
    yield fixture.close ();
}

private async void paused_load_context () throws Error {
    foreach (bool unpause in new bool[] {false, true}) {
        var fixture = yield SessionFixture.open ();
        yield fixture.coordinator.add (media ("aaaaaaaaaaa", "video", "First play"), "video", true);
        yield fixture.coordinator.add (media ("bbbbbbbbbbb", "video", "Paused selection"), "video");
        yield fixture.coordinator.select ("video", 1, false, true);
        assert (fixture.player.paused);
        if (unpause) fixture.coordinator.set_paused (false);
        yield fixture.coordinator.add (media ("ccccccccccc", "video", "Current play"), "video", true);
        fixture.recommendations ();
        yield fixture.coordinator.set_autoplay ("video", true); yield settled (fixture);
        assert (fixture.provider.requested ("video", "ccccccccccc") && fixture.provider.requested ("video", "aaaaaaaaaaa"));
        assert (fixture.provider.requested ("video", "bbbbbbbbbbb") == unpause);
        yield fixture.close ();
    }
}

private async void radio_context_exclusions () throws Error {
    var fixture = yield SessionFixture.open ();
    var first = media ("aaaaaaaaaaa", "music", "First session song");
    var recent = media ("bbbbbbbbbbb", "music", "Recently played song");
    var duplicate = media ("ccccccccccc", "music", "Recently played song (Official Audio)", "UCsession", 181);
    var fresh = media ("ddddddddddd", "music", "Fresh radio song");
    yield fixture.coordinator.play_collection ({first, recent}, "music");
    yield fixture.coordinator.advance ();
    assert (fixture.coordinator.current_item.id == recent.id);
    fixture.provider.related ("music", first.id, {first, recent, duplicate, fresh});
    fixture.provider.related ("music", recent.id, {recent, duplicate, fresh});
    fixture.recommendations ();
    yield fixture.coordinator.start_radio (first);
    assert (fixture.coordinator.radio_seed == first && fixture.coordinator.current_item.id == first.id);
    assert (fixture.provider.requests.length == 1 && fixture.provider.requested ("music", first.id));
    assert (fixture.coordinator.music.tracks.length == 2 && queued (fixture.coordinator.music, fresh.id));
    assert (!queued (fixture.coordinator.music, recent.id) && !queued (fixture.coordinator.music, duplicate.id));
    yield fixture.close ();
}

private async void cancelled_context_work () throws Error {
    foreach (string action in new string[] {"off", "selection", "shutdown"}) {
        var fixture = yield SessionFixture.open ();
        var seed = media ("aaaaaaaaaaa", "music", "Seed for slow context");
        var stale = media ("bbbbbbbbbbb", "music", "Stale generated result");
        yield fixture.coordinator.add (seed, "music", true);
        fixture.provider.related ("music", seed.id, {stale}); fixture.provider.gated = true;
        fixture.recommendations ();
        yield fixture.coordinator.set_autoplay ("music", true); yield pending (fixture);
        if (action == "shutdown") {
            yield fixture.coordinator.close ();
            assert (fixture.provider.cancelled && fixture.coordinator.music.tracks.length == 1);
            yield fixture.library.close ();
            foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (fixture.path + suffix);
            assert (DirUtils.remove (fixture.directory) == 0);
            continue;
        }
        if (action == "selection")
            yield fixture.coordinator.add (media ("ccccccccccc", "music", "Chosen during fetch"), "music", true);
        yield fixture.coordinator.set_autoplay ("music", false);
        fixture.provider.released = true; yield settled (fixture);
        assert (!queued (fixture.coordinator.music, stale.id));
        assert (fixture.coordinator.music.tracks.length == (action == "selection" ? 2 : 1));
        if (action == "selection") assert (fixture.coordinator.current_item.id == "ccccccccccc");
        yield fixture.close ();
    }
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/autoplay/context/current-recent-mode-privacy", () => {
        var loop = new MainLoop ();
        current_and_recent_seeds.begin ((o, r) => { try { current_and_recent_seeds.end (r); } catch (Error e) { error ("Session seeds: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/autoplay/context/replaced-video-queue", () => {
        var loop = new MainLoop ();
        replaced_video_queue_exclusions.begin ((o, r) => { try { replaced_video_queue_exclusions.end (r); } catch (Error e) { error ("Video exclusions: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/autoplay/context/music-recordings-explicit-queue", () => {
        var loop = new MainLoop ();
        music_recordings_and_explicit_queue.begin ((o, r) => { try { music_recordings_and_explicit_queue.end (r); } catch (Error e) { error ("Music recordings: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/autoplay/context/music-current-song", () => {
        var loop = new MainLoop ();
        music_autoplay_stays_with_current_song.begin ((o, r) => {
            try { music_autoplay_stays_with_current_song.end (r); } catch (Error e) { error ("Music autoplay seed: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/autoplay/context/music-continuous", () => {
        var loop = new MainLoop ();
        music_autoplay_recycles_and_bounds_queue.begin ((o, r) => {
            try { music_autoplay_recycles_and_bounds_queue.end (r); } catch (Error e) { error ("Continuous Music autoplay: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/autoplay/context/music-manual-switch", () => {
        var loop = new MainLoop ();
        manual_switch_replaces_autoplay.begin ((o, r) => {
            try { manual_switch_replaces_autoplay.end (r); } catch (Error e) { error ("Music manual switch: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/autoplay/context/music-anchor-ranking", () => {
        var loop = new MainLoop ();
        original_anchor_ranks_next_batch.begin ((o, r) => {
            try { original_anchor_ranks_next_batch.end (r); } catch (Error e) { error ("Music anchor ranking: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/autoplay/context/music-skip-unavailable", () => {
        var loop = new MainLoop ();
        unavailable_autoplay_is_skipped.begin ((o, r) => {
            try { unavailable_autoplay_is_skipped.end (r); } catch (Error e) { error ("Music skips: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/autoplay/context/bounded-memory", () => {
        var loop = new MainLoop ();
        bounded_session_memory.begin ((o, r) => { try { bounded_session_memory.end (r); } catch (Error e) { error ("Session bounds: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/autoplay/context/paused-load-unpause", () => {
        var loop = new MainLoop ();
        paused_load_context.begin ((o, r) => { try { paused_load_context.end (r); } catch (Error e) { error ("Paused context: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/autoplay/context/radio-session-exclusions", () => {
        var loop = new MainLoop ();
        radio_context_exclusions.begin ((o, r) => { try { radio_context_exclusions.end (r); } catch (Error e) { error ("Radio context: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/autoplay/context/cancelled-work", () => {
        var loop = new MainLoop ();
        cancelled_context_work.begin ((o, r) => { try { cancelled_context_work.end (r); } catch (Error e) { error ("Context cancellation: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    return Test.run ();
}
