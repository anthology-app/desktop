using Anthology.Storage;

private class BackupFixture : Object {
    public string directory;
    public Library library;
    public BackupFixture () throws Error {
        directory = DirUtils.make_tmp ("anthology-backup-test-XXXXXX");
        var loop = new MainLoop (); Error? failure = null;
        Library.open.begin (Path.build_filename (directory, "library.sqlite3"), null, (source, result) => {
            try { library = Library.open.end (result); } catch (Error e) { failure = e; }
            loop.quit ();
        }); loop.run (); if (failure != null) throw failure;
    }
    public void run (owned LibraryOperation operation, Cancellable? cancel = null) throws Error {
        var loop = new MainLoop (); Error? failure = null;
        library.run.begin ((owned) operation, cancel, (source, result) => {
            try { library.run.end (result); } catch (Error e) { failure = e; }
            loop.quit ();
        }); loop.run (); if (failure != null) throw failure;
    }
    public string export_data (bool history = false) throws Error {
        string data = ""; run ((r) => { data = r.backup.export_data (history); }); return data;
    }
    public void restore (string data) throws Error { run ((r) => { r.backup.restore_data (data); }); }
    public void cleanup () throws Error {
        var loop = new MainLoop (); Error? failure = null;
        library.close.begin ((source, result) => {
            try { library.close.end (result); } catch (Error e) { failure = e; }
            loop.quit ();
        }); loop.run (); if (failure != null) throw failure;
        foreach (string name in new string[] {"library.sqlite3", "library.sqlite3-wal", "library.sqlite3-shm"})
            FileUtils.unlink (Path.build_filename (directory, name));
        assert (DirUtils.remove (directory) == 0);
    }
}

private void seed (BackupFixture fixture) throws Error {
    fixture.run ((r) => {
        var song = r.catalog.save_media ("aaaaaaaaaaa", "song", "Été fixture", 181, false,
            "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg", null, null, 0, "Music credit", "music");
        r.catalog.save_media (song.service_id, "video", song.title, song.duration, false, null, null, null, 0, "Video credit", "video");
        var artist = r.catalog.save_creator ("UCfixture", "artist", "Fixture artist", "https://yt3.ggpht.com/fixture");
        r.catalog.follow (artist.id); r.catalog.link_creator (song.id, artist.id); r.catalog.like (song.id, "music");
        var local = r.playlists.create ("Fixture local", "music");
        r.playlists.append (local.id, song.id); r.playlists.append (local.id, song.id);
        var mirror = r.playlists.create ("Fixture mirror", "video", "PLfixture");
        Entry[] entries = {new Entry (song.id, "song-entry"), new Entry (null, "missing-entry", true, "Unavailable fixture")};
        r.playlists.apply_snapshot (mirror.id, new MirrorSnapshot ("Fixture mirror", entries, true));
        r.state.set_setting ("music_preload", "3"); r.state.set_setting ("hardware_decoding", "false");
        r.state.set_setting ("music_normalization", "true");
        r.state.set_setting ("download_video_directory", "/private/fixture-download-directory");
        r.state.set_setting ("subtitle_enabled", "true"); r.state.set_setting ("subtitle_language", "fr-CA");
        r.state.set_setting ("window_width", "960"); r.state.set_setting ("window_height", "640");
        r.state.set_setting ("window_maximized", "true");
        r.activity.record_play (song.id, "music"); r.activity.record_play (song.id, "music");
        r.activity.save_position (song.id, "music", 37, false, true);
        r.activity.record_collection ("MPREfixture", "album", "Played album", "music", "Fixture artist",
            "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg");
        r.activity.record_collection (local.id, "playlist", local.title, "music", "", null, true);
        r.activity.record_collection ("PLfixture", "playlist", "Played video playlist", "video");
        var history_only = r.catalog.save_media ("bbbbbbbbbbb", "video", "History-only fixture", 90);
        r.activity.record_play (history_only.id, "video");
        // Neither transient metadata nor download paths belong in the archive.
        var cached = r.catalog.save_media ("ccccccccccc", "video", "Cache-only fixture");
        r.state.cache ("fixture-cache", cached.id, get_real_time () + 1000000000);
        r.state.set_setting ("playback_history_paused", "false");
        r.state.set_setting ("search_history_paused", "true");
    });
}

private Json.Object parsed (string data) throws Error {
    var parser = new Json.Parser (); parser.load_from_data (data); return parser.get_root ().get_object ();
}
private string encoded (Json.Object object) {
    var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (object);
    var generator = new Json.Generator (); generator.set_root (node); return generator.to_data (null);
}

