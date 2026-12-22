using Anthology;

class FixtureDownloads : DownloadRunner {
    public int calls;
    public bool slow;
    public bool disk_full;
    public bool escape;
    public int transient_failures;
    public override async string run (Storage.Job job, string identity, string directory, Cancellable cancel) throws Error {
        calls++;
        assert (!FileUtils.test (Path.build_filename (directory, "media.part"), FileTest.EXISTS));
        FileUtils.set_contents (Path.build_filename (directory, "media.part"), "partial");
        Timeout.add (slow ? 150 : 5, () => { run.callback (); return Source.REMOVE; }); yield;
        cancel.set_error_if_cancelled ();
        if (disk_full) throw new IOError.NO_SPACE ("fixture");
        if (transient_failures > 0) {
            transient_failures--;
            throw new HelperError.NETWORK ("fixture");
        }
        if (escape) return "/tmp/unrelated.webm";
        var event = new Json.Object (); event.set_int_member ("downloaded_bytes", 4); event.set_int_member ("total_bytes", 7);
        progress (event);
        string output = Path.build_filename (directory, "media.webm");
        FileUtils.set_contents (output, "fixture"); return output;
    }
}
private async void delay () { Timeout.add (5, () => { delay.callback (); return Source.REMOVE; }); yield; }
private async void idle (DownloadManager manager) { while (manager.working) yield delay (); }
private async void active (DownloadManager manager) {
    for (int i = 0; i < 200; i++) {
        foreach (var row in manager.rows) if (row.job.state == "running") return;
        yield delay ();
    }
    assert_not_reached ();
}

private class ProgressDownloads : DownloadRunner {
    public bool finish;
    public void send_progress (int64 bytes) {
        var event = new Json.Object ();
        event.set_int_member ("downloaded_bytes", bytes); event.set_int_member ("total_bytes", 1000);
        progress (event);
    }
    public override async string run (Storage.Job job, string identity, string directory, Cancellable cancel) throws Error {
        while (!finish) { cancel.set_error_if_cancelled (); yield delay (); }
        string output = Path.build_filename (directory, "media.webm");
        FileUtils.set_contents (output, "fixture"); return output;
    }
}

