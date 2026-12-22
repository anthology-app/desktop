using Anthology.Storage;

private string fixture_path;

private class SyncFixture : Object {
    public string directory;
    public string path;
    public Repositories r;
    public SyncFixture () throws Error {
        directory = DirUtils.make_tmp ("anthology-sync-test-XXXXXX");
        path = Path.build_filename (directory, "library.sqlite3");
        r = new Repositories (path);
    }
    public void run (owned LibraryOperation action) throws Error {
        r.database.exec ("BEGIN IMMEDIATE");
        try { action (r); r.database.exec ("COMMIT"); }
        catch (Error e) { r.database.rollback (); throw e; }
    }
    public Json.Array ops () throws Error {
        int64 cursor;
        return r.sync.changes (0, true, true, false, out cursor);
    }
    public void receive (Json.Array operations) throws Error {
        run ((r) => { r.sync.accept (operations); });
    }
    public void cleanup () {
        r = null;
        foreach (string file in new string[] {"library.sqlite3", "library.sqlite3-wal", "library.sqlite3-shm"})
            FileUtils.unlink (Path.build_filename (directory, file));
        DirUtils.remove (directory);
    }
}

private void test_playlist_undo_sync () throws Error {
    var a = new SyncFixture ();
    var b = new SyncFixture ();
    string list = "", original = "";
    PlaylistRemoval? removed = null;
    a.run ((r) => {
        list = r.playlists.create ("Undo", "music").id;
        original = r.playlists.append (list, r.catalog.save_media ("aaaaaaaaaaa", "song", "A").id);
    });
    b.receive (a.ops ());
    a.run ((r) => { removed = r.playlists.remove_for_undo (list, original); });
    b.receive (a.ops ());
    assert (b.r.playlists.entries (list).length == 0);
    a.run ((r) => { r.playlists.restore_entry (removed); });
    b.receive (a.ops ());
    assert (b.r.playlists.entries (list).length == 1 && b.r.playlists.entries (list)[0].id != original);
    b.run ((r) => { r.playlists.append (list, r.catalog.save_media ("bbbbbbbbbbb", "song", "B").id); });
    a.receive (b.ops ());
    var entries = a.r.playlists.entries (list);
    assert (entries.length == 2 && entries[0].id == b.r.playlists.entries (list)[0].id);
    a.cleanup (); b.cleanup ();
}

private void test_catalog_refresh_churn () throws Error {
    var source = new SyncFixture (); var target = new SyncFixture ();
    string artwork = "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg";
    string avatar = "https://yt3.ggpht.com/fixture-avatar=s160";
    string device = string.nfill (32, 'a');
    source.run ((r) => {
        r.sync.set_enabled (true, true, true);
        r.host.register_device (device, "Synthetic Android", Checksum.compute_for_string (ChecksumType.SHA256, "fixture"));
        var media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", 120, false,
            artwork, "100 views", "2 days ago", 1700000000, "Fixture channel", "video");
        var creator = r.catalog.save_creator ("UCfixture", "channel", "Fixture channel", avatar);
        r.catalog.link_creator (media.id, creator.id); r.catalog.follow (creator.id); r.catalog.like (media.id, "video");
    });
    target.receive (source.ops ());
    int64 before = source.r.database.scalar ("SELECT count(*) FROM sync_ops");
    int64 pending = source.r.host.pending ();
    var original = source.r.catalog.find_media ("aaaaaaaaaaa");
    var creator = source.r.catalog.creators_for_media (original.id)[0];
    source.run ((r) => {
        for (int i = 0; i < 100; i++) {
            var media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", 120, false,
                artwork, "100 views", "2 days ago", 1700000000 + i, "Fixture channel", "video");
            var saved_creator = r.catalog.save_creator ("UCfixture", "channel", "Fixture channel", i % 2 == 0 ? avatar : null);
            r.catalog.link_creator (media.id, saved_creator.id);
            assert (media.revision == original.revision && media.modified_at == original.modified_at);
            assert (media.published_at == original.published_at);
            assert (saved_creator.revision == creator.revision && saved_creator.modified_at == creator.modified_at);
        }
        // Omitted optional fields retain their known values without a sync edit.
        var sparse = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", 120, false,
            null, null, null, 0, "", "video");
        assert (sparse.artwork_uri == artwork && sparse.view_count_text == "100 views");
        assert (sparse.published_text == "2 days ago" && sparse.video_byline == "Fixture channel");
        // A new local section context still saves even when portable metadata is identical.
        var music = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", 120, false,
            null, null, null, 0, null, "music");
        assert (music.music_kind == "video" && music.video_kind == "video");
    });
    assert (source.r.database.scalar ("SELECT count(*) FROM sync_ops") == before);
    assert (source.r.host.pending () == pending);
    source.run ((r) => {
        var media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Updated fixture", 121, false,
            artwork, "101 views", "3 days ago", 1700000100, "Updated channel", "video");
        var updated_creator = r.catalog.save_creator ("UCfixture", "channel", "Updated channel", avatar);
        assert (media.revision == original.revision + 1 && media.modified_at > original.modified_at);
        assert (updated_creator.revision == creator.revision + 1);
    });
    assert (source.r.database.scalar ("SELECT count(*) FROM sync_ops") == before + 2);
    assert (source.r.host.pending () == pending); // New snapshots supersede the older queued metadata.
    target.receive (source.ops ());
    var received = target.r.catalog.find_media ("aaaaaaaaaaa");
    assert (received.title == "Updated fixture" && received.duration == 121 && received.published_at == 1700000100);
    assert (target.r.catalog.creators_for_media (received.id)[0].name == "Updated channel");
    source.cleanup (); target.cleanup ();
}

