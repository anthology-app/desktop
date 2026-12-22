using Anthology;

private const string PENDING = """{"jsonrpc":"2.0","id":77,"method":"tools/call","params":{"name":"search","arguments":{"query":"pending fixture"}}}""";

private class Client : Object {
    public Subprocess process;
    private DataInputStream input;
    private OutputStream output;
    private int next_id;
    private Queue<Json.Object> notices = new Queue<Json.Object> ();

    public Client (string executable) throws Error {
        process = new Subprocess (SubprocessFlags.STDIN_PIPE | SubprocessFlags.STDOUT_PIPE |
            SubprocessFlags.STDERR_SILENCE, executable, "--mcp");
        input = new DataInputStream (process.get_stdout_pipe ());
        output = process.get_stdin_pipe ();
    }

    public async void send (string message) throws Error {
        string line = message + "\n";
        yield output.write_all_async (line.data, Priority.DEFAULT, null, null);
    }

    public async Json.Object receive () throws Error {
        string? line = yield input.read_line_async (Priority.DEFAULT, null);
        assert (line != null);
        assert (line.validate () && !line.contains ("example.invalid/fixture.vtt") && !line.contains ("private-canary") &&
                !line.contains (Environment.get_user_runtime_dir ()));
        return Json.from_string (line).dup_object ();
    }

    public async Json.Object notice () throws Error {
        if (!notices.is_empty ()) return notices.pop_head ();
        return yield receive ();
    }

    public async Json.Object request (string method, string args = "{}") throws Error {
        int id = ++next_id;
        yield send ("""{"jsonrpc":"2.0","id":%d,"method":"%s","params":%s}""".printf (id, method, args));
        var reply = yield receive ();
        while (!reply.has_member ("id")) {
            notices.push_tail (reply);
            reply = yield receive ();
        }
        assert (reply.get_int_member ("id") == id);
        return reply;
    }

    public async Json.Object tool (string name, string args = "{}") throws Error {
        var reply = yield request ("tools/call", """{"name":"%s","arguments":%s}""".printf (name, args));
        assert (reply.has_member ("result"));
        var result = reply.get_object_member ("result");
        if (result.has_member ("isError")) error ("%s: %s", name,
            result.get_array_member ("content").get_object_element (0).get_string_member ("text"));
        return result.get_object_member ("structuredContent");
    }

    public async void denied (string name, string args = "{}") throws Error {
        var reply = yield request ("tools/call", """{"name":"%s","arguments":%s}""".printf (name, args));
        var result = reply.get_object_member ("result");
        assert (result.get_boolean_member ("isError"));
        assert (result.get_array_member ("content").get_object_element (0).get_string_member ("text").has_prefix ("Access denied."));
    }

    public async void initialize () throws Error {
        var reply = yield request ("initialize", """{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"fixture","version":"1"}}""");
        assert (reply.get_object_member ("result").get_string_member ("protocolVersion") == "2025-11-25");
        yield send ("""{"jsonrpc":"2.0","method":"notifications/initialized"}""");
    }

    public async void expect_disconnect () throws Error {
        assert ((yield input.read_line_async ()) == null);
        yield process.wait_async ();
    }
}

private class TestCommunity : CommunityService {
    public int requests;
    public TestCommunity (Storage.Library library) { base (library); }
    public override async Json.Node get_json (string url, Cancellable cancel) throws Error {
        requests++;
        if (url.contains ("skipSegments"))
            return Json.from_string ("""[{"videoID":"ccccccccccc","segments":[{"category":"poi_highlight","actionType":"poi","segment":[42,42]}]}]""");
        if (url.contains ("branding"))
            return Json.from_string ("""{"ccccccccccc":{"titles":[{"title":"Community","original":false,"votes":3}]}}""");
        return Json.from_string ("""{"id":"ccccccccccc","likes":20,"dislikes":3}""");
    }
}

private class MusicPagingProvider : FakeProvider {
    private string continuation = string.nfill (30000, 'a');
    public Cancellable? pending_request;

    public override async Json.Object request_page (string mode, string operation, string value,
        Json.Object? options = null, Cancellable? cancel = null) throws Error {
        if (operation == "video_search" && value == "pending fixture" && cancel != null) {
            pending_request = cancel;
            var source = new CancellableSource (cancel);
            source.set_callback (() => { request_page.callback (); return Source.REMOVE; });
            source.attach (MainContext.default ());
            yield;
            cancel.set_error_if_cancelled ();
        }
        if (operation == "video_search" && value == "provider error")
            throw new HelperError.NETWORK ("Synthetic private-canary diagnostic");
        var result = yield base.request_page (mode, operation, value, options, cancel);
        if (operation == "resolve_video") {
            result.set_array_member ("streams", Json.from_string ("""[{"url":"https://example.invalid/private-canary"}]""").dup_array ());
            result.set_array_member ("chapters", Json.from_string ("""[{"title":"Intro","start_seconds":0,"end_seconds":25},
                {"title":"Main","start_seconds":25,"end_seconds":120}]""").dup_array ());
            result.set_array_member ("subtitles", Json.from_string ("""[{"language":"fr","automatic":false,"format":"vtt",
                "url":"https://example.invalid/fixture.vtt"}]""").dup_array ());
        }
        if (operation == "music_playlist" && value == "PLlargefixture") {
            if (options != null && options.has_member ("continuation")) {
                assert (options.get_string_member ("continuation") == continuation);
                result.set_boolean_member ("complete", true);
            } else result.set_string_member ("continuation", continuation);
        }
        return result;
    }
}

