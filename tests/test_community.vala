using Anthology;

private class FixtureCommunity : CommunityService {
    public int calls;
    public string last_url;
    public string response;
    public bool slow;
    public bool release_response;
    public bool waiting;
    public FixtureCommunity (Storage.Library library) { base (library); }
    public override async Json.Node get_json (string url, Cancellable cancel) throws Error {
        calls++; last_url = url;
        string payload = response;
        if (slow) {
            waiting = true;
            while (!release_response) {
                Timeout.add (5, () => { get_json.callback (); return Source.REMOVE; }); yield;
            }
            waiting = false;
        }
        cancel.set_error_if_cancelled ();
        var parser = new Json.Parser (); parser.load_from_data (payload);
        return parser.get_root ().copy ();
    }
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-community-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var service = new FixtureCommunity (library);
    var cancel = new Cancellable ();
    yield service.restore ();
    assert (!service.sponsorblock && !service.dislikes);
    assert (!service.dearrow_titles && !service.dearrow_thumbnails && !service.highlights);
    assert ((yield service.branding ("aaaaaaaaaaa", cancel)).title == null && service.calls == 0);
    assert ((yield service.sponsors ("aaaaaaaaaaa", cancel)).length == 0 && service.calls == 0);
    try { yield service.dislike_count ("aaaaaaaaaaa", cancel); assert_not_reached (); }
    catch (IOError.NOT_SUPPORTED expected) {}
    assert (service.calls == 0);
    yield service.configure (true, true);
    service.response = """[
      {"videoID":"bbbbbbbbbbb","segments":[{"segment":[0,120],"category":"sponsor","actionType":"skip"}]},
      {"videoID":"aaaaaaaaaaa","segments":[
        {"segment":[10,20],"category":"sponsor","actionType":"skip","videoDuration":120},
        null,
        {"segment":[18,25],"category":"sponsor","actionType":"skip","videoDuration":120},
        {"segment":[30,40],"category":"intro","actionType":"skip"},
        {"segment":[40,50],"category":"sponsor","actionType":"mute"},
        {"segment":[-1,50],"category":"sponsor","actionType":"skip"},
        {"segment":[80,70],"category":"sponsor","actionType":"skip"},
        {"segment":[60,"invalid"],"category":"sponsor","actionType":"skip"}
      ]}
    ]""";
    var segments = yield service.sponsors ("aaaaaaaaaaa", cancel);
    assert (segments.length == 2 && !service.last_url.contains ("aaaaaaaaaaa"));
    string hash = Checksum.compute_for_string (ChecksumType.SHA256, "aaaaaaaaaaa").substring (0, 4);
    assert (service.last_url.contains ("/skipSegments/" + hash));
    assert (CommunityService.skip_target (segments, 12, 120) == 25);
    assert (CommunityService.skip_target (segments, 9, 120) == 9);
    assert (CommunityService.skip_target (segments, 25, 120) == 25);
    assert (CommunityService.skip_target (segments, 12, 140) == 12);
    service.response = """{"id":"aaaaaaaaaaa","likes":9876,"dislikes":1234}""";
    var counts = yield service.vote_counts ("aaaaaaaaaaa", cancel);
    assert (counts.likes == 9876 && counts.dislikes == 1234);
    service.response = """{"id":"aaaaaaaaaaa","dislikes":1234}""";
    assert ((yield service.vote_counts ("aaaaaaaaaaa", cancel)).likes == -1);
    assert ((yield service.dislike_count ("aaaaaaaaaaa", cancel)) == 1234);
    foreach (string response in new string[] {
        "{\"id\":\"bbbbbbbbbbb\",\"dislikes\":5}", "{\"id\":\"aaaaaaaaaaa\",\"dislikes\":-1}",
        "{\"id\":\"aaaaaaaaaaa\",\"dislikes\":\"5\"}", "[]"}) {
        service.response = response;
        try { yield service.dislike_count ("aaaaaaaaaaa", cancel); assert_not_reached (); }
        catch (IOError.INVALID_DATA expected) {}
    }
    int calls = service.calls;
    assert ((yield service.sponsors ("invalid", cancel)).length == 0 && service.calls == calls);
    var restored = new CommunityService (library);
    yield restored.restore ();
    assert (restored.sponsorblock && restored.dislikes);
    // A preference change cancels only its own service. In particular, changing
    // RYD cannot silently lose the current video's pending sponsor segments.
    service.slow = true;
    service.response = """[{"videoID":"aaaaaaaaaaa","segments":[{"segment":[10,20],"category":"sponsor","actionType":"skip"}]}]""";
    bool finished = false;
    bool cancelled = false;
    service.sponsors.begin ("aaaaaaaaaaa", cancel, (obj, res) => {
        try { assert (service.sponsors.end (res).length == 1); }
        catch (Error e) { cancelled = true; }
        finished = true;
    });
    assert (service.waiting);
    yield service.configure (true, false);
    service.release_response = true;
    while (!finished) {
        Timeout.add (5, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    assert (!cancelled);
    finished = false;
    service.release_response = false;
    service.sponsors.begin ("aaaaaaaaaaa", cancel, (obj, res) => {
        try { service.sponsors.end (res); }
        catch (IOError.CANCELLED expected) { cancelled = true; }
        catch (Error e) { assert_not_reached (); }
        finished = true;
    });
    assert (service.waiting);
    yield service.configure (false, false);
    yield service.configure (true, false);
    service.release_response = true;
    while (!finished) {
        Timeout.add (5, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    assert (cancelled);
    service.slow = false;
    yield service.configure (true, false, {"sponsor", "intro", "outro", "selfpromo", "music_offtopic"}, true, true, true);
    service.response = """[{"videoID":"aaaaaaaaaaa","segments":[
        {"segment":[0,10],"category":"intro","actionType":"skip","videoDuration":120},
        {"segment":[10,20],"category":"sponsor","actionType":"skip","videoDuration":120},
        {"segment":[20,30],"category":"filler","actionType":"skip","videoDuration":120},
        {"segment":[40,40],"category":"poi_highlight","actionType":"poi","videoDuration":120},
        {"segment":[50,50],"category":"sponsor","actionType":"skip"},
        {"segment":[60,65],"category":"poi_highlight","actionType":"poi"}
    ]}]""";
    segments = yield service.sponsors ("aaaaaaaaaaa", cancel);
    assert (segments.length == 3 && segments[2].action == "poi");
    assert (service.last_url.contains ("category=intro") && service.last_url.contains ("category=poi_highlight"));
    assert (!service.last_url.contains ("filler") && !service.last_url.contains ("aaaaaaaaaaa"));
    assert (CommunityService.skip_target (segments, 5, 120) == 20);
    assert (CommunityService.skip_target (segments, 25, 120) == 25);
    assert (CommunityService.skip_target (segments, 40, 120) == 40);
    service.response = """{"aaaaaaaaaaa":{
        "titles":[{"title":">Clear >title & details","original":false,"votes":3,"locked":false}],
        "thumbnails":[{"timestamp":42.5,"original":false,"votes":0}],"videoDuration":120},
        "bbbbbbbbbbb":{"titles":[{"title":"Wrong video","original":false,"votes":10}]}}""";
    var branding = yield service.branding ("aaaaaaaaaaa", cancel);
    assert (branding.title == "Clear title & details" && branding.timestamp == 42.5);
    assert (!service.last_url.contains ("aaaaaaaaaaa") && service.last_url.contains ("/branding/" + hash));
    string thumbnail = branding.thumbnail_uri ("aaaaaaaaaaa");
    assert (CommunityService.valid_thumbnail_uri (thumbnail));
    assert (!MediaItem.valid_artwork_uri (thumbnail)); // Provider metadata cannot inject community endpoints.
    calls = service.calls;
    assert (service.cached_branding ("aaaaaaaaaaa") == branding && service.calls == calls);
    assert (service.cached_branding ("invalid") == null && service.cached_branding ("ccccccccccc") == null);
    branding.checked_at -= 301000000;
    assert (service.cached_branding ("aaaaaaaaaaa") == null);
    branding.checked_at = get_monotonic_time ();
    assert ((yield service.branding ("aaaaaaaaaaa", cancel)) == branding && service.calls == calls);
    assert ((yield service.branding ("invalid", cancel)).title == null && service.calls == calls);
    foreach (string invalid_uri in new string[] {thumbnail + "&url=https://example.invalid", thumbnail + "\n",
        "http://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=aaaaaaaaaaa&time=1",
        "https://dearrow-thumb.ajay.app.evil.invalid/api/v1/getThumbnail?videoID=aaaaaaaaaaa&time=1"})
        assert (!CommunityService.valid_thumbnail_uri (invalid_uri));
    foreach (string invalid_branding in new string[] {
        "null", "[]", "{}", "{\"bbbbbbbbbbb\":{\"titles\":[{\"title\":\"Wrong video\",\"votes\":1,\"original\":false}]}}",
        "{\"aaaaaaaaaaa\":{\"titles\":[{\"title\":\"Untrusted\",\"votes\":-1,\"original\":false}],\"thumbnails\":[{\"timestamp\":-1,\"votes\":0,\"original\":false}]}}",
        "{\"aaaaaaaaaaa\":{\"titles\":[{\"title\":\"Original wins\",\"votes\":5,\"original\":true},{\"title\":\"Do not use\",\"votes\":1,\"original\":false}],\"thumbnails\":[{\"timestamp\":200,\"votes\":0,\"original\":false}],\"videoDuration\":120}}"}) {
        var parser = new Json.Parser (); parser.load_from_data (invalid_branding);
        var rejected = CommunityService.parse_branding (parser.get_root (), "aaaaaaaaaaa");
        assert (rejected.title == null && rejected.timestamp == -1);
    }
    yield restored.restore ();
    assert (restored.dearrow_titles && restored.dearrow_thumbnails && restored.highlights);
    assert ("intro" in restored.skip_categories && !("filler" in restored.skip_categories));
    service.slow = true; service.release_response = false; finished = false; cancelled = false;
    service.branding.begin ("ccccccccccc", cancel, (obj, res) => {
        try { service.branding.end (res); }
        catch (IOError.CANCELLED expected) { cancelled = true; }
        catch (Error e) { assert_not_reached (); }
        finished = true;
    });
    while (!service.waiting) {
        Timeout.add (5, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    yield service.configure (true, false, null, null, false, false);
    assert (service.cached_branding ("aaaaaaaaaaa") == null);
    service.release_response = true;
    while (!finished) {
        Timeout.add (5, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    assert (cancelled);
    yield service.configure (false, false);
    yield service.close (); yield restored.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    Test.init (ref args);
    int result = 1;
    var loop = new MainLoop ();
    exercise.begin ((obj, res) => {
        try { exercise.end (res); result = 0; }
        catch (Error e) { stderr.printf ("Community service check failed (%d).\n", e.code); }
        loop.quit ();
    });
    loop.run (); return result;
}
