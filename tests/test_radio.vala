using Anthology;

class RadioProvider : FakeProvider {
    public int radio_calls;
    public int batch;
    public bool offline;
    public bool invalid;
    public bool no_songs;
    public bool waiting;

    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        if (operation != "related") return yield base.request (mode, operation, value, cancel);
        assert (mode == "music" && value == "aaaaaaaaaaa");
        radio_calls++;
        if (waiting) {
            Timeout.add (50, () => { request.callback (); return Source.REMOVE; }); yield;
        }
        if (cancel != null) cancel.set_error_if_cancelled ();
        if (offline) throw new HelperError.NETWORK ("Fixture offline");
        var parser = new Json.Parser ();
        parser.load_from_data ("""{"items":[
            {"id":"aaaaaaaaaaa","kind":"song","title":"Seed","is_live":false,"shorts_status":"unknown","creators":[]},
            {"id":"bbbbbbbbbbb","kind":"song","title":"Related","is_live":false,"shorts_status":"unknown","creators":[]},
            {"id":"bbbbbbbbbbb","kind":"song","title":"Duplicate","is_live":false,"shorts_status":"unknown","creators":[]},
            {"id":"ccccccccccc","kind":"video","title":"Video","is_live":false,"shorts_status":"regular","creators":[]},
            {"id":"ddddddddddd","kind":"song","title":"Live","is_live":true,"shorts_status":"unknown","creators":[]},
            {"id":"eeeeeeeeeee","kind":"song","title":"Unavailable","unavailable":true,"is_live":false,"shorts_status":"unknown","creators":[]},
            {"id":"fffffffffff","kind":"song","title":"Hidden artist","is_live":false,"shorts_status":"unknown","creators":[{"id":"UChidden","name":"Hidden"}]},
            {"id":"ggggggggggg","kind":"song","title":"Dismissed","is_live":false,"shorts_status":"unknown","creators":[]}
        ],"continuation":null,"complete":true}""");
        var result = parser.get_root ().get_object ();
        if (batch > 0) result.get_array_member ("items").get_object_element (1).set_string_member ("id", "hhhhhhhhhhh");
        if (invalid) result.get_array_member ("items").get_object_element (0).set_string_member ("shorts_status", "short");
        if (no_songs) result.set_array_member ("items", new Json.Array ());
        return result;
    }
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-radio-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new RadioProvider ();
    var player = new FakePlayer ();
    var c = new PlaybackCoordinator (library, provider, player);
    yield c.restore ();
    yield c.configure_music_preload (0);
    yield library.run ((r) => {
        var artist = r.catalog.save_creator ("UChidden", "artist", "Hidden");
        r.activity.hide_creator (artist.id, "music");
        var media = r.catalog.save_media ("ggggggggggg", "song", "Dismissed");
        r.activity.dismiss_media (media.id, "music");
    });
    var seed = new MediaItem ("aaaaaaaaaaa", "song", "Seed");
    yield c.add (new MediaItem ("zzzzzzzzzzz", "song", "Previous queue"), "music", true);
    player.seconds = 43;
    string previous = c.music.current;
    yield c.start_radio (new MediaItem ("aaaaaaaaaaa", "video", "Not music"));
    assert (provider.radio_calls == 0);
    provider.offline = true;
    yield c.start_radio (seed);
    assert (c.loaded && player.seconds == 43 && c.music.current == previous && c.radio_seed == null);
    provider.offline = false; provider.invalid = true;
    yield c.start_radio (seed);
    assert (c.loaded && c.music.current == previous && c.music.tracks.length == 1);
    provider.invalid = false; provider.no_songs = true;
    yield c.start_radio (seed);
    assert (c.loaded && c.music.current == previous);
    provider.no_songs = false;
    yield c.options ("music", true, "all");
    yield c.start_radio (seed);
    assert (c.loaded && c.radio_seed == seed && c.current_item.id == seed.id);
    assert (c.music.tracks.length == 2 && c.music.tracks[1].item.id == "bbbbbbbbbbb");
    assert (!c.music.shuffle && c.music.repeat_mode == "off" && !c.autoplay_music && player.seconds == 0);
    int calls = provider.radio_calls;
    yield c.advance (true);
    assert (c.current_item.id == "bbbbbbbbbbb" && provider.radio_calls == calls);
    // Explicitly queued songs win over another radio request.
    yield c.add (new MediaItem ("iiiiiiiiiii", "song", "Explicit next"), "music");
    yield c.advance (true);
    assert (c.current_item.id == "iiiiiiiiiii" && provider.radio_calls == calls);
    provider.batch = 1;
    yield c.advance ();
    assert (c.loaded && c.current_item.id == "hhhhhhhhhhh" && c.music.tracks.length == 4);
    assert (provider.radio_calls == calls + 1);
    // Duplicate-only responses terminate without repeating existing songs.
    yield c.advance (true);
    assert (!c.loaded && c.music.tracks.length == 4 && c.radio_seed == seed);
    provider.offline = true;
    yield c.advance ();
    assert (!c.loaded && c.music.tracks.length == 4);
    provider.offline = false;
    yield c.select ("music", 0);
    c.stop_radio ();
    assert (c.radio_seed == null && c.loaded && c.music.tracks.length == 4);
    yield c.start_radio (seed);
    yield c.add (new MediaItem ("jjjjjjjjjjj", "song", "Chosen song"), "music", true);
    assert (c.radio_seed == null && c.current_item.id == "jjjjjjjjjjj");
    yield c.start_radio (seed);
    yield c.play_collection ({new MediaItem ("kkkkkkkkkkk", "song", "Album")}, "music");
    assert (c.radio_seed == null && c.music.tracks.length == 1);
    yield c.start_radio (seed);
    // Heard radio candidates stay excluded after replacing the queue. An
    // exhausted restart preserves the explicitly selected collection.
    assert (c.music.tracks.length == 1 && c.current_item.id == "kkkkkkkkkkk");
    yield c.close (); yield library.close ();
    library = yield Storage.Library.open (path);
    c = new PlaybackCoordinator (library, provider, new FakePlayer ());
    yield c.restore ();
    assert (!c.loaded && c.radio_seed == null && c.music.tracks.length == 1 && c.music.tracks[0].item.id == "kkkkkkkkkkk");
    // Closing during a radio fetch cancels it before it replaces the saved queue.
    provider.waiting = true;
    calls = provider.radio_calls;
    bool done = false;
    c.start_radio.begin (seed, () => { done = true; });
    assert (c.busy && provider.radio_calls == calls + 1);
    yield c.close ();
    assert (done && !c.busy && c.music.tracks.length == 1 && c.music.tracks[0].item.id == "kkkkkkkkkkk");
    yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/music/radio", () => {
        var loop = new MainLoop ();
        exercise.begin ((o, result) => {
            try { exercise.end (result); } catch (Error e) { error ("Radio fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
