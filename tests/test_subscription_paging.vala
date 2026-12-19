using Anthology;

private const string CHANNEL_A = "UCpagingA";
private const string CHANNEL_B = "UCpagingB";
private const int64 BASE_DATE = 1800000000;

private string video_id (int number) { return "%011d".printf (number); }

private Json.Object upload (int number, string channel = CHANNEL_A, int64 published = BASE_DATE, string? title = null) {
    var result = new Json.Object ();
    result.set_string_member ("id", video_id (number));
    result.set_string_member ("kind", "video");
    result.set_string_member ("title", title ?? "Fixture upload %03d".printf (number));
    result.set_boolean_member ("is_live", false);
    result.set_string_member ("shorts_status", "regular");
    result.set_string_member ("published_text", new DateTime.from_unix_utc (published).format ("%Y-%m-%dT%H:%M:%SZ"));
    var creators = new Json.Array ();
    var creator = new Json.Object ();
    creator.set_string_member ("id", channel);
    creator.set_string_member ("name", channel == CHANNEL_A ? "Alpha channel" : "Beta channel");
    creators.add_object_element (creator);
    result.set_array_member ("creators", creators);
    return result;
}

private Json.Object response (Json.Object[] uploads, string? next = null) {
    var result = new Json.Object ();
    var items = new Json.Array ();
    foreach (var item in uploads) items.add_object_element (item);
    result.set_array_member ("items", items);
    result.set_string_member ("title", "Fixture channel");
    result.set_boolean_member ("complete", next == null);
    if (next == null) result.set_null_member ("continuation");
    else result.set_string_member ("continuation", next);
    return result;
}

private class PagingReply : Object {
    public Json.Object? payload;
    public Error? failure;
    public PagingReply (Json.Object? payload, Error? failure = null) { this.payload = payload; this.failure = failure; }
}

private class PagingProvider : Provider {
    private HashTable<string, PagingReply> replies = new HashTable<string, PagingReply> (str_hash, str_equal);
    public string[] channels = {};
    public string[] cursors = {};
    public int calls;
    public int active;
    public int peak;
    public int cancelled;
    public bool gated;
    public bool released;
    public bool ignore_cancellation;

    private static string key (string channel, string? cursor) { return channel + ":" + (cursor ?? ""); }
    public void set_page (string channel, string? cursor, Json.Object payload) {
        replies[key (channel, cursor)] = new PagingReply (payload);
    }
    public void set_failure (string channel, string? cursor, Error error) {
        replies[key (channel, cursor)] = new PagingReply (null, error);
    }

    public override async Json.Object request (string mode, string operation, string identity, Cancellable? cancel = null) throws Error {
        return yield request_page (mode, operation, identity, null, cancel);
    }

    public override async Json.Object request_page (string mode, string operation, string identity,
                                                  Json.Object? options = null, Cancellable? cancel = null) throws Error {
        assert (mode == "video" && operation == "channel");
        assert (options != null && options.has_member ("limit") && options.get_int_member ("limit") <= 50);
        string? cursor = options.has_member ("continuation") ? options.get_string_member ("continuation") : null;
        var reply = replies[key (identity, cursor)];
        if (reply == null) throw new HelperError.INVALID_REQUEST ("Missing synthetic paging response");
        channels += identity; cursors += cursor ?? ""; calls++; active++; peak = int.max (peak, active);
        try {
            while (gated && !released) {
                if (!ignore_cancellation && cancel != null) cancel.set_error_if_cancelled ();
                Timeout.add (5, () => { request_page.callback (); return Source.REMOVE; }); yield;
            }
            if (!ignore_cancellation && cancel != null) cancel.set_error_if_cancelled ();
            if (reply.failure != null) throw reply.failure.copy ();
            var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (reply.payload);
            return node.copy ().get_object ();
        } catch (IOError.CANCELLED error) { cancelled++; throw error; }
        finally { active--; }
    }
}

private class PagingCall : Object {
    public bool done;
    public bool added;
    public Error? failure;
    public async void run (SubscriptionPager pager, Cancellable? cancel = null) {
        try { added = yield pager.load_more (cancel); }
        catch (Error error) { failure = error; }
        done = true;
    }
}

private async void tick () { Timeout.add (5, () => { tick.callback (); return Source.REMOVE; }); yield; }

