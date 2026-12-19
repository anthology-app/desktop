using Anthology;

private const string CHANNEL_ID = "UCfixture";
private const string OLD_DATE = "2026-11-01T12:00:00Z";
private const string NEW_DATE = "2026-11-07T12:00:00Z";

private Json.Object upload (string id, string date = NEW_DATE) {
    var item = new Json.Object ();
    item.set_string_member ("id", id); item.set_string_member ("kind", "video");
    item.set_string_member ("title", "Fixture upload " + id); item.set_boolean_member ("is_live", false);
    item.set_string_member ("shorts_status", "unknown"); item.set_string_member ("published_text", date);
    var creators = new Json.Array (); var creator = new Json.Object ();
    creator.set_string_member ("id", CHANNEL_ID); creator.set_string_member ("name", "Fixture channel");
    creators.add_object_element (creator); item.set_array_member ("creators", creators);
    return item;
}

private Json.Object page (string[] ids) {
    var result = new Json.Object (); var items = new Json.Array ();
    foreach (string id in ids) items.add_object_element (upload (id));
    result.set_string_member ("title", "Fixture channel"); result.set_array_member ("items", items);
    result.set_boolean_member ("complete", true); result.set_null_member ("continuation");
    return result;
}

private class SubscriptionProvider : Provider {
    public int calls;
    public int invalidations;
    public int gate_call;
    public bool release;
    public bool ignore_cancellation;
    public bool offline;
    public Json.Object[] pages = {page ({"aaaaaaaaaaa"})};

    public override void invalidate_browsing (string mode, string operation, string id) {
        assert (mode == "video" && operation == "channel" && id == CHANNEL_ID);
        invalidations++;
    }

    public override async Json.Object request (string mode, string operation, string id, Cancellable? cancel = null) throws Error {
        return yield request_page (mode, operation, id, null, cancel);
    }

    public override async Json.Object request_page (string mode, string operation, string id,
                                                  Json.Object? options = null, Cancellable? cancel = null) throws Error {
        assert (mode == "video" && operation == "channel" && id == CHANNEL_ID);
        assert (options == null);
        int position = calls++;
        var captured = pages[int.min (position, pages.length - 1)];
        while (position + 1 == gate_call && !release) {
            if (!ignore_cancellation && cancel != null) cancel.set_error_if_cancelled ();
            Timeout.add (5, () => { request_page.callback (); return Source.REMOVE; }); yield;
        }
        if (!ignore_cancellation && cancel != null) cancel.set_error_if_cancelled ();
        if (offline) throw new HelperError.NETWORK ("Offline fixture provider");
        return captured;
    }
}

private async void tick () { Timeout.add (5, () => { tick.callback (); return Source.REMOVE; }); yield; }

private async void settled (LibraryService service) {
    int64 deadline = get_monotonic_time () + 10000000;
    while (service.working && get_monotonic_time () < deadline) yield tick ();
    assert (!service.working);
}

private async void provider_started (SubscriptionProvider provider, int count = 1) {
    int64 deadline = get_monotonic_time () + 3000000;
    while (provider.calls < count && get_monotonic_time () < deadline) yield tick ();
    assert (provider.calls >= count);
}

private class SubscriptionFixture : Object {
    public string directory;
    public string path;
    public string creator;
    public Storage.Library library;
    public SubscriptionProvider provider = new SubscriptionProvider ();
    public LibraryService service;

    public async void open () throws Error {
        directory = DirUtils.make_tmp ("anthology-subscription-refresh-XXXXXX");
        path = Path.build_filename (directory, "library.sqlite3");
        library = yield Storage.Library.open (path);
        yield library.run ((r) => {
            creator = r.catalog.save_creator (CHANNEL_ID, "channel", "Fixture channel").id;
            r.catalog.follow (creator);
        });
        service = new LibraryService (library, provider);
    }

    public async void seed (string id, string date = OLD_DATE, double? duration = null, string kind = "video") throws Error {
        yield library.run ((r) => {
            var item = new MediaItem.from_json (upload (id, date));
            item.duration = duration; item.kind = kind; item.live = kind == "live";
            var media = LibraryService.save_item (r, item, "video");
            r.catalog.link_creator (media.id, creator);
            r.state.cache ("feed." + creator + "." + id, media.id, get_real_time () + 90 * (int64) 86400000000);
        });
    }

