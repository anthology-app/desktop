using Anthology;

private class VideoCandidates : Provider {
    public bool gated;
    public bool started;
    public bool released;
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        started = true;
        while (gated && !released) {
            if (cancel != null) cancel.set_error_if_cancelled ();
            Timeout.add (10, () => { request.callback (); return Source.REMOVE; }); yield;
        }
        var items = new Json.Array ();
        for (int i = 1; i <= 30; i++) {
            var item = new Json.Object ();
            item.set_string_member ("id", "%011d".printf (i));
            item.set_string_member ("kind", "video");
            item.set_string_member ("title", "Suggested video %d".printf (i));
            item.set_boolean_member ("is_live", false);
            item.set_string_member ("shorts_status", "regular");
            item.set_array_member ("creators", new Json.Array ());
            items.add_object_element (item);
        }
        var result = new Json.Object ();
        result.set_array_member ("items", items); result.set_null_member ("continuation");
        result.set_boolean_member ("complete", true); return result;
    }
}

private async void delay (uint ms = 10) {
    Timeout.add (ms, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private async void settled (PlaybackCoordinator c) {
    for (int i = 0; i < 500 && (c.busy || c.loading_suggestions); i++) yield delay ();
    assert (!c.busy && !c.loading_suggestions);
}

private void cleanup (string path, string directory) {
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void sessions () throws Error {
    string directory = DirUtils.make_tmp ("anthology-video-sessions-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, new FakeProvider (), player); yield c.restore ();
    var a = new MediaItem ("aaaaaaaaaaa", "video", "First");
    var b = new MediaItem ("bbbbbbbbbbb", "video", "Second");
    var d = new MediaItem ("ddddddddddd", "video", "Play Next");
    var e = new MediaItem ("eeeeeeeeeee", "video", "Last");
    yield c.add (a, "video", true); player.seconds = 23;
    yield c.add (b, "video", true);
    assert (c.video.tracks.length == 1 && c.current_item == b && c.video.context == "single");
    yield c.add (a, "video", true);
    assert (c.video.tracks.length == 1 && player.seconds == 23);
    yield c.add (b, "video"); yield c.add (e, "video"); yield c.enqueue_next (d, "video");
    assert (c.current_item == a && c.video.context == "queue" && c.video.tracks.length == 4);
    int[] order = c.video.upcoming (10);
    assert (c.video.tracks[order[0]].item == d && c.video.tracks[order[1]].item == b);
    // Dragging the last item before the first upcoming item preserves the current occurrence.
    string current = c.video.current;
    yield c.reorder_entry ("video", c.video.tracks[3].entry.id, c.video.tracks[1].entry.id);
    order = c.video.upcoming (10);
    assert (c.video.current == current && c.video.tracks[order[0]].item == e);
    yield c.reorder_entry ("video", c.video.tracks[1].entry.id, "");
    order = c.video.upcoming (10);
    assert (c.video.tracks[order[0]].item == d && c.video.tracks[order[2]].item == e);
    yield c.advance (true);
    assert (c.current_item == d && c.autoplay_countdown == 0 && c.loaded);
    string first_entry = c.video.tracks[0].entry.id;
    string last_entry = c.video.tracks[3].entry.id;
    current = c.video.current;
    yield c.play_entry_next ("video", first_entry);
    order = c.video.upcoming (10);
    assert (c.video.current == current && c.video.tracks.length == 5 && c.video.tracks[0].entry.id == first_entry);
    assert (c.video.tracks[order[0]].item == a && c.video.tracks[order[0]].entry.id != first_entry);
    yield c.play_entry_next ("video", last_entry);
    order = c.video.upcoming (10);
    assert (c.video.current == current && c.video.tracks.length == 5 && c.video.tracks[order[0]].entry.id == last_entry);
    yield c.options ("video", true, "off");
    yield c.enqueue_next (a, "video");
    order = c.video.upcoming (10);
    assert (c.video.tracks[order[0]].item == a);
    string next_entry = c.video.tracks[order[0]].entry.id;
    yield c.add (a, "video");
    order = c.video.upcoming (10);
    assert (c.video.tracks[order[0]].entry.id == next_entry && c.video.tracks[order[order.length - 1]].item == a);
    assert (c.video.tracks[order[order.length - 1]].entry.id != next_entry);
    var playlist = new MediaItem ("PLfixture", "playlist", "Fixture playlist");
    yield c.play_collection ({a, b, a}, "video", false, playlist);
    assert (c.video.context == "playlist" && c.video.title == playlist.title);
    assert (c.video.tracks[0].entry.id != c.video.tracks[2].entry.id);
    yield c.select ("video", 1);
    yield c.close ();
    c = new PlaybackCoordinator (library, new FakeProvider (), new FakePlayer ()); yield c.restore ();
    assert (!c.loaded && c.video.context == "playlist" && c.video.title == playlist.title && c.video.index () == 1);
    yield c.add (e, "video", true);
    assert (c.video.tracks.length == 1 && c.video.context == "single" && c.video.title == "");
    yield c.close (); yield library.close (); cleanup (path, directory);
}

private async void autoplay () throws Error {
    string directory = DirUtils.make_tmp ("anthology-video-autoplay-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, new FakeProvider (), player); yield c.restore ();
    c.recommendations = new RecommendationService (library, new VideoCandidates ());
    var a = new MediaItem ("aaaaaaaaaaa", "video", "First");
    var b = new MediaItem ("bbbbbbbbbbb", "video", "Queued next");
    yield c.add (a, "video", true); yield settled (c);
    assert (c.video_suggestion != null && c.video.tracks.length == 1 && !c.autoplay_video);
    yield c.set_autoplay ("video", true); yield settled (c);
    yield c.add (b, "video");
    yield c.advance (true); yield settled (c);
    assert (c.current_item == b && c.loaded && c.autoplay_countdown == 0);
    yield c.advance (true);
    assert (!c.loaded && c.autoplay_countdown == 5 && c.video.tracks.length == 2);
    yield c.set_autoplay ("video", false);
    assert (c.autoplay_countdown == 0);
    yield delay (1100);
    assert (c.current_item == b && !c.loaded);
    // Play now remains available with autoplay disabled and starts a fresh session.
    yield c.play_video_next (); yield settled (c);
    assert (c.loaded && c.current_item != b && c.video.tracks.length == 1);
    yield c.set_autoplay ("video", true); yield settled (c);
    yield c.advance (true); c.cancel_video_autoplay ();
    assert (c.autoplay_countdown == 0 && !c.loaded);
    yield c.select ("video", 0); yield settled (c);
    yield c.advance (true);
    // Adding a chosen video during the countdown takes precedence immediately.
    yield c.enqueue_next (b, "video"); yield settled (c);
    assert (c.current_item == b && c.loaded && c.autoplay_countdown == 0);
    yield c.advance (true);
    for (int i = 0; i < 650 && (!c.loaded || c.busy); i++) yield delay ();
    yield settled (c);
    assert (c.loaded && c.current_item != b && c.video.tracks.length == 1 && c.autoplay_countdown == 0);
    yield c.close (); yield library.close (); cleanup (path, directory);
}

private async void superseded_suggestion () throws Error {
    string directory = DirUtils.make_tmp ("anthology-video-suggestion-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var candidates = new VideoCandidates (); candidates.gated = true;
    var c = new PlaybackCoordinator (library, new FakeProvider (), new FakePlayer ()); yield c.restore ();
    c.recommendations = new RecommendationService (library, candidates);
    yield c.set_autoplay ("video", true);
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "First"), "video", true);
    for (int i = 0; i < 500 && !candidates.started; i++) yield delay ();
    assert (candidates.started && !c.busy);
    bool ended = false;
    c.advance.begin (true, false, false, () => { ended = true; });
    yield c.add (new MediaItem ("zzzzzzzzzzz", "video", "New selection"), "video", true);
    candidates.released = true;
    yield settled (c);
    for (int i = 0; i < 500 && !ended; i++) yield delay ();
    assert (ended && c.loaded && c.current_item.id == "zzzzzzzzzzz" && c.video.tracks.length == 1 && c.autoplay_countdown == 0);
    yield c.advance (true); assert (c.autoplay_countdown == 5);
    yield c.close (); assert (c.autoplay_countdown == 0);
    yield library.close (); cleanup (path, directory);
}

private async void paused_suggestion () throws Error {
    string directory = DirUtils.make_tmp ("anthology-paused-suggestion-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield c.restore ();
    c.recommendations = new RecommendationService (library, new VideoCandidates ());
    yield c.set_autoplay ("video", true);
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "First"), "video", true);
    yield settled (c);
    var suggested = c.video_suggestion;
    assert (suggested != null && c.loaded);
    c.set_paused (true);
    player.defer_load = true;

    yield c.skip (false);
    assert (c.current_item == suggested && !c.loaded && player.paused);
    player.loaded (); player.restarted ();
    assert (c.loaded && player.paused);
    yield c.close (); yield library.close (); cleanup (path, directory);
}

private async void shuffle_previous () throws Error {
    string directory = DirUtils.make_tmp ("anthology-shuffle-previous-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield c.restore ();
    var first = new MediaItem ("aaaaaaaaaaa", "video", "First");
    var second = new MediaItem ("bbbbbbbbbbb", "video", "Second");
    var third = new MediaItem ("ccccccccccc", "video", "Third");
    yield c.play_collection ({first, second, third}, "video");
    yield c.options ("video", true, "off");
    var q = c.video;
    q.restore_plan ({q.tracks[2].entry.id, q.tracks[1].entry.id});
    yield c.skip (false);
    assert (c.current_item == third);
    yield c.skip (false);
    assert (c.current_item == second);
    yield c.skip (true);
    assert (c.current_item == third);
    yield c.skip (true);
    assert (c.current_item == first && q.previous () < 0 && q.upcoming (1)[0] == 2);
    yield c.skip (false);
    assert (c.current_item == third);
    yield c.skip (false);
    assert (c.current_item == second);
    yield c.stop ();
    yield c.skip (true);
    assert (c.current_item == third && !c.loaded && player.stopped);
    yield c.edit ("video", 0, 0, true);
    assert (q.previous () < 0); // The deleted occurrence cannot be selected.
    yield c.play_pause ();
    yield c.skip (false);
    assert (c.current_item == second && q.index () == 0 && q.previous () == 1);
    yield c.close (); yield library.close (); cleanup (path, directory);
}

private async void restored_position () throws Error {
    string directory = DirUtils.make_tmp ("anthology-restored-playhead-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        var media = r.catalog.save_media ("bbbbbbbbbbb", "video", "Earlier video");
        r.activity.record_play (media.id, "video");
        r.activity.save_position (media.id, "video", 31, false, true);
    });
    var links = new MediaItem[] {
        new MediaItem ("aaaaaaaaaaa", "video", "Open from timestamp"),
        new MediaItem ("bbbbbbbbbbb", "video", "Open from the beginning")
    };
    double[] positions = {62, 0};
    for (int i = 0; i < links.length; i++) {
        var player = new FakePlayer (); player.defer_load = true;
        var c = new PlaybackCoordinator (library, new FakeProvider (), player);
        yield c.restore ();
        yield c.add (links[i], "video", true, positions[i]);
        assert (!c.loaded && c.video.seconds == positions[i]);
        yield c.close ();

        player = new FakePlayer ();
        c = new PlaybackCoordinator (library, new FakeProvider (), player);
        yield c.restore ();
        assert (c.current_item.id == links[i].id && c.video.seconds == positions[i]);
        yield c.play_pause ();
        assert (c.loaded && player.position == positions[i]);
        yield c.stop ();
        yield c.play_pause ();
        assert (c.loaded && player.position == 0);
        yield c.close ();
    }
    yield library.close (); cleanup (path, directory);
}

private async void restored_music_selection () throws Error {
    string directory = DirUtils.make_tmp ("anthology-restored-music-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield c.restore (); yield c.configure_music_preload (0);
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "Earlier video"), "video", true);
    player.defer_load = true;
    var song = new MediaItem ("bbbbbbbbbbb", "song", "Music link");
    yield c.add (song, "music", true, 62);
    assert (!c.loaded && c.music.seconds == 62);
    yield c.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    player = new FakePlayer ();
    c = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield c.restore ();
    assert (c.video.tracks.length == 1 && c.mode == "music" && c.current_item.id == song.id);
    yield c.play_pause ();
    assert (c.loaded && player.position == 62);
    yield c.configure_music_preload (0);
    player.seconds = 45;
    yield c.checkpoint (true);
    yield c.play_pause (); yield c.play_pause ();
    assert (player.position == 45);
    // A row click, including the current occurrence, starts a fresh listen.
    yield c.select ("music", 0);
    assert (c.loaded && player.position == 0 && c.music.seconds == 0);
    player.seconds = 38;
    yield c.add (song, "music", true);
    assert (c.loaded && player.position == 0 && c.music.seconds == 0);
    yield c.add (song, "music", true, 17);
    assert (c.loaded && player.position == 17);
    yield c.close (); yield library.close (); cleanup (path, directory);
}

private async void reset_progress_while_opening () throws Error {
    string directory = DirUtils.make_tmp ("anthology-reset-opening-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var item = new MediaItem ("aaaaaaaaaaa", "video", "Resume this video");
    yield library.run ((r) => {
        var media = r.catalog.save_media (item.id, "video", item.title);
        r.activity.record_play (media.id, "video");
        r.activity.save_position (media.id, "video", 62, false, true);
    });
    var player = new FakePlayer (); player.defer_load = true;
    var c = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield c.restore ();
    yield c.add (item, "video", true);
    assert (!c.loaded && c.can_cancel_opening && c.video.seconds == 62);
    assert (yield c.edit_watch_state (item, "video", "reset"));
    player.loaded (); player.restarted ();
    assert (c.loaded && player.position == 0 && player.seeks == 0);
    player.seconds = 14;
    yield c.checkpoint (true);
    yield library.run ((r) => {
        assert (r.state.queue ("video").seconds == 14);
        assert (r.activity.resume_at (r.catalog.find_media (item.id).id, "video") == 14);
    });
    yield c.close (); yield library.close (); cleanup (path, directory);
}

private async void remove_current_while_opening () throws Error {
    string directory = DirUtils.make_tmp ("anthology-remove-opening-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer (); player.defer_load = true;
    var c = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield c.restore ();
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "Opening video"), "video", true, 62);
    assert (!c.loaded && c.can_cancel_opening);
    yield c.edit ("video", 0, 0, true);
    assert (player.stopped && c.current_item == null && c.video.tracks.length == 0);
    assert (!c.can_cancel_opening && c.status_text == "");
    player.loaded (); player.restarted (); player.failed ();
    assert (!c.loaded && !c.can_cancel_opening && c.playback_error == "");
    player.defer_load = false;
    yield c.add (new MediaItem ("bbbbbbbbbbb", "video", "Another video"), "video", true);
    assert (c.loaded && player.position == 0);
    yield c.close (); yield library.close (); cleanup (path, directory);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/video-queue/sessions-and-playlists", () => {
        var loop = new MainLoop ();
        sessions.begin ((o, result) => { try { sessions.end (result); } catch (Error e) { error ("Video sessions: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/video-queue/recommendations-and-countdown", () => {
        var loop = new MainLoop ();
        autoplay.begin ((o, result) => { try { autoplay.end (result); } catch (Error e) { error ("Video autoplay: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/video-queue/superseded-suggestion-and-shutdown", () => {
        var loop = new MainLoop ();
        superseded_suggestion.begin ((o, result) => { try { superseded_suggestion.end (result); } catch (Error e) { error ("Video selection: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/video-queue/paused-suggestion", () => {
        var loop = new MainLoop ();
        paused_suggestion.begin ((o, result) => { try { paused_suggestion.end (result); } catch (Error e) { error ("Paused suggestion: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/video-queue/shuffle-previous", () => {
        var loop = new MainLoop ();
        shuffle_previous.begin ((o, result) => { try { shuffle_previous.end (result); } catch (Error e) { error ("Shuffle previous: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/video-queue/restored-position", () => {
        var loop = new MainLoop ();
        restored_position.begin ((o, result) => { try { restored_position.end (result); } catch (Error e) { error ("Restored position: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/video-queue/restored-music-selection", () => {
        var loop = new MainLoop ();
        restored_music_selection.begin ((o, result) => { try { restored_music_selection.end (result); } catch (Error e) { error ("Restored music selection: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/video-queue/reset-progress-while-opening", () => {
        var loop = new MainLoop ();
        reset_progress_while_opening.begin ((o, result) => {
            try { reset_progress_while_opening.end (result); } catch (Error e) { error ("Reset while opening: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/video-queue/remove-current-while-opening", () => {
        var loop = new MainLoop ();
        remove_current_while_opening.begin ((o, result) => {
            try { remove_current_while_opening.end (result); } catch (Error e) { error ("Remove while opening: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    return Test.run ();
}