private async void wait_call (PagingCall call) {
    int64 deadline = get_monotonic_time () + 5000000;
    while (!call.done && get_monotonic_time () < deadline) yield tick ();
    assert (call.done);
}

private async void wait_started (PagingProvider provider) {
    int64 deadline = get_monotonic_time () + 5000000;
    while (provider.active == 0 && get_monotonic_time () < deadline) yield tick ();
    assert (provider.active > 0);
}

private async void wait_idle (SubscriptionPager pager) {
    int64 deadline = get_monotonic_time () + 5000000;
    while (pager.working && get_monotonic_time () < deadline) yield tick ();
    assert (!pager.working);
}

private bool contains (MediaItem[] items, int number) {
    foreach (var item in items) if (item.id == video_id (number)) return true;
    return false;
}

private class PagingFixture : Object {
    public string directory;
    public string path;
    public Storage.Library library;
    public PagingProvider provider = new PagingProvider ();
    public SubscriptionPager pager;
    public HashTable<string, string> owners = new HashTable<string, string> (str_hash, str_equal);

    public async void open () throws Error {
        directory = DirUtils.make_tmp ("anthology-subscription-paging-XXXXXX");
        path = Path.build_filename (directory, "library.sqlite3");
        library = yield Storage.Library.open (path);
        yield follow ();
        pager = new SubscriptionPager (library, provider);
    }

    public async void follow (string channel = CHANNEL_A) throws Error {
        yield library.run ((r) => {
            var creator = r.catalog.save_creator (channel, "channel", channel == CHANNEL_A ? "Alpha channel" : "Beta channel");
            owners[channel] = creator.id;
            r.catalog.follow (creator.id);
        });
    }

    public async void seed (int number, string channel = CHANNEL_A, int64 date = BASE_DATE, string? title = null) throws Error {
        yield library.run ((r) => {
            var item = new MediaItem.from_json (upload (number, channel, date, title));
            var media = LibraryService.save_item (r, item, "video");
            r.catalog.link_creator (media.id, owners[channel]);
            r.state.cache ("feed." + owners[channel] + "." + item.id, media.id, get_real_time () + 90 * (int64) 86400000000);
        });
    }

    public async void stop_pager () {
        pager.stop ();
        int64 deadline = get_monotonic_time () + 5000000;
        while (pager.working && get_monotonic_time () < deadline) yield tick ();
        assert (!pager.working);
    }

    public async void reopen () throws Error {
        yield stop_pager ();
        yield library.close ();
        library = yield Storage.Library.open (path);
        pager = new SubscriptionPager (library, provider);
    }

    public async void close () throws Error {
        yield stop_pager ();
        yield library.close ();
        FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm");
        assert (DirUtils.remove (directory) == 0);
    }
}

private async void cache_first_and_ordered_merge () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.seed (0, CHANNEL_A, BASE_DATE, "Delta latest");
    var initial = yield fixture.pager.page ();
    assert (initial.length == 1 && fixture.provider.calls == 0 && !fixture.pager.working);
    fixture.provider.set_page (CHANNEL_A, null, response ({
        upload (0, CHANNEL_A, BASE_DATE, "Delta latest"),
        upload (1, CHANNEL_A, BASE_DATE - 86400, "Alpha older"),
        upload (2, CHANNEL_A, BASE_DATE - 172800, "Charlie older"),
        upload (2, CHANNEL_A, BASE_DATE - 172800, "Charlie older")
    }, "fixture-next"));
    fixture.provider.set_page (CHANNEL_A, "fixture-next", response ({upload (3, CHANNEL_A, BASE_DATE - 259200, "Bravo oldest")}));
    for (int batch = 0; batch < 3 && fixture.pager.has_more; batch++) {
        int calls = fixture.provider.calls;
        yield fixture.pager.load_more ();
        assert (fixture.provider.calls - calls <= 2);
    }
    var items = yield fixture.pager.page ();
    assert (items.length == 4 && fixture.provider.calls == 2 && !fixture.pager.has_more);
    for (int i = 0; i < items.length; i++) assert (items[i].id == video_id (i));
    var filtered = yield fixture.pager.page ("ALPHA OLDER");
    assert (filtered.length == 1 && filtered[0].id == video_id (1));
    var sorted = yield fixture.pager.page ("", "title", 2, 1);
    assert (sorted.length == 2 && sorted[0].id == video_id (3) && sorted[1].id == video_id (2));
    var channel_match = yield fixture.pager.page ("Alpha channel");
    assert (channel_match.length == 4);
    int completed_calls = fixture.provider.calls;
    yield fixture.pager.load_more ();
    assert (fixture.provider.calls == completed_calls);
    yield fixture.close ();
}