private async void exercise (string executable, string directory) throws Error {
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new MusicPagingProvider ();
    provider.fixture_artwork = provider.fixture_video = true;
    var community = new TestCommunity (library);
    var player = new PlaybackCoordinator (library, provider, new FakePlayer (), null, community);
    var saved = new LibraryService (library, provider);
    var downloads = new DownloadManager (library, new FakeDownloader ());
    yield player.restore ();
    var server = new McpServer (player, provider, saved, downloads);
    yield server.restore ();
    assert (!server.enabled);
    var disabled = new Client (executable);
    yield disabled.expect_disconnect ();
    assert (disabled.process.get_exit_status () != 0);

    yield server.configure (true);
    assert (server.enabled && server.permissions == 0);
    var reader = new Client (executable);
    yield reader.initialize ();
    var large = new QueueTrack[10000];
    for (int i = 0; i < large.length; i++) {
        var record = new Storage.Entry (null);
        large[i] = new QueueTrack (record, new MediaItem ("%011d".printf (i), "song", "Track"));
    }
    player.music.tracks = large;
    var tail = yield reader.tool ("list_queue", """{"mode":"music","offset":9998}""");
    assert (tail.get_array_member ("items").get_length () == 2 && !tail.has_member ("next_offset"));
    player.music.tracks = {};
    yield reader.denied ("control_playback", """{"action":"stop"}""");
    yield reader.denied ("edit_playlist", """{"action":"play"}""");
    yield reader.denied ("edit_playlist_bulk");
    yield reader.denied ("edit_queue_bulk");
    yield reader.denied ("set_like");
    yield reader.denied ("edit_watch_state");
    yield reader.denied ("recommend_music");
    yield reader.denied ("library", """{"category":"history"}""");
    yield reader.denied ("search_library", """{"category":"downloads"}""");
    yield reader.denied ("list_downloads");
    yield reader.denied ("edit_downloads");
    foreach (string method in new string[] {"resources/read", "resources/subscribe"}) {
        var unavailable = yield reader.request (method, """{"uri":"anthology://downloads"}""");
        assert (unavailable.has_member ("error"));
    }
    yield server.set_permissions (McpServer.FULL);
    yield reader.expect_disconnect ();
    var client = new Client (executable);
    yield client.send ("{");
    var malformed = yield client.receive ();
    assert (malformed.get_object_member ("error").get_int_member ("code") == -32700);
    yield client.initialize ();
    // MCP pagination does not depend on which rows the desktop has loaded.
    yield library.run ((r) => {
        for (int i = 0; i < 55; i++) {
            var media = r.catalog.save_media ("%011d".printf (i), "song", "Download page");
            var job = r.downloads.request (media.id, "audio", 0, directory);
            r.downloads.transition (job.id, "cancelled");
        }
    });
    var first_jobs = yield client.tool ("list_downloads", """{"limit":50}""");
    assert (first_jobs.get_array_member ("items").get_length () == 50 && first_jobs.get_int_member ("next_offset") == 50);
    var last_jobs = yield client.tool ("list_downloads", """{"limit":50,"offset":50}""");
    assert (last_jobs.get_array_member ("items").get_length () == 5 && !last_jobs.has_member ("next_offset"));
    assert (downloads.rows.length == 0);
    yield library.run ((r) => { foreach (var job in r.downloads.jobs ()) r.downloads.release_individual (job.id); });
    var tools = yield client.request ("tools/list");
    assert (tools.get_object_member ("result").get_array_member ("tools").get_length () == 22);
    var failure = yield client.request ("tools/call", """{"name":"search","arguments":{"query":"provider error"}}""");
    assert (failure.get_object_member ("result").get_boolean_member ("isError"));

    var video = yield client.tool ("search", """{"query":"fixture","mode":"video","limit":1}""");
    assert (video.get_array_member ("items").get_object_element (0).get_string_member ("kind") == "video");
    assert (video.get_int_member ("next_offset") == 1);
    string cursor = video.get_string_member ("next_cursor");
    var following_page = yield client.tool ("search", """{"query":"fixture","mode":"video","limit":1,"cursor":"%s"}""".printf (cursor));
    assert (following_page.get_array_member ("items").get_object_element (0).get_string_member ("kind") == "channel");
    var music = yield client.tool ("search", """{"query":"fixture","mode":"music","limit":1}""");
    var song = music.get_array_member ("items").get_object_element (0);
    assert (song.get_string_member ("id") == "aaaaaaaaaaa");
    assert (song.get_string_member ("kind") == "song");

    var playlist_page = yield client.tool ("browse", """{"mode":"music","kind":"playlist","id":"PLlargefixture","limit":50}""");
    string large_cursor = playlist_page.get_string_member ("next_cursor");
    assert (large_cursor.length > 32768);
    var playlist_tail = yield client.tool ("browse",
        """{"mode":"music","kind":"playlist","id":"PLlargefixture","limit":50,"cursor":"%s"}""".printf (large_cursor));
    assert (!playlist_tail.has_member ("next_cursor"));

    yield client.tool ("edit_queue", """{"mode":"music","action":"append","id":"aaaaaaaaaaa"}""");
    var queue = yield client.tool ("list_queue", """{"mode":"music"}""");
    assert (queue.get_array_member ("items").get_length () == 1);
    assert (queue.get_array_member ("items").get_object_element (0).get_string_member ("title") == "Fixture & song");
    yield client.tool ("control_playback", """{"mode":"music","action":"play"}""");
    var playing = yield client.tool ("now_playing");
    assert (playing.get_string_member ("mode") == "music");
    assert (playing.get_string_member ("state") == "playing");
    provider.slow = true;
    provider.response_delay_ms = 400;
    player.add.begin (new MediaItem ("bbbbbbbbbbb", "video", "Video"), "video", true);
    while (!provider.resolving) {
        Timeout.add (5, () => { exercise.callback (); return Source.REMOVE; });
        yield;
    }
    assert (player.preparing_switch);
    var transition = yield client.tool ("now_playing");
    assert (transition.get_string_member ("state") == "playing");
    assert (transition.get_object_member ("item").get_string_member ("id") == "aaaaaaaaaaa");
    assert (transition.get_object_member ("pending").get_string_member ("mode") == "video");
    assert (transition.get_object_member ("pending").get_string_member ("id") == "bbbbbbbbbbb");
    yield client.tool ("control_playback", """{"action":"pause"}""");
    while (player.busy) {
        Timeout.add (5, () => { exercise.callback (); return Source.REMOVE; });
        yield;
    }
    assert (player.mode == "music" && player.loaded && provider.cancelled);
    provider.slow = provider.cancelled = false;
    assert ((yield client.tool ("now_playing")).get_string_member ("state") == "paused");

    const string LIBRARY = """{"uri":"anthology://library/music"}""";
    for (int repeat = 0; repeat < 13; repeat++) {
        var response = yield client.request ("resources/subscribe", LIBRARY);
        assert (response.has_member ("result"));
    }
    var created = yield client.tool ("edit_playlist", """{"mode":"music","action":"create","title":"Fixture playlist"}""");
    string playlist = created.get_object_member ("playlist").get_string_member ("id");
    // A repeat subscribe inside the coalescing window must not discard the update.
    yield client.request ("resources/subscribe", LIBRARY);
    var library_notice = yield client.notice ();
    assert (library_notice.get_object_member ("params").get_string_member ("uri") == "anthology://library/music");
    yield client.request ("resources/unsubscribe", LIBRARY);
    var library_read = yield client.request ("resources/read", LIBRARY);
    string library_text = library_read.get_object_member ("result").get_array_member ("contents").get_object_element (0).get_string_member ("text");
    assert (Json.from_string (library_text).get_object ().get_object_member ("playlists").get_array_member ("items").get_length () == 1);
    string resource = """{"uri":"anthology://playlist/%s"}""".printf (playlist);
    yield client.request ("resources/subscribe", resource);
    yield client.tool ("edit_playlist", """{"action":"append","playlist_id":"%s","id":"aaaaaaaaaaa"}""".printf (playlist));
    var playlist_notice = yield client.notice ();
    assert (playlist_notice.get_object_member ("params").get_string_member ("uri") == "anthology://playlist/" + playlist);
    yield client.request ("resources/unsubscribe", resource);
    var snapshot = yield client.request ("resources/read", resource);
    assert (snapshot.has_member ("result"));
    var listing = yield client.tool ("library", """{"category":"playlist","playlist_id":"%s"}""".printf (playlist));
    assert (listing.get_array_member ("items").get_length () == 1);

    yield client.tool ("set_like", """{"mode":"music","id":"aaaaaaaaaaa","enabled":true}""");
    var likes = yield client.tool ("library", """{"category":"likes","mode":"music"}""");
    assert (likes.get_array_member ("items").get_length () == 1);
    var history = yield client.tool ("library", """{"category":"history","mode":"music"}""");
    assert (history.get_array_member ("items").get_length () == 1);
    yield verify_new_tools (client, provider, library);
    yield verify_playback_details (client, provider, player, community);
    var invalid = yield client.request ("tools/call", """{"name":"list_queue","arguments":{"limit":{}}}""");
    assert (invalid.get_object_member ("result").get_boolean_member ("isError"));
    yield library.run ((r) => {
        assert (r.search.suggestions ("video", "").length == 0);
        assert (r.search.suggestions ("music", "").length == 0);
        string backup = r.backup.export_data (false);
        assert (!backup.contains ("mcp_enabled") && !backup.contains ("mcp_permissions"));
    });

    const string RESTRICTED = """{"query":"Restricted fixture","mode":"music"}""";
    string restricted_job = "";
    yield library.run ((r) => {
        var history_only = r.catalog.save_media ("eeeeeeeeeee", "song", "Restricted fixture history");
        assert (r.activity.record_play (history_only.id, "music"));
        var job_only = r.catalog.save_media ("fffffffffff", "song", "Restricted fixture downloads");
        restricted_job = r.downloads.request (job_only.id, "audio", 0, directory).id;
    });
    var unrestricted = yield client.tool ("search_library", RESTRICTED);
    assert (unrestricted.get_array_member ("items").get_length () == 2);
    var observer = new Client (executable);
    yield observer.initialize ();
    yield observer.request ("resources/subscribe", """{"uri":"anthology://downloads"}""");
    yield observer.send (PENDING);
    yield observer.request ("ping");
    var revoked = provider.pending_request;
    assert (revoked != null && !revoked.is_cancelled ());
    var transient_client = new Client (executable);
    yield transient_client.initialize ();
    yield transient_client.send (PENDING);
    yield transient_client.request ("ping");
    var abandoned = provider.pending_request;
    assert (abandoned != null && abandoned != revoked && !abandoned.is_cancelled ());
    transient_client.process.force_exit ();
    yield transient_client.process.wait_async ();
    if (!abandoned.is_cancelled ()) {
        var disconnected = new CancellableSource (abandoned);
        disconnected.set_callback (() => { exercise.callback (); return Source.REMOVE; });
        disconnected.attach (MainContext.default ());
        yield;
    }
    yield client.tool ("now_playing");
    assert (!revoked.is_cancelled ());
    // Block the writer until the commands have been dispatched and access
    // revoked. Ping runs synchronously on the same session after dispatch.
    var gate = new AsyncQueue<int> ();
    library.run.begin ((r) => { gate.pop (); }, null, (source, result) => {
        try { library.run.end (result); }
        catch (Error e) { assert_not_reached (); }
    });
    yield client.send ("""{"jsonrpc":"2.0","id":-1,"method":"tools/call","params":{"name":"edit_downloads","arguments":{"action":"remove","job_id":"%s"}}}""".printf (restricted_job));
    yield client.send ("""{"jsonrpc":"2.0","id":-2,"method":"tools/call","params":{"name":"set_like","arguments":{"mode":"music","id":"aaaaaaaaaaa","enabled":false}}}""");
    yield client.send ("""{"jsonrpc":"2.0","id":-3,"method":"tools/call","params":{"name":"set_follow","arguments":{"mode":"video","id":"UCfixture","enabled":true}}}""");
    yield client.send ("""{"jsonrpc":"2.0","id":-4,"method":"tools/call","params":{"name":"edit_watch_state","arguments":{"mode":"video","id":"aaaaaaaaaaa","action":"watched"}}}""");
    yield client.request ("ping");
    Idle.add (() => { assert (revoked.is_cancelled ()); gate.push (1); return Source.REMOVE; });
    yield server.set_permissions (McpServer.PLAYBACK);
    yield client.expect_disconnect ();
    yield observer.expect_disconnect ();
    assert (revoked.is_cancelled ());
    var controller = new Client (executable);
    yield controller.initialize ();
    yield controller.tool ("control_playback", """{"action":"pause"}""");
    yield controller.denied ("edit_playlist", """{"action":"create","title":"Denied"}""");
    yield controller.denied ("play_personalized");
    var restricted = yield controller.tool ("search_library", RESTRICTED);
    assert (restricted.get_array_member ("items").get_length () == 0);
    var resources = yield controller.request ("resources/list");
    assert (resources.get_object_member ("result").get_array_member ("resources").get_length () == 5);
    var nested = yield controller.request ("resources/read", LIBRARY);
    assert (!nested.get_object_member ("result").get_array_member ("contents").get_object_element (0)
        .get_string_member ("text").contains ("Restricted fixture"));
    yield library.run ((r) => {
        assert (r.downloads.individually_requested (restricted_job));
        assert (r.catalog.is_liked (r.catalog.find_media ("aaaaaaaaaaa").id, "music"));
        assert (!r.catalog.is_followed ("UCfixture", "channel"));
        assert (!r.activity.watch_state ("aaaaaaaaaaa", "video").completed);
        r.downloads.release_individual (restricted_job);
    });
    yield controller.denied ("search_library", """{"category":"history","query":"fixture"}""");
    var limited = yield controller.tool ("search_library", """{"mode":"music","query":"anthology sessions"}""");
    assert (limited.get_array_member ("items").get_length () > 0);
    foreach (var node in limited.get_array_member ("items").get_elements ())
        foreach (var source in node.get_object ().get_array_member ("sources").get_elements ())
            assert (source.get_string () != "history" && source.get_string () != "downloads");
    yield server.set_permissions (McpServer.LIBRARY);
    yield controller.expect_disconnect ();
    var editor = new Client (executable);
    yield editor.initialize ();
    yield editor.denied ("edit_playlist", """{"action":"enqueue","playlist_id":"%s"}""".printf (playlist));
    yield library.run ((r) => { r.downloads.save_plan (new Storage.DownloadPlan (playlist, "audio", 0, directory)); });
    foreach (string action in new string[] {"append", "delete", "refresh"}) {
        yield editor.denied ("edit_playlist", """{"action":"%s","playlist_id":"%s","id":"bbbbbbbbbbb"}""".printf (action, playlist));
    }
    yield editor.denied ("edit_playlist_bulk",
        """{"playlist_id":"%s","ids":["bbbbbbbbbbb"],"request_id":"%s"}""".printf (playlist, Uuid.string_random ()));
    yield library.run ((r) => {
        assert (r.downloads.has_playlist_downloads (playlist) && r.playlists.entries (playlist).length == 1);
        r.downloads.release_playlist_downloads (playlist);
    });
    yield server.set_permissions (McpServer.FULL);
    yield editor.expect_disconnect ();
    if (Environment.get_variable ("ANTHOLOGY_MCP_STRESS") == "1")
        yield stress_sessions (executable, server, provider);
    yield server.close ();
    if (Environment.get_variable ("ANTHOLOGY_MCP_BENCHMARK") == "1")
        yield benchmark (executable, player, saved, downloads, directory);
    var restored = new McpServer (player, provider, saved, downloads);
    yield restored.restore ();
    assert (restored.enabled && restored.permissions == McpServer.FULL);
    var reconnected = new Client (executable);
    yield reconnected.initialize ();
    provider.slow = true;
    provider.response_delay_ms = 500;
    yield reconnected.send ("""{"jsonrpc":"2.0","id":77,"method":"tools/call","params":{"name":"search","arguments":{"query":"cancel fixture"}}}""");
    for (int attempt = 0; !provider.resolving && attempt < 50; attempt++) {
        Timeout.add (10, () => { exercise.callback (); return Source.REMOVE; });
        yield;
    }
    assert (provider.resolving);
    var local = yield reconnected.tool ("library", """{"category":"playlists","mode":"music","limit":1}""");
    assert (local.get_array_member ("items").get_length () == 1 && provider.resolving);
    yield reconnected.send ("""{"jsonrpc":"2.0","id":77,"method":"ping"}""");
    var duplicate = yield reconnected.receive ();
    assert (duplicate.get_object_member ("error").get_int_member ("code") == -32000);
    yield reconnected.send ("""{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":77}}""");
    while (provider.resolving) {
        Timeout.add (5, () => { exercise.callback (); return Source.REMOVE; });
        yield;
    }
    assert (provider.cancelled);
    provider.cancelled = false;
    yield reconnected.send ("""{"jsonrpc":"2.0","id":78,"method":"tools/call","params":{"name":"search","arguments":{"query":"disconnect fixture"}}}""");
    while (!provider.resolving) {
        Timeout.add (5, () => { exercise.callback (); return Source.REMOVE; });
        yield;
    }
    yield restored.configure (false);
    yield reconnected.expect_disconnect ();
    yield restored.close ();
    assert (!restored.enabled && provider.cancelled);
    yield library.run ((r) => { assert (r.state.setting ("mcp_enabled") == "false"); });
    yield player.close ();
    yield saved.close ();
    yield downloads.close ();
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (directory);
}