private async void progress_updates () throws Error {
    string folder = DirUtils.make_tmp ("anthology-download-progress-XXXXXX");
    string path = Path.build_filename (folder, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var runner = new ProgressDownloads ();
    var manager = new DownloadManager (library, runner);
    yield manager.start (); yield idle (manager);
    yield manager.add (new MediaItem ("aaaaaaaaaaa", "song", "Progress fixture"), "music", "audio", 0, folder);
    yield active (manager);
    var original = manager.rows[0];
    int structural_changes = 0, progress_changes = 0;
    ulong changed = manager.changed.connect (() => { structural_changes++; });
    ulong progressed = manager.progress_changed.connect ((id) => {
        progress_changes++;
        assert (manager.rows[0] == original && original.job.state == "running");
    });
    for (int64 bytes = 1; bytes < 1000; bytes++) runner.send_progress (bytes);
    for (int attempt = 0; attempt < 200 && original.job.downloaded_bytes < 999; attempt++) yield delay ();
    assert (original.job.downloaded_bytes == 999 && original.job.total_bytes == 1000);
    assert (progress_changes > 0 && progress_changes <= 2 && structural_changes == 0);
    manager.disconnect (changed); manager.disconnect (progressed);
    // Finishing while a progress write is pending must never revive running state.
    runner.send_progress (1000); runner.finish = true;
    yield idle (manager);
    assert (manager.rows[0].job.state == "completed");
    runner.send_progress (1); yield delay ();
    assert (manager.rows[0].job.state == "completed");
    yield manager.close ();
    yield library.run ((r) => { foreach (var file in r.downloads.files ()) FileUtils.unlink (file.path); });
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (folder);
}

private async void exercise () throws Error {
    string folder = DirUtils.make_tmp ("anthology-download-manager-XXXXXX");
    string path = Path.build_filename (folder, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    string a = "", b = "", mirror = "", other = "";
    yield library.run ((r) => {
        a = r.catalog.save_media ("aaaaaaaaaaa", "song", "First / fixture").id;
        b = r.catalog.save_media ("bbbbbbbbbbb", "song", "Second fixture").id;
        mirror = r.playlists.create ("Mirror", "music", "PLfixture").id;
        other = r.playlists.create ("Other", "music", "PLother").id;
        r.playlists.apply_snapshot (mirror, new Storage.MirrorSnapshot ("Mirror", {new Storage.Entry (a), new Storage.Entry (b), new Storage.Entry (a)}, true));
        r.playlists.apply_snapshot (other, new Storage.MirrorSnapshot ("Other", {new Storage.Entry (a, "occurrence-a")}, true));
    });
    var runner = new FixtureDownloads ();
    var manager = new DownloadManager (library, runner);
    yield manager.start (); yield idle (manager);
    yield manager.preferences (720);
    yield library.run ((r) => { assert (!r.downloads.has_playlist_downloads (mirror) && !r.downloads.has_playlist_downloads (other)); });
    yield manager.playlist (mirror, "audio", 0, folder); yield idle (manager);
    yield library.run ((r) => { assert (r.downloads.has_playlist_downloads (mirror) && !r.downloads.has_playlist_downloads (other)); });
    assert (runner.calls == 2);
    string a_file = "", b_file = "", a_job = "";
    yield library.run ((r) => {
        assert (r.downloads.files ().length == 2);
        a_file = r.downloads.find_file (a, "audio", 0).path;
        b_file = r.downloads.find_file (b, "audio", 0).path;
        assert (r.downloads.owner_count (r.downloads.find_file (a, "audio", 0).id) == 1);
        assert (a_file.contains ("aaaaaaaaaaa") && !Path.get_basename (a_file).contains ("/"));
        foreach (var job in r.downloads.jobs ()) if (job.media_id == a) a_job = job.id;
    });
    yield manager.add (new MediaItem ("aaaaaaaaaaa", "song", "First / fixture"), "music", "audio", 0, folder);
    yield idle (manager);
    yield manager.playlist (other, "audio", 0, folder); yield idle (manager);
    assert (runner.calls == 2);
    yield library.run ((r) => { assert (r.downloads.owner_count (r.downloads.find_file (a, "audio", 0).id) == 3); });
    // Partial/failed responses never change requests or ownership.
    yield library.run ((r) => { r.playlists.refresh_failed (mirror, "incomplete"); });
    manager.refresh (); yield idle (manager);
    assert (FileUtils.test (a_file, FileTest.IS_REGULAR) && FileUtils.test (b_file, FileTest.IS_REGULAR));
    yield manager.playlist (mirror, "audio", 0, folder); yield idle (manager);
    yield library.run ((r) => { assert (r.downloads.playlist_file_count (mirror) == 2); });
    assert (runner.calls == 2 && FileUtils.test (b_file, FileTest.IS_REGULAR));
    // Unavailable occurrences retain known identities; unidentified placeholders
    // cannot establish which previous file is safe to remove.
    yield library.run ((r) => {
        r.playlists.apply_snapshot (other, new Storage.MirrorSnapshot ("Other", {new Storage.Entry (null, "occurrence-a", true, "Private item")}, true));
        assert (r.playlists.entries (other)[0].media_id == a);
        r.playlists.apply_snapshot (mirror, new Storage.MirrorSnapshot ("Mirror", {new Storage.Entry (null, null, true, "Unavailable item")}, true));
    });
    manager.refresh (); yield idle (manager);
    assert (FileUtils.test (a_file, FileTest.IS_REGULAR) && FileUtils.test (b_file, FileTest.IS_REGULAR));
    yield manager.playlist (mirror, "audio", 0, folder); yield idle (manager);
    assert (runner.calls == 2 && FileUtils.test (b_file, FileTest.IS_REGULAR));
    // Remove B, retain A through two other independent owners.
    yield library.run ((r) => { r.playlists.apply_snapshot (mirror, new Storage.MirrorSnapshot ("Mirror", {}, true)); });
    manager.refresh (); yield idle (manager);
    assert (!FileUtils.test (b_file, FileTest.EXISTS) && FileUtils.test (a_file, FileTest.EXISTS));
    yield manager.remove_playlist_downloads (other); yield idle (manager);
    yield library.run ((r) => { assert (!r.downloads.has_playlist_downloads (other) && r.downloads.has_playlist_downloads (mirror)); });
    assert (FileUtils.test (a_file, FileTest.EXISTS));
    yield manager.release (a_job); yield idle (manager);
    assert (!FileUtils.test (a_file, FileTest.EXISTS));
    // Additions from a complete snapshot start automatically. Duplicates deduplicate.
    yield library.run ((r) => { r.playlists.apply_snapshot (mirror, new Storage.MirrorSnapshot ("Mirror", {new Storage.Entry (b)}, true)); });
    manager.refresh (); yield idle (manager);
    // B's released historical job is failed; adding it again must reactivate it.
    yield library.run ((r) => {
        var file = r.downloads.find_file (b, "audio", 0);
        assert (file != null); b_file = file.path;
    });
    assert (runner.calls == 3);
    // Same-size edits must be preserved; size alone is insufficient evidence.
    FileUtils.set_contents (b_file, "changed");
    yield manager.remove_playlist_downloads (mirror); yield idle (manager);
    yield library.run ((r) => { assert (!r.downloads.has_playlist_downloads (mirror)); });
    assert (FileUtils.test (b_file, FileTest.EXISTS));
    string contents; FileUtils.get_contents (b_file, out contents); assert (contents == "changed");
    // Different exact video caps produce separate file variants.
    var item = new MediaItem ("ccccccccccc", "video", "Quality fixture");
    yield manager.add (item, "video", "video", 720, folder); yield idle (manager);
    yield manager.add (item, "video", "video", 1080, folder); yield idle (manager);
    assert (runner.calls == 5);
    // Failed writes and protocol escapes remain retryable and remove only staging.
    runner.disk_full = true;
    yield manager.add (new MediaItem ("ddddddddddd", "song", "Disk fixture"), "music", "audio", 0, folder); yield idle (manager);
    string retry_id = "";
    foreach (var row in manager.rows) if (row.title == "Disk fixture") {
        assert (row.job.state == "failed" && row.job.failure == "storage"); retry_id = row.job.id;
    }
    assert (retry_id != "");
    assert (runner.calls == 6); // Storage errors are not transient.
    assert (!FileUtils.test (Path.build_filename (folder, ".anthology-" + retry_id), FileTest.EXISTS));
    runner.disk_full = false; runner.escape = true;
    yield manager.retry (retry_id); yield idle (manager);
    yield library.run ((r) => { assert (r.downloads.job (retry_id).state == "failed"); });
    runner.escape = false;
    yield manager.retry (retry_id); yield idle (manager);
    yield library.run ((r) => { assert (r.downloads.job (retry_id).state == "completed"); });
    // Cancel a real asynchronous runner; retry does not reuse partial output.
    runner.slow = true;
    yield manager.add (new MediaItem ("eeeeeeeeeee", "song", "Cancel fixture"), "music", "audio", 0, folder);
    yield active (manager);
    string cancel_id = "";
    foreach (var row in manager.rows) if (row.title == "Cancel fixture") cancel_id = row.job.id;
    yield manager.cancel_job (cancel_id); yield idle (manager);
    yield library.run ((r) => { assert (r.downloads.job (cancel_id).state == "cancelled"); });
    runner.slow = false; yield manager.retry (cancel_id); yield idle (manager);
    // Removing a mirror during a download cancels its last outstanding request.
    string temporary_mirror = "";
    yield library.run ((r) => {
        var media = r.catalog.save_media ("iiiiiiiiiii", "song", "Removed mirror fixture");
        temporary_mirror = r.playlists.create ("Temporary", "music", "PLtemporary").id;
        r.playlists.apply_snapshot (temporary_mirror, new Storage.MirrorSnapshot ("Temporary", {new Storage.Entry (media.id)}, true));
    });
    runner.slow = true;
    yield manager.playlist (temporary_mirror, "audio", 0, folder); yield active (manager);
    yield library.run ((r) => { r.playlists.delete_playlist (temporary_mirror); });
    manager.refresh (); yield idle (manager);
    yield library.run ((r) => {
        foreach (var job in r.downloads.jobs ()) {
            if (r.catalog.get_media (job.media_id).service_id == "iiiiiiiiiii")
                assert (job.state == "cancelled" && !r.downloads.wanted (job.id));
        }
    });
    runner.slow = false;
    // Missing destination is a failure, never a completed record.
    yield manager.add (new MediaItem ("fffffffffff", "song", "Folder fixture"), "music", "audio", 0, Path.build_filename (folder, "missing"));
    yield idle (manager);
    foreach (var row in manager.rows) if (row.title == "Folder fixture") assert (row.job.state == "failed");
    // A new explicit request can repair an unwritable destination.
    yield manager.add (new MediaItem ("fffffffffff", "song", "Folder fixture"), "music", "audio", 0, folder);
    yield idle (manager);
    foreach (var row in manager.rows) if (row.title == "Folder fixture") assert (row.job.state == "completed" && row.job.destination == folder);
    // Verify detects external moves without deleting or adopting the moved file.
    string moved_job = "", moved_file = "";
    foreach (var row in manager.rows) if (row.title == "Cancel fixture") moved_job = row.job.id;
    yield library.run ((r) => { moved_file = r.downloads.file (r.downloads.job (moved_job).file_id).path; });
    string external = Path.build_filename (folder, "user-moved.webm"); FileUtils.rename (moved_file, external);
    yield manager.verify_files ();
    yield library.run ((r) => { assert (r.downloads.job (moved_job).state == "failed"); });
    yield manager.retry (moved_job); yield idle (manager);
    assert (FileUtils.test (external, FileTest.IS_REGULAR));
    yield library.run ((r) => {
        assert (r.downloads.job (moved_job).state == "completed");
        assert (r.downloads.file (r.downloads.job (moved_job).file_id).path != external);
    });
    // Shutdown interrupts the running job and drains all progress writes.
    runner.slow = true;
    yield manager.add (new MediaItem ("ggggggggggg", "song", "Restart fixture"), "music", "audio", 0, folder);
    yield active (manager); yield manager.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    runner = new FixtureDownloads ();
    manager = new DownloadManager (library, runner);
    yield manager.start (); yield idle (manager);
    assert (runner.calls == 1 && manager.height == 720 && manager.directory == Path.build_filename (Environment.get_user_data_dir (), "anthology", "downloads"));
    foreach (var row in manager.rows) if (row.title == "Restart fixture") assert (row.job.state == "completed");
    yield manager.close ();
    // Simulate a crash after filesystem publication, before SQLite completion.
    string journal_id = "", journal_target = Path.build_filename (folder, "published.webm");
    yield library.run ((r) => {
        var media = r.catalog.save_media ("hhhhhhhhhhh", "song", "Published fixture");
        var job = r.downloads.request (media.id, "audio", 0, folder); journal_id = job.id;
        r.downloads.transition (job.id, "running");
        string source = Path.build_filename (folder, "source.webm"); FileUtils.set_contents (source, "fixture");
        r.downloads.plan_file (job.id, journal_target, Storage.FileSafety.fingerprint (source));
        Storage.FileSafety.publish (source, journal_target);
    });
    yield library.close ();
    library = yield Storage.Library.open (path);
    runner = new FixtureDownloads (); manager = new DownloadManager (library, runner);
    yield manager.start (); yield idle (manager);
    yield library.run ((r) => {
        assert (r.downloads.job (journal_id).state == "completed");
        assert (r.downloads.owner_count (r.downloads.job (journal_id).file_id) == 1);
    });
    assert (runner.calls == 0);
    yield manager.close (); yield library.close ();
    // Only temporary fixture data remains; cleanup never touches the user's library.
    var entries = Dir.open (folder); string? name;
    while ((name = entries.read_name ()) != null) { assert (!name.has_prefix (".anthology-")); FileUtils.unlink (Path.build_filename (folder, name)); }
    DirUtils.remove (folder);
    stdout.printf ("ok: download ownership, mirrors, variants, errors, cancellation, restart and publication recovery\n");
}

private async void retry_and_paging () throws Error {
    string folder = DirUtils.make_tmp ("anthology-download-retry-XXXXXX");
    string path = Path.build_filename (folder, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var runner = new FixtureDownloads ();
    var manager = new DownloadManager (library, runner);
    yield manager.start (); yield idle (manager);
    runner.transient_failures = 2;
    yield manager.add (new MediaItem ("aaaaaaaaaaa", "song", "Recovering"), "music", "audio", 0, folder);
    yield idle (manager);
    assert (runner.calls == 3 && manager.rows[0].job.state == "completed");
    runner.transient_failures = 4;
    yield manager.add (new MediaItem ("bbbbbbbbbbb", "song", "Budget exhausted"), "music", "audio", 0, folder);
    yield idle (manager);
    assert (runner.calls == 6 && manager.rows[1].job.state == "failed" && manager.rows[1].job.failure == "network");
    yield manager.add (new MediaItem ("ccccccccccc", "song", "Cancel waiting"), "music", "audio", 0, folder);
    while (runner.calls == 6) yield delay ();
    while (runner.transient_failures == 1) yield delay ();
    string cancelled_id = manager.rows[2].job.id;
    yield manager.cancel_job (cancelled_id);
    yield idle (manager);
    assert (runner.calls == 7 && manager.row (cancelled_id).job.state == "cancelled");
    assert (!FileUtils.test (Path.build_filename (folder, ".anthology-" + cancelled_id), FileTest.EXISTS));
    yield library.run ((r) => {
        for (int i = 0; i < 105; i++) {
            var media = r.catalog.save_media ("%011d".printf (i), "song", "Paged item");
            var job = r.downloads.request (media.id, "audio", 0, folder);
            r.downloads.transition (job.id, "cancelled");
        }
    });
    manager.refresh (); yield idle (manager);
    assert (manager.rows.length == 50 && manager.has_more);
    string first_id = manager.rows[0].job.id;
    var first = manager.row (first_id);
    yield manager.load_more ();
    assert (manager.rows.length == 100 && manager.has_more && manager.row (first_id) == first);
    yield manager.load_more ();
    assert (manager.rows.length == 108 && !manager.has_more && manager.row (first_id) == first);
    var unique = new HashTable<string, bool> (str_hash, str_equal);
    foreach (var row in manager.rows) unique[row.job.id] = true;
    assert (unique.size () == 108);
    yield manager.close ();
    yield library.run ((r) => { foreach (var file in r.downloads.files ()) FileUtils.unlink (file.path); });
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    assert (DirUtils.remove (folder) == 0);
}

private void file_safety () throws Error {
    string folder = DirUtils.make_tmp ("anthology-file-safety-XXXXXX");
    string file = Path.build_filename (folder, "file");
    FileUtils.set_contents (file, "original"); string expected = Storage.FileSafety.fingerprint (file);
    FileUtils.set_contents (file, "modified"); assert (!Storage.FileSafety.remove (file, expected));
    expected = Storage.FileSafety.fingerprint (file);
    string moved = Path.build_filename (folder, "moved"); FileUtils.rename (file, moved);
    FileUtils.set_contents (file, "modified"); assert (!Storage.FileSafety.remove (file, expected));
    FileUtils.unlink (file); FileUtils.symlink (moved, file);
    bool refused = false; try { Storage.FileSafety.remove (file, expected); } catch (Error e) { refused = true; }
    assert (refused && FileUtils.test (moved, FileTest.EXISTS)); FileUtils.unlink (file);
    string link = Path.build_filename (folder, "link"); FileUtils.symlink (folder, link);
    refused = false; try { Storage.FileSafety.fingerprint (Path.build_filename (link, "moved")); } catch (Error e) { refused = true; }
    assert (refused); FileUtils.unlink (link);
    string occupied = Path.build_filename (folder, "occupied"); FileUtils.set_contents (occupied, "keep");
    refused = false; try { Storage.FileSafety.publish (moved, occupied); } catch (Error e) { refused = true; }
    assert (refused && FileUtils.test (moved, FileTest.EXISTS));
    string copied = Path.build_filename (folder, "copied");
    string copy_fingerprint = Storage.FileSafety.copy_verified (moved, copied, expected);
    assert (copy_fingerprint == Storage.FileSafety.fingerprint (copied));
    assert (FileUtils.test (moved, FileTest.IS_REGULAR));
    refused = false;
    try { Storage.FileSafety.copy_verified (moved, occupied, expected); } catch (Error e) { refused = true; }
    assert (refused);
    FileUtils.set_contents (moved, "user edit");
    refused = false;
    try { Storage.FileSafety.copy_verified (moved, Path.build_filename (folder, "unsafe"), expected); } catch (Error e) { refused = true; }
    assert (refused && !FileUtils.test (Path.build_filename (folder, "unsafe"), FileTest.EXISTS));
    FileUtils.unlink (moved);
    assert (Storage.FileSafety.remove (copied, copy_fingerprint));
    string staging = Path.build_filename (folder, "staging"); DirUtils.create (staging, 0700);
    string identity = Storage.FileSafety.directory_identity (staging);
    string old = Path.build_filename (folder, "old"); FileUtils.rename (staging, old); DirUtils.create (staging, 0700);
    FileUtils.set_contents (Path.build_filename (staging, "unrelated"), "keep");
    refused = false; try { Storage.FileSafety.clear_staging (staging, identity); } catch (Error e) { refused = true; }
    assert (refused && FileUtils.test (Path.build_filename (staging, "unrelated"), FileTest.EXISTS));
    Storage.FileSafety.clear_staging (staging, Storage.FileSafety.directory_identity (staging));
    DirUtils.remove (old); FileUtils.unlink (occupied); DirUtils.remove (folder);
    stdout.printf ("ok: changed files, replacements, symlinks, collisions and replaced staging preserved\n");
}
private async void default_locations () throws Error {
    string directory = DirUtils.make_tmp ("anthology-download-locations-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var manager = new DownloadManager (library, new FixtureDownloads ());
    yield manager.start (); yield idle (manager);
    assert (manager.directory == Path.build_filename (Environment.get_user_data_dir (), "anthology", "downloads"));
    yield manager.add (new MediaItem ("aaaaaaaaaaa", "song", "Audio fixture"), "music", "audio", 0, manager.directory);
    yield idle (manager);
    yield manager.add (new MediaItem ("bbbbbbbbbbb", "video", "Video fixture"), "video", "video", 720, manager.directory);
    yield idle (manager);
    assert (manager.rows.length == 2);
    string old_music = manager.destination_for ("audio");
    string old_video = manager.destination_for ("video");
    string music = Path.build_filename (directory, "Music");
    string video = Path.build_filename (directory, "Videos");
    DirUtils.create (music, 0700); DirUtils.create (video, 0700);
    string original = "", file_id = "", plan = "";
    yield library.run ((r) => {
        foreach (var file in r.downloads.files ()) if (file.variant == "audio") { original = file.path; file_id = file.id; }
        plan = r.playlists.create ("Migration playlist", "music").id;
        r.playlists.append (plan, r.downloads.file (file_id).media_id);
    });
    yield manager.playlist (plan, "audio", 0, manager.directory); yield idle (manager);
    string collision = Path.build_filename (music, Path.get_basename (original));
    FileUtils.set_contents (collision, "unrelated file");
    yield manager.change_destination ("audio", music); yield idle (manager);
    assert (manager.destination_for ("audio") == music && manager.destination_for ("video") == old_video);
    assert (!FileUtils.test (original, FileTest.EXISTS));
    string text; FileUtils.get_contents (collision, out text); assert (text == "unrelated file");
    yield library.run ((r) => {
        var file = r.downloads.file (file_id);
        assert (file.path != collision && Path.get_dirname (file.path) == music);
        assert (Storage.FileSafety.fingerprint (file.path) == file.fingerprint);
        assert (r.downloads.owner_count (file.id) == 2);
        assert (r.downloads.plans ()[0].destination == music);
    });
    yield manager.remove_playlist_downloads (plan); yield idle (manager);
    yield manager.change_destination ("video", video); yield idle (manager);
    assert (manager.destination_for ("video") == video);
    yield manager.close ();
    var resumed_runner = new FixtureDownloads ();
    manager = new DownloadManager (library, resumed_runner);
    yield manager.start (); yield idle (manager);
    assert (manager.destination_for ("audio") == music && manager.destination_for ("video") == video);
    // Edited downloads are preserved at their existing paths during later moves.
    string next_music = Path.build_filename (directory, "New Music"); DirUtils.create (next_music, 0700);
    yield library.run ((r) => { original = r.downloads.file (file_id).path; });
    FileUtils.set_contents (original, "user edited audio");
    yield manager.change_destination ("audio", next_music); yield idle (manager);
    assert (FileUtils.test (original, FileTest.EXISTS));
    FileUtils.get_contents (original, out text); assert (text == "user edited audio");
    FileUtils.unlink (original); FileUtils.unlink (collision);
    yield library.run ((r) => { r.downloads.forget_file (file_id); });
    // An active job pauses and resumes using the changed default destination.
    resumed_runner.slow = true;
    yield manager.add (new MediaItem ("ccccccccccc", "song", "Migration in flight"), "music", "audio", 0, manager.directory);
    yield active (manager);
    yield manager.change_destination ("audio", music); yield idle (manager);
    yield library.run ((r) => {
        var media = r.catalog.find_media ("ccccccccccc");
        var file = r.downloads.find_file (media.id, "audio", 0);
        assert (file != null && Path.get_dirname (file.path) == music);
    });
    DirUtils.remove (next_music); DirUtils.remove (old_music); DirUtils.remove (old_video);
    yield library.run ((r) => {
        var files = r.downloads.files ();
        assert (files.length == 2);
        foreach (var file in files) {
            assert (File.new_for_path (file.path).get_parent ().get_path () == manager.destination_for (file.variant));
            assert (FileUtils.test (file.path, FileTest.IS_REGULAR));
            FileUtils.unlink (file.path);
        }
    });
    yield manager.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (manager.destination_for ("audio")); DirUtils.remove (manager.destination_for ("video"));
    DirUtils.remove (directory);
    DirUtils.remove (manager.directory);
    DirUtils.remove (Path.build_filename (Environment.get_user_data_dir (), "anthology"));
}

private async void deletion_retention () throws Error {
    string folder = DirUtils.make_tmp ("anthology-download-deletion-XXXXXX");
    string path = Path.build_filename (folder, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var manager = new DownloadManager (library, new FixtureDownloads ());
    yield manager.start (); yield idle (manager);
    string playlist = "", shared = "", kept = "";
    yield library.run ((r) => {
        playlist = r.playlists.create ("Delete fixture", "music").id;
        shared = r.playlists.create ("Shared fixture", "music").id;
        kept = r.playlists.create ("Keep fixture", "music").id;
        for (int i = 1; i <= 4; i++) {
            var media = r.catalog.save_media ("%011d".printf (i), "song", "Deletion fixture %d".printf (i));
            r.playlists.append (i == 4 ? kept : playlist, media.id);
            if (i == 2 || i == 4) r.playlists.append (shared, media.id);
        }
    });
    yield manager.playlist (playlist, "audio", 0, folder); yield idle (manager);
    yield manager.playlist (shared, "audio", 0, folder); yield idle (manager);
    yield manager.playlist (kept, "audio", 0, folder); yield idle (manager);
    yield manager.add (new MediaItem ("00000000001", "song", "Deletion fixture 1"), "music", "audio", 0, folder); yield idle (manager);
    string modified = "", retained = "", retained_job = "";
    yield library.run ((r) => {
        assert (r.downloads.playlist_file_count (playlist) == 3);
        modified = r.downloads.suitable_file (r.catalog.find_media ("00000000003").id, "audio").path;
        retained = r.downloads.suitable_file (r.catalog.find_media ("00000000004").id, "audio").path;
        foreach (var job in r.downloads.jobs ()) if (job.media_id == r.catalog.find_media ("00000000004").id) retained_job = job.id;
    });
    FileUtils.set_contents (modified, "user edits must survive deletion");
    yield manager.delete_playlist (playlist, false); yield idle (manager);
    assert (FileUtils.test (modified, FileTest.IS_REGULAR));
    yield library.run ((r) => {
        assert (r.downloads.suitable_file (r.catalog.find_media ("00000000001").id, "audio") != null);
        assert (r.downloads.suitable_file (r.catalog.find_media ("00000000002").id, "audio") != null);
        assert (r.downloads.suitable_file (r.catalog.find_media ("00000000003").id, "audio") == null);
    });
    yield manager.delete_playlist (kept, true); yield idle (manager);
    yield manager.delete_playlist (shared, false); yield idle (manager);
    assert (FileUtils.test (retained, FileTest.IS_REGULAR));
    yield library.run ((r) => {
        assert (r.downloads.individually_requested (retained_job));
        assert (r.downloads.owner_count (r.downloads.job (retained_job).file_id) == 1);
    });
    yield manager.close ();
    yield library.run ((r) => { foreach (var file in r.downloads.files ()) FileUtils.unlink (file.path); });
    FileUtils.unlink (modified);
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    assert (DirUtils.remove (folder) == 0);
}

private async void asynchronous_verification () throws Error {
    string folder = DirUtils.make_tmp ("anthology-download-verification-XXXXXX");
    string path = Path.build_filename (folder, "library.sqlite3");
    string file_path = Path.build_filename (folder, "large-fixture.webm");
    FileUtils.set_contents (file_path, "fixture");
    assert (Posix.truncate (file_path, 256 * 1024 * 1024) == 0);
    string fingerprint = yield Storage.FileSafety.fingerprint_async (file_path);
    var library = yield Storage.Library.open (path);
    string file_id = "";
    yield library.run ((r) => {
        var media = r.catalog.save_media ("aaaaaaaaaaa", "song", "Large verification fixture");
        var file = r.downloads.register_file (media.id, "audio", 0, file_path, 256 * 1024 * 1024, true);
        file_id = file.id;
        r.downloads.set_fingerprint (file_id, fingerprint);
        r.downloads.add_owner (file_id);
        r.state.set_setting ("download_music_directory", folder);
    });
    var manager = new DownloadManager (library, new FixtureDownloads ());
    yield manager.start (); yield idle (manager);
    bool finished = false, cancelled = false;
    Error? failure = null;
    var token = new Cancellable ();
    manager.verify_files.begin (token, (source, result) => {
        try { manager.verify_files.end (result); }
        catch (IOError.CANCELLED e) { cancelled = true; }
        catch (Error e) { failure = e; }
        finished = true;
    });
    // Hashing a 256 MiB sparse file must not delay a short catalog transaction.
    yield library.run ((r) => { assert (r.downloads.file (file_id).path == file_path); });
    assert (!finished);
    token.cancel ();
    while (!finished) yield delay ();
    if (failure != null) throw failure;
    assert (cancelled);
    yield library.run ((r) => { assert (r.downloads.file (file_id).fingerprint == fingerprint); });
    // A cancelled folder migration leaves the committed destination unchanged.
    string destination = Path.build_filename (folder, "destination");
    assert (DirUtils.create (destination, 0700) == 0);
    token = new Cancellable (); finished = false; cancelled = false;
    manager.change_destination.begin ("audio", destination, token, (source, result) => {
        try { manager.change_destination.end (result); }
        catch (IOError.CANCELLED e) { cancelled = true; }
        catch (Error e) { failure = e; }
        finished = true;
    });
    yield library.run ((r) => { assert (r.downloads.file (file_id).path == file_path); });
    assert (!finished);
    token.cancel ();
    while (!finished) yield delay ();
    if (failure != null) throw failure;
    assert (cancelled && manager.destination_for ("audio") == folder);
    yield library.run ((r) => {
        assert (r.state.setting ("download_music_directory") == folder && r.downloads.file (file_id).path == file_path);
    });
    assert (DirUtils.remove (destination) == 0);
    // Shutdown cancels the active scan between hash blocks and drains its callback.
    finished = false; cancelled = false;
    manager.verify_files.begin (null, (source, result) => {
        try { manager.verify_files.end (result); }
        catch (IOError.CANCELLED e) { cancelled = true; }
        catch (Error e) { failure = e; }
        finished = true;
    });
    int64 before = get_monotonic_time ();
    yield manager.close ();
    assert (finished && cancelled && get_monotonic_time () - before < 3 * 1000000);
    if (failure != null) throw failure;
    yield library.close ();
    FileUtils.unlink (file_path);
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    assert (DirUtils.remove (folder) == 0);
}

private async void playlist_replacements () throws Error {
    string folder = DirUtils.make_tmp ("anthology-playlist-replace-XXXXXX");
    string path = Path.build_filename (folder, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var runner = new FixtureDownloads ();
    var manager = new DownloadManager (library, runner);
    yield manager.start (); yield idle (manager);
    string first = "", second = "", media = "";
    yield library.run ((r) => {
        media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Video").id;
        first = r.playlists.create ("First", "video").id;
        second = r.playlists.create ("Second", "video").id;
        r.playlists.append (first, media);
        r.playlists.append (second, media);
    });
    yield manager.playlist (first, "video", 720, folder); yield idle (manager);
    string original = "";
    yield library.run ((r) => { original = r.downloads.find_file (media, "video", 720).path; });
    runner.disk_full = true;
    yield manager.playlist (first, "video", 1080, folder); yield idle (manager);
    assert (FileUtils.test (original, FileTest.IS_REGULAR));
    yield manager.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    manager = new DownloadManager (library, runner);
    yield manager.start (); yield idle (manager);
    assert (runner.calls == 2 && FileUtils.test (original, FileTest.IS_REGULAR));
    yield library.run ((r) => { assert (r.downloads.playlist_file_count (first) == 1); });
    runner.disk_full = false;
    yield manager.playlist (first, "video", 1080, folder); yield idle (manager);
    assert (runner.calls == 3 && !FileUtils.test (original, FileTest.EXISTS));
    string replacement = "";
    yield library.run ((r) => { replacement = r.downloads.find_file (media, "video", 1080).path; });
    // The first playlist request after an external deletion repairs the file.
    assert (FileUtils.unlink (replacement) == 0);
    yield manager.playlist (first, "video", 1080, folder); yield idle (manager);
    assert (runner.calls == 4 && manager.rows[0].job.state == "completed");
    yield manager.playlist (second, "video", 1080, folder); yield idle (manager);
    assert (runner.calls == 4);
    yield library.run ((r) => { replacement = r.downloads.find_file (media, "video", 1080).path; });
    assert (FileUtils.unlink (replacement) == 0);
    yield manager.verify_files ();
    manager.refresh (); yield idle (manager);
    assert (manager.rows[0].job.state == "failed" && runner.calls == 4);
    // A second owner must not suppress an explicit retry.
    yield manager.playlist (second, "video", 1080, folder); yield idle (manager);
    assert (runner.calls == 5 && manager.rows[0].job.state == "completed");
    yield library.run ((r) => { assert (r.downloads.owner_count (r.downloads.files ()[0].id) == 2); });
    yield manager.remove_playlist_downloads (first); yield idle (manager);
    yield manager.remove_playlist_downloads (second); yield idle (manager);
    yield manager.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    assert (DirUtils.remove (folder) == 0);
}

private async void interrupted_folder_change () throws Error {
    string root = DirUtils.make_tmp ("anthology-folder-change-XXXXXX");
    string path = Path.build_filename (root, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var manager = new DownloadManager (library, new FixtureDownloads ());
    yield manager.start (); yield idle (manager);
    string original = manager.destination_for ("audio");
    foreach (string id in new string[] {"aaaaaaaaaaa", "bbbbbbbbbbb"}) {
        yield manager.add (new MediaItem (id, "song", string.nfill (90, 'a')), "music", "audio", 0, manager.directory);
        yield idle (manager);
    }
    string partial = Path.build_filename (root, "partial");
    string final_folder = Path.build_filename (root, "final");
    DirUtils.create (partial, 0700); DirUtils.create (final_folder, 0700);
    var token = new Cancellable ();
    ulong handler = manager.operation_progress.connect ((op, completed, total) => {
        if (op == "move" && completed == 1) token.cancel ();
    });
    try { yield manager.change_destination ("audio", partial, token); assert_not_reached (); }
    catch (IOError.CANCELLED e) {}
    manager.disconnect (handler); yield idle (manager);
    assert (manager.destination_for ("audio") == original);
    yield manager.close ();
    manager = new DownloadManager (library, new FixtureDownloads ());
    yield manager.start (); yield idle (manager);
    for (int i = 0; i < 5; i++) {
        string destination = i % 2 == 0 ? final_folder : partial;
        yield manager.change_destination ("audio", destination); yield idle (manager);
        yield library.run ((r) => {
            var files = r.downloads.files ();
            assert (files.length == 2);
            foreach (var file in files) {
                assert (Path.get_dirname (file.path) == destination);
                assert (Path.get_basename (file.path).length < 200);
                assert (Storage.FileSafety.fingerprint (file.path) == file.fingerprint);
            }
        });
    }
    while (manager.rows.length > 0) { yield manager.release (manager.rows[0].job.id); yield idle (manager); }
    yield manager.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    assert (DirUtils.remove (partial) == 0 && DirUtils.remove (final_folder) == 0 && DirUtils.remove (root) == 0);
}

private async void run_suite () throws Error {
    yield playlist_replacements ();
    yield interrupted_folder_change ();
    yield deletion_retention ();
    yield asynchronous_verification ();
    yield progress_updates ();
    yield retry_and_paging ();
    yield default_locations ();
    yield exercise ();
}

int main (string[] args) {
    var loop = new MainLoop (); int code = 0;
    string data_directory;
    try { data_directory = DirUtils.make_tmp ("anthology-download-data-XXXXXX"); }
    catch (Error e) { return 1; }
    Environment.set_variable ("XDG_DATA_HOME", data_directory, true);
    try { file_safety (); } catch (Error e) { stderr.printf ("File safety: %s\n", e.message); return 1; }
    run_suite.begin ((source, result) => {
        try { run_suite.end (result); }
        catch (Error e) { stderr.printf ("Download manager fixture failed (code=%d).\n", e.code); code = 1; }
        loop.quit ();
    });
    loop.run (); DirUtils.remove (data_directory); return code;
}
