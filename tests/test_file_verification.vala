using Anthology.Storage;

[CCode (cname = "anthology_test_watch_reads")]
private extern void watch_reads (string path);
[CCode (cname = "anthology_test_read_count")]
private extern int read_count ();

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-verification-XXXXXX");
    string path = Path.build_filename (directory, "fixture.audio");
    FileUtils.set_contents (path, "original audio bytes");
    string fingerprint = FileSafety.fingerprint (path);
    watch_reads (path);
    assert (yield FileSafety.verify_playback_async (path, fingerprint));
    assert (read_count () > 0);
    watch_reads (path);
    assert (yield FileSafety.verify_playback_async (path, fingerprint));
    assert (read_count () == 0);
    var cancel = new Cancellable (); cancel.cancel ();
    try { yield FileSafety.verify_playback_async (path, fingerprint, cancel); assert_not_reached (); }
    catch (IOError.CANCELLED expected) {}
    // An in-place, same-length edit with the old mtime restored still changes
    // ctime and must invalidate the previously successful verification.
    var file = File.new_for_path (path);
    var previous = file.query_info ("time::modified,time::modified-usec", FileQueryInfoFlags.NONE);
    var output = file.open_readwrite (); output.output_stream.write_all ("modified audio bytes".data, null, null); output.close ();
    file.set_attributes_from_info (previous, FileQueryInfoFlags.NONE);
    watch_reads (path);
    assert (!(yield FileSafety.verify_playback_async (path, fingerprint)));
    assert (read_count () > 0);
    fingerprint = FileSafety.fingerprint (path);
    assert (yield FileSafety.verify_playback_async (path, fingerprint));
    // Explicit verification and deletion continue to hash the file in full.
    watch_reads (path); assert ((yield FileSafety.fingerprint_async (path)) == fingerprint); assert (read_count () > 0);
    watch_reads (path); assert (FileSafety.remove (path, fingerprint)); assert (read_count () > 0);
    FileUtils.set_contents (path, "modified audio bytes");
    fingerprint = FileSafety.fingerprint (path);
    assert (yield FileSafety.verify_playback_async (path, fingerprint));
    string replacement = Path.build_filename (directory, "replacement.audio");
    FileUtils.set_contents (replacement, "modified audio bytes");
    FileUtils.rename (replacement, path);
    assert (!(yield FileSafety.verify_playback_async (path, fingerprint)));
    FileUtils.unlink (path);
    FileUtils.symlink ("/dev/null", path);
    try { yield FileSafety.verify_playback_async (path, fingerprint); assert_not_reached (); }
    catch (Error expected) {}
    FileUtils.unlink (path); DirUtils.remove (directory);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/files/playback-verification-cache", () => {
        var loop = new MainLoop ();
        exercise.begin ((source, result) => {
            try { exercise.end (result); } catch (Error e) { error ("File verification fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