private async void restart_checkpoint () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.seed (0);
    fixture.provider.set_page (CHANNEL_A, null, response ({upload (0), upload (1, CHANNEL_A, BASE_DATE - 86400)}, "fixture-two"));
    fixture.provider.set_page (CHANNEL_A, "fixture-two", response ({upload (2, CHANNEL_A, BASE_DATE - 172800)}, "fixture-three"));
    fixture.provider.set_page (CHANNEL_A, "fixture-three", response ({upload (3, CHANNEL_A, BASE_DATE - 259200)}));
    yield fixture.pager.load_more ();
    string checkpoint = "";
    yield fixture.library.run ((r) => {
        var cursor = r.state.subscription_cursor (fixture.owners[CHANNEL_A]);
        assert (cursor != null && !cursor.exhausted && cursor.entry_count >= 2);
        checkpoint = cursor.continuation;
    });
    int calls = fixture.provider.calls;
    yield fixture.reopen ();
    var local = yield fixture.pager.page ();
    assert (local.length >= 2 && fixture.provider.calls == calls);
    yield fixture.pager.load_more ();
    assert (fixture.provider.cursors[calls] == checkpoint);
    for (int batch = 0; batch < 2 && fixture.pager.has_more && !contains (yield fixture.pager.page (), 3); batch++)
        yield fixture.pager.load_more ();
    assert (contains (yield fixture.pager.page (), 3));
    yield fixture.close ();
}

private async void date_frontier_and_batch_bound () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.follow (CHANNEL_B);
    yield fixture.seed (0, CHANNEL_A, BASE_DATE - 86400);
    yield fixture.seed (10, CHANNEL_B, BASE_DATE - 20 * 86400);
    fixture.provider.set_page (CHANNEL_A, null, response ({upload (1, CHANNEL_A, BASE_DATE - 2 * 86400)}));
    fixture.provider.set_page (CHANNEL_B, null, response ({upload (11, CHANNEL_B, BASE_DATE - 21 * 86400)}));
    yield fixture.pager.load_more ();
    assert (fixture.provider.calls > 0 && fixture.provider.calls <= 2 && fixture.provider.channels[0] == CHANNEL_A);
    if (fixture.pager.has_more) yield fixture.pager.load_more ();
    assert (fixture.provider.calls == 2 && fixture.provider.peak <= 2);
    var items = yield fixture.pager.page ();
    assert (items.length == 4 && items[0].id == video_id (0) && items[1].id == video_id (1));
    yield fixture.close ();
}

private async void duplicate_and_empty_pages () throws Error {
    foreach (bool empty in new bool[] {false, true}) {
        var fixture = new PagingFixture (); yield fixture.open ();
        yield fixture.seed (0);
        fixture.provider.set_page (CHANNEL_A, null, response (empty ? new Json.Object[0] : new Json.Object[] {upload (0)}, "fixture-two"));
        fixture.provider.set_page (CHANNEL_A, "fixture-two", response (empty ? new Json.Object[0] : new Json.Object[] {upload (0)}, "fixture-three"));
        fixture.provider.set_page (CHANNEL_A, "fixture-three", response ({upload (1, CHANNEL_A, BASE_DATE - 86400)}));
        yield fixture.pager.load_more ();
        // No automatic request chain should walk an arbitrary number of empty
        // or already-known pages. An explicit retry may follow the bookmark.
        assert (fixture.provider.calls > 0 && fixture.provider.calls <= 2 && !fixture.pager.automatic && fixture.pager.has_more);
        var local = yield fixture.pager.page ();
        assert (local.length == 1 && local[0].id == video_id (0));
        for (int batch = 0; batch < 2 && fixture.pager.has_more && !contains (yield fixture.pager.page (), 1); batch++)
            yield fixture.pager.load_more ();
        assert (fixture.provider.calls == 3 && fixture.provider.cursors[1] == "fixture-two" && fixture.provider.cursors[2] == "fixture-three");
        assert (contains (yield fixture.pager.page (), 1));
        yield fixture.close ();
    }
}

