using Anthology;

private class SearchProvider : Provider {
    public int calls;
    public string last_mode;
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        assert (operation == "search_suggestions"); calls++; last_mode = mode;
        Timeout.add (30, () => { request.callback (); return Source.REMOVE; }); yield;
        if (cancel != null) cancel.set_error_if_cancelled ();
        var suggestions = new Json.Array ();
        foreach (string query in new string[] {"Fixture suggestion", "fixture suggestion", "https://private.invalid/path"})
            suggestions.add_string_element (query);
        var result = new Json.Object (); result.set_array_member ("suggestions", suggestions); return result;
    }
}

private int suggestion_index (Storage.SearchSuggestion[] suggestions, string text) {
    for (int i = 0; i < suggestions.length; i++) if (suggestions[i].text == text) return i;
    assert_not_reached ();
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-search-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        var item = r.catalog.save_media ("aaaaaaaaaaa", "video", "Fixture saved video");
        r.catalog.like (item.id, "video");
        assert (r.search.remember ("video", "  Fixture history  "));
        assert (r.search.remember ("video", "FIXTURE HISTORY"));
        assert (r.database.scalar ("SELECT count(*) FROM search_queries") == 1);
        var suggestions = r.search.suggestions ("video", "fixture");
        assert (suggestions.length == 2 && suggestions[0].text == "FIXTURE HISTORY" && suggestions[0].source == "history");
        assert (suggestions[1].text == "Fixture saved video" && suggestions[1].source == "library");
        assert (r.search.suggestions ("music", "fixture").length == 0);
        foreach (string query in new string[] {"", "https://private.invalid/secret", "//private.invalid/path", "file:///private", "mailto:private@example.invalid",
                "youtu.be/aaaaaaaaaaa", "youtube.com/watch?v=aaaaaaaaaaa", "line\nbreak", string.nfill (1025, 'x')}) {
            assert (!r.search.remember ("video", query));
            assert (r.search.suggestions ("video", query).length == (query == "" ? 1 : 0));
        }
        string old_url = "//private.invalid/path";
        r.database.write ("INSERT INTO search_queries(mode,key,query,searched_at) VALUES('video',?,?,?)",
            {old_url, old_url, (get_real_time () + 1).to_string ()});
        assert (r.search.suggestions ("video", "").length == 1);
        r.search.remove ("video", old_url);
        r.state.set_setting ("history_paused", "true");
        assert (!r.search.remember ("video", "Paused query"));
        assert (r.search.suggestions ("video", "Paused").length == 0);
        r.state.set_setting ("history_paused", "false");
        r.search.remove ("video", "fixture history");
        assert (r.search.suggestions ("video", "").length == 0);
        for (int i = 0; i < 5; i++) r.search.remember ("video", "Beat frequent");
        for (int i = 0; i < 5; i++) r.search.remember ("video", "Beat forgotten");
        r.database.write ("UPDATE search_queries SET searched_at=? WHERE key='beat forgotten'", {(get_real_time () - 40 * (int64) 86400000000).to_string ()});
        for (int i = 0; i < 20; i++) r.search.remember ("video", "Favorite beat");
        r.search.remember ("video", "Beat fresh"); r.search.remember ("video", "Beat");
        var ranked = r.search.suggestions ("video", "beat");
        assert (ranked[0].text == "Beat"); // Exact beats frequent prefixes.
        assert (suggestion_index (ranked, "Beat frequent") < suggestion_index (ranked, "Beat fresh"));
        assert (suggestion_index (ranked, "Beat fresh") < suggestion_index (ranked, "Beat forgotten"));
        assert (suggestion_index (ranked, "Beat forgotten") < suggestion_index (ranked, "Favorite beat"));
        var exact_title = r.catalog.save_media ("bbbbbbbbbbb", "video", "Beat from library");
        r.catalog.like (exact_title.id, "video");
        for (int i = 0; i < 5; i++) r.search.remember ("video", "Beat from library remix");
        ranked = r.search.suggestions ("video", "beat from library");
        assert (ranked[0].text == "Beat from library" && ranked[0].source == "library");
        r.search.remember ("video", "Most recent");
        assert (r.search.suggestions ("video", "")[0].text == "Most recent"); // Empty input uses recency only.
        assert (r.database.scalar ("SELECT use_count FROM search_queries WHERE key='beat frequent'") == 5);
        r.database.exec ("UPDATE search_queries SET use_count=10000 WHERE key='beat frequent'");
        r.search.remember ("video", "Beat frequent");
        assert (r.database.scalar ("SELECT use_count FROM search_queries WHERE key='beat frequent'") == 10000);
        r.search.clear ();
        for (int i = 0; i <= Storage.SearchRepository.HISTORY_LIMIT; i++)
            assert (r.search.remember ("video", "Query %03d".printf (i)));
        assert (r.database.scalar ("SELECT count(*) FROM search_queries WHERE mode='video'") == Storage.SearchRepository.HISTORY_LIMIT);
        assert (r.search.suggestions ("video", "Query 000").length == 0);
        assert (r.search.suggestions ("video", "")[0].text == "Query 050");
        assert (!r.backup.export_data (true).contains ("Query 050"));
        assert (r.database.scalar ("SELECT count(*) FROM sync_ops WHERE instr(data,'Query 050')>0") == 0);
        for (int i = 0; i < 16; i++) {
            var title = new StringBuilder ();
            string name = "garden";
            for (int j = 0; j < name.length; j++)
                title.append_c ((i & (1 << j)) == 0 ? name[j] : name[j].toupper ());
            var track = r.catalog.save_media ("%011d".printf (i), "song", title.str);
            r.catalog.like (track.id, "music");
        }
        for (int i = 0; i < 7; i++) {
            var track = r.catalog.save_media ("%011d".printf (i + 100), "song", "Garden Song %d".printf (i));
            r.catalog.like (track.id, "music");
        }
        var garden = r.search.suggestions ("music", "garden");
        assert (garden.length == 8 && garden[0].text.casefold () == "garden" && garden[1].text == "Garden Song 0");
        assert (r.search.remember ("music", "Garden"));
        garden = r.search.suggestions ("music", "garden");
        assert (garden.length == 8 && garden[0].source == "history" && garden[1].text == "Garden Song 0");
        for (int i = 0; i < 16; i++) {
            var title = "Orchard %02d ".printf (i) + string.nfill (260, 'x');
            var track = r.catalog.save_media ("%011d".printf (i + 200), "song", title);
            r.catalog.like (track.id, "music");
        }
        var eligible = r.catalog.save_media ("zzzzzzzzzzz", "song", "Orchard Waltz");
        r.catalog.like (eligible.id, "music");
        var orchard = r.search.suggestions ("music", "orchard");
        assert (orchard.length == 1 && orchard[0].text == "Orchard Waltz");

        string composed = "Caf\u00e9";
        string decomposed = "Cafe\u0301";
        string cafe_title = decomposed + " de nuit";
        var cafe = r.catalog.save_media ("cafefixture", "song", cafe_title);
        r.catalog.like (cafe.id, "music");
        var cafe_hits = r.search.library_items ("music", "likes", composed, 10, 0);
        assert (cafe_hits.length == 1 && cafe_hits[0].id == cafe.id);
        var collection = r.playlists.create (decomposed + " collection", "music");
        r.playlists.append (collection.id, cafe.id);
        var liked = r.catalog.library_page ("music", "likes", composed, "title", 10, 0);
        var playlists = r.playlists.page ("music", composed, "title");
        assert (liked.length == 1 && liked[0].id == cafe.id);
        assert (playlists.length == 1 && playlists[0].id == collection.id);
        var cafe_matches = r.search.suggestions ("music", composed);
        assert (cafe_matches.length == 1 && cafe_matches[0].text == cafe_title);
        // Both keys could exist in a library written before normalization.
        r.database.write ("INSERT INTO search_queries(mode,key,query,searched_at,use_count) VALUES('music',?,?,1,2)",
            {composed.casefold (), composed});
        r.database.write ("INSERT INTO search_queries(mode,key,query,searched_at,use_count) VALUES('music',?,?,2,3)",
            {decomposed.casefold (), decomposed});
        var recent = r.search.suggestions ("music", "");
        assert (recent.length == 2 && recent[1].text == decomposed); // Garden and the most recent spelling of Café.
        cafe_matches = r.search.suggestions ("music", composed);
        assert (cafe_matches.length == 2 && cafe_matches[0].source == "history" && cafe_matches[0].text == decomposed);
        assert (r.search.remember ("music", composed) && r.search.remember ("music", decomposed));
        assert (r.database.scalar ("SELECT count(*) FROM search_queries WHERE mode='music'") == 2);
        assert (r.database.scalar ("SELECT use_count FROM search_queries WHERE mode='music' AND key=?", {composed.casefold ()}) == 7);
        var blended = SearchService.blend ({new Storage.SearchSuggestion (composed, "history")},
            {new Storage.SearchSuggestion (decomposed, "youtube")});
        assert (blended.length == 1 && blended[0].source == "history");
        r.search.remove ("music", decomposed);
        assert (r.search.suggestions ("music", "").length == 1);
    });
    yield library.close ();
    library = yield Storage.Library.open (path);
    var provider = new SearchProvider ();
    var service = new SearchService (library, provider);
    assert ((yield service.local ("video", ""))[0].text == "Query 050");
    assert ((yield service.live ("video", "fixture")).length == 0 && provider.calls == 0);
    yield library.run ((r) => { r.state.set_setting ("live_search_suggestions", "true"); });
    assert ((yield service.live ("music", "fixture")).length == 1 && provider.calls == 1 && provider.last_mode == "music");
    foreach (string query in new string[] {"x", "https://private.invalid/path", "//private.invalid/path", "file:///private"})
        assert ((yield service.live ("video", query)).length == 0);
    assert (provider.calls == 1);
    var cancel = new Cancellable ();
    Timeout.add (5, () => { cancel.cancel (); return Source.REMOVE; });
    try { yield service.live ("video", "cancelled", cancel); assert_not_reached (); }
    catch (IOError.CANCELLED expected) {}
    yield library.run ((r) => {
        r.search.clear ();
        assert (r.search.suggestions ("video", "").length == 0);
        assert (r.catalog.likes ("video").length == 2);
    });
    yield library.close ();
    FileUtils.unlink (path); FileUtils.unlink (path + "-wal"); FileUtils.unlink (path + "-shm"); DirUtils.remove (directory);
}