private void roundtrip () throws Error {
    var source = new BackupFixture (); var target = new BackupFixture (); seed (source);
    string data = source.export_data (true);
    int64 album_played_at = 0;
    source.run ((r) => {
        foreach (var collection in r.activity.recent_collections ("music"))
            if (collection.identity == "MPREfixture") album_played_at = collection.played_at;
    });
    assert (!data.contains ("private/fixture") && !data.contains ("Cache-only fixture"));
    assert (!data.contains ("window_width") && !data.contains ("window_maximized"));
    target.restore (data);
    target.run ((r) => {
        var song = r.catalog.find_media ("aaaaaaaaaaa"); assert (song != null);
        assert (song.title == "Été fixture" && song.music_byline == "Music credit" && song.video_byline == "Video credit");
        assert (song.music_kind == "song" && song.video_kind == "video");
        assert (r.catalog.follows ("artist").length == 1 && r.catalog.likes ("music").length == 1);
        assert (r.catalog.creators_for_media (song.id).length == 1);
        var local = r.playlists.list ("music")[0]; var entries = r.playlists.entries (local.id);
        assert (entries.length == 2 && entries[0].media_id == song.id && entries[1].media_id == song.id && entries[0].id != entries[1].id);
        var mirror = r.playlists.list ("video")[0]; assert (mirror.is_mirror && mirror.service_id == "PLfixture" && mirror.refresh_state == "ok");
        entries = r.playlists.entries (mirror.id);
        assert (entries.length == 2 && entries[0].upstream_id == "song-entry" && entries[1].unavailable && entries[1].media_id == null && entries[1].title == "Unavailable fixture");
        assert (r.state.setting ("music_preload") == "3" && r.state.setting ("hardware_decoding") == "false");
        assert (r.state.setting ("music_normalization") == "true");
        assert (!r.activity.history_paused () && r.search.history_paused ());
        assert (r.state.setting ("download_video_directory") != "/private/fixture-download-directory");
        assert (r.state.setting ("subtitle_enabled") == "true" && r.state.setting ("subtitle_language") == "fr-CA");
        assert (r.state.setting ("window_width") == "1240" && r.state.setting ("window_maximized") == "false");
        var history = r.activity.history ("music"); assert (history.length == 1 && history[0].plays == 2);
        var collections = r.activity.recent_collections ("music");
        assert (collections.length == 2 && collections[0].is_local && collections[0].identity == local.id);
        assert (collections[1].identity == "MPREfixture" && collections[1].played_at == album_played_at &&
            collections[1].byline == "Fixture artist" && collections[1].artwork_uri != null);
        assert (r.activity.recent_collections ("video")[0].identity == "PLfixture");
        assert (r.activity.resume_at (song.id, "music") == 37);
        // Restoring saved progress is a local mutation and must be queued with
        // its resume session in the same transaction for another device.
        assert (r.database.scalar ("SELECT count(*) FROM sync_ops WHERE entity='positions'") == 1);
        assert (r.database.scalar ("SELECT count(*) FROM sync_ops WHERE entity='sessions'") == 1);
        assert (r.catalog.find_media ("ccccccccccc") == null);
    });
    // Repeated restores do not duplicate occurrences or inflate plays. Locally
    // changed preferences, metadata, positions and playlists win the merge.
    target.run ((r) => {
        var song = r.catalog.find_media ("aaaaaaaaaaa");
        r.catalog.save_media (song.service_id, "song", "Newer local title", 181);
        r.state.set_setting ("music_preload", "5");
        r.state.set_setting ("music_normalization", "false");
        r.activity.save_position (song.id, "music", 61, false, true);
        r.activity.record_collection ("MPREfixture", "album", "More recently played album", "music");
        r.playlists.append (r.playlists.list ("music")[0].id, song.id);
    });
    target.restore (data); target.restore (data);
    target.run ((r) => {
        var song = r.catalog.find_media ("aaaaaaaaaaa");
        assert (song.title == "Newer local title" && r.state.setting ("music_preload") == "5");
        assert (r.state.setting ("music_normalization") == "false");
        assert (r.activity.resume_at (song.id, "music") == 61);
        var collections = r.activity.recent_collections ("music");
        assert (collections.length == 2 && collections[0].title == "More recently played album");
        assert (r.playlists.list ("music").length == 1 && r.playlists.entries (r.playlists.list ("music")[0].id).length == 3);
        assert (r.playlists.list ("video").length == 1 && r.activity.history ("music")[0].plays == 2);
    });
    source.cleanup (); target.cleanup ();
}

