// Opt-in public helper -> refresh service -> SQLite integration. No display needed.
using Anthology;
private async void delay () { Timeout.add (50, () => { delay.callback (); return Source.REMOVE; }); yield; }

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-live-library-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new HelperProvider ();
    var service = new LibraryService (library, provider);
    try {
        var options = new Json.Object (); options.set_string_member ("filter", "playlists");
        var search = yield provider.request_page ("music", "music_search", "Beethoven", options);
        Json.Object? selected = null;
        foreach (var node in search.get_array_member ("items").get_elements ()) {
            var item = node.get_object ();
            if (item.get_string_member ("kind") != "playlist") continue;
            var page = yield provider.request ("music", "music_playlist", item.get_string_member ("id"));
            if (page.get_boolean_member ("complete") && page.get_array_member ("items").get_length () > 0) { selected = item; break; }
        }
        assert (selected != null);
        string mirror = ""; string conservative = "";
        yield library.run ((r) => {
            mirror = r.playlists.create ("Public mirror", "music", selected.get_string_member ("id")).id;
            conservative = r.playlists.create ("Last known snapshot", "video", "PLBCF2DAC6FFB574DE").id;
            var media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Sanitized placeholder");
            r.playlists.apply_snapshot (conservative, new Storage.MirrorSnapshot ("Last known snapshot", {new Storage.Entry (media.id)}, true));
        });
        yield service.refresh ();
        int64 deadline = get_monotonic_time () + 120 * (int64) 1000000;
        while (service.working && get_monotonic_time () < deadline) yield delay ();
        assert (!service.working);
        yield library.run ((r) => {
            assert (r.playlists.get_playlist (mirror).refresh_state == "ok");
            assert (r.playlists.entries (mirror).length > 0);
            var video = r.playlists.get_playlist (conservative);
            // The public sample currently advertises unavailable entries. If it
            // becomes fully available, a complete new snapshot is also valid.
            if (video.refresh_state != "ok") {
                assert (video.title == "Last known snapshot" && r.playlists.entries (conservative).length == 1);
            }
        });
        stdout.printf ("Live library refresh passed: complete public mirror and conservative unavailable-content handling.\n");
    } finally {
        yield service.close ();
        try { yield library.close (); } catch (Error e) { PlaybackCoordinator.diagnostic (e); }
        FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
    }
}
int main (string[] args) {
    if (args.length != 2 || args[1] != "--live") { stderr.printf ("Pass --live to contact public services.\n"); return 2; }
    var loop = new MainLoop ();
    int status = 1;
    exercise.begin ((obj, result) => {
        try { exercise.end (result); status = 0; }
        catch (Error e) { stderr.printf ("Live library refresh failed (code %d).\n", e.code); }
        loop.quit ();
    }); loop.run (); return status;
}