private async void download_search_checks () throws Error {
    string directory = DirUtils.make_tmp ("anthology-download-search-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    yield library.run ((r) => {
        string title = "Download fixture";
        var item = r.catalog.save_media ("aaaaaaaaaaa", "video", title);
        var job = r.downloads.request (item.id, "video", 720, directory);
        r.downloads.transition (job.id, "cancelled");
        assert (r.downloads.page (10).length == 1);
        assert (r.search.library_items ("video", "downloads", title, 10, 0).length == 1);
        assert (r.downloads.library_job_id (item.id, "video") == job.id);

        r.downloads.release_individual (job.id);
        assert (r.downloads.job (job.id).state == "cancelled");
        assert (r.downloads.page (10).length == 0);
        assert (r.downloads.library_job_id (item.id, "video") == null);
        assert (r.search.library_items ("video", "downloads", title, 10, 0).length == 0);
        assert (r.search.library_items ("video", "all", title, 10, 0).length == 0);

        r.catalog.like (item.id, "video");
        var hits = r.search.library_items ("video", "all", title, 10, 0);
        assert (hits.length == 1 && hits[0].id == item.id && hits[0].sources == "likes");
    });
    yield library.close ();
    FileUtils.unlink (path);
    DirUtils.remove (directory);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/search/blend-local-and-live-sources", () => {
        Storage.SearchSuggestion[] local = {}, remote = {};
        for (int i = 0; i < 8; i++) local += new Storage.SearchSuggestion ("Local %d".printf (i), i < 4 ? "history" : "library");
        remote += new Storage.SearchSuggestion ("LOCAL 0", "youtube");
        for (int i = 0; i < 6; i++) remote += new Storage.SearchSuggestion ("Remote %d".printf (i), "youtube");
        remote += new Storage.SearchSuggestion ("REMOTE 0", "youtube");
        var blended = SearchService.blend (local, remote);
        assert (blended.length == 8 && blended[0] == local[0] && blended[4] == local[4]);
        assert (blended[5].text == "Remote 0" && blended[6].text == "Remote 1" && blended[7].text == "Remote 2");
        var fallback = SearchService.blend (local, {});
        assert (fallback.length == 8 && fallback[7] == local[7]);
        fallback = SearchService.blend (local, {new Storage.SearchSuggestion ("LOCAL 0", "youtube")});
        assert (fallback.length == 8 && fallback[0].source == "history" && fallback[7] == local[7]);
        blended = SearchService.blend ({local[0]}, remote);
        assert (blended.length == 7 && blended[0] == local[0]);
        fallback = SearchService.blend (local, {new Storage.SearchSuggestion ("https://private.invalid/path", "youtube")});
        assert (fallback.length == 8 && fallback[7] == local[7]);
    });
    Test.add_func ("/search/local-history-privacy-and-provider-gating", () => {
        var loop = new MainLoop ();
        exercise.begin ((o, r) => {
            try { exercise.end (r); } catch (Error e) { error ("Search fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/search/download-visibility", () => {
        var loop = new MainLoop ();
        download_search_checks.begin ((source, result) => {
            try { download_search_checks.end (result); } catch (Error e) { error ("Download search fixture failed: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