private async void stress_sessions (string executable, McpServer server, MusicPagingProvider provider) throws Error {
    for (int i = 1; i <= 200; i++) {
        var client = new Client (executable);
        yield client.initialize ();
        bool full = server.permissions == McpServer.FULL;
        var tools = yield client.request ("tools/list");
        assert (McpSession.encode (tools).contains ("list_downloads") == full);
        for (int repeat = 0; repeat < 2; repeat++) {
            var subscription = yield client.request ("resources/subscribe", """{"uri":"anthology://downloads"}""");
            assert (subscription.has_member ("result") == full);
            assert (subscription.has_member ("error") != full);
        }
        yield client.send (PENDING);
        yield client.request ("ping");
        var token = provider.pending_request;
        assert (token != null && !token.is_cancelled ());
        yield server.set_permissions (full ? 0 : McpServer.FULL);
        yield client.expect_disconnect ();
        assert (token.is_cancelled ());
        if (i == 20 || i % 50 == 0) {
            stdout.printf ("MCP sessions closed %d\n", i);
            report_memory ();
        }
    }
}

private async void verify_playback_details (Client client, FakeProvider provider, PlaybackCoordinator player,
                                            TestCommunity community) throws Error {
    yield player.add (new MediaItem ("ccccccccccc", "video", "Original"), "video", true);
    var status = yield client.tool ("now_playing");
    assert (status.get_int_member ("chapter_count") == 2 && status.get_int_member ("subtitle_count") == 1);
    assert (status.has_member ("statistics") && status.has_member ("buffered_seconds"));
    var details = yield client.tool ("playback_details", """{"kind":"chapters","limit":1}""");
    assert (details.get_int_member ("next_offset") == 1);
    var chapter = yield client.tool ("control_playback", """{"action":"chapter","index":1,"entry_id":"%s"}""".printf (
        details.get_string_member ("entry_id")));
    assert (chapter.get_object_member ("chapter").get_string_member ("title") == "Main");
    assert (chapter.get_double_member ("position_seconds") == 25);
    var stale = yield client.request ("tools/call",
        """{"name":"control_playback","arguments":{"action":"chapter","index":0,"entry_id":"%s"}}""".printf (Uuid.string_random ()));
    assert (stale.get_object_member ("result").get_boolean_member ("isError") && player.backend.position == 25);
    var subtitles = yield client.tool ("playback_details", """{"kind":"subtitles"}""");
    var track = subtitles.get_array_member ("items").get_object_element (0);
    assert (track.get_string_member ("label") == "fr" && !track.has_member ("url"));
    var on = yield client.tool ("control_playback", """{"action":"subtitle","index":1}""");
    assert (on.get_int_member ("selected_subtitle") == 1);
    yield client.tool ("control_playback", """{"action":"subtitle","index":0}""");
    var quality = yield client.tool ("control_playback", """{"action":"quality","height":720}""");
    assert (quality.get_int_member ("requested_height") == 720 && provider.last_height == 720);
    var original = yield client.tool ("community_metadata");
    assert (original.get_object_member ("original").get_string_member ("title") == "Original");
    assert (community.requests == 0);
    yield community.configure (true, true, null, true, true);
    var metadata = yield client.tool ("community_metadata");
    assert (metadata.get_object_member ("dearrow").get_string_member ("title") == "Community");
    assert (metadata.get_int_member ("estimated_dislikes") == 3);
    yield client.tool ("community_metadata");
    var segments = yield client.tool ("playback_details", """{"kind":"segments"}""");
    assert (segments.get_array_member ("items").get_length () == 1 && community.requests == 3);
    var highlight = yield client.tool ("control_playback", """{"action":"highlight"}""");
    assert (highlight.get_double_member ("position_seconds") == 42);
    yield community.configure (false, false, null, false, false);
    var disabled = yield client.tool ("community_metadata");
    assert (!disabled.has_member ("estimated_dislikes") && !disabled.get_object_member ("dearrow").has_member ("title"));
    assert (player.current_item.title == "Original" && community.requests == 3);

    provider.slow = true;
    player.add.begin (new MediaItem ("ddddddddddd", "song", "Track"), "music", true);
    while (!provider.resolving) {
        Timeout.add (5, () => { verify_playback_details.callback (); return Source.REMOVE; });
        yield;
    }
    assert (player.preparing_switch);
    yield client.tool ("control_playback", """{"action":"pause"}""");
    while (player.busy) {
        Timeout.add (5, () => { verify_playback_details.callback (); return Source.REMOVE; });
        yield;
    }
    assert (player.loaded && player.mode == "video" && player.backend.paused && provider.cancelled);
    provider.slow = provider.cancelled = false;
}