private void likes_keep_dates () throws Error {
    var source = new BackupFixture (); var target = new BackupFixture ();
    source.run ((r) => {
        var old = r.catalog.save_media ("aaaaaaaaaaa", "song", "Older favorite");
        var shared = r.catalog.save_media ("bbbbbbbbbbb", "song", "Shared favorite");
        r.catalog.insert_like (old.id, "music", 100);
        r.catalog.insert_like (shared.id, "music", 200);
    });
    target.run ((r) => {
        var newer = r.catalog.save_media ("ccccccccccc", "song", "Newer favorite");
        var shared = r.catalog.save_media ("bbbbbbbbbbb", "song", "Shared favorite");
        r.catalog.insert_like (shared.id, "music", 400);
        r.catalog.insert_like (newer.id, "music", 500);
    });
    string data = source.export_data ();
    target.restore (data); target.restore (data);
    target.run ((r) => {
        var liked = r.catalog.library_page ("music", "likes", "", "recent", 5, 0);
        assert (liked.length == 3 && liked[0].service_id == "ccccccccccc" &&
            liked[1].service_id == "bbbbbbbbbbb" && liked[2].service_id == "aaaaaaaaaaa");
        assert (r.database.scalar ("SELECT created_at FROM likes WHERE media_id=?", {liked[1].id}) == 400);
        assert (r.database.scalar ("SELECT created_at FROM likes WHERE media_id=?", {liked[2].id}) == 100);
    });
    var legacy = new BackupFixture (); var archive = parsed (data);
    foreach (var node in archive.get_array_member ("likes").get_elements ()) node.get_object ().remove_member ("created_at");
    legacy.restore (encoded (archive));
    legacy.run ((r) => { assert (r.catalog.likes ("music").length == 2); });
    source.cleanup (); target.cleanup (); legacy.cleanup ();
}

private void preserve_recent_ordering () throws Error {
    var source = new BackupFixture (); var target = new BackupFixture ();
    var legacy = new BackupFixture ();
    source.run ((r) => {
        r.playlists.create ("Older playlist", "video");
        var ongoing = r.catalog.save_media ("aaaaaaaaaaa", "video", "Older video", 120);
        r.activity.record_play (ongoing.id, "video");
        r.activity.save_position (ongoing.id, "video", 25, false, true);
        var completed = r.catalog.save_media ("ccccccccccc", "video", "Older watched video", 120);
        r.activity.edit_watch_state (completed.id, "video", "watched");
    });
    string data = source.export_data (true);
    foreach (var fixture in new BackupFixture[] {target, legacy}) fixture.run ((r) => {
        r.playlists.create ("Newer playlist", "video");
        var ongoing = r.catalog.save_media ("bbbbbbbbbbb", "video", "Newer video", 120);
        r.activity.record_play (ongoing.id, "video");
        r.activity.save_position (ongoing.id, "video", 30, false, true);
        var completed = r.catalog.save_media ("ddddddddddd", "video", "Newer watched video", 120);
        r.activity.edit_watch_state (completed.id, "video", "watched");
    });
    target.restore (data); target.restore (data);
    target.run ((r) => {
        var lists = r.playlists.page ("video");
        var ongoing = r.recommendations.continue_watching ();
        var completed = r.recommendations.watch_again ();
        assert (lists.length == 2 && lists[0].title == "Newer playlist");
        assert (ongoing.length == 2 && ongoing[0].service_id == "bbbbbbbbbbb");
        assert (completed.length == 2 && completed[0].service_id == "ddddddddddd");
    });
    var archive = parsed (data);
    foreach (var node in archive.get_array_member ("playlists").get_elements ()) node.get_object ().remove_member ("created_at");
    foreach (var node in archive.get_array_member ("positions").get_elements ()) {
        node.get_object ().remove_member ("created_at"); node.get_object ().remove_member ("modified_at");
    }
    legacy.restore (encoded (archive));
    legacy.run ((r) => {
        var ongoing = r.recommendations.continue_watching ();
        assert (r.playlists.page ("video").length == 2 && r.recommendations.watch_again ().length == 2);
        assert (ongoing.length == 2 && ongoing[0].service_id == "bbbbbbbbbbb");
    });
    source.cleanup (); target.cleanup (); legacy.cleanup ();
}

