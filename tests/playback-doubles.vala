class FakePlayer : Anthology.PlaybackBackend {
    public double seconds;
    public bool stopped = true;
    public int loads;
    public int stops;
    public int seeks;
    public bool closed;
    public double rate = 1;
    public bool is_paused;
    public bool defer_load;
    public int failing_loads;
    public Anthology.PlaybackFailure failure_reason = Anthology.PlaybackFailure.NETWORK;
    public string media_title = "";
    public string loaded_title = "";
    public override void set_media_title (string title) { media_title = title; }
    public override double position { get { return seconds; } }
    public override double duration { get { return 120; } }
    public override bool seekable { get { return true; } }
    public override bool paused { get { return is_paused; } }
    public override Anthology.PlaybackFailure failure () { return failure_reason; }
    public override double playback_rate { get { return rate; } }
    public override void load (Json.Object resolution, bool paused = false) {
        assert (stopped);
        stopped = false;
        is_paused = paused;
        seconds = 0;
        loads++;
        loaded_title = media_title;
        if (failing_loads > 0) { failing_loads--; failed (); }
        else if (!defer_load) { loaded (); restarted (); }
    }
    public override void stop () { stopped = true; stops++; }
    public override void pause () { is_paused = !is_paused; }
    public override void seek (double value) { seconds = value; seeks++; }
    public override void speed (double value) { rate = value; }
    public override void subtitle (string? url) {}
    public override async void close () { stopped = true; closed = true; }
}

class FakeProvider : Anthology.Provider {
    public int calls;
    public bool fail;
    public bool slow;
    public uint response_delay_ms = 100;
    public string last_resolution;
    public bool empty;
    public bool cancelled;
    public bool resolving;
    public bool paginated;
    public bool page_fail;
    // Opt-in visual fixtures leave backend and protocol tests unchanged.
    public bool fixture_artwork;
    public bool fixture_radio;
    public string fixture_radio_id = "bbbbbbbbbbb";
    public bool fixture_resolution_metadata;
    public bool fixture_video;
    public int fixture_repetitions = 1;
    public override async Json.Object request_page (string mode, string operation, string value,
                                                  Json.Object? options = null, Cancellable? cancel = null) throws Error {
        if (operation.has_suffix ("search") && options != null && options.has_member ("filter")) {
            string filter = options.get_string_member ("filter");
            if (mode == "music") assert (filter in new string[] {"songs", "artists", "albums", "playlists", "videos"});
            else assert (filter in new string[] {"all", "video", "channel", "playlist"});
        }
        if (operation.has_prefix ("resolve_")) last_direct_audio = options != null && options.has_member ("direct_audio") && options.get_boolean_member ("direct_audio");
        if (operation.has_prefix ("resolve_") && options != null && options.has_member ("height"))
            last_height = (int) options.get_int_member ("height");
        bool more = options != null && options.has_member ("continuation");
        if (more && page_fail) throw new Anthology.HelperError.NETWORK ("fixture pagination failure");
        var result = yield request (mode, operation, value, cancel);
        if (operation.has_suffix ("search") && (fixture_repetitions > 1 || (paginated && more)))
            expand_search_results (result, paginated && more);
        if (paginated && operation.has_suffix ("search")) {
            if (more) result.set_null_member ("continuation");
            else result.set_string_member ("continuation", "fixture-next");
            result.set_boolean_member ("complete", more);
        }
        return result;
    }

    private void expand_search_results (Json.Object result, bool next_page) {
        var original = result.get_array_member ("items");
        var expanded = new Json.Array ();
        int page_size = fixture_repetitions * (int) original.get_length ();
        for (int i = 0; i < fixture_repetitions; i++) {
            foreach (var node in original.get_elements ()) {
                if (!next_page && i == 0) {
                    expanded.add_element (node.copy ());
                    continue;
                }
                var source = node.get_object ();
                var item = new Json.Object ();
                foreach (string name in source.get_members ())
                    item.set_member (name, source.get_member (name).copy ());
                int index = (next_page ? page_size : 0) + (int) expanded.get_length ();
                string kind = source.get_string_member ("kind");
                string id = kind in new string[] {"song", "video", "live"} ? "%011d".printf (index) :
                    "%s-%d".printf (source.get_string_member ("id"), index);
                item.set_string_member ("id", id);
                expanded.add_object_element (item);
            }
        }
        result.set_array_member ("items", expanded);
    }

