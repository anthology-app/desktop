using Anthology;

private MainLoop loop;
private bool stopping;
private async void serve (string destination) throws Error {
    bool share_history = Environment.get_variable ("ANTHOLOGY_SYNC_FIXTURE_NO_HISTORY") != "1";
    string directory = DirUtils.make_tmp ("anthology-cross-sync-XXXXXX");
    var library = yield Storage.Library.open (Path.build_filename (directory, "library.sqlite3"));
    yield library.run ((r) => {
        string media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Desktop synthetic fixture", 300).id;
        r.catalog.like (media, "video"); r.activity.record_play (media, "video"); r.activity.record_play (media, "video");
        r.activity.save_position (media, "video", 96, false, true);
        var playlist = r.playlists.create ("Desktop fixture", "video");
        r.playlists.append (playlist.id, media); r.playlists.append (playlist.id, media);
        r.sync.set_enabled (true, share_history, true);
    });
    var host = new SyncHost (library); yield host.refresh ();
    host.start_test_host (SyncCrypto.new_identity ());
    var descriptor = new Json.Object ();
    descriptor.set_string_member ("address", "https://127.0.0.1:47832");
    descriptor.set_string_member ("fingerprint", host.fingerprint);
    descriptor.set_int_member ("host_port", host.port);
    descriptor.set_boolean_member ("share_history", share_history);
    descriptor.set_boolean_member ("history_disabled", !share_history);
    descriptor.set_string_member ("pairing_code", host.create_pairing ("https://127.0.0.1:47832"));
    descriptor.set_string_member ("synthetic_database", Path.build_filename (directory, "library.sqlite3"));
    var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (descriptor);
    FileUtils.set_contents_full (destination, Json.to_string (node, false), -1,
        FileSetContentsFlags.CONSISTENT | FileSetContentsFlags.DURABLE, 0600);
    uint interrupt = Unix.signal_add (Posix.Signal.INT, () => { stopping = true; return Source.CONTINUE; });
    uint terminate = Unix.signal_add (Posix.Signal.TERM, () => { stopping = true; return Source.CONTINUE; });
    uint deadline = Timeout.add_seconds (600, () => { stopping = true; return Source.CONTINUE; });
    yield wait_for_stop ();
    Source.remove (interrupt); Source.remove (terminate); Source.remove (deadline);
    yield host.close (); yield library.close ();
    FileUtils.unlink (destination);
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (Path.build_filename (directory, "library.sqlite3") + suffix);
    DirUtils.remove (directory);
}
private async void wait_for_stop () {
    while (!stopping) { Timeout.add_seconds (1, () => { wait_for_stop.callback (); return Source.REMOVE; }); yield; }
}
int main (string[] args) {
    if (args.length != 2) return 2;
    loop = new MainLoop (); int result = 0;
    serve.begin (args[1], (source, response) => {
        try { serve.end (response); } catch (Error e) { stderr.printf ("Synthetic fixture host could not start.\n"); result = 1; }
        loop.quit ();
    });
    loop.run (); return result;
}
