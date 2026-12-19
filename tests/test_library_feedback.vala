using Anthology;

private class FeedbackProvider : Provider {
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        var result = new Json.Object (); result.set_array_member ("items", new Json.Array ());
        result.set_null_member ("continuation"); result.set_boolean_member ("complete", true); return result;
    }
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-feedback-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    string peer_path = Path.build_filename (directory, "peer.sqlite3");
    var library = yield Storage.Library.open (path);
    var service = new LibraryService (library, new FeedbackProvider ());
    var video = new MediaItem ("aaaaaaaaaaa", "video", "Feedback fixture");
    var song = new MediaItem (video.id, "song", "Feedback fixture");
    LibraryActionReceipt? latest = null;
    int successes = 0, failures = 0;
    service.action_completed.connect ((receipt) => { latest = receipt; successes++; });
    service.action_failed.connect ((text) => { assert (!text.contains ("private.invalid")); failures++; });
    yield service.set_media_liked (video, "video", true);
    assert (latest != null && latest.message == "Liked" && successes == 1);
    var added = latest;
    yield service.set_media_liked (video, "video", true);
    assert (successes == 1); // Repeated no-op calls create no misleading success/Undo.
    yield service.set_media_liked (song, "music", true);
    assert (yield service.undo_action (added));
    assert (!(yield service.media_is_liked (video, "video")) && (yield service.media_is_liked (song, "music")));
    assert (!(yield service.undo_action (added)));
    yield service.set_media_liked (video, "video", true); var stale_add = latest;
    yield service.set_media_liked (video, "video", false); var stale_remove = latest;
    yield service.set_media_liked (video, "video", true);
    assert (!(yield service.undo_action (stale_add)) && (yield service.media_is_liked (video, "video")));
    yield service.set_media_liked (video, "video", false);
    assert (!(yield service.undo_action (stale_remove)) && !(yield service.media_is_liked (video, "video")));
    var removed = latest;
    assert (yield service.undo_action (removed));
    assert (yield service.media_is_liked (video, "video"));

    // A later paired-device edit invalidates the receipt even when the final
    // boolean happens to match. Checking current state alone would lose it.
    yield service.set_media_liked (video, "video", false);
    yield service.set_media_liked (video, "video", true); var before_sync = latest;
    Json.Array baseline = null, incoming = null;
    yield library.run ((r) => { int64 cursor; baseline = r.sync.changes (0, true, true, false, out cursor); });
    var peer = yield Storage.Library.open (peer_path);
    yield peer.run ((r) => {
        r.sync.accept (baseline);
        var media = r.catalog.find_media (video.id);
        r.catalog.like (media.id, "video", false); r.catalog.like (media.id, "video", true);
        int64 cursor; incoming = r.sync.changes (0, true, true, false, out cursor);
    });
    yield library.run ((r) => { r.sync.accept (incoming); }); service.notify_remote_commit ();
    assert (!(yield service.undo_action (before_sync)) && (yield service.media_is_liked (video, "video")));

    var channel = new MediaItem ("UCfeedback", "channel", "Feedback <creator>");
    yield service.set_creator_followed (channel, true); var subscribed = latest;
    assert (subscribed.message == "Subscribed");
    assert (yield service.undo_action (subscribed));
    assert (!(yield service.creator_is_followed (channel)));
    yield service.set_creator_followed (channel, true);
    yield service.set_creator_followed (channel, false); var unsubscribed = latest;
    yield service.set_creator_followed (channel, true); yield service.set_creator_followed (channel, false);
    assert (!(yield service.undo_action (unsubscribed)) && !(yield service.creator_is_followed (channel)));
    var invalid = new MediaItem ("UCinvalid", "channel", "Invalid fixture"); invalid.artwork_uri = "https://private.invalid/fixture";
    try { yield service.set_creator_followed (invalid, true); assert_not_reached (); }
    catch (Storage.StorageError.INVALID expected) {}
    assert (failures == 1 && !(yield service.creator_is_followed (invalid)));
    yield service.close (); yield peer.close (); yield library.close ();
    foreach (string file in new string[] {path, peer_path}) foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (file + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/library/feedback-versioned-undo-and-sync", () => {
        var loop = new MainLoop ();
        exercise.begin ((o, r) => {
            try { exercise.end (r); } catch (Error e) { error ("Feedback fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
