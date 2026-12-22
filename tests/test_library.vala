using Anthology.Storage;

private string test_executable;

// Only sanitized, temporary databases are used. Helpers/providers are never started.
private class Fixture : Object {
    public string directory;
    public string path;
    public Library library;

    public Fixture () throws Error {
        directory = DirUtils.make_tmp ("anthology-library-test-XXXXXX");
        path = Path.build_filename (directory, "library.sqlite3");
        reopen ();
    }

    public void reopen () throws Error {
        var loop = new MainLoop ();
        Error? failure = null;
        Library.open.begin (path, null, (source, result) => {
            try { library = Library.open.end (result); } catch (Error e) { failure = e; }
            loop.quit ();
        });
        loop.run ();
        if (failure != null) throw failure;
    }

    public void run (owned LibraryOperation operation, Cancellable? cancel = null) throws Error {
        var loop = new MainLoop ();
        Error? failure = null;
        library.run.begin ((owned) operation, cancel, (source, result) => {
            try { library.run.end (result); } catch (Error e) { failure = e; }
            loop.quit ();
        });
        loop.run ();
        if (failure != null) throw failure;
    }

    public void close () throws Error {
        var loop = new MainLoop ();
        Error? failure = null;
        library.close.begin ((source, result) => {
            try { library.close.end (result); } catch (Error e) { failure = e; }
            loop.quit ();
        });
        loop.run ();
        if (failure != null) throw failure;
    }

    public void cleanup () throws Error {
        close ();
        foreach (string name in new string[] {"library.sqlite3", "library.sqlite3-wal", "library.sqlite3-shm"})
            FileUtils.unlink (Path.build_filename (directory, name));
        assert (DirUtils.remove (directory) == 0);
    }
}

private void test_catalog_restart () throws Error {
    var fixture = new Fixture ();
    string media_id = "";
    string artist_id = "";
    string channel_id = "";
    fixture.run ((r) => {
        var media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture ' ; -- title", 120);
        media_id = media.id;
        assert (Uuid.string_is_valid (media.id));
        var updated = r.catalog.save_media ("aaaaaaaaaaa", "song", "Updated fixture", 120);
        assert (updated.id == media_id);
        assert (updated.created_at == media.created_at);
        assert (updated.revision == media.revision + 1);
        assert (updated.modified_at > media.modified_at);
        var artist = r.catalog.save_creator ("UCfixture", "artist", "Fixture artist");
        var channel = r.catalog.save_creator ("UCfixture", "channel", "Fixture channel");
        artist_id = artist.id;
        channel_id = channel.id;
        assert (artist_id != channel_id);
        r.catalog.link_creator (media_id, artist_id);
        r.catalog.follow (artist_id);
        r.catalog.follow (artist_id);
        r.catalog.follow (channel_id);
        r.catalog.like (media_id, "music");
        r.catalog.like (media_id, "music");
        r.activity.dismiss_media (media_id, "video");
        r.activity.hide_creator (artist_id, "music");
    });
    fixture.close ();
    fixture.reopen ();
    fixture.run ((r) => {
        assert (r.catalog.get_media (media_id).title == "Updated fixture");
        assert (r.catalog.follows ("artist").length == 1);
        assert (r.catalog.follows ("channel")[0].id == channel_id);
        assert (r.catalog.likes ("music")[0].id == media_id);
        assert (r.catalog.likes ("video").length == 0);
        assert (r.catalog.creators_for_media (media_id)[0].id == artist_id);
        // Repeated lookups must drop old bindings and recover from a miss.
        try { r.catalog.get_media ("missing"); assert_not_reached (); }
        catch (StorageError.NOT_FOUND e) {}
        var other = r.catalog.save_media ("bbbbbbbbbbb", "video", "Another fixture");
        assert (r.catalog.get_media (other.id).music_kind == null);
        assert (r.catalog.creators_for_media (other.id).length == 0);
        assert (r.catalog.get_media (media_id).music_kind == "song");
        assert (r.catalog.creators_for_media (media_id)[0].id == artist_id);
        assert (r.activity.is_dismissed (media_id, "video"));
        assert (!r.activity.is_dismissed (media_id, "music"));
        assert (r.activity.is_hidden (artist_id, "music"));
        r.catalog.follow (channel_id, false);
        r.catalog.like (media_id, "music", false);
        r.activity.reset_feedback ();
        assert (r.catalog.follows ("channel").length == 0);
        assert (r.catalog.follows ("artist").length == 1);
        assert (r.catalog.likes ("music").length == 0);
        assert (!r.activity.is_hidden (artist_id, "music"));
    });
    fixture.cleanup ();
}

private void test_playlists () throws Error {
    var fixture = new Fixture ();
    string playlist_id = "";
    string a = "", b = "", first = "", second = "", third = "";
    fixture.run ((r) => {
        a = r.catalog.save_media ("aaaaaaaaaaa", "video", "A").id;
        b = r.catalog.save_media ("bbbbbbbbbbb", "video", "B").id;
        playlist_id = r.playlists.create ("Local fixture", "video").id;
        first = r.playlists.append (playlist_id, a);
        second = r.playlists.append (playlist_id, b);
        third = r.playlists.append (playlist_id, a);
        assert (first != third);
        r.playlists.reorder (playlist_id, {third, first, second});
    });
    fixture.close ();
    fixture.reopen ();
    fixture.run ((r) => {
        var entries = r.playlists.entries (playlist_id);
        assert (entries.length == 3);
        assert (entries[0].id == third && entries[0].media_id == a && entries[0].ordinal == 0);
        assert (entries[1].id == first && entries[1].media_id == a);
        assert (entries[2].id == second && entries[2].media_id == b);
    });
    try {
        fixture.run ((r) => { r.playlists.reorder (playlist_id, {first, first, second}); });
        assert_not_reached ();
    } catch (StorageError e) { assert (e is StorageError.INVALID); }
    fixture.run ((r) => {
        assert (r.playlists.entries (playlist_id)[0].id == third);
        r.playlists.remove_entry (playlist_id, first);
        r.playlists.rename (playlist_id, "Renamed");
        var entries = r.playlists.entries (playlist_id);
        assert (entries.length == 2 && entries[0].id == third && entries[1].id == second && entries[1].ordinal == 1);
        assert (r.playlists.get_playlist (playlist_id).title == "Renamed");
    });
    fixture.cleanup ();
}

private void test_playlist_entry_undo () throws Error {
    var fixture = new Fixture ();
    fixture.run ((r) => {
        string media = r.catalog.save_media ("aaaaaaaaaaa", "song", "Undo fixture").id;
        string playlist = r.playlists.create ("Undo", "music").id;
        string first = r.playlists.append (playlist, media);
        string removed_id = r.playlists.append (playlist, media);
        r.playlists.append (playlist, media);
        var removed = r.playlists.remove_for_undo (playlist, removed_id);
        string concurrent = r.playlists.append (playlist, media);
        r.playlists.restore_entry (removed);
        var restored = r.playlists.entries (playlist);
        assert (restored.length == 4 && restored[0].id == first && restored[1].id != removed_id &&
            restored[1].media_id == media && restored[3].id == concurrent);
        r.playlists.restore_entry (removed);
        assert (r.playlists.entries (playlist).length == 4);
    });
    fixture.cleanup ();
}

private void test_undo_after_collection () throws Error {
    var fixture = new Fixture ();
    PlaylistRemoval? removed = null;
    fixture.run ((r) => {
        var media = r.catalog.save_media ("aaaaaaaaaaa", "song", "Only reference");
        var artist = r.catalog.save_creator ("UCfixture", "artist", "Artist");
        r.catalog.link_creator (media.id, artist.id);
        var list = r.playlists.create ("Undo", "music");
        removed = r.playlists.remove_for_undo (list.id, r.playlists.append (list.id, media.id));
    });
    fixture.run ((r) => {
        r.state.cache ("feed.test", r.catalog.save_media ("bbbbbbbbbbb", "song", "Other").id, get_real_time () + 100000000);
    });
    fixture.run ((r) => {
        assert (r.catalog.find_media ("aaaaaaaaaaa") == null);
        r.playlists.restore_entry (removed);
        var restored = r.playlists.entries (removed.playlist_id)[0];
        assert (r.catalog.get_media (restored.media_id).title == "Only reference");
        assert (r.catalog.creators_for_media (restored.media_id)[0].name == "Artist");
    });
    fixture.cleanup ();
}

private void test_mirrors () throws Error {
    var fixture = new Fixture ();
    string mirror_id = "", a = "", b = "";
    string first = "", duplicate = "", removed = "";
    int64 snapshot_at = 0;
    fixture.run ((r) => {
        a = r.catalog.save_media ("aaaaaaaaaaa", "video", "A").id;
        b = r.catalog.save_media ("bbbbbbbbbbb", "video", "B").id;
        mirror_id = r.playlists.create ("Mirror", "video", "PLfixture").id;
        assert (r.playlists.create ("Ignored title", "video", "PLfixture").id == mirror_id);
        assert (r.playlists.apply_snapshot (mirror_id, new MirrorSnapshot ("Complete", {
            new Entry (a, "entry_a"), new Entry (b, "entry_b"), new Entry (a, "duplicate_a")}, true)));
        var entries = r.playlists.entries (mirror_id);
        first = entries[0].id; removed = entries[1].id; duplicate = entries[2].id;
        snapshot_at = r.playlists.get_playlist (mirror_id).snapshot_at;
    });
    foreach (string operation in new string[] {"append", "reorder", "remove", "rename"}) {
        try {
            fixture.run ((r) => {
                switch (operation) {
                    case "append": r.playlists.append (mirror_id, b); break;
                    case "reorder": r.playlists.reorder (mirror_id, {first, removed, duplicate}); break;
                    case "remove": r.playlists.remove_entry (mirror_id, first); break;
                    case "rename": r.playlists.rename (mirror_id, "Denied"); break;
                }
            });
            assert_not_reached ();
        } catch (StorageError e) { assert (e is StorageError.READ_ONLY); }
    }
    foreach (string failure in new string[] {"failed", "incomplete", "cursor", "unavailable"}) {
        fixture.run ((r) => {
            if (failure == "failed") r.playlists.refresh_failed (mirror_id);
            else {
                var snapshot = new MirrorSnapshot ("Must not replace", {}, failure != "incomplete");
                snapshot.available = failure != "unavailable";
                if (failure == "cursor") snapshot.continuation = "opaque";
                assert (!r.playlists.apply_snapshot (mirror_id, snapshot));
            }
        });
        fixture.close (); fixture.reopen ();
        fixture.run ((r) => {
            var entries = r.playlists.entries (mirror_id);
            assert (entries.length == 3 && entries[0].id == first && entries[2].id == duplicate);
            var mirror = r.playlists.get_playlist (mirror_id);
            assert (mirror.title == "Complete" && mirror.snapshot_at == snapshot_at);
            assert (mirror.refresh_state == (failure == "cursor" ? "incomplete" : failure));
        });
    }
    try {
        fixture.run ((r) => {
            r.playlists.apply_snapshot (mirror_id, new MirrorSnapshot ("Malformed", {
                new Entry (a, "same"), new Entry (b, "same")}, true));
        });
        assert_not_reached ();
    } catch (StorageError e) { assert (e is StorageError.INVALID); }
    fixture.run ((r) => {
        assert (r.playlists.entries (mirror_id).length == 3);
        assert (r.playlists.apply_snapshot (mirror_id, new MirrorSnapshot ("New complete", {
            new Entry (a, "duplicate_a"), new Entry (a, "entry_a"),
            new Entry (null, "private", true, "Unavailable item")}, true)));
        var entries = r.playlists.entries (mirror_id);
        assert (entries.length == 3 && entries[0].id == duplicate && entries[1].id == first);
        assert (entries[2].unavailable && entries[2].media_id == null && entries[2].id != removed);
        assert (r.playlists.get_playlist (mirror_id).refresh_state == "ok");
        // Providers without occurrence IDs still preserve duplicate identities by occurrence order.
        r.playlists.apply_snapshot (mirror_id, new MirrorSnapshot ("No entry IDs", {
            new Entry (a), new Entry (a), new Entry (b)}, true));
        var before = r.playlists.entries (mirror_id);
        r.playlists.apply_snapshot (mirror_id, new MirrorSnapshot ("Reordered", {
            new Entry (b), new Entry (a), new Entry (a)}, true));
        entries = r.playlists.entries (mirror_id);
        assert (entries[0].id == before[2].id && entries[1].id == before[0].id && entries[2].id == before[1].id);
        // Empty complete snapshots really do clear mirrors.
        assert (r.playlists.apply_snapshot (mirror_id, new MirrorSnapshot ("Empty", {}, true)));
        assert (r.playlists.entries (mirror_id).length == 0);
    });
    fixture.cleanup ();
}