    public async void expire () throws Error {
        yield library.run ((r) => {
            var state = r.state.refresh_check (creator);
            state.next_attempt = 0; state.checked_at = get_real_time () - 120000000;
            r.state.save_refresh_check (creator, state);
        });
    }

    public async void reopen () throws Error {
        yield service.close (); yield library.close ();
        library = yield Storage.Library.open (path);
        service = new LibraryService (library, provider);
    }

    public async void close () throws Error {
        yield service.close (); yield library.close ();
        FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
    }
}

private async void persisted_freshness () throws Error {
    var fixture = new SubscriptionFixture (); yield fixture.open ();
    yield fixture.service.refresh (); yield settled (fixture.service);
    assert (fixture.provider.calls == 1);
    yield fixture.library.run ((r) => {
        var state = r.state.refresh_check (fixture.creator);
        assert (state.checked_at > 0 && state.failures == 0);
        assert (state.next_attempt - state.checked_at >= LibraryService.FRESH_SECONDS * (int64) 1000000);
        assert (state.next_attempt - state.checked_at < (LibraryService.FRESH_SECONDS + 2) * (int64) 1000000);
        assert (r.catalog.library_page ("video", "following").length == 1);
    });
    yield fixture.service.refresh (); yield settled (fixture.service);
    assert (fixture.provider.calls == 1);
    yield fixture.reopen ();
    yield fixture.service.refresh (); yield settled (fixture.service);
    assert (fixture.provider.calls == 1);
    yield fixture.expire ();
    yield fixture.service.refresh (); yield settled (fixture.service);
    assert (fixture.provider.calls == 2);
    yield fixture.service.refresh (true); yield settled (fixture.service);
    assert (fixture.provider.calls == 3 && fixture.provider.invalidations == 1);
    yield fixture.close ();
}

private async void merge_uploads () throws Error {
    var fixture = new SubscriptionFixture (); yield fixture.open ();
    yield fixture.seed ("aaaaaaaaaaa", OLD_DATE, 241);
    yield fixture.seed ("ccccccccccc", OLD_DATE, 83, "live");
    yield fixture.seed ("ddddddddddd");
    fixture.provider.pages = {page ({"bbbbbbbbbbb", "aaaaaaaaaaa", "aaaaaaaaaaa", "ccccccccccc"})};
    // Retain the original publication times of the older entries.
    fixture.provider.pages[0].get_array_member ("items").get_object_element (1).set_string_member ("published_text", OLD_DATE);
    fixture.provider.pages[0].get_array_member ("items").get_object_element (2).set_string_member ("published_text", OLD_DATE);
    fixture.provider.pages[0].get_array_member ("items").get_object_element (3).set_string_member ("published_text", OLD_DATE);
    yield fixture.service.refresh (); yield settled (fixture.service);
    assert (fixture.provider.calls == 1);
    yield fixture.library.run ((r) => {
        var items = r.catalog.library_page ("video", "following");
        assert (items.length == 4 && items[0].service_id == "bbbbbbbbbbb");
        assert (r.catalog.find_media ("aaaaaaaaaaa").duration == 241);
        var live = r.catalog.find_media ("ccccccccccc");
        assert (live.duration == 83 && !live.is_live && live.kind == "video");
        assert (r.state.feed (fixture.creator)[0].service_id == "bbbbbbbbbbb");
    });
    yield fixture.reopen ();
    yield fixture.library.run ((r) => { assert (r.catalog.library_page ("video", "following")[0].service_id == "bbbbbbbbbbb"); });
    yield fixture.close ();
}

