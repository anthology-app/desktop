using Anthology;

class PagedProvider : Provider {
    public int calls;
    public int in_flight;
    public int peak;
    public bool fail;
    public bool partial;
    public bool hidden;
    public bool unsafe_page;
    public bool loop;
    public bool endless;
    public bool changed_order;
    public bool slow;
    public bool cancelled;
    public bool album_requested;
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        return yield request_page (mode, operation, value, null, cancel);
    }
    public override async Json.Object request_page (string mode, string operation, string value,
                                                  Json.Object? options = null, Cancellable? cancel = null) throws Error {
        calls++; in_flight++; peak = int.max (peak, in_flight);
        if (value.has_prefix ("MPRE")) { assert (operation == "album"); album_requested = true; }
        Timeout.add (slow ? 100 : 5, () => { request_page.callback (); return Source.REMOVE; });
        yield;
        in_flight--;
        if (cancel != null && cancel.is_cancelled ()) { cancelled = true; cancel.set_error_if_cancelled (); }
        bool second = options != null && options.has_member ("continuation");
        if (fail && second) throw new HelperError.NETWORK ("fixture");
        var items = new Json.Array ();
        if (operation == "channel" || operation == "artist") items.add_object_element (item ("aaaaaaaaaaa"));
        else if (changed_order) {
            if (second) items.add_object_element (item ("aaaaaaaaaaa"));
            else items.add_object_element (item ("ccccccccccc"));
        } else {
            items.add_object_element (item (second ? "bbbbbbbbbbb" : "aaaaaaaaaaa"));
            if (second) { var unavailable = item ("unavailable"); unavailable.set_boolean_member ("unavailable", true); items.add_object_element (unavailable); }
        }
        var result = new Json.Object ();
        result.set_array_member ("items", items);
        result.set_string_member ("title", "Fixture mirror");
        if (hidden && !second) result.set_int_member ("total_items", 99);
        result.set_boolean_member ("snapshot_safe", !(unsafe_page && !second));
        bool feed = operation == "channel" || operation == "artist";
        if (endless && !feed) result.set_string_member ("continuation", "fixture-next-" + calls.to_string ());
        else if ((!second || loop) && !feed) result.set_string_member ("continuation", "fixture-next");
        else result.set_null_member ("continuation");
        result.set_boolean_member ("complete", (second || feed) && !partial);
        return result;
    }
    private Json.Object item (string id) {
        var result = new Json.Object ();
        result.set_string_member ("id", id); result.set_string_member ("kind", "video");
        result.set_string_member ("title", "Fixture media"); result.set_boolean_member ("is_live", false);
        result.set_string_member ("shorts_status", "regular"); result.set_array_member ("creators", new Json.Array ());
        return result;
    }
}