private void test_queue_and_settings () throws Error {
    var fixture = new Fixture ();
    string media_id = "", current = "", first = "";
    fixture.run ((r) => {
        media_id = r.catalog.save_media ("aaaaaaaaaaa", "video", "A").id;
        assert (r.state.setting ("autoplay_video") == "false");
        assert (r.state.setting ("autoplay_music") == "false");
        assert (r.state.setting ("download_height") == "1080");
        r.state.set_setting ("autoplay_music", "true");
        r.state.set_setting ("download_directory", "/tmp/anthology fixture");
        var snapshot = new QueueSnapshot ();
        snapshot.entries = {r.state.new_queue_entry (media_id), r.state.new_queue_entry (media_id)};
        first = snapshot.entries[0].id; current = snapshot.entries[1].id;
        snapshot.current_entry = current;
        snapshot.seconds = 42.5; snapshot.shuffle = true; snapshot.repeat_mode = "all";
        r.state.save_queue ("video", snapshot);
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        var queue = r.state.queue ("video");
        assert (queue.entries.length == 2 && queue.current_entry == current);
        assert (queue.entries[0].id == first && queue.entries[1].media_id == media_id);
        assert (queue.seconds == 42.5 && queue.shuffle && queue.repeat_mode == "all");
        assert (r.state.queue ("music").entries.length == 0);
        assert (r.state.setting ("autoplay_music") == "true" && r.state.setting ("autoplay_video") == "false");
        assert (r.state.setting ("download_directory") == "/tmp/anthology fixture");
        queue.entries = {queue.entries[1], queue.entries[0]};
        r.state.save_queue ("video", queue);
    });
    try {
        fixture.run ((r) => {
            var queue = r.state.queue ("video");
            queue.entries = {queue.entries[1]};
            r.state.save_queue ("video", queue);
        });
        assert_not_reached ();
    } catch (StorageError e) { assert (e is StorageError.INVALID); }
    fixture.run ((r) => {
        assert (r.state.queue ("video").entries[0].id == current);
        r.state.save_queue ("video", new QueueSnapshot ());
        assert (r.state.queue ("video").entries.length == 0);
        assert (r.state.queue ("video").current_entry == null);
    });
    fixture.cleanup ();
}

private void test_activity_and_cache () throws Error {
    var fixture = new Fixture ();
    string media_id = "", live_id = "";
    string cached_only = "";
    fixture.run ((r) => {
        media_id = r.catalog.save_media ("aaaaaaaaaaa", "video", "A", 120, false, null, "1.2M views", "2026-10-31").id;
        assert (!r.activity.watch_state ("aaaaaaaaaaa", "video").watched);
        assert (!r.activity.watch_state ("missing", "video").watched);
        live_id = r.catalog.save_media ("bbbbbbbbbbb", "live", "Live", null, true).id;
        var playlist = r.playlists.create ("Saved live item", "video");
        r.playlists.append (playlist.id, live_id);
        assert (r.activity.record_play (media_id, "video"));
        assert (r.activity.record_play (media_id, "video"));
        assert (r.activity.save_position (media_id, "video", 32));
        assert (!r.activity.save_position (media_id, "video", 33));
        assert (r.activity.save_position (media_id, "video", 34.5, false, true));
        assert (!r.activity.save_position (live_id, "video", 100));
        r.state.set_setting ("history_paused", "true");
        assert (!r.activity.record_play (live_id, "video"));
        r.catalog.like (media_id, "video");
        r.state.cache ("fixture", media_id, get_real_time () + 10000000);
        cached_only = r.catalog.save_media ("ccccccccccc", "video", "Cache-only metadata").id;
        var creator = r.catalog.save_creator ("UCcache", "channel", "Cache-only creator");
        r.catalog.link_creator (cached_only, creator.id);
        r.state.cache ("cache_only", cached_only, get_real_time () + 10000000);
        var queue = new QueueSnapshot ();
        queue.entries = {r.state.new_queue_entry (media_id)};
        queue.current_entry = queue.entries[0].id;
        queue.seconds = 34.5;
        r.state.save_queue ("video", queue);
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        assert (r.activity.history_paused ());
        assert (r.activity.history ("video").length == 1);
        assert (r.activity.history ("video")[0].plays == 2);
        assert (r.activity.resume_at (media_id, "video") == 34.5);
        var watch = r.activity.watch_state ("aaaaaaaaaaa", "video");
        assert (watch.watched && !watch.completed && watch.seconds == 34.5 && watch.duration == 120);
        assert (!r.activity.watch_state ("aaaaaaaaaaa", "music").watched);
        var media = r.catalog.get_media (media_id);
        assert (media.view_count_text == "1.2M views" && media.published_text == "2026-10-31");
        media = r.catalog.save_media ("aaaaaaaaaaa", "video", "A", 120);
        assert (media.view_count_text == "1.2M views" && media.published_text == "2026-10-31");
        assert (r.activity.resume_at (media_id, "music") == 0);
        assert (r.activity.resume_at (live_id, "video") == 0);
        assert (r.state.cached_media ("fixture") == media_id);
        r.database.write ("UPDATE cache_entries SET expires_at=0 WHERE id='fixture'");
        assert (r.state.cached_media ("fixture") == null);
        r.state.clear_cache ();
        assert (r.state.cached_media ("fixture") == null);
        assert (r.database.scalar ("SELECT count(*) FROM media WHERE id=?", {cached_only}) == 0);
        assert (r.database.scalar ("SELECT count(*) FROM creators WHERE service_id='UCcache'") == 0);
        assert (r.catalog.likes ("video").length == 1);
        assert (!r.activity.save_position (media_id, "video", 150, true));
        assert (r.activity.position (media_id, "video").seconds == 34.5);
        r.activity.edit_watch_state (media_id, "video", "watched");
        assert (r.activity.position (media_id, "video").seconds == 120);
        assert (r.activity.watch_state ("aaaaaaaaaaa", "video").completed);
        assert (r.activity.resume_at (media_id, "video") == 0);
        assert (r.activity.record_play (media_id, "video") == false); // Still paused.
        r.state.set_setting ("history_paused", "false");
        assert (r.activity.record_play (media_id, "video"));
        assert (r.activity.history ("video")[0].plays == 3);
        assert (r.activity.record_play (live_id, "video"));
        assert (r.activity.record_play (media_id, "video"));
        var recent = r.activity.history ("video");
        assert (recent.length == 2 && recent[0].media_id == media_id && recent[0].plays == 4);
        assert (r.activity.record_play (media_id, "music"));
        assert (r.activity.history ("music").length == 1 && r.activity.history ("music")[0].plays == 1);
        r.activity.clear_history ();
        assert (r.activity.history ("video").length == 0);
        assert (r.activity.position (media_id, "video") == null);
        assert (!r.activity.watch_state ("aaaaaaaaaaa", "video").watched);
        assert (r.state.queue ("video").seconds == 0 && r.state.queue ("video").entries.length == 1);
        r.state.set_setting ("history_paused", "false");
        assert (r.activity.record_play (live_id, "video"));
        assert (r.activity.history ("video")[0].media_id == live_id);
        for (int i = 0; i <= StateRepository.CACHE_LIMIT; i++)
            r.state.cache ("fixture_" + i.to_string (), media_id, get_real_time () + 10000000);
        assert (r.state.cached_media ("fixture_0") == null);
        assert (r.state.cached_media ("fixture_512") == media_id);
    });
    fixture.cleanup ();
}

private void test_separate_history_preferences () throws Error {
    var fixture = new Fixture ();
    string media_id = "";
    fixture.run ((r) => {
        assert (!r.activity.history_paused () && !r.search.history_paused ());
        media_id = r.catalog.save_media ("aaaaaaaaaaa", "video", "History fixture", 120).id;
        r.catalog.like (media_id, "video");
        assert (r.search.remember ("video", "Saved search"));
        r.state.set_setting ("history_paused", "true");
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        // Both controls inherit an existing shared pause, including after restart.
        assert (r.activity.history_paused () && r.search.history_paused ());
        r.state.set_setting ("playback_history_paused", "false");
        assert (!r.activity.history_paused () && r.search.history_paused ());
        assert (!r.search.remember ("video", "Paused search"));
        assert (r.search.suggestions ("video", "")[0].text == "Saved search");
        foreach (string mode in new string[] {"video", "music"}) {
            assert (r.activity.record_play (media_id, mode));
            assert (r.activity.save_position (media_id, mode, 30, false, true));
            var queue = new QueueSnapshot ();
            queue.entries = {r.state.new_queue_entry (media_id)};
            queue.current_entry = queue.entries[0].id; queue.seconds = 30;
            r.state.save_queue (mode, queue);
            r.state.save_queue_position (mode, queue.current_entry, 40);
            assert (r.state.queue (mode).seconds == 40);
        }
        r.state.set_setting ("playback_history_paused", "true");
        r.state.set_setting ("search_history_paused", "false");
        assert (r.activity.history_paused () && !r.search.history_paused ());
        foreach (string mode in new string[] {"video", "music"}) {
            assert (r.search.remember (mode, "New search"));
            assert (!r.activity.record_play (media_id, mode));
            assert (!r.activity.save_position (media_id, mode, 70, false, true));
            assert (r.activity.resume_at (media_id, mode) == 30);
            var queue = r.state.queue (mode); queue.seconds = 70;
            r.state.save_queue (mode, queue);
            r.state.save_queue_position (mode, queue.current_entry, 80);
            assert (r.state.queue (mode).seconds == 40);
        }
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        assert (r.activity.history_paused () && !r.search.history_paused ());
        assert (r.activity.history ("video")[0].plays == 1);
        assert (r.search.suggestions ("video", "")[0].text == "New search");
        r.search.clear ();
        assert (r.activity.history ("video").length == 1 && r.activity.resume_at (media_id, "video") == 30);
        assert (r.search.remember ("video", "Kept search"));
        r.activity.clear_history ();
        assert (r.search.suggestions ("video", "")[0].text == "Kept search");
    });
    fixture.cleanup ();
}