private class BenchmarkProvider : HelperProvider {
    private FakeProvider fixture = new FakeProvider ();
    public int calls;
    public bool pending;

    protected override async Json.Object call_helper (string mode, string operation, string value,
                                                       Json.Object? options, Cancellable? cancel) throws Error {
        calls++;
        pending = true;
        fixture.slow = true;
        fixture.response_delay_ms = 2500;
        try { return yield fixture.request_page (mode, operation, value, options, cancel); }
        finally { pending = false; }
    }
}

private async void benchmark (string executable, PlaybackCoordinator player, LibraryService saved,
                              DownloadManager downloads, string directory) throws Error {
    string playlist_id = "", mirror_id = "";
    string[] ids = new string[10000];
    yield saved.library.run ((r) => {
        playlist_id = r.playlists.create ("Benchmark playlist", "music").id;
        mirror_id = r.playlists.create ("Benchmark mirror", "music", "PLbenchmark").id;
        for (int i = 0; i < ids.length; i++) {
            var media = r.catalog.save_media ("%011d".printf (i), "song", "Benchmark track %05d".printf (i));
            ids[i] = media.id;
        }
        r.playlists.append_many (playlist_id, ids);
        r.sync.set_enabled (true, true, true);
    });
    var provider = new BenchmarkProvider ();
    var server = new McpServer (player, provider, saved, downloads);
    yield server.restore ();
    var client = new Client (executable);
    var remote = new Client (executable);
    yield client.initialize ();
    yield remote.initialize ();
    const string QUERY = """{"query":"benchmark cold search","mode":"music","limit":10}""";
    int64 cold_start = get_monotonic_time ();
    int64 cold_micros = 0;
    Error? failure = null;
    remote.tool.begin ("search", QUERY, (source, result) => {
        try { remote.tool.end (result); cold_micros = get_monotonic_time () - cold_start; }
        catch (Error e) { failure = e; }
    });
    for (int i = 0; !provider.pending && i < 50; i++) {
        Timeout.add (10, () => { benchmark.callback (); return Source.REMOVE; });
        yield;
    }
    assert (provider.pending);
    int64[] pages = new int64[35], searches = new int64[35], warm = new int64[35];
    var previous = yield client.tool ("library",
        """{"category":"playlist","playlist_id":"%s","offset":8980,"limit":20}""".printf (playlist_id));
    string args = """{"category":"playlist","playlist_id":"%s","cursor":"%s","limit":20}""".printf (playlist_id,
        previous.get_string_member ("next_cursor"));
    for (int i = 0; i < pages.length; i++) {
        int64 start = get_monotonic_time ();
        var page = yield client.tool ("library", args);
        pages[i] = get_monotonic_time () - start;
        assert (page.get_array_member ("items").get_length () == 20);
        start = get_monotonic_time ();
        yield client.tool ("search_library", """{"query":"benchmark track","mode":"music","limit":20}""");
        searches[i] = get_monotonic_time () - start;
    }
    assert (provider.pending);
    if (cold_micros == 0 && failure == null) {
        Timeout.add (10, () => {
            if (cold_micros == 0 && failure == null) return Source.CONTINUE;
            benchmark.callback (); return Source.REMOVE;
        });
        yield;
    }
    if (failure != null) throw failure;
    int64[] pings = new int64[warm.length];
    for (int i = 0; i < warm.length; i++) {
        int64 start = get_monotonic_time ();
        yield client.tool ("search", QUERY);
        warm[i] = get_monotonic_time () - start;
        start = get_monotonic_time ();
        yield client.request ("ping");
        pings[i] = get_monotonic_time () - start;
    }
    assert (provider.calls == 1);
    stdout.printf ("MCP playlist p95 %.2f ms, local search p95 %.2f ms, cold provider %.2f ms, warm provider p95 %.2f ms\n",
        p95 (pages), p95 (searches), cold_micros / 1000.0, p95 (warm));
    stdout.printf ("MCP ping p95 %.3f ms, warm provider median %.3f ms [%.3f–%.3f]\n",
        p95 (pings), warm[warm.length / 2] / 1000.0, warm[0] / 1000.0, warm[warm.length - 1] / 1000.0);
    yield saved.library.run_timed ((r) => {
        r.downloads.save_plan (new Storage.DownloadPlan (playlist_id, "audio", 0, directory));
        r.downloads.reconcile (r.playlists, r.catalog);
    }, null, "downloads-setup");
    yield benchmark_contention (saved.library, client, args, mirror_id, ids);
    var move_page = yield client.tool ("library", args);
    string entry = move_page.get_array_member ("items").get_object_element (0).get_string_member ("entry_id");
    int64 move_start = get_monotonic_time ();
    foreach (string action in new string[] {"move_up", "move_down"})
        yield client.tool ("edit_playlist", """{"action":"%s","playlist_id":"%s","entry_id":"%s"}""".printf (action, playlist_id, entry));
    stdout.printf ("10,000-entry adjacent move and undo %.2f ms\n", (get_monotonic_time () - move_start) / 1000.0);
    var restored_page = yield client.tool ("library", args);
    assert (restored_page.get_array_member ("items").get_object_element (0).get_string_member ("entry_id") == entry);
    yield benchmark_multilingual (saved.library, client, playlist_id, 0, 10000);
    if (Environment.get_variable ("ANTHOLOGY_MCP_SCALE") == "1") {
        yield benchmark_multilingual (saved.library, client, playlist_id, 10000, 50000);
        yield benchmark_multilingual (saved.library, client, playlist_id, 50000, 100000);
    }
    yield server.close ();
    yield client.expect_disconnect ();
    yield remote.expect_disconnect ();
}

