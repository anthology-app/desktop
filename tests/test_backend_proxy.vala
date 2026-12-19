using Anthology;

private string directory;

private class FixtureRoutes : Object, ProxyResolver {
    public bool conflicting;
    public bool blocked;
    private signal void released ();
    public void release () { blocked = false; released (); }
    public bool is_supported () { return true; }
    public string[] lookup (string uri, Cancellable? cancel = null) throws Error {
        if (cancel != null) cancel.set_error_if_cancelled ();
        return conflicting && (uri.has_suffix ("/audio") || uri.has_suffix ("/caption")) ? new string[] {"direct://"} :
            new string[] {"http://127.0.0.1:9"};
    }
    public async string[] lookup_async (string uri, Cancellable? cancel = null) throws Error {
        if (blocked) {
            var ready = new ProviderCompletion ();
            ulong handler = released.connect (() => { ready.mark_completed (); });
            try { yield ready.wait (cancel); } finally { disconnect (handler); }
        }
        return lookup (uri, cancel);
    }
}

private Json.Object resolution (bool split = false) {
    var result = new Json.Object (); result.set_string_member ("id", "aaaaaaaaaaa"); result.set_string_member ("kind", "video");
    result.set_boolean_member ("is_live", false); result.set_array_member ("subtitles", new Json.Array ());
    var streams = new Json.Array ();
    for (int i = 0; i < (split ? 2 : 1); i++) {
        var stream = new Json.Object ();
        stream.set_string_member ("url", "https://127.0.0.1:9/" + (i == 0 ? "video" : "audio"));
        stream.set_string_member ("video_codec", i == 0 ? "avc1" : "none");
        stream.set_string_member ("audio_codec", i == 0 ? "none" : "opus");
        stream.set_object_member ("headers", new Json.Object ()); streams.add_object_element (stream);
    }
    result.set_array_member ("streams", streams); return result;
}

private async void delay () { Timeout.add (10, () => { delay.callback (); return Source.REMOVE; }); yield; }

private async void exercise () throws Error {
    var library = yield Storage.Library.open (Path.build_filename (directory, "library.sqlite3"));
    var proxy = NetworkProxy.get_default ();
    var routes = new FixtureRoutes (); proxy.system_resolver = routes;
    yield proxy.configure (library, "system", "");
    var backend = new MpvBackend ("null");
    var single = resolution ();
    try { backend.load (single); assert_not_reached (); } catch (IOError.CANCELLED expected) {}
    assert (!backend.uses_native_network);
    routes.conflicting = true;
    try { yield backend.prepare_network (resolution (true)); assert_not_reached (); }
    catch (IOError.NOT_SUPPORTED expected) {}
    try { backend.load (single); assert_not_reached (); } catch (IOError.CANCELLED expected) {}

    routes.conflicting = false; routes.blocked = true;
    bool finished = false, stale = false;
    backend.prepare_network.begin (single, null, (o, r) => {
        try { backend.prepare_network.end (r); }
        catch (IOError.CANCELLED expected) { stale = true; }
        catch (Error e) { error ("Unexpected network preparation failure"); }
        finished = true;
    });
    yield proxy.configure (library, "direct", ""); routes.release ();
    int64 deadline = get_monotonic_time () + 5000000;
    while (!finished && get_monotonic_time () < deadline) yield delay ();
    assert (finished && stale && !backend.uses_native_network);
    try { backend.load (single); assert_not_reached (); } catch (IOError.CANCELLED expected) {}
    yield proxy.configure (library, "system", "");
    yield backend.prepare_network (single);
    // A setting change after resolution must be caught immediately before
    // enqueueing loadfile, without exposing a URL to the stale route.
    yield proxy.configure (library, "direct", "");
    try { backend.load (single); assert_not_reached (); } catch (IOError.CANCELLED expected) {}
    yield proxy.configure (library, "system", "");
    yield backend.prepare_network (single); backend.load (single);
    assert (backend.uses_native_network);
    routes.conflicting = true; int caption_failures = 0;
    backend.subtitle_failed.connect (() => { caption_failures++; });
    backend.subtitle ("https://127.0.0.1:9/caption");
    deadline = get_monotonic_time () + 5000000;
    while (caption_failures == 0 && get_monotonic_time () < deadline) yield delay ();
    assert (caption_failures == 1); // Caption route conflicts never fetch directly.
    backend.stop (); assert (!backend.uses_native_network);
    yield backend.prepare_network (null);
    try { backend.load_cached ("https://127.0.0.1:9/cached"); assert_not_reached (); }
    catch (IOError.INVALID_ARGUMENT expected) {}
    var preloaded = resolution (); preloaded.set_string_member ("kind", "song");
    var audio = preloaded.get_array_member ("streams").get_object_element (0);
    audio.set_string_member ("video_codec", "none"); audio.set_string_member ("audio_codec", "opus");
    try { backend.load_preloaded (preloaded, "https://127.0.0.1:9/preloaded"); assert_not_reached (); }
    catch (IOError.INVALID_ARGUMENT expected) {}
    yield backend.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (Path.build_filename (directory, "library.sqlite3" + suffix));
}

int main (string[] args) {
    try { directory = DirUtils.make_tmp ("anthology-backend-proxy-XXXXXX"); } catch (Error e) { return 1; }
    Environment.set_variable ("GSETTINGS_BACKEND", "memory", true); Environment.set_variable ("GTK_A11Y", "none", true);
    Environment.set_variable ("XDG_CACHE_HOME", Path.build_filename (directory, "cache"), true);
    NetworkProxy.capture_environment ();
    Test.init (ref args); Adw.init ();
    var loop = new MainLoop (); int status = 0;
    exercise.begin ((o, r) => {
        try { exercise.end (r); } catch (Error e) { stderr.printf ("Backend proxy fixture failed (%d)\n", e.code); status = 1; }
        loop.quit ();
    }); loop.run (); return status;
}