private void test_paused_history_positions () throws Error {
    var fixture = new Fixture ();
    string media_id = "", next_id = "";
    fixture.run ((r) => {
        media_id = r.catalog.save_media ("aaaaaaaaaaa", "video", "Saved progress", 120).id;
        next_id = r.catalog.save_media ("bbbbbbbbbbb", "song", "New playback", 120).id;
        foreach (string mode in new string[] {"video", "music"}) {
            assert (r.activity.record_play (media_id, mode));
            assert (r.activity.save_position (media_id, mode, 32, false, true));
            var queue = new QueueSnapshot ();
            queue.entries = {r.state.new_queue_entry (media_id), r.state.new_queue_entry (next_id)};
            queue.current_entry = queue.entries[0].id; queue.seconds = 32;
            r.state.save_queue (mode, queue);
        }
        r.state.set_setting ("history_paused", "true");
        int64 operations = r.database.scalar ("SELECT count(*) FROM sync_ops");
        int64 sessions = r.database.scalar ("SELECT count(*) FROM sync_local WHERE entity='sessions'");
        foreach (string mode in new string[] {"video", "music"}) {
            assert (!r.activity.record_play (media_id, mode));
            assert (!r.activity.record_play (next_id, mode));
            assert (!r.activity.save_position (media_id, mode, 90, true, true));
            assert (!r.activity.save_position (next_id, mode, 70, false, true));
            assert (r.activity.resume_at (media_id, mode) == 32);
            assert (r.activity.position (next_id, mode) == null);
            var queue = r.state.queue (mode);
            r.state.save_queue_position (mode, queue.entries[1].id, 80);
            assert (r.state.queue (mode).current_entry == queue.entries[0].id);
            assert (r.state.queue (mode).seconds == 32);
            queue.seconds = 99; queue.shuffle = true;
            r.state.save_queue (mode, queue);
            assert (queue.seconds == 99); // The live player keeps its in-memory progress.
            assert (r.state.queue (mode).seconds == 32 && r.state.queue (mode).shuffle);
            queue.current_entry = queue.entries[1].id;
            r.state.save_queue (mode, queue);
            assert (r.state.queue (mode).seconds == 0 && r.state.queue (mode).entries.length == 2);
            r.state.save_queue_position (mode, queue.current_entry, 100);
            assert (r.state.queue (mode).seconds == 0);
            assert (r.activity.history (mode).length == 1 && r.activity.history (mode)[0].plays == 1);
            assert (r.database.scalar ("SELECT count(*) FROM sync_sessions WHERE media_id=? AND mode=?", {next_id, mode}) == 0);
        }
        assert (r.database.scalar ("SELECT count(*) FROM sync_ops") == operations);
        assert (r.database.scalar ("SELECT count(*) FROM sync_local WHERE entity='sessions'") == sessions);
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        assert (r.activity.history_paused ());
        foreach (string mode in new string[] {"video", "music"}) {
            assert (r.activity.resume_at (media_id, mode) == 32 && r.activity.position (next_id, mode) == null);
            assert (r.state.queue (mode).seconds == 0);
            // Direct watch-state commands remain available independently of recording.
            r.activity.edit_watch_state (media_id, mode, "watched");
            assert (r.activity.position (media_id, mode).completed);
            r.activity.edit_watch_state (media_id, mode, "reset");
            assert (r.activity.position (media_id, mode) == null);
            r.activity.edit_watch_state (media_id, mode, "unwatched");
            assert (!r.activity.watch_state ("aaaaaaaaaaa", mode).watched);
        }
        r.state.set_setting ("history_paused", "false");
        foreach (string mode in new string[] {"video", "music"}) {
            assert (r.activity.record_play (next_id, mode));
            assert (r.activity.save_position (next_id, mode, 64, false, true));
            var queue = r.state.queue (mode);
            r.state.save_queue_position (mode, queue.current_entry, 64);
            assert (r.activity.resume_at (next_id, mode) == 64 && r.state.queue (mode).seconds == 64);
        }
    });
    fixture.cleanup ();
}

private void test_download_quality_lookup () throws Error {
    var fixture = new Fixture ();
    fixture.run ((r) => {
        var media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Download quality fixture");
        var lower = r.downloads.register_file (media.id, "video", 480,
            Path.build_filename (fixture.directory, "fixture-480.mp4"), 1, true);
        var higher = r.downloads.register_file (media.id, "video", 720,
            Path.build_filename (fixture.directory, "fixture-720.mp4"), 1, true);
        assert (r.downloads.available_media ({media.id}, "video", 480).contains (media.id));
        assert (r.downloads.available_media ({media.service_id}, "video", 720, true).contains (media.service_id));
        assert (!r.downloads.available_media ({media.id}, "video", 360).contains (media.id));
        assert (r.downloads.suitable_file (media.id, "video", 0).id == higher.id);
        assert (r.downloads.suitable_file (media.id, "video", 480).id == lower.id);
        assert (r.downloads.suitable_file (media.id, "video", 0, 720).id == lower.id);
        assert (r.downloads.suitable_file (media.id, "video", 360) == null);
    });
    fixture.cleanup ();
}

private void test_download_recovery_and_owners () throws Error {
    var fixture = new Fixture ();
    string media_id = "", running_id = "", completed_id = "", file_id = "", mirror_id = "";
    string individual = "", owner = "";
    fixture.run ((r) => {
        media_id = r.catalog.save_media ("aaaaaaaaaaa", "video", "A").id;
        running_id = r.downloads.create_job (media_id, "video", 1080).id;
        r.downloads.transition (running_id, "running");
        r.downloads.progress (running_id, 123, 1000);
        var file = r.downloads.register_file (media_id, "audio", 0,
            Path.build_filename (fixture.directory, "owned.opus"), 300, true);
        FileUtils.set_contents (file.path, "sanitized file fixture");
        file_id = file.id;
        completed_id = r.downloads.create_job (media_id, "audio").id;
        r.downloads.transition (completed_id, "running");
        r.downloads.finish_job (completed_id, file_id);
        mirror_id = r.playlists.create ("Mirror", "music", "PLfixture").id;
        individual = r.downloads.add_owner (file_id);
        owner = r.downloads.add_owner (file_id, mirror_id);
        assert (r.downloads.add_owner (file_id, mirror_id) == owner);
        assert (r.downloads.owner_count (file_id) == 2);
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        var recovered = r.downloads.job (running_id);
        assert (recovered.state == "interrupted" && recovered.downloaded_bytes == 123 && recovered.total_bytes == 1000);
        assert (r.downloads.job (completed_id).state == "completed" && r.downloads.job (completed_id).file_id == file_id);
        assert (r.downloads.find_file (media_id, "audio", 0).id == file_id);
        assert (r.downloads.find_file (media_id, "video", 1080) == null);
        r.playlists.refresh_failed (mirror_id);
        assert (r.downloads.owner_count (file_id) == 2);
        r.downloads.release_owner (owner);
        assert (r.downloads.owner_count (file_id) == 1 && r.downloads.unowned_files ().length == 0);
        r.downloads.release_owner (individual);
        assert (r.downloads.unowned_files ()[0].id == file_id);
        // Releasing ownership only updates the database; no filesystem deletion occurs here.
        assert (r.downloads.file (file_id).anthology_owned);
        assert (FileUtils.test (r.downloads.file (file_id).path, FileTest.IS_REGULAR));
        r.downloads.transition (running_id, "pending");
        r.downloads.transition (running_id, "running");
        r.downloads.transition (running_id, "cancelled");
    });
    FileUtils.unlink (Path.build_filename (fixture.directory, "owned.opus"));
    fixture.cleanup ();
}

private void test_sidebar_pins () throws Error {
    var fixture = new Fixture ();
    string playlist_id = "", artist_id = "", channel_id = "";
    fixture.run ((r) => {
        assert (r.state.sidebar_pins ("music").length == 0);
        playlist_id = r.playlists.create ("Road Trip", "music").id;
        artist_id = r.catalog.save_creator ("UCfixture", "artist", "Fixture artist").id;
        channel_id = r.catalog.save_creator ("UCfixture", "channel", "Fixture channel").id;
        r.catalog.follow (artist_id);
        r.catalog.follow (channel_id);
        r.state.set_sidebar_pin ("music", "playlist", playlist_id, true);
        r.state.set_sidebar_pin ("music", "artist", "UCfixture", true);
        r.state.set_sidebar_pin ("music", "playlist", playlist_id, true);
        r.state.set_sidebar_pin ("video", "channel", "UCfixture", true);
    });
    fixture.close ();
    fixture.reopen ();
    fixture.run ((r) => {
        var music = r.state.sidebar_pins ("music");
        var video = r.state.sidebar_pins ("video");
        assert (music.length == 2 && music[0].target == playlist_id && music[1].kind == "artist");
        assert (video.length == 1 && video[0].kind == "channel");
        r.playlists.rename (playlist_id, "Renamed");
        assert (r.state.sidebar_pins ("music")[0].title == "Renamed");
        r.state.set_sidebar_pin ("video", "channel", "UCfixture", false);
        assert (r.state.sidebar_pins ("video").length == 0);
        assert (r.catalog.is_followed ("UCfixture", "channel"));
        r.catalog.follow (artist_id, false);
        r.catalog.follow (artist_id);
        assert (r.state.sidebar_pins ("music").length == 1);
        r.playlists.delete_playlist (playlist_id);
        assert (r.state.sidebar_pins ("music").length == 0);
    });
    fixture.cleanup ();
}