private async void benchmark_multilingual (Storage.Library library, Client client, string playlist_id,
                                          int previous, int size) throws Error {
    // Reuse the same tracks and memberships after finishing the ASCII comparison.
    string[] titles = {"Café", "東京", "Μουσική", "أغنية", "Песня"};
    for (int start = previous; start < size; start += 500) {
        yield library.run ((r) => {
            string[] ids = new string[500];
            for (int i = start; i < start + ids.length; i++)
                ids[i - start] = r.catalog.save_media ("%011d".printf (i), "song",
                    "%s — Étude %05d".printf (titles[i % titles.length], i)).id;
            if (previous > 0) r.playlists.append_many (playlist_id, ids);
        });
    }
    stdout.printf ("Multilingual playlist size %d\n", size);
    foreach (string query in new string[] {"éTUDE", "CAFÉ", "missing"}) {
        int64[] samples = new int64[15];
        string args = """{"query":"%s","mode":"music","category":"playlists","limit":20}""".printf (query);
        for (int i = 0; i < samples.length; i++) {
            int64 start = get_monotonic_time ();
            var page = yield client.tool ("search_library", args);
            samples[i] = get_monotonic_time () - start;
            assert (page.get_array_member ("items").get_length () == (query == "missing" ? 0 : 20));
        }
        double tail = p95 (samples);
        stdout.printf ("Multilingual %s median %.2f ms [%.2f–%.2f]\n", query,
            samples[samples.length / 2] / 1000.0, samples[0] / 1000.0, tail);
    }
    // Ping behind an outstanding search on the same connection. Consume both
    // replies even if the reader finished before the ping reached the server.
    int64[] pings = new int64[15];
    int overtook = 0;
    for (int i = 0; i < pings.length; i++) {
        yield client.send ("""{"jsonrpc":"2.0","id":-1,"method":"tools/call","params":{"name":"search_library","arguments":{"query":"étude","mode":"music","category":"playlists","offset":1000}}}""");
        int64 start = get_monotonic_time ();
        yield client.send ("""{"jsonrpc":"2.0","id":-2,"method":"ping"}""");
        bool received_ping = false;
        for (int j = 0; j < 2; j++) {
            var reply = yield client.receive ();
            assert (reply.has_member ("result"));
            if (reply.get_int_member ("id") == -2) {
                assert (!received_ping);
                received_ping = true;
                pings[i] = get_monotonic_time () - start;
                if (j == 0) overtook++;
            } else {
                assert (reply.get_int_member ("id") == -1);
                var page = reply.get_object_member ("result").get_object_member ("structuredContent");
                assert (page.get_array_member ("items").get_length () == 20);
            }
        }
        assert (received_ping);
    }
    stdout.printf ("Search ping p95 %.3f ms, returned first %d/%d\n", p95 (pings), overtook, pings.length);
    report_memory ();
}