private void recent_mirror_remapping () throws Error {
    var source = new BackupFixture (); var target = new BackupFixture ();
    string source_id = "", target_id = "";
    source.run ((r) => {
        var mirror = r.playlists.create ("Source title", "music", "PLfixture");
        source_id = mirror.id;
        r.activity.record_collection (mirror.id, "playlist", mirror.title, "music", "Source artist", null, true);
    });
    target.run ((r) => {
        target_id = r.playlists.create ("Target title", "music", "PLfixture").id;
        r.playlists.create ("Video copy", "video", "PLfixture");
    });
    assert (source_id != target_id);
    string data = source.export_data (true);
    target.restore (data); target.restore (data);
    target.run ((r) => {
        assert (r.playlists.list ("music").length == 1);
        var recent = r.activity.recent_collections ("music");
        assert (recent.length == 1 && recent[0].identity == target_id && recent[0].title == "Target title");
        assert (recent[0].byline == "Source artist" && r.activity.recent_collections ("video").length == 0);
    });
    source.cleanup (); target.cleanup ();
}

private void recommendation_feedback () throws Error {
    var source = new BackupFixture (); var target = new BackupFixture ();
    source.run ((r) => {
        var liked = r.catalog.save_media ("aaaaaaaaaaa", "song", "Dismissed favorite");
        var dismissed = r.catalog.save_media ("bbbbbbbbbbb", "video", "Dismissed video");
        var artist = r.catalog.save_creator ("UCfixture", "artist", "Hidden artist");
        r.catalog.like (liked.id, "music");
        r.activity.dismiss_media (liked.id, "music");
        r.activity.dismiss_media (dismissed.id, "video");
        r.activity.hide_creator (artist.id, "music");
        assert (r.recommendations.rank ("music").length == 0);
    });
    string data = source.export_data ();
    target.restore (data); target.restore (data);
    target.run ((r) => {
        var liked = r.catalog.find_media ("aaaaaaaaaaa");
        var dismissed = r.catalog.find_media ("bbbbbbbbbbb");
        string artist_id = "";
        var row = r.database.prepare ("SELECT id FROM creators WHERE service_id='UCfixture'");
        if (r.database.next (row)) artist_id = row.column_text (0);
        assert (artist_id != "" && r.activity.is_hidden (artist_id, "music") && !r.activity.is_hidden (artist_id, "video"));
        assert (r.activity.is_dismissed (liked.id, "music") && !r.activity.is_dismissed (liked.id, "video"));
        assert (r.activity.is_dismissed (dismissed.id, "video") && r.activity.history ("video").length == 0);
        assert (r.recommendations.rank ("music").length == 0);
        assert (r.database.scalar ("SELECT count(*) FROM feedback") == 3);
    });
    source.cleanup (); target.cleanup ();
}

private void optional_history () throws Error {
    var source = new BackupFixture (); var target = new BackupFixture (); seed (source);
    string data = source.export_data (); var archive = parsed (data);
    assert (!archive.get_boolean_member ("includes_history"));
    assert (!archive.has_member ("recent_collections"));
    assert (archive.get_array_member ("history").get_length () == 0 && archive.get_array_member ("positions").get_length () == 0);
    assert (!data.contains ("History-only fixture"));
    target.restore (data);
    target.run ((r) => {
        assert (r.catalog.likes ("music").length == 1 && r.activity.history ("music").length == 0);
        assert (r.activity.resume_at (r.catalog.find_media ("aaaaaaaaaaa").id, "music") == 0);
        assert (r.catalog.find_media ("bbbbbbbbbbb") == null);
        assert (r.activity.recent_collections ("music").length == 0 && r.activity.recent_collections ("video").length == 0);
        assert (r.state.setting ("music_normalization") == "true");
    });
    source.cleanup (); target.cleanup ();
}

private void expect_rejected (BackupFixture target, string data) throws Error {
    bool rejected = false;
    try { target.restore (data); } catch (StorageError.INVALID expected) { rejected = true; }
    assert (rejected);
    target.run ((r) => {
        assert (r.catalog.follows ("artist").length == 0 && r.catalog.likes ("music").length == 0);
        assert (r.playlists.list ("music").length == 0 && r.playlists.list ("video").length == 0);
        assert (r.catalog.find_media ("aaaaaaaaaaa") == null && r.activity.history ("music").length == 0);
    });
}