private void test_migrations () throws Error {
    var fixture = new Fixture ();
    fixture.close ();
    assert (FileUtils.unlink (fixture.path) == 0);
    string media_id;
    {
        var db = new Anthology.Storage.Database (fixture.path, 1);
        media_id = "migration-fixture";
        // Use genuine v1 records; current repositories require the migrated schema.
        db.exec ("INSERT INTO media(id,provider,service_id,kind,title,is_live,created_at,modified_at) " +
            "VALUES('migration-fixture','youtube','aaaaaaaaaaa','video','Version one',0,1,1);" +
            "INSERT INTO likes(id,media_id,mode,created_at,modified_at) VALUES('migration-like','migration-fixture','video',1,1)");
        assert (db.scalar ("PRAGMA user_version") == 1);
        // Simulate a schema collision, proving migration DDL rolls back as one unit.
        db.exec ("CREATE TABLE queue_entries(collision TEXT)");
    }
    try { fixture.reopen (); assert_not_reached (); }
    catch (StorageError e) { assert (e is StorageError.DATABASE); }
    {
        Sqlite.Database raw;
        assert (Sqlite.Database.open (fixture.path, out raw) == Sqlite.OK);
        Sqlite.Statement row;
        assert (raw.prepare_v2 ("PRAGMA user_version", -1, out row) == Sqlite.OK);
        assert (row.step () == Sqlite.ROW && row.column_int (0) == 1);
        assert (raw.prepare_v2 ("SELECT count(*) FROM sqlite_master WHERE name='settings'", -1, out row) == Sqlite.OK);
        assert (row.step () == Sqlite.ROW && row.column_int (0) == 0);
        row = null;
        assert (raw.exec ("DROP TABLE queue_entries") == Sqlite.OK);
    }
    fixture.reopen ();
    fixture.run ((r) => {
        assert (r.catalog.get_media (media_id).title == "Version one");
        assert (r.catalog.likes ("video")[0].id == media_id);
        assert (r.database.scalar ("PRAGMA user_version") == Anthology.Storage.Database.VERSION);
        assert (r.catalog.get_media (media_id).artwork_uri == null);
        assert (r.catalog.get_media (media_id).view_count_text == null);
        assert (r.catalog.get_media (media_id).published_text == null);
        assert (r.catalog.get_media (media_id).music_byline == null);
        assert (r.catalog.get_media (media_id).video_byline == null);
        assert (r.database.scalar ("SELECT count(*) FROM pragma_foreign_key_check") == 0);
        r.state.set_setting ("autoplay_video", "true");
        var creator = r.catalog.save_creator ("UCfixture", "channel", "Channel");
        r.catalog.follow (creator.id);
        r.catalog.follow (creator.id, false);
        assert (r.database.scalar ("SELECT count(*) FROM changes WHERE entity='follows' AND deleted=1") == 1);
        assert (r.database.scalar ("SELECT count(*) FROM changes WHERE entity='media' AND record_id=?", {media_id}) == 1);
    });
    fixture.close ();
    {
        var db = new Anthology.Storage.Database (fixture.path);
        db.exec ("PRAGMA user_version=999");
    }
    try { fixture.reopen (); assert_not_reached (); }
    catch (StorageError e) { assert (e is StorageError.SCHEMA); }
    // Failed open must close its worker; the database stays intact and usable by a newer app.
    {
        Sqlite.Database raw;
        assert (Sqlite.Database.open (fixture.path, out raw) == Sqlite.OK);
        assert (raw.exec ("PRAGMA user_version=" + Anthology.Storage.Database.VERSION.to_string ()) == Sqlite.OK);
    }
    fixture.reopen ();
    fixture.run ((r) => {
        assert (r.catalog.likes ("video")[0].id == media_id);
        assert (r.state.setting ("autoplay_video") == "true");
    });
    fixture.cleanup ();
}

private void test_cleanup_migration () throws Error {
    var fixture = new Fixture ();
    fixture.close ();
    assert (FileUtils.unlink (fixture.path) == 0);
    string file_id;
    {
        var db = new Database (fixture.path, 9);
        var catalog = new CatalogRepository (db);
        var downloads = new DownloadRepository (db);
        var media = catalog.save_media ("aaaaaaaaaaa", "song", "Migration fixture");
        file_id = downloads.register_file (media.id, "audio", 0, "/tmp/synthetic-migration.webm", 7, true).id;
        downloads.set_fingerprint (file_id, "synthetic-fingerprint");
        downloads.add_owner (file_id);
        db.exec ("CREATE TABLE pending_download_deletions(collision TEXT)");
    }
    try { fixture.reopen (); assert_not_reached (); }
    catch (StorageError.DATABASE e) {}
    {
        Sqlite.Database raw;
        assert (Sqlite.Database.open (fixture.path, out raw) == Sqlite.OK);
        Sqlite.Statement row;
        assert (raw.prepare_v2 ("PRAGMA user_version", -1, out row) == Sqlite.OK);
        assert (row.step () == Sqlite.ROW && row.column_int (0) == 9);
        row = null;
        assert (raw.exec ("DROP TABLE pending_download_deletions") == Sqlite.OK);
    }
    fixture.reopen ();
    fixture.run ((r) => {
        assert (r.database.scalar ("PRAGMA user_version") == Database.VERSION);
        assert (r.downloads.pending_deletions ().length == 0);
        assert (r.downloads.file (file_id).fingerprint == "synthetic-fingerprint");
        assert (r.downloads.owner_count (file_id) == 1);
        assert (r.database.scalar ("SELECT count(*) FROM pragma_foreign_key_check") == 0);
    });
    fixture.cleanup ();
}

private void test_byline_migration () throws Error {
    var fixture = new Fixture ();
    fixture.close ();
    assert (FileUtils.unlink (fixture.path) == 0);
    {
        var db = new Anthology.Storage.Database (fixture.path, 6);
        db.exec ("""
            INSERT INTO media(id,provider,service_id,kind,title,is_live,created_at,modified_at,published_at)
            VALUES('legacy-media','youtube','aaaaaaaaaaa','song','Version six',0,1,1,1793491200);
            INSERT INTO creators(id,provider,service_id,kind,name,created_at,modified_at)
            VALUES('legacy-artist','youtube','UCfixture','artist','Existing artist',1,1);
            INSERT INTO media_creators(id,media_id,creator_id,created_at,modified_at)
            VALUES('legacy-link','legacy-media','legacy-artist',1,1);
            INSERT INTO likes(id,media_id,mode,created_at,modified_at)
            VALUES('legacy-like','legacy-media','music',1,1);
            """);
        assert (db.scalar ("PRAGMA user_version") == 6);
    }
    fixture.reopen ();
    fixture.run ((r) => {
        var media = r.catalog.find_media ("aaaaaaaaaaa");
        assert (r.database.scalar ("PRAGMA user_version") == Anthology.Storage.Database.VERSION);
        assert (media.music_byline == null && media.video_byline == null);
        assert (media.published_at == 1793491200 && media.title == "Version six");
        assert (r.catalog.likes ("music")[0].id == media.id);
        assert (r.catalog.creators_for_media (media.id)[0].name == "Existing artist");
        r.catalog.save_media (media.service_id, "song", media.title, null, false, null, null, null, 0, "Existing artist, Guest", "music");
        r.catalog.save_media (media.service_id, "video", media.title, null, false, null, null, null, 0, "Uploader", "video");
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        var media = r.catalog.find_media ("aaaaaaaaaaa");
        assert (media.music_byline == "Existing artist, Guest" && media.video_byline == "Uploader");
        assert (media.music_kind == "song" && media.video_kind == "video");
        assert (r.database.scalar ("SELECT count(*) FROM pragma_foreign_key_check") == 0);
    });
    fixture.cleanup ();
}

private void test_media_context_migration () throws Error {
    var fixture = new Fixture (); fixture.close (); FileUtils.unlink (fixture.path);
    {
        var db = new Database (fixture.path, 13);
        var catalog = new CatalogRepository (db);
        var song = catalog.save_media ("aaaaaaaaaaa", "song", "Known song before Video refresh");
        catalog.like (song.id, "music");
        catalog.save_media (song.service_id, "video", "Video metadata overwrote the old type");
        assert (catalog.find_media (song.service_id).kind == "video");
    }
    fixture.reopen ();
    fixture.run ((r) => {
        var media = r.catalog.find_media ("aaaaaaaaaaa");
        assert (media.music_kind == "song" && media.video_kind == "video");
        assert (r.catalog.likes ("music")[0].id == media.id);
        assert (r.database.scalar ("SELECT count(*) FROM pragma_foreign_key_check") == 0);
    });
    fixture.cleanup ();
}

private void test_rollback_and_validation () throws Error {
    var fixture = new Fixture ();
    string media_id = "";
    fixture.run ((r) => { media_id = r.catalog.save_media ("aaaaaaaaaaa", "video", "Original").id; });
    try {
        fixture.run ((r) => {
            r.catalog.like (media_id, "video");
            r.catalog.save_media ("https://private.invalid/watch?v=aaaaaaaaaaa", "video", "Rejected");
        });
        assert_not_reached ();
    } catch (StorageError e) {
        assert (e is StorageError.INVALID && !e.message.contains ("private.invalid"));
    }
    try {
        fixture.run ((r) => {
            r.catalog.save_media ("aaaaaaaaaaa", "song", "Rolled back");
            r.catalog.link_creator (media_id, "missing-creator");
        });
        assert_not_reached ();
    } catch (StorageError e) { assert (e is StorageError.DATABASE); }
    fixture.run ((r) => {
        assert (r.catalog.likes ("video").length == 0);
        assert (r.catalog.get_media (media_id).title == "Original");
        assert (r.catalog.get_media (media_id).revision == 1);
    });
    foreach (string invalid in new string[] {"setting", "position", "queue", "foreign_queue", "download", "completion", "progress", "identity"}) {
        try {
            fixture.run ((r) => {
                switch (invalid) {
                    case "setting": r.state.set_setting ("autoplay_video", "not-a-boolean"); break;
                    case "position": r.activity.save_position (media_id, "video", double.NAN); break;
                    case "queue":
                        var queue = new QueueSnapshot ();
                        var entry = r.state.new_queue_entry (media_id);
                        queue.entries = {entry, entry};
                        r.state.save_queue ("video", queue);
                        break;
                    case "foreign_queue":
                        var queue = new QueueSnapshot ();
                        queue.entries = {r.state.new_queue_entry (media_id)};
                        r.state.save_queue ("video", queue);
                        r.state.save_queue ("music", queue);
                        break;
                    case "download": r.downloads.create_job (media_id, "audio", 1080); break;
                    case "completion":
                        var job = r.downloads.create_job (media_id, "audio");
                        r.downloads.transition (job.id, "completed");
                        break;
                    case "progress":
                        var job = r.downloads.create_job (media_id, "audio");
                        r.downloads.transition (job.id, "running");
                        r.downloads.progress (job.id, 100, 50);
                        break;
                    case "identity": r.catalog.save_media ("..........@", "video", "Rejected"); break;
                }
            });
            assert_not_reached ();
        } catch (StorageError e) { assert (e is StorageError.INVALID); }
    }
    fixture.cleanup ();
}

private void test_interrupt_read () throws Error {
    var fixture = new Fixture ();
    var loop = new MainLoop ();
    var token = new Cancellable ();
    // Cancel between rows of a single active statement. Checking the token
    // only after the operation would still drain the entire scan.
    string scan = "WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<5000) SELECT x FROM n";
    int rows = 0;
    fixture.library.run_read.begin ((r) => {
        var cursor = r.database.prepare (scan);
        while (r.database.next (cursor)) {
            if (++rows == 1) token.cancel ();
        }
    }, token, "cancel-scan", (source, result) => {
        try { fixture.library.run_read.end (result); assert_not_reached (); }
        catch (Error error) { assert (error is IOError.CANCELLED); }
        loop.quit ();
    });
    loop.run ();
    assert (rows > 0 && rows < 5000);
    // The next operation reuses the connection without the cancelled token.
    rows = 0;
    fixture.library.run_read.begin ((r) => {
        var cursor = r.database.prepare (scan);
        while (r.database.next (cursor)) rows++;
    }, null, "after-cancel", (source, result) => {
        try { fixture.library.run_read.end (result); }
        catch (Error error) { assert_not_reached (); }
        loop.quit ();
    });
    loop.run ();
    assert (rows == 5000);
    fixture.cleanup ();
}