private void test_progress_does_not_republish_metadata () throws Error {
    var source = new SyncFixture (); var target = new SyncFixture ();
    string media = "";
    source.run ((r) => {
        media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", 120).id;
        string creator = r.catalog.save_creator ("UCfixture", "channel", "Fixture creator").id;
        r.catalog.link_creator (media, creator); r.activity.record_play (media, "video");
        r.activity.save_position (media, "video", 10, false, true);
        r.catalog.save_creator ("UCprivate", "channel", "Initially private creator");
    });
    int64 cursor;
    target.receive (source.r.sync.changes (0, false, true, false, out cursor));
    assert (target.r.catalog.creators_for_media (target.r.catalog.find_media ("aaaaaaaaaaa").id).length == 1);
    int64 metadata = source.r.database.scalar ("SELECT count(*) FROM sync_ops WHERE entity IN ('media','creators','media_creators')");
    for (int i = 0; i < 10; i++) {
        source.run ((r) => { r.activity.save_position (media, "video", 20 + i, false, true); });
        int64 next = cursor;
        Json.Array? changes = null;
        source.run ((r) => { changes = r.sync.changes (cursor, false, true, false, out next); });
        assert (changes.get_length () == 1 && changes.get_object_element (0).get_string_member ("entity") == "positions");
        target.receive (changes); cursor = next;
        assert (source.r.database.scalar ("SELECT count(*) FROM sync_ops WHERE entity IN ('media','creators','media_creators')") == metadata);
    }
    assert (target.r.activity.position (target.r.catalog.find_media ("aaaaaaaaaaa").id, "video").seconds == 29);
    // A newly shared credit still promotes its previously withheld creator.
    source.run ((r) => {
        string creator = r.catalog.save_creator ("UCprivate", "channel", "Initially private creator").id;
        r.catalog.link_creator (media, creator);
    });
    Json.Array? credits = null;
    source.run ((r) => { credits = r.sync.changes (cursor, false, true); });
    target.receive (credits);
    assert (target.r.catalog.creators_for_media (target.r.catalog.find_media ("aaaaaaaaaaa").id).length == 2);
    source.cleanup (); target.cleanup ();
}

private void test_epoch_invalidates_pending_cursors () throws Error {
    var host = new SyncFixture ();
    string device = string.nfill (32, 'a');
    host.run ((r) => {
        r.sync.set_enabled (true, false, false);
        r.host.register_device (device, "Synthetic Android", Checksum.compute_for_string (ChecksumType.SHA256, "fixture"));
        string media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", 120).id;
        r.catalog.like (media, "video"); r.activity.record_play (media, "video");
    });
    var request = new Json.Object (); request.set_int_member ("version", 1);
    request.set_array_member ("changes", new Json.Array ());
    int64 head = host.r.database.scalar ("SELECT max(seq) FROM sync_ops");
    request.set_int_member ("cursor", head); request.set_int_member ("ack", head);
    host.run ((r) => { r.sync.exchange (request, device); });
    assert (host.r.host.pending () == 0);
    host.run ((r) => { r.sync.set_enabled (true, true, false); });
    // A privacy backfill is pending as soon as the epoch changes, before reconnecting.
    assert (host.r.host.pending () == 3);
    host.run ((r) => { r.sync.exchange (request, device); });
    assert (host.r.host.pending () == 0);
    host.run ((r) => {
        var previous = r.host.head (); previous.set_int_member ("sequence", head + 100);
        r.host.verify_checkpoint (previous);
    });
    assert (host.r.host.pending () == 3);
    host.cleanup ();
}

private void test_batched_retry_and_device_acknowledgements () throws Error {
    var host = new SyncFixture (); var phone = new SyncFixture ();
    string device = string.nfill (32, 'a'), other = string.nfill (32, 'b');
    host.run ((r) => {
        r.sync.set_enabled (true, true, true);
        r.host.register_device (device, "First fixture", Checksum.compute_for_string (ChecksumType.SHA256, "first"));
        r.host.register_device (other, "Second fixture", Checksum.compute_for_string (ChecksumType.SHA256, "second"));
        for (int i = 0; i < 150; i++) {
            string media = r.catalog.save_media ("%011d".printf (i), "video", "Batch fixture", 120).id;
            r.catalog.like (media, "video");
            if (i == 0) { r.activity.record_play (media, "video"); r.activity.save_position (media, "video", 45, false, true); }
        }
    });
    var request = new Json.Object (); request.set_int_member ("version", 1);
    request.set_boolean_member ("share_history", true); request.set_boolean_member ("share_resume", true);
    request.set_array_member ("changes", new Json.Array ());
    Json.Object? response = null;
    host.run ((r) => { response = r.sync.exchange (request, device); });
    assert (response.get_boolean_member ("more") && response.get_array_member ("changes").get_length () == SyncRepository.BATCH_LIMIT);
    // Lose the response, then retry the same durable cursor.
    int64 operations = host.r.database.scalar ("SELECT count(*) FROM sync_ops");
    var first = response.get_array_member ("changes");
    host.run ((r) => { response = r.sync.exchange (request, device); });
    assert (response.get_array_member ("changes").equal (first));
    assert (host.r.database.scalar ("SELECT count(*) FROM sync_ops") == operations);
    bool complete = false;
    for (int batch = 0; batch < 10; batch++) {
        var changes = response.get_array_member ("changes");
        assert (changes.get_length () <= SyncRepository.BATCH_LIMIT);
        phone.receive (changes); phone.receive (changes);
        request.set_string_member ("epoch", response.get_string_member ("epoch"));
        request.set_int_member ("cursor", response.get_int_member ("cursor"));
        request.set_int_member ("ack", response.get_int_member ("cursor"));
        complete = !response.get_boolean_member ("more");
        host.run ((r) => { response = r.sync.exchange (request, device); });
        if (complete) break;
    }
    assert (complete && response.get_array_member ("changes").get_length () == 0);
    assert (phone.r.catalog.likes ("video").length == 150);
    assert (phone.r.activity.history ("video")[0].plays == 1);
    assert (phone.r.activity.position (phone.r.catalog.find_media ("00000000000").id, "video").seconds == 45);
    // A second device's unacknowledged backlog stays pending independently.
    assert (host.r.host.pending () > 0);
    host.run ((r) => { r.host.revoke_device (other); });
    assert (host.r.host.pending () == 0);
    // Dependencies crossing a page boundary may be promoted once for a peer
    // that previously skipped them. Catch-up must settle without further echoes.
    int64 caught_up = host.r.database.scalar ("SELECT count(*) FROM sync_ops");
    assert (caught_up <= operations + 3);
    host.run ((r) => { r.sync.exchange (request, device); });
    assert (host.r.database.scalar ("SELECT count(*) FROM sync_ops") == caught_up);
    host.cleanup (); phone.cleanup ();
}

