using Anthology;

[CCode (cname = "cleanup_fail_directory_sync", cheader_filename = "cleanup-faults.h")]
private extern void fail_directory_sync ();
[CCode (cname = "cleanup_cancel_after_rename", cheader_filename = "cleanup-faults.h")]
private extern void cancel_after_rename (Cancellable cancel);

private string current_check;

// No GTK initialization or provider processes: all bytes and application data are local.
private class OfflineCleanupDownloads : DownloadRunner {
    public int calls;
    public override async string run (Storage.Job job, string identity, string directory, Cancellable cancel) throws Error {
        cancel.set_error_if_cancelled ();
        calls++;
        string path = Path.build_filename (directory, "fixture.webm");
        FileUtils.set_contents (path, "offline download");
        return path;
    }
}

private async void tick () {
    Timeout.add (5, () => { tick.callback (); return Source.REMOVE; }); yield;
}

private async void idle (DownloadManager manager) {
    int64 deadline = get_monotonic_time () + 10 * 1000000;
    while (manager.working) { assert (get_monotonic_time () < deadline); yield tick (); }
}

private class CleanupFixture : Object {
    public string folder;
    public string database;
    public Storage.Library library;
    private int sequence;

    public async void open () throws Error {
        folder = DirUtils.make_tmp ("anthology-cleanup-XXXXXX");
        database = Path.build_filename (folder, "library.sqlite3");
        library = yield Storage.Library.open (database);
    }

    public async Storage.StoredFile seed (string name, bool owned = true, int64 size = 0) throws Error {
        string path = Path.build_filename (folder, name);
        string service_id = "%011d".printf (++sequence);
        // Distinct downloads need distinct bytes. Container filesystems can
        // reuse an unlinked inode and coarse mtime while its deletion remains
        // reserved; identical fixture bytes would then collide by fingerprint.
        FileUtils.set_contents (path, "file-%012d".printf (sequence));
        if (size > 0) assert (Posix.truncate (path, (Posix.off_t) size) == 0);
        string fingerprint = yield Storage.FileSafety.fingerprint_async (path);
        Storage.StoredFile? result = null;
        yield library.run ((r) => {
            var media = r.catalog.save_media (service_id, "song", "Cleanup fixture");
            result = r.downloads.register_file (media.id, "audio", 0, path, size > 0 ? size : 17, owned);
            r.downloads.set_fingerprint (result.id, fingerprint);
            result = r.downloads.file (result.id);
            var job = r.downloads.create_job (media.id, "audio");
            r.downloads.set_destination (job.id, folder);
            r.downloads.transition (job.id, "running");
            r.downloads.finish_job (job.id, result.id);
        });
        return result;
    }

    public async Storage.PendingDeletion retire (Storage.StoredFile file) throws Error {
        Storage.PendingDeletion? result = null;
        yield library.run ((r) => {
            assert (r.downloads.retire_file (file));
            foreach (var deletion in r.downloads.pending_deletions ()) if (deletion.path == file.path) result = deletion;
            assert (r.downloads.find_file (file.media_id, file.variant, file.quality) == null);
        });
        assert (result != null);
        return result;
    }

    public async void pending (int count) throws Error {
        yield library.run ((r) => { assert (r.downloads.pending_deletions ().length == count); });
    }

    public async void restart () throws Error {
        yield library.close ();
        library = yield Storage.Library.open (database);
    }

    public async void recover () throws Error {
        var runner = new OfflineCleanupDownloads ();
        var manager = new DownloadManager (library, runner);
        yield manager.start (); yield idle (manager); yield manager.close ();
        assert (runner.calls == 0);
    }

    public async void close () throws Error {
        yield library.close ();
        // Only remove this fixture's private tree, including preserved user edits.
        remove_tree (File.new_for_path (folder));
    }
}