private void test_async_cancellation_and_close () throws Error {
    var fixture = new Fixture ();
    var main_thread = Thread.self<void*> ();
    bool ticked = false;
    Timeout.add (5, () => { ticked = true; return Source.REMOVE; });
    fixture.run ((r) => {
        assert (Thread.self<void*> () != main_thread);
        Thread.usleep (50000);
        r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture");
    });
    assert (ticked);
    var cancelled = new Cancellable ();
    cancelled.cancel ();
    bool ran = false;
    try {
        fixture.run ((r) => { ran = true; }, cancelled);
        assert_not_reached ();
    } catch (IOError e) { assert (e is IOError.CANCELLED); }
    assert (!ran);
    var during = new Cancellable ();
    try {
        fixture.run ((r) => {
            var item = r.catalog.save_media ("bbbbbbbbbbb", "video", "Rolled back");
            r.catalog.like (item.id, "video");
            during.cancel ();
        }, during);
        assert_not_reached ();
    } catch (IOError e) { assert (e is IOError.CANCELLED); }
    fixture.run ((r) => { assert (r.catalog.likes ("video").length == 0); });
    // Operations accepted before close finish in FIFO order even without awaiting each one.
    var loop = new MainLoop ();
    int done = 0;
    bool wrote = false;
    fixture.library.run.begin ((r) => {
        Thread.usleep (10000);
        r.state.set_setting ("autoplay_music", "true");
        wrote = true;
    }, null, (source, result) => {
        try { fixture.library.run.end (result); } catch (Error e) { assert_not_reached (); }
        done++;
        if (done == 2) loop.quit ();
    });
    fixture.library.run.begin ((r) => {
        assert (wrote && r.state.setting ("autoplay_music") == "true");
    }, null, (source, result) => {
        try { fixture.library.run.end (result); } catch (Error e) { assert_not_reached (); }
        done++;
        if (done == 2) loop.quit ();
    });
    fixture.close ();
    if (done != 2) loop.run ();
    try { fixture.run ((r) => {}); assert_not_reached (); }
    catch (StorageError e) { assert (e is StorageError.CLOSED); }
    fixture.reopen ();
    fixture.run ((r) => { assert (r.state.setting ("autoplay_music") == "true"); });
    fixture.cleanup ();
}

private async void crash_writer (string path, bool uncommitted) throws Error {
    var library = yield Library.open (path);
    yield library.run ((r) => {
        var media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Committed fixture", 120);
        r.catalog.like (media.id, "video");
        r.activity.save_position (media.id, "video", 19.5);
        var job = r.downloads.create_job (media.id, "audio");
        r.downloads.transition (job.id, "running");
        var queue = new QueueSnapshot ();
        queue.entries = {r.state.new_queue_entry (media.id), r.state.new_queue_entry (media.id)};
        queue.current_entry = queue.entries[1].id;
        queue.seconds = 19.5;
        r.state.save_queue ("video", queue);
    });
    if (uncommitted) {
        yield library.run ((r) => {
            r.catalog.save_media ("aaaaaaaaaaa", "video", "Uncommitted fixture");
            r.state.save_queue ("video", new QueueSnapshot ());
            Posix._exit (0);
        });
    }
    // Simulate abrupt process loss with no library close, finalizers, or SQLite checkpoint.
    Posix._exit (0);
}

private void test_abrupt_restart () throws Error {
    foreach (string mode in new string[] {"--crash-committed", "--crash-uncommitted"}) {
        var fixture = new Fixture ();
        fixture.close ();
        var child = new Subprocess.newv ({test_executable, mode, fixture.path}, SubprocessFlags.NONE);
        child.wait_check ();
        fixture.reopen ();
        fixture.run ((r) => {
            var liked = r.catalog.likes ("video");
            assert (liked.length == 1 && liked[0].title == "Committed fixture");
            assert (r.activity.resume_at (liked[0].id, "video") == 19.5);
            var queue = r.state.queue ("video");
            assert (queue.entries.length == 2 && queue.current_entry == queue.entries[1].id);
            assert (queue.seconds == 19.5);
            assert (r.downloads.jobs ()[0].state == "interrupted");
            assert (r.database.scalar ("SELECT count(*) FROM pragma_foreign_key_check") == 0);
        });
        fixture.cleanup ();
    }
}

private void test_open_failures () throws Error {
    string directory = DirUtils.make_tmp ("anthology-broken-library-XXXXXX");
    string path = Path.build_filename (directory, "corrupt.sqlite3");
    FileUtils.set_contents (path, "not a SQLite database");
    foreach (string invalid_path in new string[] {path, Path.build_filename (directory, "missing", "library.sqlite3")}) {
        var loop = new MainLoop ();
        bool failed = false;
        Library.open.begin (invalid_path, null, (source, result) => {
            try { Library.open.end (result); }
            catch (StorageError e) { assert (e is StorageError.DATABASE && !e.message.contains (directory)); failed = true; }
            catch (Error e) { assert_not_reached (); }
            loop.quit ();
        });
        loop.run ();
        assert (failed);
    }
    FileUtils.unlink (path);
    assert (DirUtils.remove (directory) == 0);
}

private void test_artwork_persistence () throws Error {
    var fixture = new Fixture ();
    string media_id = "", creator_id = "";
    string cover = "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg";
    string avatar = "https://yt3.ggpht.com/fixture=s480";
    fixture.run ((r) => {
        media_id = r.catalog.save_media ("aaaaaaaaaaa", "video", "Artwork fixture", null, false, cover).id;
        creator_id = r.catalog.save_creator ("UCfixture", "channel", "Artwork creator", avatar).id;
        r.catalog.link_creator (media_id, creator_id);
        r.catalog.like (media_id, "video");
        // Sparse metadata refreshes must keep previously retrieved artwork.
        assert (r.catalog.save_media ("aaaaaaaaaaa", "video", "Refreshed title").artwork_uri == cover);
        assert (r.catalog.save_creator ("UCfixture", "channel", "Refreshed creator").artwork_uri == avatar);
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        assert (r.catalog.get_media (media_id).artwork_uri == cover);
        assert (r.catalog.get_creator (creator_id).artwork_uri == avatar);
        assert (r.catalog.creators_for_media (media_id)[0].artwork_uri == avatar);
    });
    foreach (string invalid in new string[] {"file:///private", "http://i.ytimg.com/image", "https://example.invalid/image",
            "https://i.ytimg.com.evil.invalid/image", "https://user@i.ytimg.com/image", "https://i.ytimg.com:444/image"}) {
        bool rejected = false;
        try { fixture.run ((r) => { r.catalog.save_media ("bbbbbbbbbbb", "video", "Invalid artwork", null, false, invalid); }); }
        catch (Error e) { rejected = true; }
        assert (rejected);
    }
    fixture.cleanup ();
}

private void test_cache_maintenance () throws Error {
    var fixture = new Fixture ();
    string expired = "", protected_media = "";
    fixture.run ((r) => {
        assert (r.state.setting ("navigation_rail") == "false");
        r.state.set_setting ("navigation_rail", "true");
        assert (r.state.setting ("artwork_cache_mib") == "128" && r.state.cache_limit () == 512);
        assert (r.state.setting ("artwork_cache_images") == "256" && r.state.setting ("music_cache_songs") == "250");
        r.state.set_setting ("music_cache_mib", "8192");
        r.state.set_setting ("artwork_cache_mib", "64");
        assert (r.state.setting ("music_cache_songs") == "2048" && r.state.setting ("artwork_cache_images") == "128");
        r.state.set_setting ("music_cache_mib", "0"); r.state.set_setting ("artwork_cache_mib", "0");
        assert (r.state.setting ("music_cache_songs") == "0" && r.state.setting ("artwork_cache_images") == "0");
        r.state.set_setting ("music_cache_songs", "100"); r.state.set_setting ("artwork_cache_images", "200");
        r.state.set_setting ("music_cache_mib", "1024");
        r.state.set_setting ("artwork_cache_mib", "0");
        r.state.set_setting ("metadata_cache_entries", "128");
        var creator = r.catalog.save_creator ("UCexpired", "channel", "Expired creator");
        var media = r.catalog.save_media ("expired0000", "video", "Expired candidate"); expired = media.id;
        r.catalog.link_creator (media.id, creator.id);
        r.state.cache ("home.video.expired", media.id, get_real_time () + 10000000);
        protected_media = r.catalog.save_media ("protected00", "song", "Dismissed candidate").id;
        r.activity.dismiss_media (protected_media, "music");
        r.state.cache ("home.music.protected", protected_media, get_real_time () + 10000000);
        r.database.exec ("UPDATE cache_entries SET expires_at=0");
        for (int i = 0; i < 35; i++)
            r.state.save_browse_snapshot (i.to_string (), "fixture", "{}", get_real_time () + 60000000);
        assert (r.database.scalar ("SELECT count(*) FROM browse_snapshots") == 32);
        r.database.exec ("UPDATE browse_snapshots SET expires_at=0 WHERE id='34'");
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        assert (r.state.setting ("navigation_rail") == "true");
        int64 snapshot_expiry;
        assert (r.state.browse_snapshot ("33", out snapshot_expiry) == "{}" && snapshot_expiry > get_real_time ());
        assert (r.state.browse_snapshot ("34", out snapshot_expiry) == null);
        assert (r.state.setting ("artwork_cache_mib") == "0" && r.state.cache_limit () == 128);
        assert (r.state.setting ("music_cache_songs") == "100" && r.state.setting ("artwork_cache_images") == "200");
        assert (r.state.cache_count () == 0);
        assert (r.catalog.find_media ("expired0000") == null);
        assert (r.database.scalar ("SELECT count(*) FROM creators WHERE service_id='UCexpired'") == 0);
        assert (r.activity.is_dismissed (protected_media, "music"));
        r.state.clear_cache ();
        assert (r.state.browse_snapshot ("33", out snapshot_expiry) == null);
        var a = r.catalog.save_creator ("UCfeedA", "channel", "Feed A");
        var b = r.catalog.save_creator ("UCfeedB", "channel", "Feed B");
        var artist = r.catalog.save_creator ("UCmusic", "artist", "Music feed");
        r.catalog.follow (a.id); r.catalog.follow (b.id); r.catalog.follow (artist.id);
        int64 expiry = get_real_time () + 10000000;
        var music = r.catalog.save_media ("music000000", "song", "Music candidate");
        r.state.cache ("home.music.fixture", music.id, expiry);
        r.state.cache ("feed." + artist.id + ".fixture", music.id, expiry);
        r.state.cache ("feed." + b.id + ".fixture", music.id, expiry);
        for (int i = 0; i < 100; i++) {
            var media = r.catalog.save_media ("cache%06d".printf (i), "video", "Candidate");
            r.catalog.link_creator (media.id, a.id);
            r.state.cache ("home.video." + i.to_string (), media.id, expiry);
            r.state.cache ("feed." + a.id + "." + i.to_string (), media.id, expiry);
        }
        assert (r.state.cache_count () <= 128);
        assert (r.state.cached_media ("home.music.fixture") == music.id);
        assert (r.state.feed (a.id).length <= 16 && r.state.feed (b.id).length == 1);
        assert (r.state.feed (artist.id).length == 1);
    });
    // Orphans from eviction are collected once after the candidate transaction.
    fixture.run ((r) => {
        assert (r.catalog.find_media ("cache000000") == null);
        r.state.clear_cache ();
        assert (r.activity.is_dismissed (protected_media, "music"));
        assert (r.catalog.follows ("channel").length == 2);
        assert (r.database.scalar ("SELECT count(*) FROM pragma_foreign_key_check") == 0);
    });
    foreach (string key in new string[] {"artwork_cache_mib", "metadata_cache_entries", "music_cache_songs", "artwork_cache_images"}) {
        foreach (string value in new string[] {"-1", "999999", "invalid", "1.5", "01"}) {
            try { fixture.run ((r) => { r.state.set_setting (key, value); }); assert_not_reached (); }
            catch (StorageError.INVALID expected) {}
        }
    }
    fixture.cleanup ();
}

