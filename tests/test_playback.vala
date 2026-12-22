using Anthology;

private class LinkMetadataProvider : FakeProvider {
    public bool live_media;
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        var result = yield base.request (mode, operation, value, cancel);
        if (operation.has_prefix ("resolve_")) {
            var metadata = new Json.Object ();
            metadata.set_string_member ("id", value);
            metadata.set_string_member ("kind", live_media ? "live" : operation == "resolve_music" ? "song" : "video");
            metadata.set_string_member ("title", "Resolved public title");
            metadata.set_string_member ("description", "Public video description\nWith a second line.");
            metadata.set_boolean_member ("is_live", live_media);
            metadata.set_string_member ("shorts_status", "unknown");
            metadata.set_string_member ("artwork_uri", "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg");
            var creator = new Json.Object ();
            creator.set_string_member ("id", "UCfixture"); creator.set_string_member ("name", "Resolved creator");
            var creators = new Json.Array (); creators.add_object_element (creator);
            metadata.set_array_member ("creators", creators);
            result.set_object_member ("item", metadata);
        }
        return result;
    }
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-coordinator-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var provider = new FakeProvider ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    assert (player.loads == 0);
    var first = new MediaItem ("aaaaaaaaaaa", "video", "First");
    first.duration = 120;
    first.artwork_uri = "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg";
    var creator = new MediaItem ("UCfixture", "channel", "Fixture creator");
    creator.artwork_uri = "https://yt3.ggpht.com/fixture=s480";
    first.creators = {creator};
    first.byline = creator.title;
    yield c.add (first, "video", true);
    assert (player.loads == 1 && c.loaded);
    assert (player.loaded_title == "First");
    player.seconds = 37;
    provider.slow = true;
    bool switched = false;
    c.add.begin (new MediaItem ("bbbbbbbbbbb", "song", "Second"), "music", true, null, () => { switched = true; });
    while (!provider.resolving && !switched) {
        Timeout.add (1, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    assert (!switched && c.loaded && c.mode == "video" && !player.stopped);
    player.seconds = 39;
    while (!switched) {
        Timeout.add (1, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    assert (c.mode == "music" && c.video.tracks.length == 1 && c.music.tracks.length == 1);
    assert (provider.last_operation == "resolve_music");
    assert (c.video.seconds == 39 && player.loads == 2);
    assert (player.loaded_title == "Second");
    switched = false;
    c.select.begin ("video", 0, false, false, null, () => { switched = true; });
    while (!provider.resolving && !switched) {
        Timeout.add (1, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    assert (!switched && c.loaded && c.mode == "music" && !player.stopped);
    while (!switched) {
        Timeout.add (1, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    provider.slow = false;
    assert (player.position == 39 && c.mode == "video");
    assert (player.loaded_title == "First");
    c.pause ();
    assert (player.paused);
    c.seek (45);
    assert (player.position == 45);
    yield c.add (first, "video");
    assert (c.video.tracks[0].entry.id != c.video.tracks[1].entry.id);
    string id = c.video.tracks[0].entry.id;
    yield c.edit ("video", 0, 1);
    assert (c.video.tracks[1].entry.id == id && c.video.index () == 1);
    yield c.options ("video", true, "all");
    assert (c.video.next () == 0);
    c.video.select (0);
    assert (c.video.next () == 1);
    yield c.options ("video", false, "one");
    assert (c.video.next (true) == 0 && c.video.next () == 1);
    // Restore the playing selection before recording its position.
    c.video.current = id;
    yield c.checkpoint (true);
    yield c.close ();
    assert (player.closed);
    yield library.close ();

    library = yield Storage.Library.open (path);
    player = new FakePlayer ();
    c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    assert (player.loads == 0 && c.video.index () == 1 && c.video.seconds == 45);
    assert (c.video.tracks[0].item.artwork_uri == first.artwork_uri);
    assert (c.video.tracks[0].item.byline == "Fixture creator");
    assert (c.video.tracks[0].item.creators[0].artwork_uri == creator.artwork_uri);
    assert (c.video.repeat_mode == "one" && c.music.tracks.length == 1);
    yield c.select ("video", 1);
    assert (player.seconds == 45);
    yield c.advance (true);
    assert (!c.busy && player.seconds == 0 && c.loaded); // repeat one restarts at zero.
    yield c.options ("video", false, "off");
    yield c.advance (true);
    assert (!c.loaded && !c.busy && player.stopped && c.video.seconds == 0);
    yield c.select ("video", 1);
    assert (player.seconds == 0);
    yield c.edit ("video", 1, 0, true);
    assert (player.stopped && !c.loaded && c.video.current == null);
    // Resolution failure remains retryable and retains the queue.
    provider.fail = true;
    yield c.select ("video", 0);
    assert (!c.loaded && !c.busy && c.video.tracks.length == 1);
    provider.fail = false;
    yield c.retry ();
    assert (c.loaded);
    // Player failures before FILE_LOADED receive one bounded URL refresh.
    player.defer_load = true;
    yield c.select ("video", 0);
    int calls = provider.calls;
    player.failed ();
    while (c.busy) {
        Timeout.add (1, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    assert (provider.calls == calls + 1 && !c.loaded);
    player.failed ();
    assert (!c.loaded && player.stopped && provider.calls == calls + 1);
    player.defer_load = false;
    yield c.retry ();
    assert (c.loaded);
    player.seconds = 61;
    yield c.advance (); // Manual next at the end must flush unfinished media.
    assert (!c.busy && !c.loaded && c.video.seconds == 61);
    yield c.select ("video", 0);
    assert (player.seconds == 61);
    // Pause during a switch leaves the outgoing track paused and cancels the target.
    provider.slow = true;
    c.add.begin (new MediaItem ("ccccccccccc", "song", "Pending"), "music", true);
    while (!provider.resolving) {
        Timeout.add (1, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    yield c.play_pause ();
    while (c.busy) {
        Timeout.add (1, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    assert (provider.cancelled && player.paused && c.loaded && c.mode == "video");
    c.pause ();
    provider.cancelled = false;
    // Shutdown during extraction cancels it and drains owned work before returning.
    bool selected = false;
    c.select.begin ("music", 0, false, false, null, () => { selected = true; });
    while (!provider.resolving) {
        Timeout.add (1, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    yield c.close ();
    assert (selected && provider.cancelled && player.closed && !c.busy);
    yield library.close ();
    FileUtils.unlink (path);
    FileUtils.unlink (path + "-wal");
    FileUtils.unlink (path + "-shm");
    DirUtils.remove (directory);
}

private async void exercise_media_contexts () throws Error {
    string directory = DirUtils.make_tmp ("anthology-media-contexts-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var c = new PlaybackCoordinator (library, provider, new FakePlayer ());
    yield c.restore (); yield c.configure_music_preload (0);
    yield c.add (new MediaItem ("aaaaaaaaaaa", "song", "Shared fixture song"), "music");
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "Shared fixture video"), "video");
    yield c.add (new MediaItem ("bbbbbbbbbbb", "video", "Explicit music video"), "music");
    yield c.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    c = new PlaybackCoordinator (library, provider, new FakePlayer ());
    yield c.restore (); yield c.configure_music_preload (0);
    assert (c.music.tracks[0].item.kind == "song" && c.video.tracks[0].item.kind == "video");
    assert (c.music.tracks[1].item.kind == "video");
    yield c.select ("music", 0); assert (provider.last_operation == "resolve_music");
    yield c.select ("video", 0); assert (provider.last_operation == "resolve_video");
    yield c.select ("music", 1); assert (provider.last_operation == "resolve_video");
    provider.fail = true;
    int calls = provider.calls;
    yield c.add (new MediaItem ("ccccccccccc", "video", "Retry target"), "video", true);
    assert (!c.loaded && c.playback_error != "" && provider.calls == calls + 1);
    assert (c.mode == "video" && c.current_item.id == "ccccccccccc");
    provider.fail = false;
    yield c.retry ();
    assert (c.loaded && c.playback_error == "" && c.current_item.id == "ccccccccccc");
    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void exercise_collections () throws Error {
    string directory = DirUtils.make_tmp ("anthology-collections-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var provider = new FakeProvider ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    var previous = new MediaItem ("aaaaaaaaaaa", "video", "Previous video");
    var song = new MediaItem ("bbbbbbbbbbb", "song", "Collection song");
    var second = new MediaItem ("ccccccccccc", "song", "Second collection song");
    var unavailable = new MediaItem ("ddddddddddd", "song", "Unavailable song");
    unavailable.unavailable = true;
    // A video discovered in Music must retain video playback, while songs use
    // the audio resolver. Both belong to the Music queue/navigation context.
    yield c.play_collection ({new MediaItem ("fffffffffff", "video", "Music video")}, "music");
    assert (c.loaded && c.mode == "music" && provider.last_operation == "resolve_video");
    var album = new MediaItem ("MPREfixture", "album", "Fixture album");
    yield c.play_collection ({song}, "music", false, album);
    assert (c.loaded && c.mode == "music" && provider.last_operation == "resolve_music");
    yield library.run ((r) => { assert (r.activity.recent_collections ("music")[0].identity == album.id); });
    yield c.add (new MediaItem ("eeeeeeeeeee", "song", "Old queue entry"), "music");
    yield c.add (previous, "video", true);
    player.seconds = 37;
    int loads = player.loads;
    int queue_toasts = 0;
    c.message.connect ((text) => { if (text == "Added to queue") queue_toasts++; });
    // Nonplayable entries are ignored; repeated media keep distinct occurrences.
    yield c.play_collection ({song, unavailable, new MediaItem ("UCfixture", "artist", "Artist"), song}, "music");
    assert (c.mode == "music" && c.loaded && player.loads == loads + 1 && !c.busy);
    assert (c.music.tracks.length == 2 && c.music.index () == 0 && !c.music.shuffle);
    assert (c.music.tracks[0].entry.id != c.music.tracks[1].entry.id);
    assert (c.video.tracks.length == 1 && c.video.seconds == 37 && queue_toasts == 0);
    string selected = c.music.current;
    yield library.run ((r) => {
        var snapshot = r.state.queue ("music");
        assert (snapshot.entries.length == 2 && snapshot.current_entry == selected);
        assert (r.activity.resume_at (c.video.tracks[0].entry.media_id, "video") == 37);
    });
    loads = player.loads;
    // A failed second item rolls back the whole replacement and preserves audio.
    var invalid = new MediaItem ("invalid", "song", "Invalid canonical identity");
    yield c.play_collection ({second, invalid}, "music");
    assert (c.music.current == selected && c.music.tracks.length == 2);
    assert (c.loaded && !player.stopped && player.loads == loads && !c.busy);
    yield library.run ((r) => {
        assert (r.state.queue ("music").current_entry == selected);
        // The earlier successful insert in the rejected batch was rolled back.
        assert (r.catalog.save_media (second.id, second.kind, second.title).revision == 1);
    });
    yield c.play_collection ({unavailable}, "music");
    assert (c.music.current == selected && player.loads == loads);
    // Rejected replacement must leave failure handling connected to the old item.
    player.seconds = 24;
    player.failed ();
    while (c.busy) { Timeout.add (1, () => { exercise_collections.callback (); return Source.REMOVE; }); yield; }
    assert (c.loaded && player.loads == loads + 1 && c.music.current == selected && player.seconds == 24);
    yield c.play_collection ({song, second}, "music", true);
    assert (c.music.shuffle && c.music.tracks.length == 2 && c.music.index () >= 0);
    int other = c.music.next ();
    assert (other >= 0 && other != c.music.index ());
    // Resolution errors retain the accepted replacement for Retry.
    provider.fail = true;
    var failed_album = new MediaItem ("MPREretry", "album", "Retry album");
    yield c.play_collection ({second}, "music", false, failed_album);
    assert (!c.loaded && !c.busy && c.music.tracks.length == 1 && c.current_item.id == second.id);
    yield library.run ((r) => { assert (r.activity.recent_collections ("music").length == 1); });
    provider.fail = false;
    yield c.retry ();
    assert (c.loaded);
    yield library.run ((r) => { assert (r.activity.recent_collections ("music")[0].identity == failed_album.id); });
    provider.fail = true;
    yield c.play_collection ({second}, "music", false, new MediaItem ("MPREabandoned", "album", "Abandoned collection"));
    provider.fail = false;
    yield c.add (second, "music", true);
    // A separate selection of the same song is not a retry of the failed collection.
    yield library.run ((r) => { assert (r.activity.recent_collections ("music").length == 2); });
    // Queue edits are gated during collection extraction; shutdown drains it.
    provider.slow = true;
    bool finished = false;
    c.play_collection.begin ({song, second}, "music", false, null, (source, result) => {
        c.play_collection.end (result); finished = true;
    });
    while (!provider.resolving) {
        Timeout.add (1, () => { exercise_collections.callback (); return Source.REMOVE; }); yield;
    }
    assert (c.busy);
    yield c.add (previous, "music");
    assert (c.music.tracks.length == 2);
    yield c.close ();
    assert (finished && provider.cancelled && player.closed && !c.busy);
    yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm");
    DirUtils.remove (directory);
}

private async void exercise_enqueue_collections () throws Error {
    string directory = DirUtils.make_tmp ("anthology-enqueue-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var backend = new FakePlayer (); var provider = new FakeProvider ();
    var c = new PlaybackCoordinator (library, provider, backend);
    yield c.restore (); yield c.configure_music_preload (0);
    var first = new MediaItem ("aaaaaaaaaaa", "song", "Current song");
    var song = new MediaItem ("bbbbbbbbbbb", "song", "Album song");
    var other = new MediaItem ("ccccccccccc", "song", "Existing manual choice");
    var suggestion = new MediaItem ("ddddddddddd", "song", "Suggested song");
    yield c.play_collection ({first, other, song, suggestion}, "music");
    c.music.tracks[2].suggested = c.music.tracks[3].suggested = true;
    backend.seconds = 37;
    string selected = c.music.current;
    int loads = backend.loads;
    var unavailable = new MediaItem ("eeeeeeeeeee", "song", "Unavailable"); unavailable.unavailable = true;
    yield c.add_collection ({song, unavailable, new MediaItem ("UCfixture", "artist", "Artist"), song}, "music");
    assert (c.music.tracks.length == 5 && c.music.current == selected);
    assert (c.music.tracks[0].item == first && c.music.tracks[1].item == other);
    assert (c.music.tracks[2].item == song && c.music.tracks[3].item == song && c.music.tracks[4].item == suggestion);
    assert (!c.music.tracks[2].suggested && !c.music.tracks[3].suggested && c.music.tracks[4].suggested);
    assert (c.music.tracks[2].entry.id != c.music.tracks[3].entry.id);
    assert (backend.loads == loads && backend.seconds == 37 && c.loaded);
    string first_occurrence = c.music.tracks[2].entry.id;
    string second_occurrence = c.music.tracks[3].entry.id;
    // A failure after one valid insert must roll back the entire album, retaining queue and playback.
    var pending = new MediaItem ("fffffffffff", "song", "Rolled back song");
    yield c.add_collection ({pending, new MediaItem ("invalid", "song", "Invalid identity")}, "music");
    assert (c.music.tracks.length == 5 && c.music.current == selected && backend.loads == loads && backend.seconds == 37);
    yield library.run ((r) => {
        assert (r.catalog.find_media (pending.id) == null);
        var saved = r.state.queue ("music");
        assert (saved.entries.length == 5 && saved.current_entry == selected);
        assert (saved.entries[2].id == first_occurrence && saved.entries[3].id == second_occurrence);
    });
    yield c.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    backend = new FakePlayer (); c = new PlaybackCoordinator (library, provider, backend);
    yield c.restore ();
    assert (c.music.tracks.length == 5 && c.music.current == selected && c.music.seconds == 37 && backend.loads == 0);
    assert (c.music.tracks[2].entry.id == first_occurrence && c.music.tracks[3].entry.id == second_occurrence);
    yield c.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void exercise_direct_links () throws Error {
    string directory = DirUtils.make_tmp ("anthology-direct-links-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var provider = new LinkMetadataProvider ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "YouTube video"), "video", true, 32);
    assert (c.loaded && player.seconds == 32 && c.current_item.title == "Resolved public title");
    assert (player.loaded_title == "Resolved public title");
    assert (c.current_item.description == "Public video description\nWith a second line.");
    assert (provider.last_height == 1080);
    c.set_paused (true);
    yield c.configure_video_quality (720);
    assert (c.loaded && player.seconds == 32 && player.paused && provider.last_height == 720);
    assert (c.video_height == 720);
    yield library.run ((r) => { assert (r.state.setting ("playback_height") == "720"); });
    yield c.configure_video_quality (0);
    assert (c.loaded && player.seconds == 32 && player.paused && provider.last_height == 0);
    c.set_paused (false);
    assert (c.current_item.byline == "Resolved creator" && c.current_item.artwork_uri != null);
    yield library.run ((r) => {
        var saved = r.catalog.get_media (r.state.queue ("video").entries[0].media_id);
        assert (saved.title == "Resolved public title" && saved.artwork_uri != null);
    });
    player.seconds = 84;
    yield c.checkpoint (true);
    yield c.select ("video", 0);
    assert (player.seconds == 84);
    // Explicit zero is distinct from a link without a timestamp.
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "YouTube video"), "video", true, 0);
    assert (c.loaded && player.seconds == 0);
    yield c.add (new MediaItem ("bbbbbbbbbbb", "song", "YouTube Music track"), "music", true, 9);
    assert (provider.last_operation == "resolve_music" && c.current_item.kind == "song" && player.seconds == 9);
    assert (c.current_item.title == "Resolved public title" && player.loaded_title == "Resolved public title");
    assert (c.current_item.byline == "Resolved creator"); // Extraction fills unknown credits.
    var parser = new Json.Parser ();
    parser.load_from_data ("""
        {"id":"ddddddddddd","kind":"song","title":"Known credits","is_live":false,
         "creators":[{"id":null,"name":"Unlinked artist"},{"id":"UCcollaborator","name":"Collaborator"},{"id":null,"name":"Guest"}]}
        """);
    var known_song = new MediaItem.from_json (parser.get_root ().get_object ());
    yield c.add (known_song, "music", true);
    assert (c.current_item.title == "Known credits" && player.loaded_title == "Known credits");
    assert (c.current_item.byline == "Unlinked artist, Collaborator, Guest");
    assert (c.current_item.creators.length == 1 && c.current_item.creators[0].id == "UCcollaborator");
    yield c.retry ();
    assert (c.current_item.title == "Known credits" && player.loaded_title == "Known credits");
    var title_only = new MediaItem ("eeeeeeeeeee", "song", "Song without artist credits");
    yield c.add (title_only, "music", true);
    assert (c.current_item.title == "Song without artist credits" && player.loaded_title == title_only.title);
    var known_video = new MediaItem ("ggggggggggg", "video", "Known collaborators");
    known_video.byline = "Uploader and Guest";
    known_video.creators = {new MediaItem ("UCuploader", "channel", "Uploader"), new MediaItem ("UCguest", "channel", "Guest")};
    yield c.add (known_video, "video", true);
    assert (c.current_item.byline == "Uploader and Guest" && c.current_item.creators.length == 2);
    provider.live_media = true;
    yield c.add (new MediaItem ("ccccccccccc", "video", "YouTube live"), "video", true, 32);
    assert (c.current_item.live && player.seconds == 0 && c.video.seconds == 0);
    yield c.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    c = new PlaybackCoordinator (library, new FakeProvider (), new FakePlayer ());
    yield c.restore ();
    assert (c.video.tracks[0].item.title == "Resolved public title" && c.video.tracks[0].item.byline == "Resolved creator");
    assert (c.music.tracks[0].item.kind == "song");
    assert (c.music.tracks[0].item.title == "Resolved public title");
    assert (c.music.tracks[1].item.title == "Known credits");
    assert (c.music.tracks[2].item.title == "Song without artist credits");
    assert (c.music.tracks[1].item.byline == "Unlinked artist, Collaborator, Guest");
    assert (c.music.tracks[1].item.creators.length == 1 && c.music.tracks[1].item.creators[0].id == "UCcollaborator");
    yield c.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void exercise_paused_recording () throws Error {
    string directory = DirUtils.make_tmp ("anthology-paused-playback-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var coordinator = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield coordinator.restore (); yield coordinator.configure_music_preload (0);
    var saved = new MediaItem ("aaaaaaaaaaa", "video", "Saved video"); saved.duration = 120;
    var fresh = new MediaItem ("bbbbbbbbbbb", "video", "Paused video"); fresh.duration = 120;
    var song = new MediaItem ("ccccccccccc", "song", "Paused song"); song.duration = 120;
    yield coordinator.add (saved, "video", true);
    player.seconds = 32; yield coordinator.checkpoint (true);
    yield library.run ((r) => { r.state.set_setting ("history_paused", "true"); });
    player.seconds = 90; yield coordinator.checkpoint (true);
    assert (coordinator.video.seconds == 90);
    yield library.run ((r) => {
        assert (r.activity.resume_at (r.catalog.find_media (saved.id).id, "video") == 32);
        assert (r.state.queue ("video").seconds == 32);
    });
    yield coordinator.add (fresh, "video", true);
    player.seconds = 64; yield coordinator.checkpoint (true);
    yield coordinator.add (song, "music", true);
    player.seconds = 45; yield coordinator.checkpoint (true);
    yield coordinator.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        assert (r.activity.history_paused ());
        assert (r.activity.resume_at (r.catalog.find_media (saved.id).id, "video") == 32);
        assert (r.activity.history ("video").length == 1 && r.activity.history ("music").length == 0);
        assert (r.activity.position (r.catalog.find_media (fresh.id).id, "video") == null);
        assert (r.activity.position (r.catalog.find_media (song.id).id, "music") == null);
        assert (r.state.queue ("video").seconds == 0 && r.state.queue ("music").seconds == 0);
        r.state.set_setting ("history_paused", "false");
    });
    player = new FakePlayer ();
    coordinator = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield coordinator.restore (); yield coordinator.configure_music_preload (0);
    yield coordinator.select ("music", 0);
    player.seconds = 10; yield coordinator.checkpoint (true);
    yield library.run ((r) => {
        assert (r.activity.history ("music").length == 1);
        assert (r.activity.resume_at (r.catalog.find_media (song.id).id, "music") == 10);
        assert (r.state.queue ("music").seconds == 10);
    });
    yield coordinator.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void exercise_watch_edits () throws Error {
    string directory = DirUtils.make_tmp ("anthology-watch-edits-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield c.restore ();
    int routine_toasts = 0;
    c.message.connect ((text) => {
        if (text == "Playing" || text == "Opening media…" || text == "Finding a suggestion…") routine_toasts++;
    });
    var video = new MediaItem ("aaaaaaaaaaa", "video", "Fixture"); video.duration = 120;
    yield c.add (video, "video", true);
    player.seconds = 30; yield c.checkpoint (true);
    // Video and Music can share a canonical item without sharing watch state.
    yield library.run ((r) => { r.catalog.save_media (video.id, "song", "Music fixture", 120); });
    var sparse = new MediaItem (video.id, "video", "Fixture");
    yield c.edit_watch_state (sparse, "video", "watched");
    player.seconds = 50; yield c.checkpoint (true);
    yield library.run ((r) => {
        var state = r.activity.watch_state (video.id, "video");
        assert (state.completed && state.duration == 120 && state.seconds == 120);
        assert (!r.activity.watch_state (video.id, "music").watched);
        assert (r.state.queue ("video").seconds == 0);
    });
    yield c.edit_watch_state (video, "video", "unwatched");
    yield c.checkpoint (true);
    yield library.run ((r) => { assert (!r.activity.watch_state (video.id, "video").watched); });
    yield c.select ("video", 0);
    assert (player.seconds == 0);
    player.seconds = 70; yield c.checkpoint (true);
    yield c.edit_watch_state (video, "video", "reset");
    assert (player.seconds == 0);
    yield library.run ((r) => { assert (r.activity.watch_state (video.id, "video").seconds == 0); });
    player.seconds = 20; yield c.checkpoint (true);
    yield c.clear_history ();
    yield c.checkpoint (true);
    yield library.run ((r) => {
        assert (r.activity.history ("video").length == 0 && r.activity.history ("music").length == 0);
        assert (!r.activity.watch_state (video.id, "video").watched);
        assert (r.state.queue ("video").seconds == 0);
    });
    assert (routine_toasts == 0);
    yield c.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    yield library.run ((r) => { assert (!r.activity.watch_state (video.id, "video").watched); });
    yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void exercise_music_fallback () throws Error {
    string directory = DirUtils.make_tmp ("anthology-music-fallback-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var player = new FakePlayer (); player.failing_loads = 1;
    var coordinator = new PlaybackCoordinator (library, provider, player);
    yield coordinator.restore ();
    yield coordinator.add (new MediaItem ("aaaaaaaaaaa", "song", "Fixture song"), "music", true);
    for (int i = 0; i < 100 && (coordinator.busy || !coordinator.loaded); i++) {
        Timeout.add (5, () => { exercise_music_fallback.callback (); return Source.REMOVE; }); yield;
    }
    assert (coordinator.loaded && player.loads == 2 && provider.last_direct_audio);
    yield coordinator.select ("music", 0);
    assert (coordinator.loaded && !provider.last_direct_audio);
    yield coordinator.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void exercise_memory () throws Error {
    foreach (bool remember in new bool[] {false, true}) foreach (bool queues in new bool[] {false, true}) {
        string directory = DirUtils.make_tmp ("anthology-memory-XXXXXX");
        string path = Path.build_filename (directory, "library.sqlite3");
        var library = yield Storage.Library.open (path);
        var player = new FakePlayer ();
        var coordinator = new PlaybackCoordinator (library, new FakeProvider (), player);
        yield coordinator.restore ();
        assert (coordinator.remember_playback && coordinator.remember_queue);
        yield coordinator.add (new MediaItem ("aaaaaaaaaaa", "video", "First video"), "video");
        yield coordinator.add (new MediaItem ("bbbbbbbbbbb", "video", "Second video"), "video");
        yield coordinator.select ("video", 1); player.seconds = 17;
        yield coordinator.add (new MediaItem ("ccccccccccc", "song", "First song"), "music");
        yield coordinator.add (new MediaItem ("ddddddddddd", "song", "Second song"), "music");
        yield coordinator.select ("music", 1); player.seconds = 23;
        yield coordinator.configure_memory (remember, queues);
        assert (coordinator.video.tracks.length == 2 && coordinator.music.tracks.length == 2 && coordinator.loaded);
        yield coordinator.checkpoint (true);
        yield coordinator.close (); yield library.close ();
        library = yield Storage.Library.open (path);
        player = new FakePlayer ();
        coordinator = new PlaybackCoordinator (library, new FakeProvider (), player);
        yield coordinator.restore ();
        int count = queues ? 2 : remember ? 1 : 0;
        assert (coordinator.video.tracks.length == count && coordinator.music.tracks.length == count);
        assert (coordinator.remember_playback == remember && coordinator.remember_queue == queues);
        assert (player.loads == 0);
        if (remember) {
            assert (coordinator.mode == "music" && coordinator.current_item.id == "ddddddddddd");
            assert (coordinator.music.seconds == 23 && coordinator.video.seconds == 17);
        } else assert (coordinator.video.current == null && coordinator.music.current == null);
        yield coordinator.close (); yield library.close ();
        foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
        DirUtils.remove (directory);
    }
}

private async void exercise_history_counts () throws Error {
    string directory = DirUtils.make_tmp ("anthology-play-counts-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield c.restore (); yield c.configure_music_preload (0);
    yield c.add (new MediaItem ("aaaaaaaaaaa", "song", "Repeated song"), "music", true);
    yield library.run ((r) => { assert (r.activity.history ("music")[0].plays == 1); });
    yield c.retry ();
    player.failed ();
    while (c.busy) { Timeout.add (1, () => { exercise_history_counts.callback (); return Source.REMOVE; }); yield; }
    player.loaded (); // A duplicate backend notification is not a new play.
    yield library.run ((r) => { assert (r.activity.history ("music")[0].plays == 1); });
    yield c.select ("music", 0, true);
    yield c.options ("music", false, "one");
    yield c.advance (true);
    yield library.run ((r) => {
        var history = r.activity.history ("music");
        assert (history.length == 1 && history[0].plays == 3);
    });
    yield c.add (new MediaItem ("bbbbbbbbbbb", "song", "Other song"), "music", true);
    yield c.select ("music", 0, true);
    yield library.run ((r) => {
        var history = r.activity.history ("music");
        assert (history.length == 2 && history[0].plays == 4 && history[1].plays == 1);
        assert (r.catalog.get_media (history[0].media_id).service_id == "aaaaaaaaaaa");
    });
    yield c.close (); yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void exercise_switch_after_cache_clear () throws Error {
    foreach (bool recreate in new bool[] {false, true}) {
        string directory = DirUtils.make_tmp ("anthology-switch-cache-XXXXXX");
        string path = Path.build_filename (directory, "library.sqlite3");
        var library = yield Storage.Library.open (path);
        var player = new FakePlayer ();
        var coordinator = new PlaybackCoordinator (library, new FakeProvider (), player);
        yield coordinator.restore ();
        yield coordinator.configure_music_preload (0);
        yield coordinator.configure_memory (false, false);
        yield library.run ((r) => { r.state.set_setting ("playback_history_paused", "true"); });
        var song = new MediaItem ("aaaaaaaaaaa", "song", "Transient fixture song");
        var next = new MediaItem ("ccccccccccc", "song", "Other transient song");
        yield coordinator.add (song, "music", true);
        yield coordinator.add (next, "music");
        yield coordinator.add (song, "music");
        assert (coordinator.loaded && coordinator.mode == "music");
        string[] occurrences = {};
        foreach (var track in coordinator.music.tracks) occurrences += track.entry.id;
        string previous_media = coordinator.music.tracks[0].entry.media_id;
        yield library.run ((r) => {
            r.state.clear_cache ();
            assert (r.catalog.find_media (song.id) == null && r.catalog.find_media (next.id) == null);
        });
        // A paused checkpoint must not recreate cleared metadata or history.
        player.seconds = 27;
        yield coordinator.checkpoint (true);
        yield library.run ((r) => {
            assert (r.catalog.find_media (song.id) == null);
            assert (r.activity.history ("music").length == 0);
            r.state.set_setting ("playback_history_paused", "false");
            // Browsing another section can recreate the same canonical item
            // under a new storage UUID before the old queue checkpoints.
            if (recreate) r.catalog.save_media (song.id, "video", "Re-created fixture video", 120);
        });
        string? message = null;
        coordinator.message.connect ((text) => { message = text; });
        if (recreate) yield coordinator.checkpoint (true);
        yield coordinator.add (new MediaItem ("bbbbbbbbbbb", "video", "Switch fixture video"), "video", true);
        assert (coordinator.loaded && coordinator.mode == "video" && message == null);
        assert (coordinator.music.current == occurrences[0]);
        yield library.run ((r) => {
            var restored = r.catalog.find_media (song.id);
            assert (restored != null && restored.id != previous_media);
            assert (LibraryService.load_item (r, restored, "music").kind == "song");
            if (recreate) assert (LibraryService.load_item (r, restored, "video").kind == "video");
            assert (r.activity.position (restored.id, "music").seconds == 27);
            assert (r.state.queue ("music").entries.length == 0);
        });
        // A different stale queue item can still be selected, then all queued
        // occurrences can be persisted without changing their identities.
        yield coordinator.select ("music", 1);
        assert (coordinator.loaded && coordinator.mode == "music" && player.seconds == 0);
        yield coordinator.configure_memory (true, true);
        yield library.run ((r) => {
            var saved = r.state.queue ("music");
            assert (saved.entries.length == occurrences.length);
            for (int i = 0; i < saved.entries.length; i++) assert (saved.entries[i].id == occurrences[i]);
            assert (saved.entries[0].media_id == saved.entries[2].media_id);
            assert (saved.current_entry == occurrences[1]);
        });
        yield coordinator.select ("music", 0);
        assert (coordinator.loaded && coordinator.mode == "music" && player.seconds == 0 && message == null);
        yield coordinator.close (); yield library.close ();
        foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
        DirUtils.remove (directory);
    }
}

private async void exercise_checkpoint_after_queue_clear () throws Error {
    foreach (bool remember in new bool[] {false, true}) {
        string directory = DirUtils.make_tmp ("anthology-checkpoint-queue-XXXXXX");
        string path = Path.build_filename (directory, "library.sqlite3");
        var library = yield Storage.Library.open (path);
        var player = new FakePlayer ();
        var coordinator = new PlaybackCoordinator (library, new FakeProvider (), player);
        yield coordinator.restore (); yield coordinator.configure_music_preload (0);
        yield coordinator.configure_memory (remember, true);
        yield library.run ((r) => { r.state.set_setting ("playback_history_paused", "true"); });
        var song = new MediaItem ("aaaaaaaaaaa", "song", "Remembered fixture song");
        yield coordinator.add (song, "music", true);
        yield coordinator.add (new MediaItem ("ccccccccccc", "song", "Remembered next song"), "music");
        string[] occurrences = {};
        foreach (var track in coordinator.music.tracks) occurrences += track.entry.id;
        // An external queue reset can remove the persisted references while
        // this process still has an active, detached playback queue.
        yield library.run ((r) => {
            r.state.save_queue ("music", new Storage.QueueSnapshot ());
            r.state.clear_cache ();
            assert (r.catalog.find_media (song.id) == null);
            r.state.set_setting ("playback_history_paused", "false");
        });
        player.seconds = 39;
        yield coordinator.checkpoint (true);
        yield library.run ((r) => {
            var saved = r.state.queue ("music");
            assert (saved.entries.length == occurrences.length);
            for (int i = 0; i < saved.entries.length; i++) assert (saved.entries[i].id == occurrences[i]);
            assert (saved.current_entry == (remember ? occurrences[0] : null));
            assert (saved.seconds == (remember ? 39 : 0));
            assert (r.activity.position (saved.entries[0].media_id, "music").seconds == 39);
        });
        yield coordinator.add (new MediaItem ("bbbbbbbbbbb", "video", "Remembered switch video"), "video", true);
        assert (coordinator.loaded && coordinator.mode == "video");
        // Manually selecting the checkpointed song starts a new listen.
        yield coordinator.select ("music", 0);
        assert (coordinator.loaded && coordinator.mode == "music" && player.seconds == 0);
        yield coordinator.close (); yield library.close ();
        foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
        DirUtils.remove (directory);
    }
}

private class CaptionProvider : FakeProvider {
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        var result = yield base.request (mode, operation, value, cancel);
        if (operation == "resolve_video") {
            var track = new Json.Object ();
            track.set_string_member ("language", "fr");
            track.set_string_member ("format", "vtt");
            track.set_string_member ("url", "https://example.invalid/fixture.vtt");
            track.set_boolean_member ("automatic", false);
            result.get_array_member ("subtitles").add_object_element (track);
        }
        return result;
    }
}

private class DecoderPlayer : FakePlayer {
    public string? observed;
    public bool captions;
    public override void subtitle (string? url) { captions = url != null; }
    public override void stop () { base.stop (); captions = false; }
    public DecoderFallback tier;
    public override void decoder_fallback (DecoderFallback fallback) { tier = fallback; }
    public override string hardware_decoder { owned get {
        if (observed != null) return observed;
        return tier == DecoderFallback.NONE ? "vaapi" : tier == DecoderFallback.COPY ? "vaapi-copy" : "no";
    } }
}

private async void decoder_recovery () throws Error {
    var dir = DirUtils.make_tmp ("anthology-decoder-XXXXXX");
    var path = Path.build_filename (dir, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new DecoderPlayer ();
    var c = new PlaybackCoordinator (library, new CaptionProvider (), player);
    var desktop = new MprisPlayer (c);
    yield c.restore ();
    var item = new MediaItem ("aaaaaaaaaaa", "video", "Video");
    yield c.add (item, "video", true);
    string occurrence = c.video.current;
    c.seek (37); c.pause (); c.subtitle (1); player.speed (1.5);
    player.failure_reason = PlaybackFailure.VIDEO_OUTPUT;
    foreach (var tier in new DecoderFallback[] {DecoderFallback.COPY, DecoderFallback.SOFTWARE}) {
        player.failed ();
        assert (c.decoder_recovering && c.can_seek && c.transport_paused && c.transport_duration == 120);
        if (tier == DecoderFallback.COPY) {
            assert (desktop.can_pause && desktop.can_play && desktop.can_seek && desktop.playback_status == "Paused");
            yield desktop.play ();
            assert (desktop.playback_status == "Playing");
            desktop.pause ();
            yield desktop.seek (1000000); // While persisting the first retry.
            assert (c.transport_position == 38 && desktop.position == 38000000);
        } else {
            // During backoff the player has stopped. Accept the latest intent.
            yield c.configure_hardware (false);
            assert (!c.hardware_acceleration && c.decoder_recovering);
            assert (desktop.can_seek && desktop.position == 38000000);
            yield desktop.seek (11000000);
            yield c.configure_hardware (true);
            assert (c.transport_position == 49 && player.tier == DecoderFallback.COPY);
            assert (player.loads == 2 && c.recovery_count == 2);
            yield c.configure_video_quality (720);
            yield c.prepare_for_sleep (true);
            yield c.prepare_for_sleep (false);
            assert (c.loaded && c.transport_paused && c.recovery_count == 2);
            yield c.play_pause ();
        }
        for (int i = 0; i < 300 && !c.loaded; i++) {
            Timeout.add (10, () => { decoder_recovery.callback (); return Source.REMOVE; }); yield;
        }
        assert (c.loaded && player.tier == tier && c.video.current == occurrence);
        assert (player.playback_rate == 1.5 && player.captions && c.selected_subtitle == 1);
        if (tier == DecoderFallback.COPY)
            assert (player.hardware_decoder == "vaapi-copy" && player.position == 38 && player.paused);
        else
            assert (player.hardware_decoder == "no" && player.position == 49 && !player.paused && c.video_height == 720);
    }
    player.failed ();
    assert (!c.loaded && !c.recovering && player.loads == 3 && c.hardware_acceleration);
    yield c.add (item, "video", true);
    assert (player.tier == DecoderFallback.NONE && c.loaded);
    // mpv may already have fallen back in-stream. The first hardware
    // frame must not override a subsequent positive software observation.
    player.first_video_frame ();
    player.observed = "no";
    player.failed ();
    assert (!c.loaded && !c.recovering && player.loads == 4);
    player.observed = "nvdec-copy";
    yield c.add (item, "video", true);
    player.failed ();
    for (int i = 0; i < 300 && !c.loaded; i++) {
        Timeout.add (10, () => { decoder_recovery.callback (); return Source.REMOVE; }); yield;
    }
    assert (c.loaded && player.tier == DecoderFallback.SOFTWARE);
    player.observed = null;
    assert (player.hardware_decoder == "no" && player.loads == 6);
    yield c.configure_hardware (false);
    player.failed ();
    assert (!c.loaded && !c.recovering && player.loads == 6);
    yield c.close (); yield library.close ();
    FileUtils.unlink (path); DirUtils.remove (dir);
}

private class SegmentPlayer : FakePlayer {
    public bool stalled;
    public override bool buffering { get { return stalled; } }
}

private class SegmentFixture : CommunityService {
    public SegmentFixture (Storage.Library library) { base (library); }

    public override async Json.Node get_json (string url, Cancellable cancel) throws Error {
        var parser = new Json.Parser ();
        parser.load_from_data ("""[{"videoID":"aaaaaaaaaaa","segments":[
            {"segment":[15,20],"category":"sponsor","actionType":"skip"},
            {"segment":[10,16],"category":"sponsor","actionType":"skip"},
            {"segment":[20,22],"category":"sponsor","actionType":"skip"},
            {"segment":[24,30],"category":"intro","actionType":"skip"},
            {"segment":[50,50],"category":"poi_highlight","actionType":"poi"},
            {"segment":[40,40],"category":"poi_highlight","actionType":"poi"}
        ]}]""");
        return parser.get_root ().copy ();
    }
}

private async void sponsor_switch () throws Error {
    var dir = DirUtils.make_tmp ("anthology-segments-XXXXXX");
    var path = Path.build_filename (dir, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new SegmentPlayer ();
    var provider = new FakeProvider ();
    var service = new SegmentFixture (library);
    var c = new PlaybackCoordinator (library, provider, player, null, service);
    yield c.restore ();
    yield service.configure (true, false, {"sponsor", "intro"}, true, null, null, {"intro"});
    uint64 action = 0;
    bool undo = false;
    c.sponsor_action.connect ((serial, category, automatic) => {
        if (category != null) { action = serial; undo = automatic; }
    });
    yield c.add (new MediaItem ("aaaaaaaaaaa", "video", "Playing"), "video", true);
    player.seconds = 12;
    provider.slow = true; provider.response_delay_ms = 800;
    c.add.begin (new MediaItem ("bbbbbbbbbbb", "song", "Pending"), "music", true);
    while (c.busy && !provider.resolving) {
        Timeout.add (2, () => { sponsor_switch.callback (); return Source.REMOVE; }); yield;
    }
    assert (c.preparing_switch);
    player.buffer_changed ();
    Timeout.add (320, () => { sponsor_switch.callback (); return Source.REMOVE; }); yield;
    assert (c.preparing_switch && player.position == 22 && player.seeks == 1);
    assert (c.pending_mode == "music" && c.pending_item.id == "bbbbbbbbbbb" && undo);
    c.activate_sponsor_action (action);
    assert (player.position == 12 && player.seeks == 2);
    var mpris = new MprisPlayer (c);
    assert (mpris.can_pause && !mpris.can_seek && !mpris.can_go_next);
    mpris.pause ();
    while (c.busy) {
        Timeout.add (10, () => { sponsor_switch.callback (); return Source.REMOVE; }); yield;
    }
    assert (provider.cancelled && player.paused && c.mode == "video");
    assert (c.pending_mode == null && c.pending_item == null);
    c.pause ();
    Timeout.add (80, () => { sponsor_switch.callback (); return Source.REMOVE; }); yield;
    assert (player.position == 12);
    c.seek (17);
    Timeout.add (80, () => { sponsor_switch.callback (); return Source.REMOVE; }); yield;
    assert (player.position == 17);
    c.jump_highlight (); assert (player.position == 40);
    c.jump_highlight (); assert (player.position == 50);
    c.jump_highlight (); assert (player.position == 40);
    c.seek (25);
    Timeout.add (80, () => { sponsor_switch.callback (); return Source.REMOVE; }); yield;
    assert (player.position == 25 && !undo);
    c.activate_sponsor_action (action);
    assert (player.position == 30);
    player.stalled = true;
    c.seek (8); player.seconds = 11; player.buffer_changed ();
    Timeout.add (80, () => { sponsor_switch.callback (); return Source.REMOVE; }); yield;
    assert (player.position == 11);
    player.stalled = false; player.buffer_changed ();
    Timeout.add (80, () => { sponsor_switch.callback (); return Source.REMOVE; }); yield;
    assert (player.position == 22 && undo);
    yield service.configure (false, false);
    c.activate_sponsor_action (action);
    assert (player.position == 22 && c.sponsor_segments.length == 0);
    yield c.close ();
    yield library.close ();
    FileUtils.unlink (path); DirUtils.remove (dir);
}

private class OfflinePlayer : FakePlayer {
    public string local_path = "";
    public override void load_local (string path, bool paused = false) throws Error {
        local_path = path;
        load (new Json.Object (), paused);
    }
}

private async void offline_music_video () throws Error {
    string root = DirUtils.make_tmp ("anthology-mixed-playlist-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    string audio = Path.build_filename (root, "audio.m4a");
    FileUtils.set_contents (audio, "audio");
    string fingerprint = Storage.FileSafety.fingerprint (audio);
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var backend = new OfflinePlayer ();
    var coordinator = new PlaybackCoordinator (library, provider, backend);
    yield coordinator.restore ();
    MediaItem? item = null;
    yield library.run ((r) => {
        var media = LibraryService.save_item (r, new MediaItem ("aaaaaaaaaaa", "video", "Music video"), "music");
        var list = r.playlists.create ("Videos", "music");
        r.playlists.append (list.id, media.id);
        r.downloads.save_plan (new Storage.DownloadPlan (list.id, "audio", 0, root));
        var job = r.downloads.next_pending ();
        r.downloads.transition (job.id, "running");
        var file = r.downloads.register_file (media.id, "audio", 0, audio, 5, true);
        r.downloads.set_fingerprint (file.id, fingerprint);
        r.downloads.finish_job (job.id, file.id);
        r.downloads.attach_owners (job.id, file.id);
        assert (r.downloads.available_media ({media.id}, "audio", 0).contains (media.id));
        item = LibraryService.load_item (r, r.catalog.get_media (media.id), "music");
    });
    yield coordinator.add (new MediaItem ("bbbbbbbbbbb", "video", "Previous"), "video", true);
    assert (coordinator.loaded);
    provider.fail = true;
    int calls = provider.calls;
    yield coordinator.play_collection ({item}, "music");
    assert (coordinator.loaded && backend.local_path == audio && provider.calls == calls);
    yield coordinator.close (); yield library.close ();
    FileUtils.unlink (audio); FileUtils.unlink (path); DirUtils.remove (root);
}

private async void large_collection () throws Error {
    string root = DirUtils.make_tmp ("anthology-large-playlist-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var coordinator = new PlaybackCoordinator (library, new FakeProvider (), new FakePlayer ());
    yield coordinator.restore ();
    var items = new MediaItem[10001];
    var repeated = new MediaItem ("aaaaaaaaaaa", "song", "Repeated song");
    for (int i = 0; i < items.length; i++) items[i] = repeated;
    foreach (bool shuffle in new bool[] {false, true}) {
        yield coordinator.play_collection (items, "music", shuffle);
        var queue = coordinator.music;
        assert (coordinator.loaded && queue.tracks.length == items.length && queue.shuffle == shuffle);
        assert (queue.tracks[0].entry.id != queue.tracks[10000].entry.id);
        yield library.run_read ((r) => {
            var saved = r.state.queue ("music");
            assert (saved.entries.length == items.length && saved.current_entry == queue.current);
        });
    }
    yield coordinator.close (); yield library.close ();
    FileUtils.unlink (path); DirUtils.remove (root);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/playback/offline-music-video", () => {
        var loop = new MainLoop ();
        offline_music_video.begin ((obj, res) => {
            try { offline_music_video.end (res); } catch (Error e) { error ("%s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/playback/large-collection", () => {
        var loop = new MainLoop ();
        large_collection.begin ((obj, res) => {
            try { large_collection.end (res); } catch (Error e) { error ("%s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/playback/decoder-recovery", () => {
        var loop = new MainLoop ();
        decoder_recovery.begin ((obj, res) => {
            try { decoder_recovery.end (res); } catch (Error e) { error ("%s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/playback/sponsor-switch", () => {
        var loop = new MainLoop ();
        sponsor_switch.begin ((obj, res) => {
            try { sponsor_switch.end (res); } catch (Error e) { error ("%s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/playback/checkpoint-after-external-queue-clear", () => {
        var loop = new MainLoop ();
        exercise_checkpoint_after_queue_clear.begin ((source, result) => {
            try { exercise_checkpoint_after_queue_clear.end (result); } catch (Error e) { error ("Cleared queue checkpoint fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/switch-after-cache-clear", () => {
        var loop = new MainLoop ();
        exercise_switch_after_cache_clear.begin ((source, result) => {
            try { exercise_switch_after_cache_clear.end (result); } catch (Error e) { error ("Cache-clear switch fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/section-specific-media-kinds", () => {
        var loop = new MainLoop ();
        exercise_media_contexts.begin ((source, result) => {
            try { exercise_media_contexts.end (result); } catch (Error e) { error ("Media context fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/history-counts", () => {
        var loop = new MainLoop ();
        exercise_history_counts.begin ((o, result) => {
            try { exercise_history_counts.end (result); } catch (Error e) { error ("Play count fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/coordinator", () => {
        var loop = new MainLoop ();
        exercise.begin ((o, result) => {
            try { exercise.end (result); } catch (Error e) { error ("Coordinator test failed: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/playback/collections", () => {
        var loop = new MainLoop ();
        exercise_collections.begin ((source, result) => {
            try { exercise_collections.end (result); } catch (Error e) { error ("Collection test failed: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/playback/enqueue-collections", () => {
        var loop = new MainLoop ();
        exercise_enqueue_collections.begin ((source, result) => {
            try { exercise_enqueue_collections.end (result); } catch (Error e) { error ("Enqueue collection test failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/direct-links", () => {
        var loop = new MainLoop ();
        exercise_direct_links.begin ((source, result) => {
            try { exercise_direct_links.end (result); } catch (Error e) { error ("Direct link test failed: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/playback/watch-edits", () => {
        var loop = new MainLoop ();
        exercise_watch_edits.begin ((source, result) => {
            try { exercise_watch_edits.end (result); } catch (Error e) { error ("Watch state test failed: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/playback/paused-history-and-positions", () => {
        var loop = new MainLoop ();
        exercise_paused_recording.begin ((source, result) => {
            try { exercise_paused_recording.end (result); } catch (Error e) { error ("Paused playback fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/playback/music-fallback", () => {
        var loop = new MainLoop ();
        exercise_music_fallback.begin ((source, result) => {
            try { exercise_music_fallback.end (result); } catch (Error e) { error ("Music fallback failed: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/playback/memory-preferences", () => {
        var loop = new MainLoop ();
        exercise_memory.begin ((source, result) => {
            try { exercise_memory.end (result); } catch (Error e) { error ("Memory preferences failed: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    return Test.run ();
}