private async void idle (LibraryService service) {
    while (service.working) {
        Timeout.add (5, () => { idle.callback (); return Source.REMOVE; }); yield;
    }
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-refresh-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    assert (LibraryService.playlist_id ("https://music.youtube.com/playlist?list=PLfixture&feature=share") == "PLfixture");
    assert (LibraryService.playlist_id ("https://www.youtube.com/playlist?list=PLfixture&label=Part%26list%3DPLother") == "PLfixture");
    assert (LibraryService.playlist_id ("https://www.youtube.com/playlist?list=PL%5Ffixture&label=Rock%20%26%20Roll") == "PL_fixture");
    assert (LibraryService.playlist_id ("VLPLfixture") == "PLfixture");
    bool rejected = false;
    try { LibraryService.playlist_id ("https://example.invalid/playlist?list=PLfixture"); } catch (Error e) { rejected = true; }
    assert (rejected);
    var library = yield Storage.Library.open (path);
    string mirror = ""; string local = ""; string occurrence = "";
    yield library.run ((r) => {
        mirror = r.playlists.create ("Initial", "video", "PLfixture").id;
        r.playlists.create ("Other mirror", "music", "PLother");
        var creator = r.catalog.save_creator ("UCfixture", "channel", "Untitled"); r.catalog.follow (creator.id);
        var artist = r.catalog.save_creator ("UCfixture", "artist", "Fixture artist"); r.catalog.follow (artist.id);
        var media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture");
        local = r.playlists.create ("Local", "video").id;
        occurrence = r.playlists.append (local, media.id);
        r.playlists.append (local, media.id);
        var entries = r.playlists.entries (local);
        r.playlists.reorder (local, {entries[1].id, entries[0].id});
        r.catalog.like (media.id, "video");
    });
    var provider = new PagedProvider ();
    var service = new LibraryService (library, provider);
    service.start ();
    yield idle (service);
    assert (provider.peak > 0 && provider.peak <= 2);
    string retained_id = "";
    yield library.run ((r) => {
        var entries = r.playlists.entries (mirror);
        assert (entries.length == 3 && entries[2].unavailable && entries[2].media_id == null);
        retained_id = entries[0].id;
        assert (r.playlists.get_playlist (mirror).refresh_state == "ok");
        foreach (var creator in r.catalog.follows ("channel")) {
            assert (r.state.feed (creator.id).length == 1);
            assert (creator.name == "Fixture mirror");
        }
    });
    int calls = provider.calls;
    yield service.refresh (); yield idle (service);
    assert (calls == provider.calls); // Success interval prevents immediate re-fetch.
    provider.changed_order = true;
    yield service.refresh (true); yield idle (service);
    yield library.run ((r) => {
        var entries = r.playlists.entries (mirror);
        assert (entries.length == 2 && entries[1].id == retained_id);
        assert (r.catalog.get_media (entries[0].media_id).service_id == "ccccccccccc");
    });
    provider.fail = true;
    yield service.refresh (true); yield idle (service);
    yield library.run ((r) => {
        assert (r.playlists.entries (mirror).length == 2);
        assert (r.playlists.get_playlist (mirror).refresh_state == "failed");
    });
    calls = provider.calls;
    yield service.refresh (); yield idle (service);
    assert (calls == provider.calls); // Backoff also applies to failed jobs.
    provider.fail = false; provider.partial = true;
    yield service.refresh (true); yield idle (service);
    yield library.run ((r) => { assert (r.playlists.entries (mirror).length == 2 && r.playlists.get_playlist (mirror).refresh_state == "incomplete"); });
    provider.partial = false; provider.hidden = true;
    yield service.refresh (true); yield idle (service);
    yield library.run ((r) => { assert (r.playlists.entries (mirror).length == 2 && r.playlists.get_playlist (mirror).refresh_state == "incomplete"); });
    provider.hidden = false; provider.unsafe_page = true;
    yield service.refresh (true); yield idle (service);
    yield library.run ((r) => { assert (r.playlists.entries (mirror).length == 2 && r.playlists.get_playlist (mirror).refresh_state == "incomplete"); });
    provider.unsafe_page = false; provider.loop = true;
    calls = provider.calls;
    yield service.refresh (true); yield idle (service);
    assert (provider.calls - calls < 10); // Repeated cursor terminates without applying.
    yield library.run ((r) => { assert (r.playlists.get_playlist (mirror).refresh_state == "incomplete"); });
    provider.loop = false; provider.endless = true;
    calls = provider.calls;
    yield service.refresh (true); yield idle (service);
    assert (provider.calls - calls == 2 * LibraryService.MAX_PAGES + 2);
    yield library.run ((r) => { assert (r.playlists.get_playlist (mirror).refresh_state == "incomplete"); });
    provider.endless = false; provider.slow = true;
    yield service.refresh (true);
    while (provider.in_flight == 0) {
        Timeout.add (5, () => { exercise.callback (); return Source.REMOVE; }); yield;
    }
    yield service.close ();
    assert (provider.cancelled && !service.working && provider.in_flight == 0);
    yield library.close ();
    library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        assert (r.catalog.follows ("channel").length == 1 && r.catalog.follows ("artist").length == 1);
        assert (r.catalog.likes ("video").length == 1);
        var entries = r.playlists.entries (local);
        assert (entries.length == 2 && entries[1].id == occurrence);
        assert (r.playlists.entries (mirror)[1].id == retained_id);
    });
    int64 now = 1800000000;
    var newest = new MediaItem ("aaaaaaaaaaa", "video", "Channel A newest");
    var older = new MediaItem ("bbbbbbbbbbb", "video", "Channel A older");
    var middle = new MediaItem ("ccccccccccc", "video", "Channel B middle");
    var unknown = new MediaItem ("ddddddddddd", "video", "Unknown date");
    newest.published_text = "Streamed 2 hours ago";
    newest.published_at = MediaItem.publication_time (newest.published_text, now);
    middle.published_at = MediaItem.publication_time ("13h ago", now);
    older.published_at = MediaItem.publication_time ("3 days ago", now);
    assert (newest.published_at == now - 7200 && middle.published_at == now - 46800);
    assert (MediaItem.publication_time ("2026-11-01", now) == 1793491200);
    assert (MediaItem.publication_time ("not a date", now) == 0);
    assert (MediaItem.publication_time ("999999999999999999 years ago", now) == 0);
    yield library.run ((r) => {
        int64 today = get_real_time () / 1000000;
        var saved = r.catalog.save_media ("hhhhhhhhhhh", "video", "Cached relative date", null, false,
            null, null, "1 hour ago", today - 90000);
        var cached = LibraryService.load_item (r, saved, "video");
        assert (cached.published_at == today - 90000 && cached.published_text == "1 day ago");
        saved = r.catalog.save_media ("iiiiiiiiiii", "video", "Cached minutes", null, false,
            null, null, "2 minutes ago", today - 7200);
        assert (LibraryService.load_item (r, saved, "video").published_text == "2 hours ago");
    });
    var sorted = LibraryService.newest_uploads ({older, newest, unknown, middle});
    assert (sorted[0] == newest && sorted[1] == middle && sorted[2] == older && sorted[3] == unknown);
    yield library.run ((r) => {
        var saved = LibraryService.save_item (r, newest, "video");
        assert (LibraryService.load_item (r, saved, "video").published_at == now - 7200);
        // Saving incomplete display metadata must retain the known publication date.
        saved = LibraryService.save_item (r, new MediaItem (newest.id, "video", newest.title), "video");
        assert (saved.published_at == now - 7200);
    });
    // Names without browse IDs must survive saves and restarts alongside linked artists.
    var parser = new Json.Parser ();
    parser.load_from_data ("""
        {"id":"eeeeeeeeeee","kind":"song","title":"Unlinked artist fixture","is_live":false,
         "creators":[{"id":null,"name":"Unlinked artist"},{"id":"UCcollaborator","name":"Collaborator"},{"id":"","name":"No browse link"}]}
        """);
    var song = new MediaItem.from_json (parser.get_root ().get_object ());
    assert (song.byline == "Unlinked artist, Collaborator, No browse link");
    var video = new MediaItem (song.id, "video", "Same media in Video");
    video.byline = "Uploader channel";
    video.creators = {new MediaItem ("UCuploader", "channel", video.byline)};
    yield library.run ((r) => {
        var saved = LibraryService.save_item (r, song, "music");
        r.catalog.like (saved.id, "music");
        var queue = new Storage.QueueSnapshot ();
        queue.entries = {r.state.new_queue_entry (saved.id)};
        queue.current_entry = queue.entries[0].id;
        r.state.save_queue ("music", queue);
        // Video and Music share media identity, but keep independent display credits.
        saved = LibraryService.save_item (r, video, "video");
        r.catalog.like (saved.id, "video");
        assert (LibraryService.load_item (r, saved, "music").byline == song.byline);
        assert (LibraryService.load_item (r, saved, "video").byline == video.byline);
        assert (new MediaItem.from_media (saved).byline == video.byline);
        var legacy = r.catalog.save_media ("fffffffffff", "song", "Metadata without saved bylines");
        var artist = r.catalog.save_creator ("UClegacyartist", "artist", "Legacy artist");
        var channel = r.catalog.save_creator ("UClegacychannel", "channel", "Legacy channel");
        r.catalog.link_creator (legacy.id, artist.id); r.catalog.link_creator (legacy.id, channel.id);
        r.catalog.like (legacy.id, "music");
    });
    yield library.close ();
    library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        var saved = r.catalog.find_media (song.id);
        assert (saved != null);
        var restored = LibraryService.load_item (r, saved, "music");
        assert (restored.byline == song.byline);
        assert (restored.creators.length == 1 && restored.creators[0].id == "UCcollaborator");
        assert (LibraryService.load_item (r, saved, "video").byline == video.byline);
        assert (LibraryService.load_item (r, saved, "video").creators[0].id == "UCuploader");
        var queue = r.state.queue ("music");
        assert (queue.entries.length == 1 && queue.current_entry == queue.entries[0].id);
        assert (LibraryService.load_item (r, r.catalog.get_media (queue.entries[0].media_id), "music").byline == song.byline);
        // Sparse updates must preserve the full known byline, including unlinked artists.
        saved = LibraryService.save_item (r, new MediaItem (song.id, "song", song.title), "music");
        assert (LibraryService.load_item (r, saved, "music").byline == song.byline);
        assert (new MediaItem.from_media (saved).byline == song.byline);
        saved = LibraryService.save_item (r, new MediaItem (song.id, "video", video.title), "video");
        assert (LibraryService.load_item (r, saved, "music").byline == song.byline);
        assert (LibraryService.load_item (r, saved, "video").byline == video.byline);
        var legacy = r.catalog.find_media ("fffffffffff");
        assert (legacy.music_byline == null && legacy.video_byline == null);
        assert (LibraryService.load_item (r, legacy, "music").byline == "Legacy artist");
        assert (LibraryService.load_item (r, legacy, "video").byline == "Legacy channel");
    });
    // Android's saved albums use the shared upstream-playlist representation.
    string album_mirror = "";
    yield library.run ((r) => { album_mirror = r.playlists.create ("Saved album", "music", "MPREfixture").id; });
    var album_provider = new PagedProvider (); var album_service = new LibraryService (library, album_provider);
    yield album_service.refresh_playlist (album_mirror); yield idle (album_service);
    assert (album_provider.album_requested);
    yield library.run ((r) => { assert (r.playlists.get_playlist (album_mirror).refresh_state == "ok"); assert (r.playlists.entries (album_mirror).length == 3); });
    yield album_service.close ();
    yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

int main (string[] args) {
    var loop = new MainLoop ();
    int status = 1;
    exercise.begin ((obj, result) => {
        try { exercise.end (result); status = 0; stdout.printf ("Library refresh and restart checks passed.\n"); }
        catch (Error e) { stderr.printf ("Library refresh check failed (%d).\n", e.code); }
        loop.quit ();
    });
    loop.run ();
    return status;
}