private void test_recent_collections () throws Error {
    var fixture = new Fixture ();
    fixture.close (); assert (FileUtils.unlink (fixture.path) == 0);
    { var previous = new Anthology.Storage.Database (fixture.path, 7); }
    fixture.reopen ();
    string playlist_id = "";
    fixture.run ((r) => {
        assert (r.database.scalar ("PRAGMA user_version") == Anthology.Storage.Database.VERSION);
        assert (r.activity.recent_collections ("music").length == 0);
        playlist_id = r.playlists.create ("Local collection", "music").id;
        r.activity.record_collection ("MPREfixture", "album", "Fixture album", "music", "Fixture artist");
        r.activity.record_collection (playlist_id, "playlist", "Local collection", "music", "", null, true);
        r.activity.record_collection ("PLvideo", "playlist", "Video collection", "video");
        assert (r.activity.recent_collections ("music")[0].is_local);
        r.activity.record_collection ("MPREfixture", "album", "Updated album", "music");
        var recent = r.activity.recent_collections ("music");
        assert (recent.length == 2 && recent[0].title == "Updated album" && recent[0].revision == 2);
        r.state.set_setting ("history_paused", "true");
        r.activity.record_collection ("MPREpaused", "album", "Paused history", "music");
        assert (r.activity.recent_collections ("music").length == 2);
        r.state.set_setting ("history_paused", "false");
        r.playlists.rename (playlist_id, "Renamed collection");
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        var recent = r.activity.recent_collections ("music");
        assert (recent.length == 2 && recent[1].title == "Renamed collection");
        assert (r.activity.recent_collections ("video").length == 1);
        r.playlists.delete_playlist (playlist_id);
        assert (r.activity.recent_collections ("music").length == 1);
        for (int i = 0; i < 30; i++) r.activity.record_collection ("MPRE%d".printf (i), "album", "Bounded collection", "music");
        assert (r.activity.recent_collections ("music", 24).length == 24);
        assert (r.database.scalar ("SELECT count(*) FROM recent_collections WHERE mode='music'") == 24);
        r.activity.clear_history ();
        assert (r.activity.recent_collections ("music").length == 0 && r.activity.recent_collections ("video").length == 0);
    });
    try { fixture.run ((r) => { r.activity.record_collection ("private/url", "album", "Rejected", "music"); }); assert_not_reached (); }
    catch (StorageError.INVALID expected) {}
    fixture.cleanup ();
}

private void test_library_queries () throws Error {
    var fixture = new Fixture ();
    fixture.run ((r) => {
        var alice = r.catalog.save_creator ("UCalice", "artist", "Émilie Artist");
        var bob = r.catalog.save_creator ("UCbob", "artist", "Bob Creator");
        var channel = r.catalog.save_creator ("UCuploader", "channel", "Alice Uploads");
        r.catalog.follow (alice.id);
        assert (r.catalog.is_followed (alice.service_id, "artist"));
        assert (!r.catalog.is_followed (alice.service_id, "channel"));
        var first = r.catalog.save_media ("aaaaaaaaaaa", "song", "Zulu", 100, false, null, null, null, 10, null, "music");
        var second = r.catalog.save_media ("bbbbbbbbbbb", "song", "Alpha", 100, false, null, null, null, 20, "Bob Creator", "music");
        var literal = r.catalog.save_media ("ccccccccccc", "song", "100%_literal ' ; --", 100);
        r.catalog.link_creator (first.id, alice.id); r.catalog.link_creator (second.id, bob.id);
        r.catalog.link_creator (first.id, channel.id);
        r.catalog.like (first.id, "music"); r.catalog.like (second.id, "music"); r.catalog.like (literal.id, "music");
        r.catalog.like (first.id, "video");
        r.activity.record_play (first.id, "music"); r.activity.record_play (second.id, "music");
        r.state.cache ("feed." + alice.id + ".first", first.id, get_real_time () + 60000000);
        r.state.cache ("feed." + alice.id + ".duplicate", first.id, get_real_time () + 60000000);
        r.state.cache ("feed." + bob.id + ".not-followed", second.id, get_real_time () + 60000000);
        assert (r.database.scalar ("SELECT COUNT(*) FROM pragma_index_info('cache_media') WHERE name='media_id'") == 1);
        var links = r.catalog.page_creators ({first.id, second.id, literal.id});
        assert (links[first.id].length == 2 && links[second.id].length == 1 && !links.contains (literal.id));
        assert (r.downloads.available_media ({first.id, second.id}, "audio", 0).size () == 0);
        assert (r.catalog.library_page ("music", "likes", "ÉMILIE").length == 1);
        assert (r.catalog.library_page ("music", "likes", "Alice Uploads").length == 0);
        assert (r.catalog.library_page ("video", "likes", "Alice Uploads")[0].id == first.id);
        assert (r.catalog.library_page ("video", "likes", "ÉMILIE").length == 0);
        assert (r.search.library_items ("music", "likes", "ÉMILIE", 10, 0)[0].id == first.id);
        assert (r.search.library_items ("music", "likes", "Alice Uploads", 10, 0).length == 0);
        assert (r.search.library_items ("video", "likes", "Alice Uploads", 10, 0)[0].id == first.id);
        assert (r.search.library_items ("video", "likes", "ÉMILIE", 10, 0).length == 0);
        assert (r.catalog.library_page ("music", "likes", "%_literal")[0].id == literal.id);
        assert (r.catalog.library_page ("music", "likes", "' ; --")[0].id == literal.id);
        assert (r.catalog.library_page ("music", "likes", "missing").length == 0);
        assert (r.catalog.library_page ("video", "likes").length == 1);
        var title = r.catalog.library_page ("music", "likes", "", "title", 1, 1);
        assert (title.length == 1 && title[0].id == second.id);
        var creator = r.catalog.library_page ("music", "likes", "", "creator");
        assert (creator.length == 3 && creator[1].id == second.id && creator[2].id == first.id);
        assert (r.catalog.library_page ("music", "history", "", "recent")[0].id == second.id);
        assert (r.catalog.library_page ("music", "history", "Zulu")[0].id == first.id);
        assert (r.catalog.library_page ("music", "following").length == 1);
        assert (r.catalog.library_page ("music", "following", "ÉMILIE")[0].id == first.id);
        r.catalog.follow (alice.id, false);
        assert (!r.catalog.is_followed (alice.service_id, "artist"));
        assert (r.catalog.library_page ("music", "following").length == 0);
        var p1 = r.playlists.create ("Été collection", "music");
        r.playlists.append (p1.id, first.id);
        r.playlists.create ("Alphabet collection", "music");
        r.playlists.create ("Other section", "video");
        assert (r.playlists.page ("music", "ÉTÉ").length == 1);
        assert (r.playlists.page ("music", "", "title", 1, 1)[0].id == p1.id);
        assert (r.playlists.page ("music", "", "title", 1, 2).length == 0);
        for (int i = 0; i < 240; i++) {
            var media = r.catalog.save_media ("%011d".printf (i), "song", "Paged item %03d".printf (i));
            r.catalog.like (media.id, "music");
        }
        var seen = new HashTable<string, bool> (str_hash, str_equal);
        int offset = 0;
        while (true) {
            var page = r.catalog.library_page ("music", "likes", "Paged item", "title", 37, offset);
            foreach (var item in page) { assert (!seen.contains (item.id)); seen[item.id] = true; }
            offset += page.length;
            if (page.length < 37) break;
        }
        assert (seen.size () == 240);
    });
    foreach (string sort in new string[] {"injected DESC", "unknown"}) {
        try { fixture.run ((r) => { r.catalog.library_page ("music", "likes", "", sort); }); assert_not_reached (); }
        catch (StorageError.INVALID expected) {}
    }
    try { fixture.run ((r) => { r.catalog.library_page ("music", "likes", "", "recent", 501); }); assert_not_reached (); }
    catch (StorageError.INVALID expected) {}
    try { fixture.run ((r) => { r.playlists.page ("music", "", "recent", 100, -1); }); assert_not_reached (); }
    catch (StorageError.INVALID expected) {}
    fixture.cleanup ();
}

private delegate void CheckedTest () throws Error;

private string[] subscription_media (Repositories r, string creator_id, int start, int count) throws Error {
    string[] result = {};
    for (int i = start; i < start + count; i++) {
        var media = r.catalog.save_media ("%011d".printf (i), "video", "Older upload %d".printf (i),
            null, false, null, null, null, 1800000000 - i);
        r.catalog.link_creator (media.id, creator_id);
        result += media.id;
    }
    return result;
}