private void report_memory () throws Error {
    string status;
    if (FileUtils.test ("/proc/self/status", FileTest.EXISTS)) {
        FileUtils.get_contents ("/proc/self/status", out status);
        foreach (string line in status.split ("\n"))
            if (line.has_prefix ("VmRSS:") || line.has_prefix ("VmHWM:")) stdout.printf ("%s\n", line);
    }
}

private async void benchmark_contention (Storage.Library library, Client client, string page_args,
                                         string mirror_id, string[] ids) throws Error {
    int64[] pages = new int64[7], searches = new int64[7], downloads = new int64[7];
    var request = new Json.Object ();
    request.set_int_member ("version", 1); request.set_int_member ("cursor", 0); request.set_int_member ("ack", 0);
    request.set_array_member ("changes", new Json.Array ());
    for (int i = 0; i < pages.length; i++) {
        int iteration = i;
        int pending = 0;
        Error? failure = null;
        foreach (string category in new string[] {"sync", "playlist-refresh", "downloads-reconcile", "playback"}) {
            pending++;
            string operation = category;
            library.run_timed.begin ((r) => {
                switch (operation) {
                    case "sync": r.sync.exchange (request); break;
                    case "playlist-refresh":
                        var entries = new Storage.Entry[100];
                        for (int n = 0; n < entries.length; n++)
                            entries[n] = new Storage.Entry (ids[n], "occurrence-" + n.to_string ());
                        r.playlists.apply_snapshot (mirror_id, new Storage.MirrorSnapshot ("Benchmark mirror %d".printf (iteration), entries, true));
                        break;
                    case "downloads-reconcile": r.downloads.reconcile (r.playlists, r.catalog); break;
                    case "playback": r.activity.save_position (ids[0], "music", 20 + iteration); break;
                }
            }, null, operation, (obj, result) => {
                try { library.run_timed.end (result); }
                catch (Error error) { failure = error; }
                pending--;
            });
        }
        int64 start = get_monotonic_time ();
        var page = yield client.tool ("library", page_args);
        pages[i] = get_monotonic_time () - start;
        assert (page.get_array_member ("items").get_length () == 20);
        start = get_monotonic_time ();
        var search = yield client.tool ("search_library", """{"query":"benchmark track","mode":"music","limit":20}""");
        searches[i] = get_monotonic_time () - start;
        assert (search.get_array_member ("items").get_length () == 20);
        start = get_monotonic_time ();
        yield library.run_read ((r) => { assert (r.downloads.page (51).length == 51); }, null, "downloads-list");
        downloads[i] = get_monotonic_time () - start;
        if (pending > 0) {
            Timeout.add (10, () => {
                if (pending > 0) return Source.CONTINUE;
                benchmark_contention.callback (); return Source.REMOVE;
            });
            yield;
        }
        if (failure != null) throw failure;
    }
    stdout.printf ("Concurrent 10,000-entry fixture p95: playlist %.2f ms, local search %.2f ms, download list %.2f ms\n",
        p95 (pages), p95 (searches), p95 (downloads));
}

