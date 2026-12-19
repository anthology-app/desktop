using Anthology;

private class NormalizationPlayer : FakePlayer {
    public bool normalized;
    public bool normalized_at_load;
    public bool reject;
    public override bool set_normalization (bool enabled) {
        if (enabled && reject) return false;
        normalized = enabled; return true;
    }
    public override void load (Json.Object resolution, bool paused = false) {
        normalized_at_load = normalized;
        base.load (resolution, paused);
    }
    public void reject_filter () { normalized = false; normalization_failed (); }
}

private async void delay () { Timeout.add (5, () => { delay.callback (); return Source.REMOVE; }); yield; }

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-normalization-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var player = new NormalizationPlayer ();
    var coordinator = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield coordinator.restore (); yield coordinator.configure_music_preload (0);
    assert (!coordinator.music_normalization);
    yield coordinator.configure_music_normalization (true);
    assert (coordinator.music_normalization && !player.normalized && player.loads == 0);
    var song = new MediaItem ("aaaaaaaaaaa", "song", "Normalized song");
    yield coordinator.add (song, "music", true);
    assert (coordinator.loaded && player.normalized_at_load && player.normalized);
    yield coordinator.add (new MediaItem ("bbbbbbbbbbb", "video", "Ordinary video"), "video", true);
    assert (coordinator.loaded && !player.normalized_at_load && !player.normalized && coordinator.music_normalization);
    yield coordinator.add (new MediaItem ("ccccccccccc", "live", "Live Music"), "music", true);
    assert (coordinator.loaded && !player.normalized_at_load && !player.normalized);
    yield coordinator.add (song, "music", true);
    assert (player.normalized_at_load);
    yield coordinator.close (); yield library.close ();

    library = yield Storage.Library.open (path);
    player = new NormalizationPlayer ();
    coordinator = new PlaybackCoordinator (library, new FakeProvider (), player);
    yield coordinator.restore (); yield coordinator.configure_music_preload (0);
    assert (coordinator.music_normalization && !coordinator.loaded && player.loads == 0);
    yield coordinator.add (song, "music", true);
    assert (coordinator.loaded && player.normalized_at_load);
    player.seconds = 37; player.volume = 0.42;
    int loads = player.loads, stops = player.stops, notices = 0;
    coordinator.message.connect (() => { notices++; });

    // A pending enable write must not restore true after an async filter failure.
    bool configured = false;
    coordinator.configure_music_normalization.begin (true, (o, r) => {
        try { coordinator.configure_music_normalization.end (r); }
        catch (Error e) { error ("Normalization preference failed: %s", e.message); }
        configured = true;
    });
    player.reject_filter (); player.reject_filter ();
    while (!configured) yield delay ();
    yield library.run ((r) => { assert (r.state.setting ("music_normalization") == "false"); });
    assert (!coordinator.music_normalization && !player.normalized && notices == 1);
    assert (coordinator.loaded && !player.stopped && player.loads == loads && player.stops == stops);
    assert (player.seconds == 37 && player.volume == 0.42 && coordinator.playback_error == "");

    // An unsupported backend also disables the optional filter without reloads.
    player.reject = true;
    yield coordinator.configure_music_normalization (true);
    yield library.run ((r) => { assert (r.state.setting ("music_normalization") == "false"); });
    assert (!coordinator.music_normalization && notices == 2 && player.loads == loads && player.stops == stops);
    yield coordinator.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    yield library.run ((r) => { assert (r.state.setting ("music_normalization") == "false"); });
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    assert (DirUtils.remove (directory) == 0);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/music/normalization/preference-modes-and-optional-failure", () => {
        var loop = new MainLoop ();
        exercise.begin ((o, r) => {
            try { exercise.end (r); } catch (Error e) { error ("Normalization fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