private void test_subscription_prefix_cache () throws Error {
    var fixture = new Fixture ();
    string creator_id = "", follow_id = "", liked = "";
    fixture.run ((r) => {
        var creator = r.catalog.save_creator ("UColder", "channel", "Older fixture");
        creator_id = creator.id; r.catalog.follow (creator_id);
        follow_id = r.catalog.follow_identity (creator_id);
        var ids = subscription_media (r, creator_id, 0, 3);
        liked = ids[1]; r.catalog.like (liked, "video");
        r.state.cache ("feed." + creator_id + ".00000000000", ids[0], get_real_time () + 86400000000);
        int64 changes = r.database.scalar ("SELECT count(*) FROM changes");
        assert (r.state.cache_subscription_page (creator_id, follow_id, null, "fixture-page-2", false, {ids[0], ids[1], ids[1]}, 1799999999));
        assert (r.database.scalar ("SELECT count(*) FROM changes") == changes);
        assert (r.state.subscription_cursor (creator_id).entry_count == 2);
        var loaded = r.catalog.library_page ("video", "following");
        assert (loaded.length == 2 && loaded[0].id == ids[0] && loaded[1].id == ids[1]);
        assert (r.catalog.library_page ("music", "following").length == 0);
        assert (r.state.feed (creator_id).length == 1);
        var guest = r.catalog.save_creator ("UCguest", "channel", "Linked guest");
        r.catalog.follow (guest.id); r.catalog.link_creator (ids[1], guest.id);
        var sources = r.catalog.subscription_sources (ids[1]);
        assert (sources.length == 1 && sources[0].id == creator_id);
        // An unretained request cannot jump the durable cursor past a gap.
        assert (!r.state.cache_subscription_page (creator_id, follow_id, "missing-page", "fixture-page-3", false, {ids[2]}, 1799999998));
        assert (r.state.subscription_cursor (creator_id).continuation == "fixture-page-2");
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        var checkpoint = r.state.subscription_cursor (creator_id);
        assert (checkpoint != null && checkpoint.follow_id == follow_id && checkpoint.continuation == "fixture-page-2");
        assert (!checkpoint.exhausted && checkpoint.entry_count == 2);
        var next = subscription_media (r, creator_id, 2, 1);
        assert (r.state.cache_subscription_page (creator_id, follow_id, checkpoint.continuation, null, true, next, 1799999998));
        checkpoint = r.state.subscription_cursor (creator_id);
        assert (checkpoint.exhausted && checkpoint.continuation == null && checkpoint.entry_count == 3);
        assert (r.catalog.library_page ("video", "following").length == 3);
        // Repair an incomplete prefix atomically; never retain its far-end cursor.
        r.database.write ("DELETE FROM cache_entries WHERE id=?", {"older." + creator_id + ".00000000001"});
        assert (r.state.subscription_cursor (creator_id) == null);
        assert (r.database.scalar ("SELECT count(*) FROM cache_entries WHERE id GLOB ?", {"older." + creator_id + ".*"}) == 0);
        assert (r.catalog.library_page ("video", "following").length == 1);
        assert (r.catalog.is_liked (liked, "video"));
    });
    fixture.run ((r) => {
        var old = subscription_media (r, creator_id, 4, 1);
        assert (r.state.cache_subscription_page (creator_id, follow_id, null, "fixture-page-2", false, old, 1799999996));
        r.state.cache ("feed." + creator_id + ".liked", liked, get_real_time () + 86400000000);
        assert (r.catalog.subscription_sources (liked).length == 1);
        r.catalog.follow (creator_id, false);
        assert (r.state.subscription_cursor (creator_id) == null && r.catalog.library_page ("video", "following").length == 0);
        assert (r.catalog.subscription_sources (liked).length == 0);
        assert (r.state.cache_count () == 0);
        r.catalog.follow (creator_id);
        assert (!r.state.cache_subscription_page (creator_id, follow_id, null, "stale-follow", false, old, 1799999996));
        follow_id = r.catalog.follow_identity (creator_id);
        assert (r.state.cache_subscription_page (creator_id, follow_id, null, null, true, old, 1799999996));
        r.state.clear_cache ();
        assert (r.state.subscription_cursor (creator_id) == null && r.state.cache_count () == 0);
        assert (r.catalog.is_liked (liked, "video") && r.catalog.is_followed ("UColder", "channel"));
        var tie_a = r.catalog.save_media ("tie00000001", "video", "Same-date A", null, false, null, null, null, 1800000100);
        var tie_b = r.catalog.save_media ("tie00000002", "video", "Same-date B", null, false, null, null, null, 1800000100);
        r.state.cache ("feed." + creator_id + ".tie00000001", tie_a.id, get_real_time () + 86400000000);
        r.state.cache ("feed." + creator_id + ".tie00000002", tie_b.id, get_real_time () + 86400000000);
        // UI/session merging uses the same stable provider-ID tie breaker.
        assert (r.catalog.library_page ("video", "following", "", "recent", 1)[0].service_id == "tie00000001");
        assert (r.catalog.library_page ("video", "following", "", "recent", 1, 1)[0].service_id == "tie00000002");
        assert (r.database.scalar ("SELECT count(*) FROM pragma_foreign_key_check") == 0);
    });
    fixture.cleanup ();
}

private void test_subscription_cache_bounds () throws Error {
    var fixture = new Fixture ();
    string creator_a = "", creator_b = "";
    fixture.run ((r) => {
        r.state.set_setting ("metadata_cache_entries", "128");
        creator_a = r.catalog.save_creator ("UCprefixA", "channel", "Prefix A").id;
        creator_b = r.catalog.save_creator ("UCprefixB", "channel", "Prefix B").id;
        r.catalog.follow (creator_a); r.catalog.follow (creator_b);
        var first = subscription_media (r, creator_a, 0, 20);
        string follow = r.catalog.follow_identity (creator_a);
        assert (r.state.cache_subscription_page (creator_a, follow, null, "page-2", false, first, 1799999981));
        var next = subscription_media (r, creator_a, 20, 20);
        assert (!r.state.cache_subscription_page (creator_a, follow, "page-2", "page-3", false, next, 1799999961));
        assert (r.state.subscription_cursor (creator_a).entry_count == 20);
        assert (r.state.subscription_cursor (creator_a).continuation == "page-2");
        // Routine refresh trimming cannot discard the older page just loaded.
        for (int i = 40; i < 110; i++) {
            var media = subscription_media (r, creator_a, i, 1);
            r.state.cache ("feed." + creator_a + "." + i.to_string (), media[0], get_real_time () + 86400000000);
            r.state.cache ("home.video." + i.to_string (), media[0], get_real_time () + 86400000000);
        }
        assert (r.state.subscription_cursor (creator_a).entry_count == 20 && r.state.cache_count () <= 128);
        var other = subscription_media (r, creator_b, 110, 20);
        assert (r.state.cache_subscription_page (creator_b, r.catalog.follow_identity (creator_b), null, "other-page-2", false, other, 1799999871));
        // LRU eviction removes the whole older prefix with its checkpoint.
        assert (r.state.subscription_cursor (creator_a) == null);
        assert (r.database.scalar ("SELECT count(*) FROM cache_entries WHERE id GLOB ?", {"older." + creator_a + ".*"}) == 0);
        assert (r.state.subscription_cursor (creator_b).entry_count == 20);
        assert (r.state.cache_count () <= 128);
        r.database.write ("UPDATE subscription_cursors SET checked_at=? WHERE creator_id=?",
            {(get_real_time () - 86400000001).to_string (), creator_b});
        assert (r.state.subscription_cursor (creator_b) == null);
        assert (r.database.scalar ("SELECT count(*) FROM cache_entries WHERE id GLOB 'older.*'") == 0);
        foreach (string invalid in new string[] {"", "line\nfeed", "carriage\rreturn", string.nfill (16001, 'a')}) {
            bool rejected = false;
            try { r.state.cache_subscription_page (creator_a, follow, null, invalid, false, {}, 0); }
            catch (StorageError.INVALID expected) { rejected = true; }
            assert (rejected);
        }
    });
    fixture.cleanup ();
}

private void test_subscription_cursor_migration () throws Error {
    var fixture = new Fixture ();
    fixture.close (); assert (FileUtils.unlink (fixture.path) == 0);
    string creator_id = "";
    {
        var db = new Database (fixture.path, 11);
        var catalog = new CatalogRepository (db);
        creator_id = catalog.save_creator ("UCmigration", "channel", "Before pagination").id;
        catalog.follow (creator_id);
        var media = catalog.save_media ("aaaaaaaaaaa", "video", "Saved before pagination");
        catalog.like (media.id, "video");
        db.exec ("CREATE TABLE subscription_cursors(collision TEXT)");
    }
    try { fixture.reopen (); assert_not_reached (); }
    catch (StorageError.DATABASE expected) {}
    {
        var db = new Database (fixture.path, 11);
        assert (db.scalar ("PRAGMA user_version") == 11);
        db.exec ("DROP TABLE subscription_cursors");
    }
    fixture.reopen ();
    fixture.run ((r) => {
        assert (r.database.scalar ("PRAGMA user_version") == Database.VERSION);
        assert (r.catalog.is_followed ("UCmigration", "channel") && r.catalog.likes ("video").length == 1);
        var media = r.catalog.find_media ("aaaaaaaaaaa");
        assert (r.state.cache_subscription_page (creator_id, r.catalog.follow_identity (creator_id), null, null, true, {media.id}, 0));
        r.catalog.follow (creator_id, false);
        assert (r.state.cache_count () == 0 && r.state.subscription_cursor (creator_id) == null);
        assert (r.database.scalar ("SELECT count(*) FROM pragma_foreign_key_check") == 0);
    });
    fixture.cleanup ();
}