private void test_catalog_publication_updates () throws Error {
    var source = new SyncFixture ();
    source.run ((r) => {
        var media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture");
        var dated = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", null, false, null, null,
            "2 days ago", 1700000000);
        assert (dated.revision == media.revision + 1 && dated.published_at == 1700000000);
        // A more precise date replaces the estimate, including a time correction
        // that leaves an absolute date's displayed label unchanged.
        var exact = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", null, false, null, null,
            "2023-11-14", 1700000010);
        var corrected = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", null, false, null, null,
            "2023-11-14", 1700000020);
        assert (corrected.revision == exact.revision + 1 && corrected.published_at == 1700000020);
        // Nullable fields can transition both ways; missing optional metadata
        // must not keep a real title, duration, or creator update from syncing.
        var cleared = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", null, false, null, "", "", 0, "Artist", "music");
        assert (cleared.view_count_text == "" && cleared.published_text == "" && cleared.music_byline == "Artist");
        var duration = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", 120);
        var unknown = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture");
        assert (unknown.duration == null && unknown.revision == duration.revision + 1);
        var creator = r.catalog.save_creator ("UCfixture", "channel", "Creator");
        var avatar = r.catalog.save_creator ("UCfixture", "channel", "Creator", "https://yt3.ggpht.com/fixture-avatar=s160");
        assert (avatar.revision == creator.revision + 1 && avatar.artwork_uri != null);
    });
    source.cleanup ();
}

private void test_merge () throws Error {
    var a = new SyncFixture (); var b = new SyncFixture ();
    string am = "", bm = "";
    a.run ((r) => {
        am = r.catalog.save_media ("aaaaaaaaaaa", "video", "Synthetic A", 300).id;
        r.catalog.like (am, "video"); r.activity.record_play (am, "video");
        r.activity.record_play (am, "video"); r.activity.save_position (am, "video", 120, false, true);
    });
    b.run ((r) => {
        bm = r.catalog.save_media ("aaaaaaaaaaa", "video", "Synthetic B", 300).id;
        r.catalog.like (bm, "video"); r.activity.record_play (bm, "video");
    });
    a.receive (b.ops ()); b.receive (a.ops ());
    a.run ((r) => {
        assert (r.catalog.find_media ("aaaaaaaaaaa").id == am);
        assert (r.catalog.likes ("video").length == 1);
        assert (r.activity.history ("video")[0].plays == 3);
    });
    int64 before = a.r.database.scalar ("SELECT count(*) FROM sync_ops");
    a.receive (b.ops ()); a.receive (b.ops ());
    assert (a.r.database.scalar ("SELECT count(*) FROM sync_ops") == before);
    assert (a.r.activity.history ("video")[0].plays == 3);
    // Local privacy choices and active queue state are never synchronized.
    a.run ((r) => { r.state.set_setting ("hardware_decoding", "false"); });
    b.receive (a.ops ());
    assert (b.r.state.setting ("hardware_decoding") == "true");
    a.cleanup (); b.cleanup ();
}

private void test_atomic_protocol () throws Error {
    var a = new SyncFixture (); var b = new SyncFixture ();
    a.run ((r) => { r.catalog.like (r.catalog.save_media ("aaaaaaaaaaa", "video", "Synthetic media").id, "video"); });
    var changes = a.ops ();
    var invalid = new Json.Object ();
    invalid.set_string_member ("id", Uuid.string_random ()); invalid.set_string_member ("actor", "invalid");
    invalid.set_string_member ("entity", "settings"); invalid.set_string_member ("key", "private-path");
    invalid.set_int_member ("clock", 100); invalid.set_int_member ("counter", 100);
    invalid.set_object_member ("data", new Json.Object ()); invalid.set_object_member ("context", new Json.Object ());
    changes.add_object_element (invalid);
    try { b.receive (changes); assert_not_reached (); }
    catch (SyncError.INVALID expected) {}
    assert (b.r.database.scalar ("SELECT count(*) FROM media") == 0);
    assert (b.r.database.scalar ("SELECT count(*) FROM sync_ops") == 0);
    var request = new Json.Object (); request.set_int_member ("version", 999);
    try { b.run ((r) => { r.sync.exchange (request); }); assert_not_reached (); }
    catch (SyncError.VERSION expected) {}
    request.set_int_member ("version", 1); request.set_array_member ("changes", new Json.Array ());
    try { b.run ((r) => { r.sync.exchange (request); }); assert_not_reached (); }
    catch (SyncError.INVALID expected) {} // No enabled listener can exchange while disabled.
    a.cleanup (); b.cleanup ();
}

private void test_exchange_recovery () throws Error {
    var host = new SyncFixture (); var phone = new SyncFixture ();
    host.run ((r) => { r.sync.set_enabled (true, true, true); });
    phone.run ((r) => {
        string media = r.catalog.save_media ("aaaaaaaaaaa", "song", "Synthetic song").id;
        r.catalog.like (media, "music");
    });
    var request = new Json.Object ();
    request.set_int_member ("version", 1); request.set_int_member ("cursor", 100000);
    request.set_int_member ("ack", 0); request.set_boolean_member ("share_history", true);
    request.set_boolean_member ("share_resume", true); request.set_array_member ("changes", phone.ops ());
    Json.Object? reply = null;
    host.run ((r) => { reply = r.sync.exchange (request, phone.r.sync.status ().get_string_member ("actor")); });
    assert (reply.get_boolean_member ("reset"));
    assert (reply.get_array_member ("ack").get_length () == 2);
    int64 count = host.r.database.scalar ("SELECT count(*) FROM sync_ops");
    host.run ((r) => { reply = r.sync.exchange (request, phone.r.sync.status ().get_string_member ("actor")); });
    assert (host.r.database.scalar ("SELECT count(*) FROM sync_ops") == count);
    assert (host.r.catalog.likes ("music").length == 1);
    request.set_string_member ("epoch", "old-epoch"); request.set_int_member ("cursor", 0);
    host.run ((r) => { reply = r.sync.exchange (request); });
    assert (reply.get_boolean_member ("reset"));
    request.set_string_member ("group_id", "another-group");
    try { host.run ((r) => { r.sync.exchange (request); }); assert_not_reached (); }
    catch (SyncError.GROUP expected) {}
    host.cleanup (); phone.cleanup ();
}