    public string last_operation;
    public int last_height = -1;
    public bool last_direct_audio;
    public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
        calls++;
        bool response_empty = empty;
        last_operation = operation;
        if (slow) {
            resolving = true;
            Timeout.add (response_delay_ms, () => { request.callback (); return Source.REMOVE; });
            yield;
            resolving = false;
        }
        if (cancel != null && cancel.is_cancelled ()) { cancelled = true; cancel.set_error_if_cancelled (); }
        if (fail) throw new Anthology.HelperError.NETWORK ("sanitized fixture");
        var parser = new Json.Parser ();
        if (operation == "media_details") {
            parser.load_from_data ("""{
                "item":{"id":"aaaaaaaaaaa","kind":"video","title":"Public fixture video","description":"Fixture details.",
                    "creators":[],"is_live":false,"duration_seconds":120,"shorts_status":"unknown"},
                "chapters":[{"title":"Introduction","start_seconds":0,"end_seconds":25}]
            }""");
            parser.get_root ().get_object ().get_object_member ("item").set_string_member ("id", value);
        } else if (operation.has_prefix ("resolve_")) {
            last_resolution = operation;
            parser.load_from_data ("""{"subtitles":[],"streams":[]}""");
        } else if (operation == "comments") {
            parser.load_from_data ("""{"comments":[],"continuation":null,"complete":true}""");
        } else if (response_empty) {
            parser.load_from_data ("""{"items":[],"continuation":null,"complete":true}""");
        } else {
            parser.load_from_data ("""{"items":[
                {"id":"aaaaaaaaaaa","kind":"song","title":"Fixture & song","creators":[],"is_live":false,"shorts_status":"unknown","duration_seconds":120},
                {"id":"UCfixture","kind":"artist","title":"Fixture artist","creators":[],"is_live":false,"shorts_status":"unknown"},
                {"id":"MPREfixture","kind":"album","title":"Fixture album","creators":[],"is_live":false,"shorts_status":"unknown"}
            ],"continuation":null,"complete":false}""");
        }
        var result = parser.get_root ().get_object ();
        if (fixture_resolution_metadata && operation.has_prefix ("resolve_")) {
            var item = new Json.Object ();
            item.set_string_member ("id", value);
            item.set_string_member ("kind", operation == "resolve_music" ? "song" : operation == "resolve_live" ? "live" : "video");
            item.set_string_member ("title", operation == "resolve_music" ? "Resolved fixture song" : "Resolved fixture video");
            item.set_boolean_member ("is_live", operation == "resolve_live");
            item.set_string_member ("shorts_status", "unknown");
            item.set_int_member ("duration_seconds", 120);
            // Match the provisional pasted-link thumbnail exactly: display
            // metadata must refresh even when identity and artwork do not.
            item.set_string_member ("artwork_uri", "https://i.ytimg.com/vi/" + value + "/hqdefault.jpg");
            var creator = new Json.Object (); creator.set_string_member ("id", "UCresolved");
            creator.set_string_member ("name", "Resolved fixture creator");
            creator.set_string_member ("artwork_uri", "https://i.ytimg.com/vi/fixture-art-1/hqdefault.jpg");
            var creators = new Json.Array (); creators.add_object_element (creator); item.set_array_member ("creators", creators);
            result.set_object_member ("item", item);
        }
        if (fixture_artwork && result.has_member ("items")) {
            int index = 0;
            foreach (var node in result.get_array_member ("items").get_elements ()) {
                var item = node.get_object ();
                item.set_string_member ("artwork_uri", "https://i.ytimg.com/vi/fixture-art-%d/hqdefault.jpg".printf (index++));
                if (fixture_video && mode == "video") {
                    string kind = item.get_string_member ("kind");
                    item.set_string_member ("kind", kind == "song" ? "video" : kind == "artist" ? "channel" : "playlist");
                    if (item.get_string_member ("kind") == "video") {
                        var description = new StringBuilder ("Fixture video description.\n");
                        for (int i = 0; i < 12; i++) description.append ("Public description text that wraps naturally and can be expanded.\n");
                        item.set_string_member ("description", description.str);
                    }
                }
                if (item.get_string_member ("kind") == "song" || item.get_string_member ("kind") == "video") {
                    var creator = new Json.Object ();
                    creator.set_string_member ("id", "UCfixture");
                    creator.set_string_member ("name", mode == "music" ? "Anthology Sessions" : "Anthology Studio");
                    creator.set_string_member ("artwork_uri", "https://i.ytimg.com/vi/fixture-art-1/hqdefault.jpg");
                    var creators = new Json.Array (); creators.add_object_element (creator);
                    item.set_array_member ("creators", creators);
                }
            }
        }
        if (fixture_radio && operation == "related") {
            var song = result.get_array_member ("items").get_element (0).copy ();
            song.get_object ().set_string_member ("id", fixture_radio_id);
            song.get_object ().set_string_member ("title", "Related fixture song");
            result.get_array_member ("items").add_element (song);
        }
        return result;
    }
}

class FakeDownloader : Anthology.DownloadRunner {
    public int calls;
    public override async string run (Anthology.Storage.Job job, string identity, string directory, Cancellable cancel) throws Error {
        calls++;
        Timeout.add (20, () => { run.callback (); return Source.REMOVE; }); yield;
        cancel.set_error_if_cancelled ();
        string output = Path.build_filename (directory, "media.webm");
        FileUtils.set_contents (output, "fixture"); return output;
    }
}