private void test_legacy_subscription_cleanup () throws Error {
    var fixture = new Fixture ();
    fixture.close (); assert (FileUtils.unlink (fixture.path) == 0);
    string channel_id = "", artist_id = "", saved_id = "", music_id = "", playlist_id = "", mirror_id = "";
    string expiry = (get_real_time () + 86400000000).to_string ();
    {
        var db = new Database (fixture.path, 12);
        var catalog = new CatalogRepository (db);
        var state = new StateRepository (db);
        var playlists = new PlaylistRepository (db);
        channel_id = catalog.save_creator ("UCfixture", "channel", "Fixture channel").id;
        artist_id = catalog.save_creator ("UCfixture", "artist", "Fixture artist").id;
        catalog.follow (channel_id); catalog.follow (artist_id);
        var legacy = catalog.save_media ("aaaaaaaaaaa", "video", "Unclassified RSS upload");
        catalog.link_creator (legacy.id, channel_id);
        state.cache ("feed." + channel_id + "." + legacy.service_id, legacy.id, int64.parse (expiry));
        state.cache ("home.video." + legacy.service_id, legacy.id, int64.parse (expiry));
        var saved = catalog.save_media ("bbbbbbbbbbb", "video", "Saved upload"); saved_id = saved.id;
        catalog.like (saved.id, "video");
        playlist_id = playlists.create ("Saved videos", "video").id;
        playlists.append (playlist_id, saved.id);
        mirror_id = playlists.create ("Saved mirror", "video", "PLfixture").id;
        catalog.link_creator (saved.id, channel_id);
        state.cache ("feed." + channel_id + "." + saved.service_id, saved.id, int64.parse (expiry));
        var older = catalog.save_media ("ccccccccccc", "video", "Older cached upload");
        assert (state.cache_subscription_page (channel_id, catalog.follow_identity (channel_id), null, "fixture-next", false, {older.id}, 0));
        var music = catalog.save_media ("ddddddddddd", "song", "Cached song"); music_id = music.id;
        catalog.link_creator (music.id, artist_id);
        state.cache ("feed." + artist_id + "." + music.service_id, music.id, int64.parse (expiry));
        state.cache ("home.music." + music.service_id, music.id, int64.parse (expiry));
        var fresh = new RefreshCheck ();
        fresh.checked_at = get_real_time (); fresh.next_attempt = get_real_time () + 1800000000;
        foreach (string id in new string[] {channel_id, artist_id, mirror_id, "home.video", "home.music"}) state.save_refresh_check (id, fresh);
        // A failed upgrade must roll back cache deletions and cursor resets too.
        db.exec ("CREATE TRIGGER fail_cleanup BEFORE DELETE ON refresh_checks BEGIN SELECT RAISE(ABORT,'Synthetic migration failure'); END");
    }
    try { fixture.reopen (); assert_not_reached (); }
    catch (StorageError.DATABASE expected) {}
    {
        var db = new Database (fixture.path, 12);
        assert (db.scalar ("PRAGMA user_version") == 12);
        assert (db.scalar ("SELECT count(*) FROM cache_entries") == 6);
        assert (db.scalar ("SELECT count(*) FROM subscription_cursors") == 1);
        assert (db.scalar ("SELECT count(*) FROM refresh_checks") == 5);
        db.exec ("DROP TRIGGER fail_cleanup");
    }
    fixture.reopen ();
    fixture.run ((r) => {
        assert (r.database.scalar ("PRAGMA user_version") == Database.VERSION);
        assert (r.catalog.is_followed ("UCfixture", "channel") && r.catalog.is_followed ("UCfixture", "artist"));
        assert (r.catalog.library_page ("video", "following").length == 0 && r.state.feed (channel_id).length == 0);
        assert (r.catalog.subscription_sources (saved_id).length == 0 && r.state.subscription_cursor (channel_id) == null);
        assert (r.state.refresh_check (channel_id).next_attempt == 0 && r.state.refresh_check ("home.video").next_attempt == 0);
        assert (r.catalog.find_media ("aaaaaaaaaaa") == null && r.catalog.find_media ("ccccccccccc") == null);
        assert (r.catalog.likes ("video").length == 1 && r.playlists.entries (playlist_id)[0].media_id == saved_id);
        assert (r.state.feed (artist_id)[0].id == music_id && r.state.cached_media ("home.music.ddddddddddd") == music_id);
        foreach (string id in new string[] {artist_id, mirror_id, "home.music"}) assert (r.state.refresh_check (id).next_attempt > 0);
        // Filtered provider uploads, including brief regular videos, survive restart.
        var regular = r.catalog.save_media ("eeeeeeeeeee", "video", "Brief regular upload", 8);
        r.catalog.link_creator (regular.id, channel_id);
        r.state.cache ("feed." + channel_id + "." + regular.service_id, regular.id, int64.parse (expiry));
        r.state.cache ("home.video." + regular.service_id, regular.id, int64.parse (expiry));
        assert (r.state.cache_subscription_page (channel_id, r.catalog.follow_identity (channel_id), null, null, true, {regular.id}, 0));
        var fresh = new RefreshCheck (); fresh.next_attempt = get_real_time () + 1800000000;
        r.state.save_refresh_check (channel_id, fresh);
        assert (r.database.scalar ("SELECT count(*) FROM pragma_foreign_key_check") == 0);
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        var uploads = r.catalog.library_page ("video", "following");
        assert (uploads.length == 1 && uploads[0].service_id == "eeeeeeeeeee" && uploads[0].duration == 8);
        assert (r.state.cached_media ("home.video.eeeeeeeeeee") == uploads[0].id);
        assert (r.state.subscription_cursor (channel_id).exhausted && r.state.refresh_check (channel_id).next_attempt > 0);
    });
    fixture.cleanup ();
}

private void test_subscription_owner_identity () throws Error {
    var fixture = new Fixture ();
    fixture.run ((r) => {
        // Legacy/imported local identities need not be UUIDs. An underscore in
        // an identity must never act as a SQL wildcard for another cache owner.
        foreach (string id in new string[] {"ownerA", "ownerA_", "ownerAx"}) {
            r.database.write ("""
                INSERT INTO creators(id,provider,service_id,kind,name,created_at,modified_at)
                VALUES(?,'youtube',?,'channel',?,1,1)
                """, {id, "UC" + id, id});
            r.catalog.follow (id);
        }
        var media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Shared credit fixture");
        r.catalog.like (media.id, "video");
        foreach (string id in new string[] {"ownerA", "ownerA_", "ownerAx"}) r.catalog.link_creator (media.id, id);
        r.state.cache ("feed.ownerAx.aaaaaaaaaaa", media.id, get_real_time () + 86400000000);
        assert (r.state.cache_subscription_page ("ownerAx", r.catalog.follow_identity ("ownerAx"), null, null, true, {media.id}, 0));
        var sources = r.catalog.subscription_sources (media.id);
        assert (sources.length == 1 && sources[0].id == "ownerAx");
        assert (r.state.feed ("ownerA").length == 0 && r.state.feed ("ownerA_").length == 0 && r.state.feed ("ownerAx").length == 1);
        r.catalog.follow ("ownerA_", false);
        assert (r.state.cache_count () == 2 && r.state.subscription_cursor ("ownerAx") != null);
        assert (r.catalog.library_page ("video", "following").length == 1);
        r.catalog.follow ("ownerAx", false);
        assert (r.state.cache_count () == 0 && r.catalog.library_page ("video", "following").length == 0);
        assert (r.catalog.subscription_sources (media.id).length == 0);
    });
    fixture.cleanup ();
}

private void test_refresh_cache_state () throws Error {
    var fixture = new Fixture ();
    string creator_id = "", occurrence = "";
    fixture.run ((r) => {
        var creator = r.catalog.save_creator ("UCrefresh", "channel", "Refresh fixture");
        creator_id = creator.id; r.catalog.follow (creator_id);
        occurrence = r.catalog.follow_identity (creator_id);
        var state = new RefreshCheck ();
        state.checked_at = get_real_time (); state.next_attempt = state.checked_at + 1800000000;
        state.failures = 2;
        int64 changes = r.database.scalar ("SELECT count(*) FROM changes");
        r.state.save_refresh_check (creator_id, state);
        assert (r.database.scalar ("SELECT count(*) FROM changes") == changes);
        for (int i = 0; i < 35; i++) {
            var media = r.catalog.save_media ("%011d".printf (i), "video", "Refresh fixture", null, false, null, null, null, i + 1);
            r.state.cache ("feed." + creator_id + "." + media.service_id, media.id, get_real_time () + 86400000000);
        }
        // Repeated sparse updates to an old upload must not evict newer uploads.
        var oldest = r.catalog.find_media ("00000000003");
        if (oldest != null) r.state.cache ("feed." + creator_id + "." + oldest.service_id, oldest.id, get_real_time () + 86400000000);
        assert (r.state.feed (creator_id)[0].service_id == "00000000034");
    });
    fixture.close (); fixture.reopen ();
    fixture.run ((r) => {
        var saved = r.state.refresh_check (creator_id);
        assert (saved.checked_at > 0 && saved.next_attempt > saved.checked_at && saved.failures == 2);
        r.catalog.follow (creator_id, false);
        assert (r.state.feed (creator_id).length == 0 && r.state.refresh_check (creator_id).checked_at == 0);
        r.catalog.follow (creator_id);
        assert (r.catalog.follow_identity (creator_id) != occurrence);
        r.state.save_refresh_check (creator_id, saved);
        r.state.save_refresh_check ("home.video", saved);
        r.state.clear_cache ();
        assert (r.state.refresh_check (creator_id).next_attempt == 0 && r.state.refresh_check ("home.video").next_attempt == 0);
        assert (r.catalog.is_followed ("UCrefresh", "channel"));
    });
    fixture.cleanup ();
}

private void checked (CheckedTest test) {
    try { test (); }
    catch (Error e) { stderr.printf ("Unexpected storage error: %s\n", e.message); Test.fail (); }
}

int main (string[] args) {
    if (args.length == 3 && args[1].has_prefix ("--crash-")) {
        var loop = new MainLoop ();
        crash_writer.begin (args[2], args[1] == "--crash-uncommitted", (source, result) => {
            try { crash_writer.end (result); } catch (Error e) { Posix._exit (1); }
        });
        loop.run ();
        return 1;
    }
    test_executable = File.new_for_path (args[0]).get_path ();
    Test.init (ref args);
    Test.add_func ("/storage/library-query-paging-search-sort", () => checked (test_library_queries));
    Test.add_func ("/storage/catalog-restart", () => checked (test_catalog_restart));
    Test.add_func ("/storage/artwork-persistence", () => checked (test_artwork_persistence));
    Test.add_func ("/storage/playlist-undo-after-collection", () => checked (test_undo_after_collection));
    Test.add_func ("/storage/playlist-entry-undo", () => checked (test_playlist_entry_undo));
    Test.add_func ("/storage/playlist-order", () => checked (test_playlists));
    Test.add_func ("/storage/mirror-refresh", () => checked (test_mirrors));
    Test.add_func ("/storage/queue-settings-restart", () => checked (test_queue_and_settings));
    Test.add_func ("/storage/activity-cache", () => checked (test_activity_and_cache));
    Test.add_func ("/storage/paused-history-and-positions", () => checked (test_paused_history_positions));
    Test.add_func ("/storage/separate-history-preferences", () => checked (test_separate_history_preferences));
    Test.add_func ("/storage/local-refresh-state-unsubscribe-and-newest", () => checked (test_refresh_cache_state));
    Test.add_func ("/storage/subscription-prefix-cache-restart-and-unsubscribe", () => checked (test_subscription_prefix_cache));
    Test.add_func ("/storage/subscription-prefix-cache-bounds-and-expiry", () => checked (test_subscription_cache_bounds));
    Test.add_func ("/storage/subscription-cursor-migration-v11", () => checked (test_subscription_cursor_migration));
    Test.add_func ("/storage/legacy-subscription-cleanup-v12", () => checked (test_legacy_subscription_cleanup));
    Test.add_func ("/storage/subscription-cache-owner-exact-identity", () => checked (test_subscription_owner_identity));
    Test.add_func ("/storage/cache-maintenance-quotas-settings", () => checked (test_cache_maintenance));
    Test.add_func ("/storage/download-recovery-ownership", () => checked (test_download_recovery_and_owners));
    Test.add_func ("/storage/download-quality-lookup", () => checked (test_download_quality_lookup));
    Test.add_func ("/storage/migrations", () => checked (test_migrations));
    Test.add_func ("/storage/sidebar-pins", () => checked (test_sidebar_pins));
    Test.add_func ("/storage/download-cleanup-migration-v9", () => checked (test_cleanup_migration));
    Test.add_func ("/storage/byline-migration-v6", () => checked (test_byline_migration));
    Test.add_func ("/storage/media-context-migration-v13", () => checked (test_media_context_migration));
    Test.add_func ("/storage/recent-collections-v7", () => checked (test_recent_collections));
    Test.add_func ("/storage/rollback-validation", () => checked (test_rollback_and_validation));
    Test.add_func ("/storage/interrupt-read", () => checked (test_interrupt_read));
    Test.add_func ("/storage/async-cancel-close", () => checked (test_async_cancellation_and_close));
    Test.add_func ("/storage/abrupt-process-restart", () => checked (test_abrupt_restart));
    Test.add_func ("/storage/open-failures", () => checked (test_open_failures));
    return Test.run ();
}