private void test_activity_privacy () throws Error {
    var a = new SyncFixture (); var b = new SyncFixture ();
    string am = "", bm = "";
    a.run ((r) => {
        am = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture", 300).id;
        r.activity.record_play (am, "video"); r.activity.save_position (am, "video", 80, false, true);
    });
    b.receive (a.ops ()); bm = b.r.catalog.find_media ("aaaaaaaaaaa").id;
    // Remote state only touches saved library state: the app's live player is not
    // reachable from SyncRepository, and device-local queues remain unchanged.
    a.run ((r) => { r.activity.edit_watch_state (am, "video", "reset"); });
    b.run ((r) => { r.activity.save_position (bm, "video", 100, false, true); });
    a.receive (b.ops ()); b.receive (a.ops ());
    assert (a.r.activity.position (am, "video") == null);
    b.run ((r) => { r.activity.record_play (bm, "video"); r.activity.save_position (bm, "video", 50, false, true); });
    a.receive (b.ops ()); assert (a.r.activity.position (am, "video").seconds == 50);
    b.run ((r) => {
        r.state.set_setting ("history_paused", "true");
        int64 journal = r.database.scalar ("SELECT count(*) FROM sync_ops");
        int64 sequence = r.database.scalar ("SELECT sum(sequence) FROM sync_sessions");
        assert (!r.activity.record_play (bm, "video"));
        assert (!r.activity.record_play (bm, "music"));
        assert (!r.activity.save_position (bm, "video", 150, true, true));
        assert (!r.activity.save_position (bm, "music", 60, false, true));
        assert (r.database.scalar ("SELECT count(*) FROM sync_ops") == journal);
        assert (r.database.scalar ("SELECT sum(sequence) FROM sync_sessions") == sequence);
        assert (r.database.scalar ("SELECT count(*) FROM sync_sessions WHERE mode='music'") == 0);
    });
    assert (b.r.activity.history ("video")[0].plays == 2);
    assert (b.r.activity.position (bm, "video").seconds == 50 && b.r.activity.position (bm, "music") == null);
    a.receive (b.ops ());
    assert (a.r.activity.position (am, "video").seconds == 50 && a.r.activity.history ("video")[0].plays == 2);
    b.run ((r) => { r.activity.clear_history (); });
    a.receive (b.ops ()); assert (a.r.activity.history ("video").length == 0);
    a.cleanup (); b.cleanup ();
}

private void test_device_capacity () throws Error {
    var host = new SyncFixture ();
    string retired = string.nfill (32, 'f');
    host.run ((r) => {
        r.host.register_device (retired, "Retired fixture", Checksum.compute_for_string (ChecksumType.SHA256, "retired"));
        r.host.revoke_device (retired);
        for (int i = 0; i < 32; i++)
            r.host.register_device ("%032x".printf (i), "Synthetic device", Checksum.compute_for_string (ChecksumType.SHA256, i.to_string ()));
    });
    bool full = false;
    try { host.run ((r) => { r.host.register_device (retired, "Returning fixture", Checksum.compute_for_string (ChecksumType.SHA256, "returning")); }); }
    catch (StorageError.INVALID expected) { full = true; }
    assert (full);
    assert (host.r.database.scalar ("SELECT count(*) FROM sync_devices WHERE revoked=0") == 32);
    // An already active device can still recover an interrupted pairing at capacity.
    string active = "%032x".printf (0);
    string replacement = Checksum.compute_for_string (ChecksumType.SHA256, "replacement");
    host.run ((r) => { r.host.register_device (active, "Recovered fixture", replacement); });
    assert (host.r.host.authenticate (replacement) == active);
    host.run ((r) => { r.host.revoke_device (active); r.host.register_device (retired, "Returning fixture", Checksum.compute_for_string (ChecksumType.SHA256, "returning")); });
    assert (host.r.database.scalar ("SELECT count(*) FROM sync_devices WHERE revoked=0") == 32);
    host.cleanup ();
}

private void test_restored_acknowledgements () throws Error {
    var host = new SyncFixture ();
    string device = string.nfill (32, 'a');
    host.run ((r) => {
        r.sync.set_enabled (true, false, false);
        r.host.register_device (device, "Synthetic Android", Checksum.compute_for_string (ChecksumType.SHA256, "fixture"));
        r.playlists.create ("Restored library", "video");
    });
    var request = new Json.Object (); request.set_int_member ("version", 1);
    request.set_array_member ("changes", new Json.Array ());
    // Android still remembers the larger journal from before the host restore.
    request.set_string_member ("epoch", "previous-epoch");
    request.set_int_member ("cursor", 100000); request.set_int_member ("ack", 100000);
    Json.Object? reply = null;
    host.run ((r) => { reply = r.sync.exchange (request, device); });
    assert (reply.get_boolean_member ("reset"));
    assert (host.r.host.pending () == 1);
    request.set_string_member ("epoch", reply.get_string_member ("epoch"));
    request.set_int_member ("cursor", reply.get_int_member ("cursor"));
    request.set_int_member ("ack", reply.get_int_member ("cursor"));
    host.run ((r) => { reply = r.sync.exchange (request, device); });
    assert (host.r.host.pending () == 0);
    // An out-of-range ack without an epoch change must not hide future edits either.
    request.set_int_member ("ack", 100000);
    host.run ((r) => { r.sync.exchange (request, device); });
    request.set_int_member ("ack", request.get_int_member ("cursor"));
    host.run ((r) => { r.playlists.create ("New edit after recovery", "video"); });
    assert (host.r.host.pending () == 1);
    host.run ((r) => { reply = r.sync.exchange (request, device); });
    assert (host.r.host.pending () == 1); // Sending a response is not a durable client acknowledgement.
    request.set_int_member ("cursor", reply.get_int_member ("cursor"));
    request.set_int_member ("ack", reply.get_int_member ("cursor"));
    host.run ((r) => { r.sync.exchange (request, device); });
    assert (host.r.host.pending () == 0);
    host.cleanup ();
}