private void rollback_and_validation () throws Error {
    var source = new BackupFixture (); var target = new BackupFixture (); seed (source);
    string data = source.export_data (true);
    foreach (string invalid in new string[] {"", " ", "{", "[]", "null", "{}"}) expect_rejected (target, invalid);
    var archive = parsed (data); archive.set_int_member ("version", 2); expect_rejected (target, encoded (archive));
    archive = parsed (data);
    var feedback = new Json.Array (); var entry = new Json.Object ();
    entry.set_string_member ("mode", "music"); entry.set_string_member ("action", "hide_creator");
    entry.set_string_member ("target", "artist:UCmissing");
    feedback.add_object_element (entry); archive.set_array_member ("feedback", feedback);
    expect_rejected (target, encoded (archive));
    archive = parsed (data); archive.get_array_member ("positions").get_object_element (0).set_double_member ("seconds", -1);
    expect_rejected (target, encoded (archive)); // Fails after creators/media/playlists/settings, exercising rollback.
    assert (!parsed (data).get_object_member ("settings").has_member ("mcp_permissions"));
    archive = parsed (data); archive.get_object_member ("settings").set_string_member ("mcp_permissions", "15");
    expect_rejected (target, encoded (archive));
    archive = parsed (data); archive.get_object_member ("settings").set_string_member ("download_directory", "/private/untrusted");
    expect_rejected (target, encoded (archive));
    archive = parsed (data); archive.get_array_member ("media").get_object_element (0).set_string_member ("artwork", "https://example.invalid/private");
    expect_rejected (target, encoded (archive));
    archive = parsed (data); archive.get_array_member ("likes").get_object_element (0).set_string_member ("media", "unknown-id");
    expect_rejected (target, encoded (archive));
    archive = parsed (data); archive.set_boolean_member ("includes_history", false); expect_rejected (target, encoded (archive));
    archive.set_array_member ("history", new Json.Array ());
    archive.set_array_member ("positions", new Json.Array ());
    expect_rejected (target, encoded (archive));
    archive = parsed (data); archive.get_array_member ("recent_collections").get_object_element (0)
        .set_string_member ("artwork", "https://example.invalid/private");
    expect_rejected (target, encoded (archive));
    archive = parsed (data); archive.get_array_member ("media").get_object_element (0).set_null_member ("creators");
    expect_rejected (target, encoded (archive));
    archive = parsed (data); archive.get_array_member ("creators").get_object_element (0).set_string_member ("id", "https://private.invalid");
    expect_rejected (target, encoded (archive));
    // A pre-cancelled operation cannot apply any part of the backup.
    var cancelled = new Cancellable (); cancelled.cancel ();
    try { target.run ((r) => { r.backup.restore_data (data, cancelled); }, cancelled); assert_not_reached (); }
    catch (IOError.CANCELLED expected) {}
    // Cancellation after mutation but before Library.run commits must still
    // discard all imported rows, including preferences and mirror snapshots.
    cancelled = new Cancellable ();
    try { target.run ((r) => { r.backup.restore_data (data, cancelled); cancelled.cancel (); }, cancelled); assert_not_reached (); }
    catch (IOError.CANCELLED expected) {}
    target.run ((r) => {
        assert (r.catalog.find_media ("aaaaaaaaaaa") == null && r.playlists.list ("music").length == 0);
        assert (r.state.setting ("music_preload") == "1");
    });
    string oversized = string.nfill (BackupRepository.MAX_BYTES + 1, ' '); expect_rejected (target, oversized);
    archive = parsed (data);
    archive.remove_member ("music_normalization"); archive.remove_member ("recent_collections");
    archive.remove_member ("feedback");
    target.restore (encoded (archive));
    target.run ((r) => {
        assert (r.activity.history ("music").length == 1 && r.activity.recent_collections ("music").length == 0);
        assert (r.state.setting ("music_normalization") == "false");
    });
    source.cleanup (); target.cleanup ();
}

private delegate void BackupTest () throws Error;
private void checked (BackupTest test) {
    try { test (); } catch (Error e) { stderr.printf ("Backup fixture failed: %s\n", e.message); Test.fail (); }
}
int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/backup/roundtrip-and-additive-merge", () => checked (roundtrip));
    Test.add_func ("/backup/liked-dates-and-legacy-import", () => checked (likes_keep_dates));
    Test.add_func ("/backup/recent-ordering-and-legacy-import", () => checked (preserve_recent_ordering));
    Test.add_func ("/backup/recent-mirror-remapping", () => checked (recent_mirror_remapping));
    Test.add_func ("/backup/recommendation-feedback", () => checked (recommendation_feedback));
    Test.add_func ("/backup/optional-history-and-private-paths", () => checked (optional_history));
    Test.add_func ("/backup/atomic-invalid-and-bounded-import", () => checked (rollback_and_validation));
    return Test.run ();
}
