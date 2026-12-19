private void check_request_limits () throws Error {
    var parser = new Json.Parser ();
    parser.load_from_data (Anthology.Protocol.request ("fixture", "channel", "UCfixture"));
    assert (parser.get_root ().get_object ().get_object_member ("params").get_int_member ("limit") == 20);
    foreach (int64 limit in new int64[] {1, 20, 32, 50}) {
        var options = new Json.Object ();
        options.set_int_member ("limit", limit);
        options.set_string_member ("value", "ignored-option-value");
        options.set_string_member ("continuation", "fixture-next");
        parser.load_from_data (Anthology.Protocol.request ("fixture", "channel", "UCfixture", options));
        var parameters = parser.get_root ().get_object ().get_object_member ("params");
        assert (parameters.get_int_member ("limit") == limit && parameters.get_string_member ("value") == "UCfixture");
        assert (parameters.get_string_member ("continuation") == "fixture-next");
    }
    foreach (int64 limit in new int64[] {0, -1, 51, int64.MAX}) {
        var options = new Json.Object (); options.set_int_member ("limit", limit);
        try { Anthology.Protocol.request ("fixture", "channel", "UCfixture", options); assert_not_reached (); }
        catch (Anthology.HelperError.INVALID_REQUEST expected) {}
    }
    foreach (string value in new string[] {"\"PRIVATE_LIMIT\"", "50.0", "true", "null", "[]", "{}"}) {
        parser.load_from_data ("{\"limit\":" + value + "}");
        try { Anthology.Protocol.request ("fixture", "channel", "UCfixture", parser.get_root ().get_object ()); assert_not_reached (); }
        catch (Anthology.HelperError.INVALID_REQUEST expected) { assert (!expected.message.contains ("PRIVATE_LIMIT")); }
    }
}

private void check_resolution_metadata () throws Error {
    var parser = new Json.Parser ();
    parser.load_from_data ("""{"id":"aaaaaaaaaaa","kind":"video","is_live":false,
        "streams":[{"url":"https://example.invalid/ephemeral","audio_codec":"aac","video_codec":"h264","headers":{}}],
        "subtitles":[],"item":{"id":"aaaaaaaaaaa","kind":"video","title":"Public title","creators":[],
        "is_live":false,"shorts_status":"unknown","artwork_uri":"https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg"}}""");
    var result = parser.get_root ().get_object ();
    Anthology.ResultValidator.validate (result, "resolve_video");
    var item = result.get_object_member ("item");
    item.set_string_member ("description", "Public description\nWith Unicode: é 🎵");
    Anthology.ResultValidator.validate (result, "resolve_video");
    item.set_int_member ("description", 5);
    try { Anthology.ResultValidator.validate (result, "resolve_video"); assert_not_reached (); }
    catch (Anthology.HelperError.PROTOCOL expected) {}
    var description = new StringBuilder ();
    for (int i = 0; i < 32769; i++) description.append ("x");
    item.set_string_member ("description", description.str);
    try { Anthology.ResultValidator.validate (result, "resolve_video"); assert_not_reached (); }
    catch (Anthology.HelperError.PROTOCOL expected) {}
    item.set_null_member ("description");
    item.set_string_member ("id", "bbbbbbbbbbb");
    bool rejected = false;
    try { Anthology.ResultValidator.validate (result, "resolve_video"); }
    catch (Anthology.HelperError.PROTOCOL e) { rejected = true; }
    assert (rejected);
    item.set_string_member ("id", "aaaaaaaaaaa");
    item.set_string_member ("artwork_uri", "https://example.invalid/PRIVATE");
    rejected = false;
    try { Anthology.ResultValidator.validate (result, "resolve_video"); }
    catch (Anthology.HelperError.PROTOCOL e) { rejected = true; assert (!e.message.contains ("PRIVATE")); }
    assert (rejected);
}

private void check_detail_metadata () throws Error {
    var parser = new Json.Parser ();
    parser.load_from_data ("""{"items":[],"continuation":null,"complete":true,
        "description":"Public biography","monthly_listeners":"1.2M","songs_playlist":"PLfixture",
        "channel_tabs":["videos","live","playlists"],"channel_sorts":["newest","popular","oldest"],
        "channel_tab":"videos","channel_sort":"newest","handle":"@fixture","subscriber_count_text":"1K subscribers",
        "video_count_text":"10 videos","singles":[],"related_artists":[],
        "metadata":{"id":"aaaaaaaaaaa","kind":"song","title":"Fixture","creators":[],"is_live":false,
        "shorts_status":"unknown","album_id":"MPREfixture","album_title":"Fixture album"}}""");
    var result = parser.get_root ().get_object ();
    Anthology.ResultValidator.validate (result, "related");
    foreach (string field in new string[] {"description", "channel_tabs", "channel_sorts", "channel_tab", "channel_sort", "metadata"}) {
        var saved = result.get_member (field).copy ();
        result.set_int_member (field, 42);
        try { Anthology.ResultValidator.validate (result, "related"); assert_not_reached (); }
        catch (Anthology.HelperError.PROTOCOL expected) {}
        result.set_member (field, saved);
    }
    var metadata = result.get_object_member ("metadata");
    metadata.set_string_member ("album_id", "https://example.invalid/PRIVATE");
    try { Anthology.ResultValidator.validate (result, "related"); assert_not_reached (); }
    catch (Anthology.HelperError.PROTOCOL expected) { assert (!expected.message.contains ("PRIVATE")); }
    metadata.set_string_member ("album_id", "MPREfixture");
    result.set_string_member ("channel_tab", "shorts");
    try { Anthology.ResultValidator.validate (result, "channel"); assert_not_reached (); }
    catch (Anthology.HelperError.PROTOCOL expected) {}
}