private async void repeated_cursor_stops () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.seed (0);
    fixture.provider.set_page (CHANNEL_A, null, response ({upload (1, CHANNEL_A, BASE_DATE - 86400)}, "fixture-loop"));
    fixture.provider.set_page (CHANNEL_A, "fixture-loop", response ({upload (2, CHANNEL_A, BASE_DATE - 172800)}, "fixture-loop"));
    for (int batch = 0; batch < 3 && fixture.pager.has_more; batch++) {
        try { yield fixture.pager.load_more (); } catch (HelperError.PROTOCOL expected) {}
        assert (fixture.provider.calls <= 2);
    }
    assert (!fixture.pager.automatic || !fixture.pager.has_more);
    assert (contains (yield fixture.pager.page (), 1));
    yield fixture.close ();
}

private async void stale_cursor_restarts_once () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.seed (0);
    yield fixture.library.run ((r) => {
        string creator = fixture.owners[CHANNEL_A];
        var saved = r.catalog.find_media (video_id (0));
        assert (r.state.cache_subscription_page (creator, r.catalog.follow_identity (creator), null,
            "fixture-stale", false, {saved.id}, saved.published_at));
    });
    fixture.provider.set_failure (CHANNEL_A, "fixture-stale", new HelperError.INVALID_REQUEST ("Expired synthetic bookmark"));
    fixture.provider.set_page (CHANNEL_A, null, response ({upload (0), upload (1, CHANNEL_A, BASE_DATE - 86400)}));
    yield fixture.pager.load_more ();
    assert (fixture.provider.calls == 2 && fixture.provider.cursors[0] == "fixture-stale" && fixture.provider.cursors[1] == "");
    assert (contains (yield fixture.pager.page (), 1));
    yield fixture.close ();
}

private async void network_backoff_preserves_content () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.seed (0);
    fixture.provider.set_failure (CHANNEL_A, null, new HelperError.NETWORK ("Synthetic offline response"));
    try { yield fixture.pager.load_more (); assert_not_reached (); } catch (HelperError.NETWORK expected) {}
    assert (fixture.provider.calls == 1);
    try { yield fixture.pager.load_more (); } catch (Error expected) {}
    assert (fixture.provider.calls == 1);
    assert (contains (yield fixture.pager.page (), 0));
    yield fixture.library.run ((r) => { assert (r.state.subscription_cursor (fixture.owners[CHANNEL_A]) == null); });
    yield fixture.close ();
}

private async void bounded_disk_retains_visit () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.library.run ((r) => { r.state.set_setting ("metadata_cache_entries", "128"); });
    yield fixture.seed (0);
    Json.Object[] first = {}, second = {}, third = {};
    for (int i = 0; i < 10; i++) first += upload (i, CHANNEL_A, BASE_DATE - i * 86400);
    for (int i = 10; i < 40; i++) second += upload (i, CHANNEL_A, BASE_DATE - i * 86400);
    for (int i = 40; i < 50; i++) third += upload (i, CHANNEL_A, BASE_DATE - i * 86400);
    fixture.provider.set_page (CHANNEL_A, null, response (first, "fixture-two"));
    fixture.provider.set_page (CHANNEL_A, "fixture-two", response (second, "fixture-three"));
    fixture.provider.set_page (CHANNEL_A, "fixture-three", response (third));
    for (int batch = 0; batch < 4 && fixture.pager.has_more; batch++) yield fixture.pager.load_more ();
    assert ((yield fixture.pager.page ()).length == 50 && fixture.provider.calls == 3);
    yield fixture.seed (100, CHANNEL_A, BASE_DATE + 86400, "Latest channel refresh");
    var visible = yield fixture.pager.page ();
    assert (visible.length == 51 && visible[0].id == video_id (100) && contains (visible, 49));
    yield fixture.library.run ((r) => {
        var saved = r.state.subscription_cursor (fixture.owners[CHANNEL_A]);
        assert (saved != null && saved.continuation == "fixture-two");
        assert (r.state.cache_count () <= 128 && saved.entry_count == 10);
    });
    yield fixture.reopen ();
    int calls = fixture.provider.calls;
    yield fixture.pager.load_more ();
    assert (fixture.provider.cursors[calls] == "fixture-two");
    yield fixture.close ();
}