private async void unsubscribe_during_fetch () throws Error {
    var fixture = new SubscriptionFixture (); yield fixture.open ();
    yield fixture.seed ("aaaaaaaaaaa");
    fixture.provider.pages = {page ({"bbbbbbbbbbb", "aaaaaaaaaaa"})};
    fixture.provider.gate_call = 1; fixture.provider.ignore_cancellation = true;
    yield fixture.service.refresh (); yield provider_started (fixture.provider);
    yield fixture.service.set_creator_followed (new MediaItem (CHANNEL_ID, "channel", "Fixture channel"), false);
    yield fixture.library.run ((r) => {
        assert (!r.catalog.is_followed (CHANNEL_ID, "channel"));
        assert (r.catalog.library_page ("video", "following").length == 0);
    });
    fixture.provider.release = true; yield settled (fixture.service);
    yield fixture.library.run ((r) => {
        assert (r.catalog.find_media ("bbbbbbbbbbb") == null);
        assert (r.catalog.library_page ("video", "following").length == 0);
    });
    yield fixture.reopen ();
    yield fixture.service.refresh (); yield settled (fixture.service);
    assert (fixture.provider.calls == 1);
    yield fixture.library.run ((r) => { assert (r.catalog.library_page ("video", "following").length == 0); });
    yield fixture.close ();
}

private async void follow_occurrence_race () throws Error {
    var fixture = new SubscriptionFixture (); yield fixture.open ();
    yield fixture.seed ("aaaaaaaaaaa");
    string? before = null;
    yield fixture.library.run ((r) => { before = r.catalog.follow_identity (fixture.creator); });
    fixture.provider.pages = {page ({"bbbbbbbbbbb", "aaaaaaaaaaa"})};
    fixture.provider.gate_call = 1; fixture.provider.ignore_cancellation = true;
    yield fixture.service.refresh (); yield provider_started (fixture.provider);
    var channel = new MediaItem (CHANNEL_ID, "channel", "Fixture channel");
    yield fixture.service.set_creator_followed (channel, false);
    yield fixture.service.set_creator_followed (channel, true);
    yield fixture.library.run ((r) => { assert (r.catalog.follow_identity (fixture.creator) != before); });
    fixture.provider.pages = {page ({"ccccccccccc", "aaaaaaaaaaa"})};
    fixture.provider.release = true;
    yield settled (fixture.service);
    assert (fixture.provider.calls == 2);
    yield fixture.library.run ((r) => {
        assert (r.catalog.is_followed (CHANNEL_ID, "channel"));
        assert (r.catalog.find_media ("bbbbbbbbbbb") == null);
        assert (r.catalog.find_media ("ccccccccccc") != null);
    });
    yield fixture.close ();
}

private async void temporary_failure_backoff () throws Error {
    var fixture = new SubscriptionFixture (); yield fixture.open ();
    yield fixture.seed ("aaaaaaaaaaa"); fixture.provider.offline = true;
    yield fixture.service.refresh (); yield settled (fixture.service);
    assert (fixture.provider.calls == 1);
    yield fixture.library.run ((r) => {
        var state = r.state.refresh_check (fixture.creator);
        assert (state.failures == 1 && state.checked_at == 0);
        assert (state.next_attempt > get_real_time () + 50000000);
        assert (r.catalog.library_page ("video", "following").length == 1);
    });
    yield fixture.service.refresh (); yield settled (fixture.service);
    assert (fixture.provider.calls == 1);
    yield fixture.reopen ();
    yield fixture.service.refresh (); yield settled (fixture.service);
    assert (fixture.provider.calls == 1);
    fixture.provider.offline = false;
    yield fixture.service.refresh (true); yield settled (fixture.service);
    assert (fixture.provider.calls == 2 && fixture.provider.invalidations == 1);
    yield fixture.library.run ((r) => {
        var state = r.state.refresh_check (fixture.creator);
        assert (state.failures == 0 && state.checked_at > 0);
    });
    yield fixture.close ();
}

