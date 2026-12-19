// Explicit opt-in integration check: real helpers, UI, coordinator, storage and renderer.
using Anthology;
private async void delay () {
    Timeout.add (250, () => { delay.callback (); return Source.REMOVE; });
    yield;
}
private async void exercise (Adw.Application app) throws Error {
    string directory = DirUtils.make_tmp ("anthology-live-ui-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new HelperProvider ();
    var player = new MpvBackend ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    var window = new Anthology.Window (app, c, provider, player.view);
    window.present ();
    try {
        window.video.search.text = "Beethoven";
        yield window.video.find ();
        assert (window.video.state_name == "results" && window.video.result_count > 0);
        window.lookup_action ("section").activate (new Variant.string ("music"));
        window.music.search.text = "Beethoven";
        yield window.music.find ();
        assert (window.music.state_name == "results" && window.music.result_count > 0);
        var found = yield provider.request ("music", "music_search", "Beethoven");
        MediaItem? artist = null;
        foreach (var node in found.get_array_member ("items").get_elements ()) {
            var item = new MediaItem.from_json (node.get_object ());
            if (item.kind == "artist") { artist = item; break; }
        }
        assert (artist != null);
        window.music.show_item (artist);
        while (window.music.working) yield delay ();
        var detail = yield provider.request ("music", "artist", artist.id);
        assert (detail.get_array_member ("albums").get_length () > 0);
        var album = new MediaItem.from_json (detail.get_array_member ("albums").get_object_element (0));
        window.music.show_item (album);
        while (window.music.working) yield delay ();
        var tracks = yield provider.request ("music", "album", album.id);
        assert (tracks.get_array_member ("items").get_length () > 0);
        stdout.printf ("Live application browsing passed: video, music, artist, album.\n");
        window.show_player ();
        yield delay ();
        var item = new MediaItem ("dQw4w9WgXcQ", "video", "Public playback sample");
        yield c.add (item, "video", true);
        int64 deadline = get_monotonic_time () + 30 * 1000000;
        while ((!c.loaded || player.position < 2) && get_monotonic_time () < deadline) yield delay ();
        assert (c.loaded && player.position >= 2 && player.audio_tracks > 0 && player.video_width > 0);
        c.seek (20);
        player.speed (1.25);
        while (player.position < 19 && get_monotonic_time () < deadline) yield delay ();
        assert (player.position >= 19 && player.current_speed == 1.25);
        window.show_browser ();
        yield c.add (new MediaItem ("dQw4w9WgXcQ", "song", "Public audio sample"), "music");
        yield c.select ("music", 0);
        deadline = get_monotonic_time () + 30 * 1000000;
        while ((!c.loaded || player.position < 2) && get_monotonic_time () < deadline) yield delay ();
        assert (c.loaded && player.position >= 2 && player.audio_tracks > 0);
        yield c.select ("video", 0);
        deadline = get_monotonic_time () + 30 * 1000000;
        while ((!c.loaded || player.position < 19) && get_monotonic_time () < deadline) yield delay ();
        assert (c.loaded && player.position >= 19);
        stdout.printf ("Live application playback passed: video, music, seek, speed, mode switching, saved position.\n");
    } finally {
        yield window.prepare_close ();
        yield c.close ();
        window.destroy ();
        try { yield library.close (); } catch (Error e) { PlaybackCoordinator.diagnostic (e); }
    }
    library = yield Storage.Library.open (path);
    player = new MpvBackend ();
    c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    assert (c.video.tracks.length == 1 && c.music.tracks.length == 1 && c.video.seconds >= 19 && !c.loaded);
    window = new Anthology.Window (app, c, provider, player.view);
    window.present ();
    window.show_player ();
    yield delay ();
    yield c.select ("video", 0);
    int64 deadline = get_monotonic_time () + 30 * 1000000;
    while ((!c.loaded || player.position < 19) && get_monotonic_time () < deadline) yield delay ();
    assert (c.loaded && player.position >= 19);
    yield window.prepare_close ();
    yield c.close ();
    window.destroy ();
    yield library.close ();
    FileUtils.unlink (path);
    FileUtils.unlink (path + "-wal");
    FileUtils.unlink (path + "-shm");
    DirUtils.remove (directory);
    stdout.printf ("Live application restart/resume passed.\n");
}
int main (string[] args) {
    if (args.length != 2 || args[1] != "--live") {
        stderr.printf ("Pass --live to contact public providers and open playback windows.\n"); return 2;
    }
    NetworkProxy.capture_environment ();
    Adw.init ();
    var app = new Adw.Application ("com.vysp3r.Anthology.LiveCheck", ApplicationFlags.NON_UNIQUE);
    int result = 1;
    app.activate.connect (() => {
        app.hold ();
        exercise.begin (app, (obj, res) => {
            try { exercise.end (res); result = 0; }
            catch (Error e) { PlaybackCoordinator.diagnostic (e); }
            app.release (); app.quit ();
        });
    });
    app.run ({args[0]});
    return result;
}