private async void unsubscribe_and_refollow_race () throws Error {
    foreach (bool refollow in new bool[] {false, true}) {
        var fixture = new PagingFixture (); yield fixture.open ();
        yield fixture.seed (0);
        fixture.provider.set_page (CHANNEL_A, null, response ({upload (1, CHANNEL_A, BASE_DATE - 86400)}));
        fixture.provider.gated = true; fixture.provider.ignore_cancellation = true;
        var request = new PagingCall (); request.run.begin (fixture.pager);
        yield wait_started (fixture.provider);
        yield fixture.library.run ((r) => {
            string creator = fixture.owners[CHANNEL_A];
            r.catalog.follow (creator, false);
            if (refollow) r.catalog.follow (creator);
        });
        fixture.provider.set_page (CHANNEL_A, null, response ({upload (2, CHANNEL_A, BASE_DATE - 172800)}));
        fixture.provider.released = true;
        yield wait_call (request);
        var visible = yield fixture.pager.page ();
        assert (!contains (visible, 1));
        if (!refollow) assert (visible.length == 0);
        yield fixture.library.run ((r) => {
            assert (r.catalog.find_media (video_id (1)) == null);
            if (!refollow) assert (r.state.subscription_cursor (fixture.owners[CHANNEL_A]) == null);
        });
        yield fixture.close ();
    }
}

private async void cancellation_and_shutdown () throws Error {
    foreach (bool stop in new bool[] {false, true}) {
        var fixture = new PagingFixture (); yield fixture.open ();
        yield fixture.seed (0);
        fixture.provider.set_page (CHANNEL_A, null, response ({upload (1, CHANNEL_A, BASE_DATE - 86400)}));
        fixture.provider.gated = true;
        var cancel = new Cancellable ();
        var request = new PagingCall (); request.run.begin (fixture.pager, cancel);
        yield wait_started (fixture.provider);
        assert (fixture.pager.working);
        if (stop) fixture.pager.stop (); else cancel.cancel ();
        yield wait_call (request);
        yield wait_idle (fixture.pager);
        assert (request.failure is IOError.CANCELLED && fixture.provider.cancelled == 1 && !fixture.pager.working);
        yield fixture.library.run ((r) => {
            assert (r.state.subscription_cursor (fixture.owners[CHANNEL_A]) == null);
            assert (r.catalog.find_media (video_id (1)) == null);
        });
        yield fixture.close ();
    }
}

private async void clear_cache_discards_checkpoint () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.seed (0);
    fixture.provider.set_page (CHANNEL_A, null, response ({upload (0), upload (1, CHANNEL_A, BASE_DATE - 86400)}, "fixture-two"));
    fixture.provider.set_page (CHANNEL_A, "fixture-two", response ({upload (2, CHANNEL_A, BASE_DATE - 172800)}, "fixture-three"));
    fixture.provider.set_page (CHANNEL_A, "fixture-three", response ({upload (3, CHANNEL_A, BASE_DATE - 259200)}));
    yield fixture.pager.load_more ();
    yield fixture.library.run ((r) => {
        assert (r.state.subscription_cursor (fixture.owners[CHANNEL_A]) != null);
        r.state.clear_cache ();
        assert (r.state.subscription_cursor (fixture.owners[CHANNEL_A]) == null);
    });
    yield fixture.reopen ();
    assert ((yield fixture.pager.page ()).length == 0);
    int calls = fixture.provider.calls;
    yield fixture.pager.load_more ();
    assert (fixture.provider.cursors[calls] == "");
    yield fixture.close ();
}