private void check_comments () throws Error {
    var parser = new Json.Parser ();
    parser.load_from_data ("""{"comments":[{"id":"fixture","author":"@viewer","text":"Public text 🎵",
        "published_text":"2 days ago","like_count_text":"12","pinned":true,"channel_owner":false}],
        "continuation":null,"complete":true}""");
    var result = parser.get_root ().get_object ();
    Anthology.ResultValidator.validate (result, "comments");
    foreach (string field in new string[] {"continuation", "complete"}) {
        var saved = result.get_member (field).copy ();
        result.set_int_member (field, 42);
        try { Anthology.ResultValidator.validate (result, "comments"); assert_not_reached (); }
        catch (Anthology.HelperError.PROTOCOL expected) {}
        result.remove_member (field);
        try { Anthology.ResultValidator.validate (result, "comments"); assert_not_reached (); }
        catch (Anthology.HelperError.PROTOCOL expected) {}
        result.set_member (field, saved);
    }
    result.set_string_member ("continuation", string.nfill (16001, 'x'));
    try { Anthology.ResultValidator.validate (result, "comments"); assert_not_reached (); }
    catch (Anthology.HelperError.PROTOCOL expected) {}
    result.set_null_member ("continuation");
    var comment = result.get_array_member ("comments").get_object_element (0);
    foreach (string field in new string[] {"id", "author", "text", "published_text", "like_count_text", "pinned", "channel_owner"}) {
        var saved = comment.get_member (field).copy ();
        comment.set_int_member (field, 42);
        try { Anthology.ResultValidator.validate (result, "comments"); assert_not_reached (); }
        catch (Anthology.HelperError.PROTOCOL expected) {}
        comment.set_member (field, saved);
    }
    foreach (string field in new string[] {"id", "text"}) {
        var saved = comment.get_member (field).copy (); comment.set_string_member (field, " ");
        try { Anthology.ResultValidator.validate (result, "comments"); assert_not_reached (); }
        catch (Anthology.HelperError.PROTOCOL expected) {}
        comment.set_member (field, saved);
    }
    foreach (string field in new string[] {"id", "author", "text", "published_text", "like_count_text"}) {
        int limit = field == "text" ? 8192 : field == "published_text" ? 128 : field == "like_count_text" ? 64 : 256;
        var saved = comment.get_member (field).copy ();
        comment.set_string_member (field, string.nfill (limit + 1, 'x'));
        try { Anthology.ResultValidator.validate (result, "comments"); assert_not_reached (); }
        catch (Anthology.HelperError.PROTOCOL expected) {}
        comment.set_member (field, saved);
    }
    var comments = result.get_array_member ("comments");
    var copy = comments.get_element (0).copy ();
    for (int i = 0; i < 5; i++) comments.add_element (copy.copy ());
    try { Anthology.ResultValidator.validate (result, "comments"); assert_not_reached (); }
    catch (Anthology.HelperError.PROTOCOL expected) {}
    result.set_array_member ("comments", new Json.Array ());
    Anthology.ResultValidator.validate (result, "comments");
}

