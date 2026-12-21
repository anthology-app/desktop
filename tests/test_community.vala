using Anthology;

private class FixtureCommunity : CommunityService {
    public int calls;
    public Cancellable active;
    public string last_url;
    public string response;
    public bool slow;
    public bool release_response;
    public bool waiting;
    public FixtureCommunity (Storage.Library library) { base (library); }
    public override async Json.Node get_json (string url, Cancellable cancel) throws Error {
        calls++; last_url = url; active = cancel;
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

private async void test_concurrency (Storage.Library library) throws Error {
    var service = new FixtureCommunity (library);
    yield service.configure (true, true, null, false, true, false);
    service.response = "{}";
    // Warm the start interval so both duplicates arrive before a slot opens.
    yield service.branding ("zzzzzzzzzzz", new Cancellable ());
    service.slow = true;
    int completed = 0;
    bool cancelled = false;
    Cancellable? first = null;
    foreach (string id in new string[] {"aaaaaaaaaaa", "aaaaaaaaaaa", "bbbbbbbbbbb"}) {
        var caller = new Cancellable ();
        if (first == null) first = caller;
        service.branding.begin (id, caller, false, (obj, res) => {
            try { service.branding.end (res); }
            catch (IOError.CANCELLED expected) { cancelled = true; }
            catch (Error e) { assert_not_reached (); }
            completed++;
        });
    }
    Timeout.add (950, () => { test_concurrency.callback (); return Source.REMOVE; }); yield;
    int started = service.calls - 1;
    first.cancel ();
    while (!cancelled) { Timeout.add (5, () => { test_concurrency.callback (); return Source.REMOVE; }); yield; }
    stdout.printf ("DeArrow starts after 950 ms: %d\n", started);
    service.release_response = true;
    while (completed != 3) {
        Timeout.add (5, () => { test_concurrency.callback (); return Source.REMOVE; }); yield;
    }
    assert (started == 2 && service.calls == 3 && completed == 3);
    assert (service.cached_branding ("aaaaaaaaaaa") != null);
    // Cancelling the last consumer must stop shared work even if the
    // transport delays its cancellation acknowledgement.
    service.release_response = false; cancelled = false;
    var solo = new Cancellable ();
    service.branding.begin ("ccccccccccc", solo, false, (obj, res) => {
        try { service.branding.end (res); assert_not_reached (); }
        catch (IOError.CANCELLED expected) { cancelled = true; }
        catch (Error e) { assert_not_reached (); }
    });
    while (!service.waiting) { Timeout.add (5, () => { test_concurrency.callback (); return Source.REMOVE; }); yield; }
    solo.cancel ();
    while (!cancelled) { Timeout.add (5, () => { test_concurrency.callback (); return Source.REMOVE; }); yield; }
    assert (service.active.is_cancelled ());
    service.release_response = true;
    yield service.close ();
}

private async void test_votes (Storage.Library library) throws Error {
    var service = new FixtureCommunity (library);
    yield service.configure (false, true);
    int notifications = 0;
    service.dislikes_changed.connect (() => { notifications++; });
    service.slow = true;
    service.response = """{"id":"aaaaaaaaaaa","likes":7,"dislikes":3}""";
    var left = new Cancellable ();
    var right = new Cancellable ();
    bool cancelled = false, finished = false;
    service.vote_counts.begin ("aaaaaaaaaaa", left, (obj, res) => {
        try { service.vote_counts.end (res); assert_not_reached (); }
        catch (IOError.CANCELLED expected) { cancelled = true; }
        catch (Error e) { assert_not_reached (); }
    });
    service.vote_counts.begin ("aaaaaaaaaaa", right, (obj, res) => {
        try { assert (service.vote_counts.end (res).dislikes == 3); }
        catch (Error e) { assert_not_reached (); }
        finished = true;
    });
    left.cancel ();
    yield service.configure (true, true, {"intro"}, true, true, false, {"intro"});
    while (!cancelled) { Timeout.add (5, () => { test_votes.callback (); return Source.REMOVE; }); yield; }
    assert (notifications == 0 && !finished && service.calls == 1);
    service.release_response = true;
    while (!finished) { Timeout.add (5, () => { test_votes.callback (); return Source.REMOVE; }); yield; }
    assert ((yield service.vote_counts ("aaaaaaaaaaa", right)).likes == 7 && service.calls == 1);
    service.slow = false;
    foreach (string id in new string[] {"bbbbbbbbbbb", "ccccccccccc", "ddddddddddd"}) {
        int before = service.calls;
        service.response = id == "bbbbbbbbbbb" ? "null" : id == "ccccccccccc" ? "{" : "{}";
        for (int i = 0; i < 2; i++) {
            try { yield service.vote_counts (id, right); assert_not_reached (); }
            catch (IOError.FAILED expected) {}
        }
        assert (service.calls == before + 1);
    }
    service.slow = true; service.release_response = false; cancelled = false;
    service.vote_counts.begin ("eeeeeeeeeee", right, (obj, res) => {
        try { service.vote_counts.end (res); assert_not_reached (); }
        catch (IOError.CANCELLED expected) { cancelled = true; }
        catch (Error e) { assert_not_reached (); }
    });
    while (!service.waiting) { Timeout.add (5, () => { test_votes.callback (); return Source.REMOVE; }); yield; }
    yield service.configure (true, false);
    assert (notifications == 1 && service.active.is_cancelled ());
    service.release_response = true;
    while (!cancelled) { Timeout.add (5, () => { test_votes.callback (); return Source.REMOVE; }); yield; }
    var restored = new CommunityService (library);
    yield restored.restore ();
    assert (restored.skip_categories.length == 1 && restored.skip_categories[0] == "intro");
    assert (restored.manual_categories.length == 1 && restored.manual_categories[0] == "intro");
    int before = service.calls;
    yield service.configure (true, false, {}, false);
    assert ((yield service.sponsors ("aaaaaaaaaaa", right)).length == 0 && service.calls == before);
    yield service.configure (true, false, {}, true);
    service.response = "[]";
    yield service.sponsors ("aaaaaaaaaaa", right);
    assert (service.last_url.contains ("?category=poi_highlight&actionType=poi") && service.calls == before + 1);
    yield restored.close ();
    yield service.close ();
}

private void test_cache () {
    var pool = new CommunityPool (2);
    var a = new CommunityLookup ();
    var b = new CommunityLookup ();
    var c = new CommunityLookup ();
    pool.remember ("a", a); pool.remember ("b", b); pool.remember ("c", c);
    assert (pool.cache["a"] == null && pool.cache["b"] == b && pool.cache["c"] == c);
    a.votes = new VoteCounts ();
    a.checked_at = get_monotonic_time () - 299 * TimeSpan.SECOND;
    assert (a.fresh ());
    a.checked_at -= 2 * TimeSpan.SECOND;
    assert (!a.fresh ());
    b.checked_at = get_monotonic_time () - 44 * TimeSpan.SECOND;
    assert (b.fresh ());
    b.checked_at -= 2 * TimeSpan.SECOND;
    assert (!b.fresh ());
    c.failures = 1; c.checked_at = get_monotonic_time () - 16 * TimeSpan.SECOND;
    assert (!c.fresh ());
    c.failures = 2; assert (c.fresh ());
    assert (CommunityService.retry_delay ("90") == 90);
    assert (CommunityService.retry_delay ("invalid") == 60);
    assert (CommunityService.retry_delay ("") == 60);
    assert (CommunityService.retry_delay ("+5") == 60);
    assert (CommunityService.retry_delay ("0") == 1);
    assert (CommunityService.retry_delay ("90000") == 86400);
    assert (CommunityService.retry_delay (null) == 60);
    string date = Soup.date_time_to_string (new DateTime.now_utc ().add_minutes (2), Soup.DateFormat.HTTP);
    assert (CommunityService.retry_delay (date) >= 119 && CommunityService.retry_delay (date) <= 120);
}

// Exercise the real Soup transport through a non-forwarding loopback proxy.
private async void test_transport (Storage.Library library) throws Error {
    var proxy = new Soup.Server ("server-header", "Anthology fixture", null);
    uint status = 200;
    int hits = 0;
    string body = "";
    proxy.add_handler (null, (server, message, path, query) => {
        hits++;
        assert (message.get_method () == "GET");
        message.set_status (status, null);
        if (status == 302) message.get_response_headers ().replace ("Location", "/unexpected");
        if (status == 429 || status == 503) message.get_response_headers ().replace ("Retry-After", "90");
        message.set_response ("application/json", Soup.MemoryUse.COPY, body.data);
    });
    proxy.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
    var network = NetworkProxy.get_default ();
    yield network.configure (library, "custom", proxy.get_uris ().data.to_string ());
    string target = "http://127.0.0.1:1/fixture";
    var cancel = new Cancellable ();
    var service = new CommunityService (library);
    // JSON-GLib returns a truncated C string for an embedded escaped NUL.
    foreach (string escape in new string[] {"\\u0000", "\\0", "\\00", "\\000"}) {
        body = """{"id":"aaaaaaaaaaa%swrong","dislikes":42}""".printf (escape);
        try {
            var response = yield service.get_json (target, cancel);
            CommunityService.parse_votes (response, "aaaaaaaaaaa");
            assert_not_reached ();
        } catch (IOError.INVALID_DATA expected) {}
    }
    body = """{"title":"literal \\u0000"}""";
    assert ((yield service.get_json (target, cancel)).get_object ().get_string_member ("title") == "literal \\u0000");
    body = string.nfill (512 * 1024 + 1, ' ');
    try { yield service.get_json (target, cancel); assert_not_reached (); }
    catch (IOError.INVALID_DATA expected) {}
    body = "{}";
    status = 302;
    try { yield service.get_json (target, cancel); assert_not_reached (); }
    catch (IOError.FAILED expected) {}
    assert (hits == 7);
    foreach (uint code in new uint[] {429, 503}) {
        status = code;
        int before = hits;
        try { yield service.get_json (target, cancel); assert_not_reached (); }
        catch (IOError.FAILED expected) {}
        try { yield service.get_json (target + "/other", cancel); assert_not_reached (); }
        catch (IOError.BUSY expected) {}
        assert (hits == before + 1);
        yield service.close ();
        service = new CommunityService (library);
    }
    yield service.close ();
    proxy.disconnect ();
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
    service.response = """{"id":"bbbbbbbbbbb","dislikes":1234}""";
    assert ((yield service.vote_counts ("bbbbbbbbbbb", cancel)).likes == -1);
    assert ((yield service.dislike_count ("aaaaaaaaaaa", cancel)) == 1234);
    foreach (string response in new string[] {
        "{\"id\":\"bbbbbbbbbbb\",\"dislikes\":5}", "{\"id\":\"aaaaaaaaaaa\",\"dislikes\":-1}",
        "{\"id\":\"aaaaaaaaaaa\",\"dislikes\":\"5\"}", "[]"}) {
        var parser = new Json.Parser (); parser.load_from_data (response);
        try { CommunityService.parse_votes (parser.get_root (), "aaaaaaaaaaa"); assert_not_reached (); }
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
    var locked = new Json.Parser ();
    locked.load_from_data ("""{"aaaaaaaaaaa":{"titles":[{"title":"Locked","original":false,"locked":true,"votes":-1}]}}""");
    assert (CommunityService.parse_branding (locked.get_root (), "aaaaaaaaaaa").title == "Locked");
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
    service.branding.begin ("ccccccccccc", cancel, false, (obj, res) => {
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
    yield test_concurrency (library);
    yield test_votes (library);
    test_cache ();
    yield test_transport (library);
    yield service.close (); yield restored.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

int main (string[] args) {
    NetworkProxy.capture_environment ();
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