private async void shared_requests_keep_remaining_consumer () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.seed (0);
    fixture.provider.set_page (CHANNEL_A, null, response ({upload (1, CHANNEL_A, BASE_DATE - 86400)}));
    fixture.provider.gated = true;
    var first_cancel = new Cancellable ();
    var first = new PagingCall (); var second = new PagingCall ();
    first.run.begin (fixture.pager, first_cancel);
    second.run.begin (fixture.pager, new Cancellable ());
    yield wait_started (fixture.provider);
    first_cancel.cancel ();
    yield wait_call (first);
    assert (first.failure is IOError.CANCELLED && !second.done && fixture.provider.active == 1 && fixture.provider.cancelled == 0);
    fixture.provider.released = true;
    yield wait_call (second); yield wait_idle (fixture.pager);
    assert (second.failure == null && second.added && fixture.provider.calls == 1 && fixture.provider.cancelled == 0);
    assert (contains (yield fixture.pager.page (), 1));
    yield fixture.close ();
}

private async void visit_has_a_fixed_memory_bound () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.seed (0);
    for (int batch = 0; batch < SubscriptionPager.MAX_SESSION_ITEMS / 50 + 1; batch++) {
        Json.Object[] items = {};
        for (int i = 0; i < 50; i++) {
            int number = batch * 50 + i;
            items += upload (number, CHANNEL_A, BASE_DATE - number * 60);
        }
        string? cursor = batch == 0 ? null : "fixture-batch-" + batch.to_string ();
        fixture.provider.set_page (CHANNEL_A, cursor, response (items, "fixture-batch-" + (batch + 1).to_string ()));
    }
    for (int batch = 0; batch < SubscriptionPager.MAX_SESSION_ITEMS / 50 + 2 && fixture.pager.has_more; batch++)
        yield fixture.pager.load_more ();
    assert (!fixture.pager.has_more);
    int calls = fixture.provider.calls;
    assert (calls <= SubscriptionPager.MAX_SESSION_ITEMS / 50 + 1);
    var items = yield fixture.pager.page ("", "recent", SubscriptionPager.MAX_SESSION_ITEMS + 100);
    assert (items.length <= SubscriptionPager.MAX_SESSION_ITEMS + 1 && contains (items, 0));
    yield fixture.pager.load_more ();
    assert (fixture.provider.calls == calls);
    yield fixture.close ();
}

private async void reopened_pages_survive_other_archive_eviction () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.follow (CHANNEL_B);
    yield fixture.seed (0);
    yield fixture.seed (100, CHANNEL_B, BASE_DATE - 40 * 86400);
    yield fixture.library.run ((r) => {
        r.state.set_setting ("metadata_cache_entries", "128");
        string owner = fixture.owners[CHANNEL_A];
        string[] ids = {};
        for (int i = 1; i <= 20; i++) {
            var item = new MediaItem.from_json (upload (i, CHANNEL_A, BASE_DATE - i * 86400));
            var saved = LibraryService.save_item (r, item, "video");
            ids += saved.id;
            if (i == 1) {
                // A collaborator remains followed, and a like keeps this
                // metadata alive after A's archive references are evicted.
                r.catalog.link_creator (saved.id, fixture.owners[CHANNEL_B]);
                r.catalog.like (saved.id, "video");
            }
        }
        assert (r.state.cache_subscription_page (owner, r.catalog.follow_identity (owner), null, null,
            true, ids, BASE_DATE - 20 * 86400));
        var sources = r.catalog.subscription_sources (ids[0]);
        assert (sources.length == 1 && sources[0].id == owner);
    });
    yield fixture.reopen ();
    var before = yield fixture.pager.page ();
    assert (contains (before, 1) && fixture.provider.calls == 0);
    Json.Object[] older_b = {};
    for (int i = 200; i < 220; i++) older_b += upload (i, CHANNEL_B, BASE_DATE - (i - 150) * 86400);
    fixture.provider.set_page (CHANNEL_B, null, response (older_b));
    yield fixture.pager.load_more ();
    assert (fixture.provider.calls == 1 && fixture.provider.channels[0] == CHANNEL_B);
    yield fixture.library.run ((r) => {
        assert (r.state.subscription_cursor (fixture.owners[CHANNEL_A]) == null);
        assert (r.state.subscription_cursor (fixture.owners[CHANNEL_B]) != null);
    });
    var retained = yield fixture.pager.page ();
    assert (contains (retained, 1) && contains (retained, 219));
    assert (!fixture.pager.has_more);
    int completed = fixture.provider.calls;
    yield fixture.pager.load_more ();
    assert (fixture.provider.calls == completed && !fixture.pager.has_more);
    yield fixture.library.run ((r) => { r.catalog.follow (fixture.owners[CHANNEL_A], false); });
    var after = yield fixture.pager.page ();
    assert (!contains (after, 1) && contains (after, 219));
    yield fixture.library.run ((r) => {
        var saved = r.catalog.find_media (video_id (1));
        assert (saved != null && r.catalog.is_liked (saved.id, "video"));
        assert (r.catalog.is_followed (CHANNEL_B, "channel"));
        bool linked = false;
        foreach (var creator in r.catalog.creators_for_media (saved.id)) if (creator.service_id == CHANNEL_B) linked = true;
        assert (linked && r.catalog.subscription_sources (saved.id).length == 0);
    });
    yield fixture.close ();
}