private async void check (string python, string script, string mode, string path,
                          int expected = -1) {
    var client = new Anthology.HelperClient ();
    int events = 0;
    client.progress.connect ((event) => { events++; });
    var cancel = new Cancellable ();
    uint cancel_timer = 0;
    if (mode == "cancel" || mode == "progress_cancel") {
        cancel_timer = Timeout.add (300, () => { cancel.cancel (); cancel_timer = 0; return Source.REMOVE; });
    }
    if (mode == "pre_cancel") cancel.cancel ();
    string[] argv = {python, script, mode};
    if (mode == "missing") argv = {"/anthology-test-no-such-executable"};
    try {
        var result = yield client.call (argv, mode.has_prefix ("progress") ? "download_video" : "test", path,
            mode == "timeout" ? 300 : 5000, cancel);
        assert (expected == -1);
        if (mode.has_prefix ("progress")) {
            assert (events == 1);
            assert (result.get_int_member ("bytes") == 20);
        } else assert (result.get_array_member ("items").get_length () == 0);
    } catch (Error e) {
        if (expected == -2 ? !(e is IOError.CANCELLED) : (!(e is Anthology.HelperError) || e.code != expected)) {
            stderr.printf ("%s: unexpected error: %s (%d), expected %d\n", mode, e.message, e.code, expected);
            assert_not_reached ();
        }
        assert (!e.message.contains ("PRIVATE_URL"));
    }
    if (cancel_timer != 0) Source.remove (cancel_timer);
    if (mode == "timeout" || mode == "cancel" || mode == "orphan" || mode == "progress_cancel") {
        try {
            string pid_text;
            FileUtils.get_contents (path, out pid_text);
            int pid = int.parse (pid_text);
            // A killed descendant can briefly remain a zombie until adopted/reaped.
            for (int attempt = 0; attempt < 50; attempt++) {
                string state;
                // Reaping can remove the proc entry between an existence check and read.
                try { FileUtils.get_contents ("/proc/%d/stat".printf (pid), out state); }
                catch (FileError e) {
                    // procfs can report ESRCH as well as ENOENT while a child is reaped.
                    if (!FileUtils.test ("/proc/%d".printf (pid), FileTest.EXISTS)) break;
                    throw e;
                }
                if (state.contains (") Z ") || state.contains (") X ")) break;
                assert (attempt < 49);
                Timeout.add (20, () => { check.callback (); return Source.REMOVE; });
                yield;
            }
            FileUtils.unlink (path);
        } catch (FileError e) {
            stderr.printf ("Child lifecycle check failed: %s\n", e.message);
            assert_not_reached ();
        }
    }
    stdout.printf ("ok: %s\n", mode);
}

private async void suite (string[] args) {
    try {
        Anthology.Protocol.response ("""{"version":1,"id":"fixture","ok":false,
            "error":{"code":"age_restricted","message":"PRIVATE_PROVIDER_TEXT"}}""", "fixture");
        assert_not_reached ();
    } catch (Anthology.HelperError.AGE_RESTRICTED expected) {
        assert (!expected.message.contains ("PRIVATE_PROVIDER_TEXT"));
    } catch (Error unexpected) { assert_not_reached (); }
    try {
        var client = new Anthology.HelperClient ();
        string[] command = {args[1], args[2], "extractor_setup"};
        var installed = yield client.call (command, "provision_extractor", "");
        assert (installed.get_string_member ("dependency_stamp") == string.nfill (64, 'a'));
        var refreshed = yield client.call (command, "refresh_extractor", "");
        assert (refreshed.get_members ().length () == 0);
    } catch (Error e) { error ("Extractor setup reply rejected: %s", e.message); }
    string path = "";
    try { path = DirUtils.make_tmp ("anthology-test-XXXXXX"); } catch (Error e) { assert_not_reached (); }
    string pid_path = Path.build_filename (path, "child.pid");
    yield check (args[1], args[2], "success", pid_path);
    yield check (args[1], args[2], "missing", pid_path, Anthology.HelperError.MISSING_DEPENDENCY);
    yield check (args[1], args[2], "invalid", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "invalid_utf8", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "nul", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "bad_items", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "pre_cancel", pid_path, -2);
    yield check (args[1], args[2], "empty", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "wrong_id", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "wrong_version", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "bad_result", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "multi", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "early", pid_path, Anthology.HelperError.PROCESS);
    yield check (args[1], args[2], "provider", pid_path, Anthology.HelperError.PROVIDER);
    yield check (args[1], args[2], "flood", pid_path, Anthology.HelperError.OUTPUT_LIMIT);
    yield check (args[1], args[2], "timeout", pid_path, Anthology.HelperError.TIMEOUT);
    yield check (args[1], args[2], "cancel", pid_path, -2);
    yield check (args[1], args[2], "orphan", pid_path);
    yield check (args[1], args[2], "progress", pid_path);
    yield check (args[1], args[2], "progress_wrong_id", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "progress_negative", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "progress_private", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "progress_bad_stage", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "progress_bad_result", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "progress_no_terminal", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "progress_after_terminal", pid_path, Anthology.HelperError.PROTOCOL);
    yield check (args[1], args[2], "progress_cancel", pid_path, -2);
    DirUtils.remove (path);
}

int main (string[] args) {
    Test.init (ref args);
    try { check_request_limits (); check_resolution_metadata (); check_detail_metadata (); check_comments (); }
    catch (Error e) { error ("Resolution metadata validation failed"); }
    var loop = new MainLoop ();
    suite.begin (args, (obj, res) => { suite.end (res); loop.quit (); });
    loop.run ();
    return 0;
}
