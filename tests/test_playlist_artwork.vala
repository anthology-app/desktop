using Anthology.Storage;

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-playlist-artwork-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Library.open (path);
    yield library.run ((r) => {
        var playlist = r.playlists.create ("Fixture playlist", "music");
        string[] covers = {"https://i.ytimg.com/vi/cover-a/hqdefault.jpg", "https://i.ytimg.com/vi/cover-b/hqdefault.jpg",
            "https://i.ytimg.com/vi/cover-b/hqdefault.jpg", "https://i.ytimg.com/vi/cover-c/hqdefault.jpg",
            "https://i.ytimg.com/vi/cover-d/hqdefault.jpg"};
        Media[] songs = {};
        for (int i = 0; i < 6; i++) {
            var song = r.catalog.save_media ("%011d".printf (i), "song", "Fixture song %d".printf (i), 120, false,
                i < covers.length ? covers[i] : null);
            songs += song; r.playlists.append (playlist.id, song.id);
        }
        // Repeated occurrences and shared album covers must not fill the collage.
        r.playlists.append (playlist.id, songs[0].id);
        string[] images = r.playlists.artwork_uris (playlist.id);
        assert (images.length == 4 && images[0] == covers[0] && images[1] == covers[1] && images[2] == covers[3] && images[3] == covers[4]);
        for (int i = 0; i < 5; i++) r.activity.record_play (songs[3].id, "music");
        for (int i = 0; i < 4; i++) r.activity.record_play (songs[1].id, "music");
        for (int i = 0; i < 3; i++) r.activity.record_play (songs[4].id, "music");
        r.activity.record_play (songs[0].id, "music");
        for (int i = 0; i < 8; i++) r.activity.record_play (songs[5].id, "video");
        images = r.playlists.artwork_uris (playlist.id);
        assert (images.length == 4 && images[0] == covers[3] && images[1] == covers[1] && images[2] == covers[4] && images[3] == covers[0]);
        // A tie returns the earlier playlist occurrence; Video counts cannot rank Music covers.
        for (int i = 0; i < 2; i++) r.activity.record_play (songs[0].id, "music");
        images = r.playlists.artwork_uris (playlist.id);
        assert (images[2] == covers[0] && images[3] == covers[4]);
        for (int i = 0; i < 6; i++) r.activity.record_play (songs[5].id, "music");
        images = r.playlists.artwork_uris (playlist.id);
        assert (images[0] == "https://i.ytimg.com/vi/00000000005/hqdefault.jpg");
        assert (r.playlists.artwork (playlist.id) == images[0]);
        // Service playlists keep their first cover rather than using listening history.
        var mirror = r.playlists.create ("Fixture mirror", "music", "PLfixture");
        r.playlists.apply_snapshot (mirror.id, new MirrorSnapshot (mirror.title,
            {new Entry (songs[5].id), new Entry (songs[0].id), new Entry (songs[3].id)}, true));
        images = r.playlists.artwork_uris (mirror.id);
        assert (images.length == 1 && images[0] == covers[0]);
        var empty = r.playlists.create ("Empty fixture", "music");
        assert (r.playlists.artwork_uris (empty.id).length == 0 && r.playlists.artwork (empty.id) == null);
        r.playlists.append (empty.id, songs[0].id);
        assert (r.playlists.artwork_uris (empty.id).length == 1);
        var live = r.catalog.save_media ("lllllllllll", "live", "Live fixture", null, true, covers[4]);
        r.playlists.append (empty.id, live.id);
        assert (r.playlists.artwork_uris (empty.id).length == 1);
    });
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    Test.init (ref args);
    var loop = new MainLoop (); int result = 0;
    exercise.begin ((source, response) => {
        try { exercise.end (response); }
        catch (Error e) { stderr.printf ("Playlist cover selection failed: %s\n", e.message); result = 1; }
        loop.quit ();
    }); loop.run (); return result;
}