private async void undisplayed_evicted_prefix_can_be_fetched_again () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.follow (CHANNEL_B);
    yield fixture.seed (0);
    yield fixture.seed (100, CHANNEL_B, BASE_DATE - 40 * 86400);
    yield fixture.library.run ((r) => {
        r.state.set_setting ("metadata_cache_entries", "128");
        string owner = fixture.owners[CHANNEL_A];
        string[] ids = {};
        for (int i = 1; i <= 20; i++) {
            var item = new MediaItem.from_json (upload (i, CHANNEL_A, BASE_DATE - i * 86400));
            ids += LibraryService.save_item (r, item, "video").id;
        }
        assert (r.state.cache_subscription_page (owner, r.catalog.follow_identity (owner), null, null,
            true, ids, BASE_DATE - 20 * 86400));
    });
    yield fixture.reopen ();
    var filtered = yield fixture.pager.page ("Beta channel");
    assert (filtered.length == 1 && filtered[0].id == video_id (100) && fixture.provider.calls == 0);
    Json.Object[] older_b = {}, older_a = {};
    for (int i = 200; i < 220; i++) older_b += upload (i, CHANNEL_B, BASE_DATE - (i - 150) * 86400);
    for (int i = 1; i <= 20; i++) older_a += upload (i, CHANNEL_A, BASE_DATE - i * 86400);
    fixture.provider.set_page (CHANNEL_B, null, response (older_b));
    fixture.provider.set_page (CHANNEL_A, null, response (older_a));
    yield fixture.pager.load_more ();
    assert (fixture.provider.calls == 1 && fixture.provider.channels[0] == CHANNEL_B);
    yield fixture.library.run ((r) => { assert (r.state.subscription_cursor (fixture.owners[CHANNEL_A]) == null); });
    var before = yield fixture.pager.page ();
    assert (!contains (before, 1) && contains (before, 219) && fixture.pager.has_more);
    yield fixture.pager.load_more ();
    assert (fixture.provider.calls == 2 && fixture.provider.channels[1] == CHANNEL_A && fixture.provider.cursors[1] == "");
    var restored = yield fixture.pager.page ();
    assert (contains (restored, 1) && contains (restored, 20) && contains (restored, 219));
    assert (!fixture.pager.has_more);
    yield fixture.pager.load_more ();
    assert (fixture.provider.calls == 2 && !fixture.pager.has_more);
    yield fixture.close ();
}

private async void merged_creator_sort_precedes_offset () throws Error {
    var fixture = new PagingFixture (); yield fixture.open ();
    yield fixture.follow (CHANNEL_B);
    yield fixture.library.run ((r) => {
        // Legacy records reconstruct their byline from linked creators. The
        // SQL fallback uses the first creator, while the displayed byline
        // includes both; slicing before the final merge would choose wrongly.
        var legacy = r.catalog.save_media (video_id (1), "video", "Alpha legacy", null, false,
            null, null, null, BASE_DATE - 86400);
        r.catalog.link_creator (legacy.id, fixture.owners[CHANNEL_A]);
        r.catalog.link_creator (legacy.id, fixture.owners[CHANNEL_B]);
        r.state.cache ("feed." + fixture.owners[CHANNEL_A] + "." + legacy.service_id, legacy.id,
            get_real_time () + 90 * (int64) 86400000000);
    });
    yield fixture.seed (2, CHANNEL_A, BASE_DATE - 172800, "Zulu plain");
    var first = yield fixture.pager.page ("", "creator", 1);
    var second = yield fixture.pager.page ("", "creator", 1, 1);
    assert (first.length == 1 && first[0].id == video_id (2));
    assert (second.length == 1 && second[0].id == video_id (1));
    assert (fixture.provider.calls == 0);
    yield fixture.close ();
}