private void test_recovered_actor_counter () throws Error {
    var host = new SyncFixture (); var phone = new SyncFixture ();
    string media = "";
    host.run ((r) => { media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Before backup").id; });
    string actor = host.r.sync.status ().get_string_member ("actor");
    var backup = File.new_for_path (host.path + ".backup");
    host.r = null;
    File.new_for_path (host.path).copy (backup, FileCopyFlags.NONE);
    host.r = new Repositories (host.path);
    host.run ((r) => { r.catalog.like (media, "video"); r.activity.record_play (media, "video"); });
    var checkpoint = host.r.host.head ();
    phone.receive (host.ops ());
    phone.run ((r) => { r.playlists.create ("Peer knows the lost counters", "video"); });
    var retained = phone.ops (); var relayed = new Json.Array ();
    foreach (var element in retained.get_elements ()) {
        var op = element.get_object ();
        if (op.get_string_member ("actor") != actor) relayed.add_object_element (op);
    }
    foreach (bool context_only in new bool[] {false, true}) {
        host.r = null; backup.copy (File.new_for_path (host.path), FileCopyFlags.OVERWRITE);
        host.r = new Repositories (host.path);
        host.run ((r) => { r.host.verify_checkpoint (checkpoint); });
        // A peer can first return our missing operations or only their causal context.
        host.receive (context_only ? relayed : retained);
        int64 observed = host.r.database.scalar ("SELECT counter FROM sync_seen WHERE actor=?", {actor});
        host.run ((r) => { r.catalog.save_media ("ccccccccccc", "video", "Local edit after recovery"); });
        assert (host.r.database.scalar ("SELECT counter FROM sync_meta") > observed);
        host.receive (retained);
        host.run ((r) => { r.catalog.save_media ("ddddddddddd", "video", "Local edit after full catch-up"); });
        assert (host.r.catalog.likes ("video").length == 1);
        assert (host.r.activity.history ("video")[0].plays == 1);
    }
    // Opening an already recovered library also repairs an older app's stale counter.
    host.run ((r) => { r.database.exec ("UPDATE sync_meta SET counter=0"); });
    host.r = null; host.r = new Repositories (host.path);
    host.run ((r) => { r.catalog.save_media ("eeeeeeeeeee", "video", "Local edit after reopening"); });
    backup.delete ();
    host.cleanup (); phone.cleanup ();
}

private void test_shared_fixture () throws Error {
    var fixture = new SyncFixture ();
    var parser = new Json.Parser (); parser.load_from_file (fixture_path);
    var root = parser.get_root ().get_object ();
    fixture.receive (root.get_array_member ("changes")); fixture.receive (root.get_array_member ("changes"));
    var expected = root.get_object_member ("expected");
    assert (fixture.r.activity.history ("video")[0].plays == expected.get_int_member ("plays"));
    string media = fixture.r.catalog.find_media ("aaaaaaaaaaa").id;
    assert (fixture.r.activity.position (media, "video").seconds == expected.get_int_member ("seconds"));
    fixture.cleanup ();
}

private void test_schema_upgrade_drift () throws Error {
    var old = new SyncFixture (); var fresh = new SyncFixture ();
    old.r = null; FileUtils.unlink (old.path);
    { var legacy = new Database (old.path, 1); }
    old.r = new Repositories (old.path);
    var a = old.r.database.prepare ("SELECT name,sql FROM sqlite_master WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY name");
    var b = fresh.r.database.prepare ("SELECT name,sql FROM sqlite_master WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY name");
    var spaces = new Regex ("\\s+");
    while (old.r.database.next (a)) {
        assert (fresh.r.database.next (b));
        assert (a.column_text (0) == b.column_text (0));
        string left = spaces.replace (a.column_text (1), -1, 0, "");
        string right = spaces.replace (b.column_text (1), -1, 0, "");
        assert (left == right);
    }
    assert (!fresh.r.database.next (b)); a = null; b = null;
    old.cleanup (); fresh.cleanup ();
}

private Json.Object copy_op (Json.Object source) throws Error {
    var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (source);
    var parser = new Json.Parser (); parser.load_from_data (Json.to_string (node, false));
    return parser.get_root ().get_object ();
}

private Json.Object find_op (Json.Array changes, string entity) {
    for (uint i = 0; i < changes.get_length (); i++)
        if (changes.get_object_element (i).get_string_member ("entity") == entity) return changes.get_object_element (i);
    assert_not_reached ();
}

private void reject_op (SyncFixture target, Json.Object op) throws Error {
    var changes = new Json.Array (); changes.add_object_element (op);
    int64 before = target.r.database.scalar ("SELECT count(*) FROM sync_ops");
    try { target.receive (changes); assert_not_reached (); } catch (SyncError.INVALID expected) {}
    assert (target.r.database.scalar ("SELECT count(*) FROM sync_ops") == before);
}

private void seed_identities (Repositories r, string service, string creator, string upstream, string collection) throws Error {
    string media = r.catalog.save_media (service, "video", "Synthetic media", 300).id;
    string channel = r.catalog.save_creator (creator, "channel", "Synthetic channel").id;
    r.catalog.link_creator (media, channel); r.catalog.follow (channel); r.catalog.like (media, "video");
    r.activity.dismiss_media (media, "video");
    string playlist = r.playlists.create ("Synthetic upstream", "video", upstream).id;
    r.playlists.apply_snapshot (playlist, new MirrorSnapshot ("Synthetic upstream", {new Entry (media)}, true));
    r.activity.record_collection (collection, "album", "Synthetic album", "music");
}

private void test_identity_integrity () throws Error {
    var source = new SyncFixture (); var target = new SyncFixture ();
    source.run ((r) => { seed_identities (r, "aaaaaaaaaaa", "UCsource", "PLsource", "MPREsource"); });
    target.run ((r) => { seed_identities (r, "bbbbbbbbbbb", "UCtarget", "PLtarget", "MPREtarget"); });
    var source_ops = source.ops (); var target_ops = target.ops ();
    var malformed = copy_op (find_op (source_ops, "media"));
    malformed.set_string_member ("key", "youtube:bbbbbbbbbbb"); reject_op (target, malformed);
    // Every ON CONFLICT(id) projection must prevent reassignment, including
    // relationships and recency rows whose local IDs have no external meaning.
    foreach (string entity in new string[] {"media", "creators", "media_creators", "follows", "likes", "feedback", "playlists", "playlist_entries", "recent_collections"}) {
        var collision = copy_op (find_op (source_ops, entity));
        collision.get_object_member ("data").set_string_member ("id", find_op (target_ops, entity).get_object_member ("data").get_string_member ("id"));
        reject_op (target, collision);
    }
    assert (target.r.catalog.find_media ("bbbbbbbbbbb") != null);
    assert (target.r.catalog.find_media ("aaaaaaaaaaa") == null);
    // A new UUID for a natural record already present locally remains a valid
    // alias, and the receiver preserves its existing physical primary key.
    string physical = target.r.catalog.find_media ("bbbbbbbbbbb").id;
    var alias = copy_op (find_op (source_ops, "media"));
    alias.set_string_member ("key", "youtube:bbbbbbbbbbb"); alias.get_object_member ("data").set_string_member ("service_id", "bbbbbbbbbbb");
    var alias_batch = new Json.Array (); alias_batch.add_object_element (alias); target.receive (alias_batch);
    assert (target.r.catalog.find_media ("bbbbbbbbbbb").id == physical);
    // An otherwise new batch cannot claim one UUID for two natural records.
    var first = copy_op (find_op (source_ops, "media"));
    var second = copy_op (first); second.set_string_member ("id", Uuid.string_random ().replace ("-", ""));
    second.set_int_member ("counter", second.get_int_member ("counter") + 100);
    second.set_string_member ("key", "youtube:ccccccccccc"); second.get_object_member ("data").set_string_member ("service_id", "ccccccccccc");
    var batch = new Json.Array (); batch.add_object_element (first); batch.add_object_element (second);
    var empty = new SyncFixture ();
    try { empty.receive (batch); assert_not_reached (); } catch (SyncError.INVALID expected) {}
    assert (empty.r.database.scalar ("SELECT count(*) FROM media") == 0);
    empty.cleanup (); source.cleanup (); target.cleanup ();
}

private void test_orphan_collection_upgrade () throws Error {
    var fixture = new SyncFixture (); fixture.r = null; FileUtils.unlink (fixture.path);
    {
        var old = new Database (fixture.path, 8);
        old.exec ("INSERT INTO recent_collections(id,identity,kind,mode,is_local,title,byline,played_at,created_at,modified_at) VALUES('old-recent','deleted-local-playlist','playlist','music',1,'Hidden old playlist','',1,1,1)");
    }
    fixture.r = new Repositories (fixture.path);
    assert (fixture.r.database.scalar ("PRAGMA user_version") == Database.VERSION);
    assert (fixture.r.database.scalar ("SELECT count(*) FROM recent_collections WHERE id='old-recent'") == 1);
    assert (fixture.r.database.scalar ("SELECT count(*) FROM sync_state WHERE entity='recent_collections'") == 0);
    assert (fixture.r.activity.recent_collections ("music").length == 0);
    fixture.cleanup ();
}

private void test_sync_completion_upgrade () throws Error {
    var fixture = new SyncFixture (); fixture.r = null; FileUtils.unlink (fixture.path);
    string actor = string.nfill (32, 'a');
    string token_hash = Checksum.compute_for_string (ChecksumType.SHA256, "synthetic credential");
    {
        var old = new Database (fixture.path, 20);
        old.write ("INSERT INTO sync_devices(device_id,name,token_hash,last_sync) VALUES(?,?,?,123)",
            {actor, "Synthetic Android", token_hash});
    }
    fixture.r = new Repositories (fixture.path);
    var devices = fixture.r.host.devices ();
    var device = devices.get_object_element (0);
    assert (device.get_int_member ("last_connected") == 123);
    assert (device.get_int_member ("last_completed_sync") == 0);
    assert (fixture.r.host.authenticate (token_hash) == actor);
    fixture.cleanup ();
}

private delegate void SyncTest () throws Error;
private void test_deferred_browsing_catalog () throws Error {
    var source = new SyncFixture (); var target = new SyncFixture ();
    string later_liked = "", private_play = "";
    source.run ((r) => {
        r.database.exec ("INSERT INTO temp.browsing_catalog_context VALUES (1)");
        var shed = r.catalog.save_media ("aaaaaaaaaaa", "video", "Discarded cache fixture");
        var shed_creator = r.catalog.save_creator ("UCdiscarded", "channel", "Discarded credit fixture");
        r.catalog.link_creator (shed.id, shed_creator.id);
        later_liked = r.catalog.save_media ("bbbbbbbbbbb", "video", "Retained cache fixture").id;
        var creator = r.catalog.save_creator ("UCretained", "channel", "Retained credit fixture");
        r.catalog.link_creator (later_liked, creator.id);
        r.catalog.save_media ("bbbbbbbbbbb", "video", "Updated cache fixture");
        private_play = r.catalog.save_media ("ccccccccccc", "video", "Private activity fixture", 120).id;
        foreach (string id in new string[] {shed.id, later_liked, private_play})
            r.state.cache ("home.video." + id, id, get_real_time () + 3600000000L);
        r.database.exec ("DELETE FROM temp.browsing_catalog_context");
        assert (r.database.scalar ("SELECT count(*) FROM sync_ops") == 0);
        assert (r.database.scalar ("SELECT count(*) FROM sync_state") == 0);
    });
    var public_item = source.r.catalog.save_media ("ddddddddddd", "video", "Known shared fixture");
    source.r.catalog.like (public_item.id, "video");
    int64 cursor;
    target.receive (source.r.sync.changes (0, false, false, false, out cursor));
    source.r = null; source.r = new Repositories (source.path);
    source.run ((r) => {
        r.catalog.like (later_liked, "video");
        r.activity.record_play (private_play, "video");
        r.state.clear_cache ();
        assert (r.catalog.find_media ("aaaaaaaaaaa") == null);
        assert (r.catalog.find_media ("bbbbbbbbbbb") != null);
        assert (r.database.scalar ("SELECT count(*) FROM sync_ops WHERE entity='media'") == 1);
        r.sync.prepare_shared_metadata (false, false);
        assert (r.sync.pending_browsing_catalog () == 3);
    });
    var promoted = source.r.sync.changes (cursor, false, false, false, out cursor);
    target.receive (promoted);
    var liked = target.r.catalog.find_media ("bbbbbbbbbbb");
    assert (liked != null && liked.title == "Updated cache fixture" && target.r.catalog.is_liked (liked.id, "video"));
    assert (target.r.catalog.creators_for_media (liked.id).length == 1);
    assert (target.r.catalog.find_media ("aaaaaaaaaaa") == null && target.r.catalog.find_media ("ccccccccccc") == null);
    source.run ((r) => {
        assert (r.database.scalar ("SELECT count(*) FROM sync_ops WHERE entity='media'") == 2);
        assert (r.database.scalar ("SELECT count(*) FROM sync_ops WHERE record_key LIKE '%UCdiscarded%'") == 0);
        r.sync.prepare_shared_metadata (false, false);
        assert (r.sync.pending_browsing_catalog () == 0);
    });
    target.receive (source.r.sync.changes (0, true, false));
    assert (target.r.catalog.find_media ("ccccccccccc") != null && target.r.activity.history ("video").length == 1);
    source.cleanup (); target.cleanup ();
}

private void test_metadata_privacy () throws Error {
    var source = new SyncFixture (); var target = new SyncFixture ();
    string cached = "";
    source.run ((r) => {
        cached = r.catalog.save_media ("aaaaaaaaaaa", "video", "Cached private fixture").id;
        var creator = r.catalog.save_creator ("UCprivate", "channel", "Private fixture credit");
        r.catalog.link_creator (cached, creator.id);
        r.state.cache ("home.video.aaaaaaaaaaa", cached, get_real_time () + 3600000000L);
        r.state.clear_cache ();
        // Keep a separate cached row for a later explicit Like action.
        cached = r.catalog.save_media ("aaaaaaaaaaa", "video", "Cached private fixture").id;
        creator = r.catalog.save_creator ("UCprivate", "channel", "Private fixture credit");
        r.catalog.link_creator (cached, creator.id);
        r.state.cache ("home.video.aaaaaaaaaaa", cached, get_real_time () + 3600000000L);
        var watched = r.catalog.save_media ("bbbbbbbbbbb", "video", "History private fixture");
        r.activity.record_play (watched.id, "video"); r.activity.save_position (watched.id, "video", 20, false, true);
        var public_media = r.catalog.save_media ("ccccccccccc", "song", "Liked public fixture");
        r.catalog.like (public_media.id, "music");
    });
    int64 cursor;
    var first = source.r.sync.changes (0, false, false, false, out cursor);
    foreach (var node in first.get_elements ()) {
        var op = node.get_object ();
        assert (!op.get_string_member ("key").contains ("aaaaaaaaaaa") && !op.get_string_member ("key").contains ("bbbbbbbbbbb"));
        assert (!op.get_string_member ("key").contains ("UCprivate"));
    }
    target.receive (first);
    assert (target.r.catalog.find_media ("ccccccccccc") != null);
    assert (target.r.catalog.find_media ("aaaaaaaaaaa") == null);
    assert (target.r.catalog.find_media ("bbbbbbbbbbb") == null);
    // A previously withheld dependency must arrive even though its original
    // journal sequence is behind the receiver's durable cursor.
    source.run ((r) => { r.catalog.like (cached, "video"); });
    for (int batch = 0; batch < 20; batch++) {
        int64 next = cursor;
        Json.Array? changes = null;
        source.run ((r) => { changes = r.sync.changes (cursor, false, false, false, out next); });
        assert (changes.get_length () <= SyncRepository.BATCH_LIMIT);
        target.receive (changes);
        if (next == cursor) break;
        cursor = next;
    }
    var promoted = target.r.catalog.find_media ("aaaaaaaaaaa");
    assert (promoted != null && target.r.catalog.is_liked (promoted.id, "video"));
    assert (target.r.catalog.creators_for_media (promoted.id).length == 1);
    assert (target.r.catalog.find_media ("bbbbbbbbbbb") == null);
    // The independently permitted activity categories also authorize their
    // required catalog payloads, while never including browsing-only metadata.
    var history = source.r.sync.changes (0, true, false);
    assert (find_op (history, "plays") != null);
    var history_peer = new SyncFixture (); history_peer.receive (history);
    var watched = history_peer.r.catalog.find_media ("bbbbbbbbbbb"); assert (watched != null);
    assert (history_peer.r.activity.history ("video").length == 1);
    assert (history_peer.r.activity.position (watched.id, "video") == null);
    var progress = source.r.sync.changes (0, false, true);
    assert (find_op (progress, "positions") != null);
    var progress_peer = new SyncFixture (); progress_peer.receive (progress);
    watched = progress_peer.r.catalog.find_media ("bbbbbbbbbbb"); assert (watched != null);
    assert (progress_peer.r.activity.position (watched.id, "video").seconds == 20);
    assert (progress_peer.r.activity.history ("video").length == 0);
    source.cleanup (); target.cleanup (); history_peer.cleanup (); progress_peer.cleanup ();
}

private void test_private_metadata_paging () throws Error {
    var source = new SyncFixture (); var target = new SyncFixture ();
    source.run ((r) => {
        for (int i = 0; i < 140; i++) r.catalog.save_media ("%011d".printf (i), "video", "Private queue/cache metadata");
        r.catalog.like (r.catalog.save_media ("aaaaaaaaaaa", "video", "Public fixture after private rows").id, "video");
    });
    int64 cursor;
    var hidden = source.r.sync.changes (0, false, false, false, out cursor);
    assert (hidden.get_length () == 2 && cursor == source.r.database.scalar ("SELECT MAX(seq) FROM sync_ops"));
    target.receive (hidden);
    assert (source.r.sync.changes (cursor, false, false).get_length () == 0);
    assert (target.r.catalog.find_media ("aaaaaaaaaaa") != null);
    // Upload drains restart at unacknowledged rows. Withheld metadata must be
    // excluded before LIMIT so it cannot permanently starve later public edits.
    var upload = source.r.sync.changes (0, false, false, true);
    assert (upload.get_length () == 2);
    assert (find_op (upload, "media").get_string_member ("key") == "youtube:aaaaaaaaaaa");
    source.cleanup (); target.cleanup ();
}

private void test_noisy_backlog_transfers_current_state () throws Error {
    var host = new SyncFixture (); var phone = new SyncFixture ();
    string device = string.nfill (32, 'a');
    string media = "";
    host.run ((r) => {
        r.sync.set_enabled (true, true, true);
        r.host.register_device (device, "Synthetic Android", Checksum.compute_for_string (ChecksumType.SHA256, "fixture"));
        media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Initial title", 120).id;
        var creator = r.catalog.save_creator ("UCfixture", "channel", "Fixture creator");
        r.catalog.link_creator (media, creator.id); r.catalog.like (media, "video");
        r.activity.record_play (media, "video"); r.activity.record_play (media, "video");
        for (int i = 0; i < 1000; i++) {
            r.catalog.save_media ("aaaaaaaaaaa", "video", "Refreshed title %d".printf (i), 120);
            // Reproduce bookkeeping-only revisions from an older application.
            r.database.write ("UPDATE creators SET revision=revision+1,modified_at=modified_at+1 WHERE id=?", {creator.id});
            r.activity.save_position (media, "video", i % 100, false, true);
        }
        r.activity.save_position (media, "video", 12, false, true); // A backward seek is the latest value.
    });
    int64 retained = host.r.database.scalar ("SELECT count(*) FROM sync_ops");
    assert (retained > 3000);
    int64 pending = host.r.host.pending ();
    assert (pending < 12);
    Test.message ("Noisy backlog: %lld retained operations, %lld transfers", retained, pending);
    var request = new Json.Object (); request.set_int_member ("version", 1);
    request.set_boolean_member ("share_history", true); request.set_boolean_member ("share_resume", true);
    request.set_array_member ("changes", new Json.Array ());
    Json.Object? response = null;
    host.run ((r) => { response = r.sync.exchange (request, device); });
    assert (!response.get_boolean_member ("more"));
    assert (response.get_array_member ("changes").get_length () == pending);
    phone.receive (response.get_array_member ("changes"));
    assert (phone.r.catalog.find_media ("aaaaaaaaaaa").title == "Refreshed title 999");
    assert (phone.r.activity.history ("video")[0].plays == 2);
    assert (phone.r.activity.position (phone.r.catalog.find_media ("aaaaaaaaaaa").id, "video").seconds == 12);
    request.set_int_member ("cursor", response.get_int_member ("cursor"));
    request.set_int_member ("ack", response.get_int_member ("cursor"));
    for (int i = 0; i < 5; i++) {
        host.run ((r) => { response = r.sync.exchange (request, device); });
        assert (response.get_array_member ("changes").get_length () == 0 && !response.get_boolean_member ("more"));
        assert (host.r.host.pending () == 0);
    }
    assert (host.r.database.scalar ("SELECT count(*) FROM sync_ops") == retained);
    host.cleanup (); phone.cleanup ();
}

private void test_sparse_metadata_and_late_sharing () throws Error {
    var source = new SyncFixture (); var fresh = new SyncFixture (); var returning = new SyncFixture ();
    string artwork = "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg";
    string avatar = "https://yt3.ggpht.com/fixture-avatar=s160";
    string media = "";
    source.run ((r) => {
        media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Old title", 120, false, artwork).id;
        var creator = r.catalog.save_creator ("UCfixture", "channel", "Creator", avatar);
        r.catalog.link_creator (media, creator.id);
        r.database.write ("UPDATE media SET title='Current title',artwork_uri=NULL,revision=revision+1,modified_at=modified_at+1 WHERE id=?", {media});
        r.database.write ("UPDATE creators SET artwork_uri=NULL,revision=revision+1,modified_at=modified_at+1 WHERE id=?", {creator.id});
    });
    // A peer has already passed all of this item's private cache metadata.
    int64 cursor;
    assert (source.r.sync.changes (0, false, false, false, out cursor).get_length () == 0);
    source.run ((r) => { r.catalog.like (media, "video"); });
    fresh.receive (source.r.sync.changes (0, false, false));
    var initial = fresh.r.catalog.find_media ("aaaaaaaaaaa");
    assert (initial.title == "Current title" && initial.artwork_uri == artwork);
    assert (fresh.r.catalog.creators_for_media (initial.id)[0].artwork_uri == avatar);
    Json.Array? changes = null;
    source.run ((r) => { changes = r.sync.changes (cursor, false, false); });
    returning.receive (changes);
    var received = returning.r.catalog.find_media ("aaaaaaaaaaa");
    assert (received != null && received.title == "Current title" && received.artwork_uri == artwork);
    assert (returning.r.catalog.creators_for_media (received.id)[0].artwork_uri == avatar);
    source.cleanup (); fresh.cleanup (); returning.cleanup ();
}

private void test_filtered_backlog_byte_limit () throws Error {
    var host = new SyncFixture (); var phone = new SyncFixture ();
    host.run ((r) => {
        r.sync.set_enabled (true, false, false);
        for (int i = 0; i < 80; i++) {
            var media = r.catalog.save_media ("%011d".printf (i), "video", string.nfill (4000, 't'), 120,
                false, null, null, null, 0, string.nfill (4000, 'c'), "video");
            r.catalog.like (media.id, "video");
        }
        for (int i = 80; i < 250; i++) r.catalog.save_media ("%011d".printf (i), "video", "Unshared cache tail");
    });
    int64 cursor = 0;
    bool complete = false;
    for (int batch = 0; batch < 10; batch++) {
        int64 next;
        var changes = host.r.sync.changes (cursor, false, false, false, out next);
        assert (changes.get_length () <= SyncRepository.BATCH_LIMIT && next > cursor);
        if (batch == 0) assert (changes.get_length () < SyncRepository.BATCH_LIMIT && next < host.r.database.scalar ("SELECT MAX(seq) FROM sync_ops"));
        phone.receive (changes);
        cursor = next;
        if (cursor == host.r.database.scalar ("SELECT MAX(seq) FROM sync_ops")) { complete = true; break; }
    }
    assert (complete && phone.r.catalog.likes ("video").length == 80);
    assert (phone.r.database.scalar ("SELECT count(*) FROM media") == 80);
    host.cleanup (); phone.cleanup ();
}

private void check (SyncTest test) { try { test (); } catch (Error e) { stderr.printf ("Synthetic sync test failed: %s\n", e.message); assert_not_reached (); } }

int main (string[] args) {
    Test.init (ref args); fixture_path = args[1];
    Test.add_func ("/sync/noisy-backlog-transfers-current-state", () => { check (test_noisy_backlog_transfers_current_state); });
    Test.add_func ("/sync/sparse-metadata-and-late-sharing", () => { check (test_sparse_metadata_and_late_sharing); });
    Test.add_func ("/sync/filtered-backlog-byte-limit", () => { check (test_filtered_backlog_byte_limit); });
    Test.add_func ("/sync/progress-does-not-republish-metadata", () => { check (test_progress_does_not_republish_metadata); });
    Test.add_func ("/sync/epoch-invalidates-pending-cursors", () => { check (test_epoch_invalidates_pending_cursors); });
    Test.add_func ("/sync/batched-retry-and-device-acknowledgements", () => { check (test_batched_retry_and_device_acknowledgements); });
    Test.add_func ("/sync/playlist-undo", () => { check (test_playlist_undo_sync); });
    Test.add_func ("/sync/catalog-refresh-churn", () => { check (test_catalog_refresh_churn); });
    Test.add_func ("/sync/catalog-publication-updates", () => { check (test_catalog_publication_updates); });
    Test.add_func ("/sync/deferred-browsing-catalog", () => { check (test_deferred_browsing_catalog); });
    Test.add_func ("/sync/catalog-privacy-and-late-dependencies", () => { check (test_metadata_privacy); });
    Test.add_func ("/sync/private-metadata-bounded-paging", () => { check (test_private_metadata_paging); });
    Test.add_func ("/sync/initial-natural-key-merge", () => { check (test_merge); });
    Test.add_func ("/sync/atomic-invalid-protocol", () => { check (test_atomic_protocol); });
    Test.add_func ("/sync/exchange-cursor-recovery", () => { check (test_exchange_recovery); });
    Test.add_func ("/sync/activity-resets-and-privacy", () => { check (test_activity_privacy); });
    Test.add_func ("/sync/device-capacity", () => { check (test_device_capacity); });
    Test.add_func ("/sync/restored-acknowledgements", () => { check (test_restored_acknowledgements); });
    Test.add_func ("/sync/recovered-actor-counter", () => { check (test_recovered_actor_counter); });
    Test.add_func ("/sync/shared-cross-platform-fixture", () => { check (test_shared_fixture); });
    Test.add_func ("/sync/historical-migration-schema-drift", () => { check (test_schema_upgrade_drift); });
    Test.add_func ("/sync/immutable-identities-and-collision-rollback", () => { check (test_identity_integrity); });
    Test.add_func ("/sync/schema8-hidden-orphan-recency-upgrade", () => { check (test_orphan_collection_upgrade); });
    Test.add_func ("/sync/schema20-sync-completion-upgrade", () => { check (test_sync_completion_upgrade); });
    return Test.run ();
}