private void remove_tree (File file) throws Error {
    var info = file.query_info (FileAttribute.STANDARD_TYPE, FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
    if (info.get_file_type () == FileType.DIRECTORY) {
        var children = file.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
        FileInfo? child;
        while ((child = children.next_file ()) != null) remove_tree (file.get_child (child.get_name ()));
    }
    file.delete ();
}

private async void atomic_retirement_and_restart () throws Error {
    var f = new CleanupFixture (); yield f.open ();
    var file = yield f.seed ("retire.webm");
    bool rolled_back = false;
    try {
        yield f.library.run ((r) => {
            assert (r.downloads.retire_file (file));
            throw new IOError.FAILED ("rollback fixture");
        });
    } catch (IOError.FAILED e) { rolled_back = true; }
    assert (rolled_back);
    yield f.pending (0);
    yield f.library.run ((r) => { assert (r.downloads.current_file (file)); });
    var cancel = new Cancellable ();
    bool cancelled = false;
    try {
        yield f.library.run ((r) => { assert (r.downloads.retire_file (file)); cancel.cancel (); }, cancel);
    } catch (IOError.CANCELLED e) { cancelled = true; }
    assert (cancelled);
    yield f.pending (0);
    yield f.library.run ((r) => { assert (r.downloads.current_file (file)); });
    var deletion = yield f.retire (file);
    assert (FileUtils.test (file.path, FileTest.EXISTS));
    yield f.restart (); yield f.pending (1);
    yield f.recover (); yield f.pending (0);
    assert (!FileUtils.test (file.path, FileTest.EXISTS));
    // Deletion succeeded but acknowledgement did not commit: replay is harmless.
    var replay = yield f.seed ("acknowledge.webm");
    deletion = yield f.retire (replay);
    assert (yield Storage.FileSafety.remove_pending_async (deletion));
    try { yield f.library.run ((r) => {
        r.downloads.complete_deletion (deletion.id);
        throw new IOError.FAILED ("acknowledgement rollback");
    }); } catch (IOError.FAILED e) {}
    yield f.restart (); yield f.pending (1); yield f.recover (); yield f.pending (0);
    yield f.close ();
}

private async void cancellation_and_quarantine () throws Error {
    var f = new CleanupFixture (); yield f.open ();
    var file = yield f.seed ("cancel.webm");
    var deletion = yield f.retire (file);
    var cancel = new Cancellable (); cancel.cancel ();
    bool cancelled = false;
    try { yield Storage.FileSafety.remove_pending_async (deletion, cancel); }
    catch (IOError.CANCELLED e) { cancelled = true; }
    assert (cancelled && FileUtils.test (file.path, FileTest.EXISTS));
    yield f.pending (1);
    // Cancel the real filesystem operation immediately after its guarded rename.
    cancel = new Cancellable ();
    cancel_after_rename (cancel);
    cancelled = false;
    try { yield Storage.FileSafety.remove_pending_async (deletion, cancel); }
    catch (IOError.CANCELLED e) { cancelled = true; }
    assert (cancelled && FileUtils.test (deletion.quarantine, FileTest.EXISTS));
    yield f.pending (1);
    // A new, unrelated original filename must survive quarantine recovery.
    FileUtils.set_contents (deletion.path, "user replacement");
    yield f.restart (); yield f.recover (); yield f.pending (0);
    assert (!FileUtils.test (deletion.quarantine, FileTest.EXISTS));
    string contents; FileUtils.get_contents (deletion.path, out contents); assert (contents == "user replacement");
    var changed = yield f.seed ("changed-quarantine.webm");
    deletion = yield f.retire (changed);
    assert (FileUtils.rename (deletion.path, deletion.quarantine) == 0);
    FileUtils.set_contents (deletion.quarantine, "user changed the quarantined file");
    yield f.restart (); yield f.recover (); yield f.pending (0);
    FileUtils.get_contents (deletion.quarantine, out contents); assert (contents == "user changed the quarantined file");
    yield f.close ();
}

private async void failed_directory_sync () throws Error {
    var f = new CleanupFixture (); yield f.open ();
    var file = yield f.seed ("sync.webm");
    var deletion = yield f.retire (file);
    fail_directory_sync ();
    bool failed = false;
    try { yield Storage.FileSafety.remove_pending_async (deletion); }
    catch (IOError e) { failed = true; }
    assert (failed && !FileUtils.test (file.path, FileTest.EXISTS) && !FileUtils.test (deletion.quarantine, FileTest.EXISTS));
    yield f.pending (1);
    yield f.restart (); yield f.recover (); yield f.pending (0);
    yield f.close ();
}

private async void failures_and_safety_verdicts () throws Error {
    var f = new CleanupFixture (); yield f.open ();
    string locked = Path.build_filename (f.folder, "locked");
    assert (DirUtils.create (locked, 0700) == 0);
    var blocked = yield f.seed ("locked/blocked.webm");
    var quarantined = yield f.seed ("locked/quarantined.webm");
    var deletion = yield f.retire (quarantined);
    assert (FileUtils.rename (deletion.path, deletion.quarantine) == 0);
    var owned = yield f.seed ("locked/owned.webm");
    yield f.library.run ((r) => { r.downloads.add_owner (owned.id); });
    // Opening and hashing still work, but rename/unlink must fail, even offline.
    assert (FileUtils.chmod (locked, 0500) == 0);
    var missing = yield f.seed ("missing.webm"); yield f.retire (missing); assert (FileUtils.unlink (missing.path) == 0);
    var modified = yield f.seed ("modified.webm"); yield f.retire (modified); FileUtils.set_contents (modified.path, "changed download!");
    var link = yield f.seed ("symlink.webm"); yield f.retire (link);
    assert (FileUtils.unlink (link.path) == 0);
    assert (Posix.symlink (modified.path, link.path) == 0);
    string parent = Path.build_filename (f.folder, "parent"); assert (DirUtils.create (parent, 0700) == 0);
    var parent_link = yield f.seed ("parent/file.webm"); yield f.retire (parent_link);
    string moved = Path.build_filename (f.folder, "moved"); assert (FileUtils.rename (parent, moved) == 0);
    assert (Posix.symlink (moved, parent) == 0);
    var hardlink = yield f.seed ("hardlink.webm"); yield f.retire (hardlink);
    assert (Posix.link (hardlink.path, Path.build_filename (f.folder, "other-link")) == 0);
    yield f.recover (); yield f.pending (2);
    assert (FileUtils.test (blocked.path, FileTest.EXISTS));
    assert (FileUtils.test (modified.path, FileTest.EXISTS) && FileUtils.test (link.path, FileTest.IS_SYMLINK));
    assert (FileUtils.test (parent_link.path, FileTest.EXISTS) && FileUtils.test (hardlink.path, FileTest.EXISTS));
    // Failures survive reopen; a later pass succeeds after permissions recover.
    assert (FileUtils.chmod (locked, 0000) == 0);
    yield f.restart (); yield f.recover (); yield f.pending (2);
    yield f.library.run ((r) => { assert (r.downloads.current_file (owned) && r.downloads.owner_count (owned.id) == 1); });
    assert (FileUtils.chmod (locked, 0700) == 0);
    yield f.recover (); yield f.pending (0);
    assert (!FileUtils.test (blocked.path, FileTest.EXISTS));
    assert (!FileUtils.test (deletion.quarantine, FileTest.EXISTS));
    yield f.recover (); yield f.pending (0);
    yield f.close ();
}

private async void ownership_and_reservations () throws Error {
    var f = new CleanupFixture (); yield f.open ();
    var individual = yield f.seed ("individual.webm");
    var shared = yield f.seed ("shared.webm");
    var external = yield f.seed ("external.webm", false);
    string owner = "", playlist = "", other = "";
    yield f.library.run ((r) => {
        r.downloads.add_owner (individual.id);
        playlist = r.playlists.create ("First", "music").id;
        other = r.playlists.create ("Second", "music").id;
        owner = r.downloads.add_owner (shared.id, playlist);
        r.downloads.add_owner (shared.id, other);
        assert (!r.downloads.retire_file (individual) && !r.downloads.retire_file (shared) && !r.downloads.retire_file (external));
        r.downloads.release_owner (owner);
        assert (!r.downloads.retire_file (shared));
    });
    yield f.pending (0);
    // Ownership acquired after the unowned snapshot but before retirement wins.
    var raced = yield f.seed ("raced.webm");
    yield f.library.run ((r) => { r.downloads.add_owner (raced.id); });
    yield f.library.run ((r) => { assert (!r.downloads.retire_file (raced)); });
    var retired = yield f.seed ("reserved.webm"); var deletion = yield f.retire (retired);
    bool refused = false;
    try { yield f.library.run ((r) => {
        r.downloads.register_file (retired.media_id, "audio", 0, Path.build_filename (f.folder, ".", "reserved.webm"), 17, true);
    }); } catch (Storage.StorageError.DATABASE e) { refused = true; }
    assert (refused);
    refused = false;
    try { yield f.library.run ((r) => { r.downloads.relocate_file (individual.id, deletion.quarantine, individual.fingerprint); }); }
    catch (Storage.StorageError.DATABASE e) { refused = true; }
    assert (refused);
    refused = false;
    try { yield f.library.run ((r) => {
        var job = r.downloads.create_job (retired.media_id, "audio");
        r.downloads.transition (job.id, "running"); r.downloads.plan_file (job.id, deletion.path, deletion.fingerprint);
    }); } catch (Storage.StorageError.DATABASE e) { refused = true; }
    assert (refused);
    refused = false;
    try { yield f.library.run ((r) => { r.downloads.set_fingerprint (individual.id, deletion.fingerprint); }); }
    catch (Storage.StorageError.DATABASE e) { refused = true; }
    assert (refused);
    yield f.library.run ((r) => { assert (r.downloads.queue_deletion (individual.path, individual.fingerprint) == null); });
    yield f.recover (); yield f.pending (0);
    assert (FileUtils.test (individual.path, FileTest.EXISTS) && FileUtils.test (shared.path, FileTest.EXISTS) &&
        FileUtils.test (external.path, FileTest.EXISTS) && FileUtils.test (raced.path, FileTest.EXISTS));
    yield f.close ();
}

private async void relocation_retirement () throws Error {
    var f = new CleanupFixture (); yield f.open ();
    var file = yield f.seed ("old.webm");
    string target = Path.build_filename (f.folder, "new.webm");
    string fingerprint = yield Storage.FileSafety.copy_async (file.path, target, file.fingerprint);
    yield f.library.run ((r) => {
        r.downloads.add_owner (file.id);
        r.downloads.relocate_file (file.id, target, fingerprint);
        r.downloads.queue_deletion (file.path, file.fingerprint);
    });
    yield f.restart (); yield f.pending (1); yield f.recover (); yield f.pending (0);
    assert (!FileUtils.test (file.path, FileTest.EXISTS) && FileUtils.test (target, FileTest.EXISTS));
    yield f.library.run ((r) => { assert (r.downloads.file (file.id).path == target && r.downloads.owner_count (file.id) == 1); });
    yield f.close ();
}

private async void shutdown_and_concurrent_request () throws Error {
    var f = new CleanupFixture (); yield f.open ();
    var file = yield f.seed ("large.webm", true, 256 * 1024 * 1024);
    yield f.retire (file);
    var runner = new OfflineCleanupDownloads ();
    var manager = new DownloadManager (f.library, runner);
    int64 before = get_monotonic_time ();
    yield manager.start ();
    assert (get_monotonic_time () - before < 1000000);
    yield tick ();
    // A short DB operation remains responsive while the file worker hashes.
    yield f.pending (1);
    assert (manager.working);
    before = get_monotonic_time ();
    yield manager.close ();
    assert (get_monotonic_time () - before < 3 * 1000000);
    yield f.pending (1);
    yield f.restart ();
    manager = new DownloadManager (f.library, runner);
    yield manager.start (); yield tick ();
    yield manager.add (new MediaItem ("00000000001", "song", "New owner"), "music", "audio", 0, f.folder);
    yield idle (manager);
    assert (runner.calls == 1);
    yield f.pending (0);
    Storage.StoredFile? current = null;
    yield f.library.run ((r) => {
        current = r.downloads.find_file (file.media_id, "audio", 0);
        assert (current != null && current.path != file.path && r.downloads.owner_count (current.id) == 1);
    });
    assert ((yield Storage.FileSafety.fingerprint_async (current.path)) == current.fingerprint);
    assert (!FileUtils.test (file.path, FileTest.EXISTS));
    yield manager.close (); yield f.close ();
}

private async void suite () throws Error {
    current_check = "atomic-retirement-and-restart";
    yield atomic_retirement_and_restart ();
    current_check = "cancellation-and-quarantine";
    yield cancellation_and_quarantine ();
    current_check = "directory-sync-failure";
    yield failed_directory_sync ();
    current_check = "safety-verdicts";
    yield failures_and_safety_verdicts ();
    current_check = "ownership-and-reservations";
    yield ownership_and_reservations ();
    current_check = "relocation-retirement";
    yield relocation_retirement ();
    current_check = "shutdown-and-concurrent-request";
    yield shutdown_and_concurrent_request ();
}

int main (string[] args) {
    var loop = new MainLoop ();
    int code = 0;
    string data;
    try { data = DirUtils.make_tmp ("anthology-cleanup-data-XXXXXX"); }
    catch (Error e) { return 1; }
    Environment.set_variable ("XDG_DATA_HOME", data, true);
    suite.begin ((source, result) => {
        try { suite.end (result); }
        catch (Error e) { stderr.printf ("Cleanup fixture failed (%s): %s\n", current_check, e.message); code = 1; }
        loop.quit ();
    });
    loop.run (); DirUtils.remove (data);
    return code;
}