private delegate void StartScenario (AsyncReadyCallback? callback);
private delegate void EndScenario (AsyncResult result) throws Error;
private void check (StartScenario start, EndScenario finish) {
    var loop = new MainLoop ();
    start ((object, result) => {
        try { finish (result); }
        catch (Error failure) { error ("Subscription paging fixture failed (domain=%u code=%d)", failure.domain, failure.code); }
        loop.quit ();
    }); loop.run ();
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/subscription-paging/cache-first-ordered-merge", () => { check ((cb) => { cache_first_and_ordered_merge.begin (cb); }, (result) => { cache_first_and_ordered_merge.end (result); }); });
    Test.add_func ("/subscription-paging/restart-checkpoint", () => { check ((cb) => { restart_checkpoint.begin (cb); }, (result) => { restart_checkpoint.end (result); }); });
    Test.add_func ("/subscription-paging/date-frontier-batch-bound", () => { check ((cb) => { date_frontier_and_batch_bound.begin (cb); }, (result) => { date_frontier_and_batch_bound.end (result); }); });
    Test.add_func ("/subscription-paging/duplicate-empty-stop-automatic", () => { check ((cb) => { duplicate_and_empty_pages.begin (cb); }, (result) => { duplicate_and_empty_pages.end (result); }); });
    Test.add_func ("/subscription-paging/repeated-cursor-stop", () => { check ((cb) => { repeated_cursor_stops.begin (cb); }, (result) => { repeated_cursor_stops.end (result); }); });
    Test.add_func ("/subscription-paging/stale-cursor-bounded-restart", () => { check ((cb) => { stale_cursor_restarts_once.begin (cb); }, (result) => { stale_cursor_restarts_once.end (result); }); });
    Test.add_func ("/subscription-paging/network-backoff", () => { check ((cb) => { network_backoff_preserves_content.begin (cb); }, (result) => { network_backoff_preserves_content.end (result); }); });
    Test.add_func ("/subscription-paging/bounded-disk-retains-visit", () => { check ((cb) => { bounded_disk_retains_visit.begin (cb); }, (result) => { bounded_disk_retains_visit.end (result); }); });
    Test.add_func ("/subscription-paging/unsubscribe-refollow-late-response", () => { check ((cb) => { unsubscribe_and_refollow_race.begin (cb); }, (result) => { unsubscribe_and_refollow_race.end (result); }); });
    Test.add_func ("/subscription-paging/cancellation-shutdown", () => { check ((cb) => { cancellation_and_shutdown.begin (cb); }, (result) => { cancellation_and_shutdown.end (result); }); });
    Test.add_func ("/subscription-paging/clear-cache-checkpoint", () => { check ((cb) => { clear_cache_discards_checkpoint.begin (cb); }, (result) => { clear_cache_discards_checkpoint.end (result); }); });
    Test.add_func ("/subscription-paging/shared-request-consumer-cancellation", () => { check ((cb) => { shared_requests_keep_remaining_consumer.begin (cb); }, (result) => { shared_requests_keep_remaining_consumer.end (result); }); });
    Test.add_func ("/subscription-paging/visit-memory-bound", () => { check ((cb) => { visit_has_a_fixed_memory_bound.begin (cb); }, (result) => { visit_has_a_fixed_memory_bound.end (result); }); });
    Test.add_func ("/subscription-paging/reopened-visit-survives-archive-eviction", () => { check ((cb) => { reopened_pages_survive_other_archive_eviction.begin (cb); }, (result) => { reopened_pages_survive_other_archive_eviction.end (result); }); });
    Test.add_func ("/subscription-paging/merged-creator-sort-before-offset", () => { check ((cb) => { merged_creator_sort_precedes_offset.begin (cb); }, (result) => { merged_creator_sort_precedes_offset.end (result); }); });
    Test.add_func ("/subscription-paging/undisplayed-evicted-prefix-can-refetch", () => { check ((cb) => { undisplayed_evicted_prefix_can_be_fetched_again.begin (cb); }, (result) => { undisplayed_evicted_prefix_can_be_fetched_again.end (result); }); });
    return Test.run ();
}