private async void legacy_feed_state () throws Error {
    var fixture = new SubscriptionFixture (); yield fixture.open ();
    yield fixture.seed ("aaaaaaaaaaa");
    // Existing RSS state must not throttle the provider after a restart.
    Sqlite.Database db;
    assert (Sqlite.Database.open (fixture.path, out db) == Sqlite.OK);
    Sqlite.Statement insert;
    assert (db.prepare_v2 ("""
            INSERT INTO refresh_checks(id,checked_at,next_attempt,failures,fallback_until,retry_until,etag,last_modified)
            VALUES(?,?,?,1,?,?,?,?)
            """, -1, out insert) == Sqlite.OK);
    insert.bind_text (1, fixture.creator);
    insert.bind_int64 (2, get_real_time ());
    for (int i = 3; i <= 5; i++) insert.bind_int64 (i, get_real_time () + 86400000000);
    insert.bind_text (6, "fixture-etag");
    insert.bind_text (7, "Sat, 07 Nov 2026 12:00:00 GMT");
    assert (insert.step () == Sqlite.DONE);
    insert = null; db = null;
    yield fixture.reopen ();
    yield fixture.service.refresh (true); yield settled (fixture.service);
    assert (fixture.provider.calls == 1 && fixture.provider.invalidations == 1);
    yield fixture.library.run ((r) => {
        var state = r.state.refresh_check (fixture.creator);
        assert (state.failures == 0 && state.next_attempt < get_real_time () + 1810 * (int64) 1000000);
        assert (r.catalog.library_page ("video", "following").length == 1);
    });
    yield fixture.close ();
}

private async void unavailable_uploads () throws Error {
    var fixture = new SubscriptionFixture (); yield fixture.open ();
    yield fixture.seed ("aaaaaaaaaaa");
    fixture.provider.pages = {page ({"aaaaaaaaaaa", "bbbbbbbbbbb"})};
    fixture.provider.pages[0].get_array_member ("items").get_object_element (0).set_boolean_member ("unavailable", true);
    yield fixture.service.refresh (true); yield settled (fixture.service);
    yield fixture.library.run ((r) => {
        var uploads = r.catalog.library_page ("video", "following");
        assert (uploads.length == 1 && uploads[0].service_id == "bbbbbbbbbbb");
        foreach (var candidate in r.recommendations.rank ("video")) assert (candidate.media.service_id != "aaaaaaaaaaa");
    });
    yield fixture.reopen ();
    yield fixture.library.run ((r) => {
        var uploads = r.catalog.library_page ("video", "following");
        assert (uploads.length == 1 && uploads[0].service_id == "bbbbbbbbbbb");
    });
    yield fixture.close ();
}

private delegate void StartScenario (AsyncReadyCallback? callback);
private delegate void EndScenario (AsyncResult response) throws Error;

private void check (StartScenario start, EndScenario finish) {
    var loop = new MainLoop ();
    start ((object, response) => {
        try { finish (response); }
        catch (Error e) { error ("Subscription refresh fixture failed (domain=%u code=%d)", e.domain, e.code); }
        loop.quit ();
    }); loop.run ();
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/subscription-refresh/remove-unavailable-cached-uploads", () => { check ((callback) => { unavailable_uploads.begin (callback); }, (response) => { unavailable_uploads.end (response); }); });
    Test.add_func ("/subscription-refresh/persistent-freshness", () => { check ((callback) => { persisted_freshness.begin (callback); }, (response) => { persisted_freshness.end (response); }); });
    Test.add_func ("/subscription-refresh/merge-newest-deduplicate-preserve-metadata", () => { check ((callback) => { merge_uploads.begin (callback); }, (response) => { merge_uploads.end (response); }); });
    Test.add_func ("/subscription-refresh/unsubscribe-during-fetch", () => { check ((callback) => { unsubscribe_during_fetch.begin (callback); }, (response) => { unsubscribe_during_fetch.end (response); }); });
    Test.add_func ("/subscription-refresh/refollow-occurrence-race", () => { check ((callback) => { follow_occurrence_race.begin (callback); }, (response) => { follow_occurrence_race.end (response); }); });
    Test.add_func ("/subscription-refresh/network-failure-backoff", () => { check ((callback) => { temporary_failure_backoff.begin (callback); }, (response) => { temporary_failure_backoff.end (response); }); });
    Test.add_func ("/subscription-refresh/legacy-feed-state", () => { check ((callback) => { legacy_feed_state.begin (callback); }, (response) => { legacy_feed_state.end (response); }); });
    return Test.run ();
}