private double p95 (int64[] values) {
    for (int i = 0; i < values.length; i++) {
        for (int j = i + 1; j < values.length; j++) {
            if (values[j] >= values[i]) continue;
            int64 minimum = values[j];
            values[j] = values[i];
            values[i] = minimum;
        }
    }
    return values[(values.length * 95 + 99) / 100 - 1] / 1000.0;
}

private async void verify_new_tools (Client client, FakeProvider provider, Storage.Library library) throws Error {
    string first_request = "be5d4dde-1946-4898-88dd-0fe23a550470";
    string second_request = "be5d4dde-1946-4898-88dd-0fe23a550471";
    const string PLAYBACK = """{"uri":"anthology://playback"}""";
    const string QUEUE = """{"uri":"anthology://queue/music"}""";
    var resources = yield client.request ("resources/list");
    assert (resources.get_object_member ("result").get_array_member ("resources").get_length () == 6);
    var read = yield client.request ("resources/read", PLAYBACK);
    var contents = read.get_object_member ("result").get_array_member ("contents").get_object_element (0);
    assert (Json.from_string (contents.get_string_member ("text")).get_object ().get_string_member ("state") == "paused");
    var subscription = yield client.request ("resources/subscribe", QUEUE);
    assert (subscription.has_member ("result"));

    string queue_args = """{"mode":"music","ids":["aaaaaaaaaaa","bbbbbbbbbbb","aaaaaaaaaaa"],"request_id":"%s"}""".printf (first_request);
    var added = yield client.tool ("edit_queue_bulk", queue_args);
    var entry_ids = added.get_array_member ("entry_ids");
    assert (entry_ids.get_length () == 3);
    assert (entry_ids.get_string_element (0) != entry_ids.get_string_element (2));
    var notice = yield client.notice ();
    assert (notice.get_string_member ("method") == "notifications/resources/updated");
    assert (notice.get_object_member ("params").get_string_member ("uri") == "anthology://queue/music");
    yield client.request ("resources/unsubscribe", QUEUE);
    var retry = yield client.tool ("edit_queue_bulk", queue_args);
    assert (retry.get_array_member ("entry_ids").get_string_element (0) == entry_ids.get_string_element (0));
    var queue = yield client.tool ("list_queue", """{"mode":"music"}""");
    assert (queue.get_array_member ("items").get_length () == 4);
    var conflict = yield client.request ("tools/call",
        """{"name":"edit_queue_bulk","arguments":{"mode":"music","ids":["bbbbbbbbbbb"],"request_id":"%s"}}""".printf (first_request));
    assert (conflict.get_object_member ("result").get_boolean_member ("isError"));

    string playlist_args = """{"action":"create","title":"Rap Français","ids":["aaaaaaaaaaa","aaaaaaaaaaa"],"request_id":"%s"}""".printf (second_request);
    var playlist = yield client.tool ("edit_playlist_bulk", playlist_args);
    string playlist_id = playlist.get_object_member ("playlist").get_string_member ("id");
    var repeated = yield client.tool ("edit_playlist_bulk", playlist_args);
    assert (repeated.get_object_member ("playlist").get_string_member ("id") == playlist_id);
    var page = yield client.tool ("library", """{"category":"playlist","playlist_id":"%s","limit":1}""".printf (playlist_id));
    assert (page.get_int_member ("next_offset") == 1);
    assert (page.get_array_member ("items").get_object_element (0).get_string_member ("entry_id") ==
        playlist.get_array_member ("entry_ids").get_string_element (0));
    var next = yield client.tool ("library", """{"category":"playlist","playlist_id":"%s","limit":1,"cursor":"%s"}""".printf (
        playlist_id, page.get_string_member ("next_cursor")));
    assert (!next.has_member ("next_cursor"));
    assert (next.get_array_member ("items").get_object_element (0).get_string_member ("entry_id") ==
        playlist.get_array_member ("entry_ids").get_string_element (1));
    string second = next.get_array_member ("items").get_object_element (0).get_string_member ("entry_id");
    yield client.tool ("edit_playlist", """{"action":"move_up","playlist_id":"%s","entry_id":"%s"}""".printf (playlist_id, second));
    var moved = yield client.tool ("library", """{"category":"playlist","playlist_id":"%s"}""".printf (playlist_id));
    assert (moved.get_array_member ("items").get_object_element (0).get_string_member ("entry_id") == second);
    var edge = yield client.request ("tools/call", """{"name":"edit_playlist","arguments":{"action":"move_up","playlist_id":"%s","entry_id":"%s"}}""".printf (playlist_id, second));
    assert (edge.get_object_member ("result").get_boolean_member ("isError"));
    var tracks = yield client.tool ("search_library", """{"query":"anthology sessions","mode":"music"}""");
    var found = tracks.get_array_member ("items").get_object_element (0);
    assert (found.get_string_member ("id") == "aaaaaaaaaaa" && found.get_array_member ("sources").get_length () == 3);
    string prefix_id = "", substring_id = "";
    yield library.run ((r) => {
        prefix_id = r.playlists.create ("RAP FRANÇAIS archive", "music").id;
        substring_id = r.playlists.create ("A history of rap français", "music").id;
        string backup = r.backup.export_data (false);
        assert (!backup.contains (first_request) && !backup.contains (second_request));
    });
    var playlists = yield client.tool ("search_library", """{"query":"rap FRANÇAIS","mode":"music","category":"playlists"}""");
    var matches = playlists.get_array_member ("items");
    assert (matches.get_length () == 3);
    assert (matches.get_object_element (0).get_string_member ("id") == playlist_id);
    assert (matches.get_object_element (1).get_string_member ("id") == prefix_id);
    assert (matches.get_object_element (2).get_string_member ("id") == substring_id);

    var details = yield client.tool ("media_details", """{"id_or_url":"https://youtu.be/aaaaaaaaaaa?t=2"}""");
    assert (details.get_string_member ("description") == "Fixture details.");
    assert (details.get_array_member ("chapters").get_object_element (0).get_string_member ("url").has_suffix ("&t=0s"));
    provider.fixture_radio = true;
    var selection = yield client.tool ("play_personalized", """{"query":"French rap"}""");
    assert (selection.get_string_member ("status") == "started");
    assert (selection.get_object_member ("item").get_string_member ("id") == "aaaaaaaaaaa");
    assert (selection.get_object_member ("item").get_string_member ("reason") == "liked_track");
    for (int attempt = 0; attempt < 50; attempt++) {
        var filled = yield client.tool ("list_queue", """{"mode":"music"}""");
        if (filled.get_array_member ("items").get_length () > 1) break;
        assert (attempt < 49);
        Timeout.add (10, () => { verify_new_tools.callback (); return Source.REMOVE; });
        yield;
    }
    var recommendations = yield client.tool ("recommend_music", """{"query":"French rap","exclude_queue":false}""");
    assert (recommendations.get_array_member ("items").get_object_element (0).get_string_member ("id") == "bbbbbbbbbbb");
    yield client.tool ("music_feedback", """{"action":"hide_artist","id":"UCfixture"}""");
    var blocked = yield client.tool ("play_personalized", """{"query":"French rap"}""");
    assert (blocked.get_string_member ("status") == "needs_seed");
    yield client.tool ("music_feedback", """{"action":"hide_artist","id":"UCfixture","enabled":false}""");
    yield client.tool ("music_feedback", """{"action":"less_like_this","id":"bbbbbbbbbbb"}""");
    var filtered = yield client.tool ("recommend_music", """{"seed_id":"aaaaaaaaaaa","exclude_queue":false}""");
    assert (filtered.get_array_member ("items").get_length () == 0);
}

int main (string[] args) {
    assert (args.length == 2);
    try {
        string directory = DirUtils.make_tmp ("anthology-mcp-XXXXXX");
        Environment.set_variable ("XDG_RUNTIME_DIR", directory, true);
        Environment.set_variable ("XDG_CACHE_HOME", directory, true);
        Environment.set_variable ("XDG_DATA_HOME", directory, true);
        var loop = new MainLoop ();
        exercise.begin (args[1], directory, (source, result) => {
            try { exercise.end (result); } catch (Error e) { error ("MCP fixture: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    } catch (Error e) { error ("MCP fixture setup: %s", e.message); }
    return 0;
}
