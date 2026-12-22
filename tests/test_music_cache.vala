using Anthology;

[CCode (cname = "anthology_test_reset_counters", cheader_filename = "performance-counters.h")]
private extern void reset_counters ();
[CCode (cname = "anthology_test_audio_reads", cheader_filename = "performance-counters.h")]
private extern int audio_reads ();
[CCode (cname = "anthology_test_hashes", cheader_filename = "performance-counters.h")]
private extern int hashes ();

private class AudioFixture : Object {
    public Soup.Server server = new Soup.Server ("server-header", "Anthology fixture", null);
    public string url;
    public int requests;
    public int64 sent;
    public string mode = "ok";
    public Soup.ServerMessage? stalled;
    public uint8[] audio = new uint8[MusicCache.BLOCK_BYTES * 2 + 1234];
    public AudioFixture (bool listen = true) throws Error {
        for (int i = 0; i < audio.length; i++) audio[i] = (uint8) ((i * 17 + i / 101) % 251);
        server.add_handler (null, (s, msg, path, query) => {
            requests++;
            if (mode == "offline") { msg.set_status (503, null); return; }
            if (mode == "redirect") { msg.set_redirect (302, url + "redirect"); return; }
            string range = msg.get_request_headers ().get_one ("Range");
            assert (range.has_prefix ("bytes="));
            string[] parts = range.substring (6).split ("-");
            int start = int.parse (parts[0]); int end = int.min (int.parse (parts[1]), audio.length - 1);
            if (mode == "ignored") msg.get_request_headers ().remove ("Range");
            msg.set_status (mode == "ignored" ? 200 : 206, null);
            msg.get_response_headers ().set_content_type ("audio/webm", null);
            msg.get_response_headers ().set_content_range (mode == "bad-range" ? start + 1 : start, end, audio.length);
            msg.get_response_headers ().replace ("ETag", mode == "changed" ? "\"v2\"" : "\"v1\"");
            int length = mode == "truncated" ? (end - start) / 2 : end - start + 1;
            uint8[] body = audio[start:start + length];
            msg.get_response_body ().append_bytes (new Bytes (body));
            msg.get_response_body ().complete (); sent += length;
            if (mode == "stalled") { server.pause_message (msg); stalled = msg; }
        });
        if (listen) {
            server.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
            url = server.get_uris ().data.to_string () + "audio";
        } else url = "";
    }
    public Json.Object resolution (string id = "aaaaaaaaaaa") {
        var result = new Json.Object ();
        result.set_string_member ("id", id); result.set_boolean_member ("is_live", false);
        result.set_array_member ("subtitles", new Json.Array ());
        var streams = new Json.Array (); var stream = new Json.Object ();
        stream.set_string_member ("url", url); stream.set_string_member ("format_id", "251");
        stream.set_string_member ("audio_codec", "opus"); stream.set_string_member ("video_codec", "none");
        stream.set_object_member ("headers", new Json.Object ()); streams.add_object_element (stream);
        result.set_array_member ("streams", streams); return result;
    }
}

private async void read_at (MusicCache cache, string uri, AudioFixture fixture, int offset, int count, Cancellable? cancel = null) throws Error {
    yield MusicCache.run (() => {
        var input = cache.open_stream (uri); assert (input != null);
        try {
            ((Seekable) input).seek (offset, SeekType.SET, cancel);
            uint8[] bytes = new uint8[count]; size_t n;
            input.read_all (bytes, out n, cancel); assert (n == count);
            for (int i = 0; i < count; i++) assert (bytes[i] == fixture.audio[offset + i]);
        } finally { try { input.close (); } catch (Error ignored) {} }
    });
}

private async void delay (uint milliseconds = 10) {
    Timeout.add (milliseconds, () => { delay.callback (); return Source.REMOVE; }); yield;
}

private string seed_cached_song (string root, string id, uint8[] audio) throws Error {
    string key = Checksum.compute_for_string (ChecksumType.SHA256, id + ":251:opus");
    string folder = Path.build_filename (root, key);
    assert (DirUtils.create_with_parents (folder, 0700) == 0);
    var index = new KeyFile ();
    index.set_string ("song", "id", id); index.set_string ("song", "format", "251:opus");
    index.set_string ("song", "title", "Lazy verification fixture"); index.set_string ("song", "byline", "Fixture artist");
    index.set_string ("song", "artwork", ""); index.set_double ("song", "duration", 180);
    index.set_int64 ("song", "total", audio.length); index.set_int64 ("song", "touched", get_real_time ());
    for (int start = 0, number = 0; start < audio.length; start += MusicCache.BLOCK_BYTES, number++) {
        uint8[] block = audio[start:int.min (audio.length, start + MusicCache.BLOCK_BYTES)];
        FileUtils.set_data (Path.build_filename (folder, "%d.audio".printf (number)), block);
        index.set_string ("blocks", number.to_string (), Checksum.compute_for_data (ChecksumType.SHA256, block));
    }
    FileUtils.set_contents (Path.build_filename (folder, "entry.ini"), index.to_data ());
    return folder;
}

private void change_block (string path) throws Error {
    var file = File.new_for_path (path);
    var timestamps = file.query_info ("time::modified,time::modified-usec", FileQueryInfoFlags.NONE);
    var output = file.open_readwrite ();
    output.output_stream.write_all ("changed block".data, null, null); output.close ();
    file.set_attributes_from_info (timestamps, FileQueryInfoFlags.NONE);
}

private class CoverTransport : ArtworkTransport {
    public int calls;
    public string? last_uri;

    public override async ArtworkResponse fetch (string uri, string? etag, string? modified, Cancellable cancel) throws Error {
        calls++;
        last_uri = uri;
        var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 16, 16);
        pixbuf.fill (0x3584e4ff);
        uint8[] data;
        pixbuf.save_to_buffer (out data, "png");
        var response = new ArtworkResponse ();
        response.bytes = new Bytes (data);
        return response;
    }
}

private string artwork_path (string uri) {
    return Path.build_filename (ArtworkCache.directory (), Checksum.compute_for_string (ChecksumType.SHA256, uri) + ".image");
}

private async void offline_covers () throws Error {
    string root = DirUtils.make_tmp ("anthology-music-covers-XXXXXX");
    string library_path = Path.build_filename (root, "library.sqlite3");
    var library = yield Anthology.Storage.Library.open (library_path);
    var fixture = new AudioFixture ();
    seed_cached_song (root, "aaaaaaaaaaa", fixture.audio);
    seed_cached_song (root, "ddddddddddd", fixture.audio);
    string older = "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg";
    string browse = "https://i.ytimg.com/vi/ccccccccccc/hqdefault.jpg";
    string legacy = "https://yt3.googleusercontent.com/old-cover";
    var stored = new MediaItem ("ddddddddddd", "song", "Legacy song");
    stored.artwork_uri = legacy;
    stored.creators = {new MediaItem ("UCfixture", "artist", "Fixture artist")};
    yield library.run ((r) => { LibraryService.save_item (r, stored, "music"); });
    var transport = new CoverTransport ();
    ArtworkCache.transport = transport;
    yield ArtworkCache.configure (2);
    yield ArtworkCache.load (older);
    yield ArtworkCache.load (browse);

    var cache = new MusicCache (root);
    yield cache.prepare ();
    yield cache.track_artwork (library);
    yield ArtworkCache.configure (1);
    assert ((yield ArtworkCache.usage ()).images == 2);
    assert (transport.calls == 2);
    // An existing index with no cover can backfill from its library metadata
    // the first time it is displayed online.
    yield ArtworkCache.load (legacy);
    assert (FileUtils.test (artwork_path (legacy), FileTest.IS_REGULAR));

    var song = new MediaItem ("bbbbbbbbbbb", "song", "New cached song");
    song.artwork_uri = "https://yt3.googleusercontent.com/new-cover";
    string uri = yield cache.stream_uri (song, fixture.resolution (song.id));
    yield read_at (cache, uri, fixture, 0, fixture.audio.length);
    cache.release_uri (uri);
    for (int i = 0; i < 100 && (yield ArtworkCache.usage ()).images < 4; i++) yield delay ();
    assert (transport.calls == 4 && transport.last_uri == song.artwork_uri);
    ArtworkCache.network_enabled = false;
    ArtworkCache.release_memory ();
    yield ArtworkCache.load (older);
    yield ArtworkCache.load (legacy);
    yield ArtworkCache.load (song.artwork_uri);

    // Clearing images leaves cached audio available.
    yield ArtworkCache.clear ();
    assert ((yield ArtworkCache.usage ()).images == 0 && (yield cache.usage ()).songs == 3);
    ArtworkCache.network_enabled = true;
    yield ArtworkCache.configure (0);
    yield ArtworkCache.load (older);
    assert ((yield ArtworkCache.usage ()).images == 0);
    yield ArtworkCache.clear ();
    yield ArtworkCache.configure (1);
    yield ArtworkCache.load (older);
    yield ArtworkCache.load (legacy);
    yield cache.configure (true, 0, true);
    for (int i = 0; i < 100 && (yield ArtworkCache.usage ()).images > 1; i++) yield delay ();
    assert ((yield ArtworkCache.usage ()).images == 1);
    yield cache.close ();
    yield library.close ();
    fixture.server.disconnect ();
    FileUtils.unlink (Path.build_filename (root, ".lock"));
    FileUtils.unlink (library_path);
    FileUtils.unlink (library_path + "-wal");
    FileUtils.unlink (library_path + "-shm");
    assert (DirUtils.remove (root) == 0);

    yield ArtworkCache.clear ();
    ArtworkCache.transport = null;
    yield ArtworkCache.configure (256);
}

private async void lazy_verification () throws Error {
    string root = DirUtils.make_tmp ("anthology-cache-verification-XXXXXX");
    var fixture = new AudioFixture (false);
    string first = seed_cached_song (root, "aaaaaaaaaaa", fixture.audio);
    string second = seed_cached_song (root, "bbbbbbbbbbb", fixture.audio);
    string third = seed_cached_song (root, "ccccccccccc", fixture.audio);
    var cache = new MusicCache (root);
    reset_counters ();
    yield cache.prepare (); assert (cache.available);
    assert ((yield cache.songs (false)).length == 3);
    assert ((yield cache.songs ()).length == 3 && (yield cache.songs ()).length == 3);
    string uri = yield cache.local_uri ("aaaaaaaaaaa"); assert (uri != null);
    string unread = yield cache.local_uri ("bbbbbbbbbbb"); assert (unread != null);
    assert (audio_reads () == 0 && hashes () == 0); // Opening and browsing read only the index/stat metadata.

    yield read_at (cache, uri, fixture, 0, 32);
    assert (audio_reads () > 0 && hashes () > 0);
    reset_counters ();
    yield read_at (cache, uri, fixture, 0, 32);
    assert (audio_reads () > 0 && hashes () == 0); // A new reader reuses verification of unchanged bytes.

    // Restoring mtime after a same-length edit must not reuse the old hash.
    change_block (Path.build_filename (first, "0.audio"));
    reset_counters ();
    try { yield read_at (cache, uri, fixture, 0, 32); assert_not_reached (); }
    catch (IOError expected) {}
    assert (hashes () > 0 && (yield cache.local_uri ("aaaaaaaaaaa")) == null);

    // An unread corrupt block is also rejected before any bytes reach playback.
    change_block (Path.build_filename (second, "1.audio"));
    reset_counters ();
    yield MusicCache.run (() => {
        var input = cache.open_stream (unread); assert (input != null);
        try {
            ((Seekable) input).seek (MusicCache.BLOCK_BYTES, SeekType.SET);
            uint8[] buffer = {0xa5, 0xa5, 0xa5, 0xa5};
            try { input.read (buffer); assert_not_reached (); }
            catch (IOError expected) { foreach (uint8 value in buffer) assert (value == 0xa5); }
        } finally { try { input.close (); } catch (Error ignored) {} }
    });
    assert (hashes () > 0 && (yield cache.local_uri ("bbbbbbbbbbb")) == null);
    assert ((yield cache.songs ()).length == 1);
    FileUtils.unlink (Path.build_filename (third, "2.audio"));
    assert ((yield cache.songs ()).length == 0 && (yield cache.local_uri ("ccccccccccc")) == null);
    assert (fixture.requests == 0);
    cache.release_uri (uri); cache.release_uri (unread);
    yield cache.configure (true, 0, true); yield cache.close ();
    fixture.server.disconnect (); FileUtils.unlink (Path.build_filename (root, ".lock")); assert (DirUtils.remove (root) == 0);
}

private async void responsive_reads () throws Error {
    string root = DirUtils.make_tmp ("anthology-cache-readers-XXXXXX");
    var fixture = new AudioFixture ();
    var cache = new MusicCache (root); yield cache.prepare ();
    var item = new MediaItem ("aaaaaaaaaaa", "song", "Concurrent readers");
    string uri = yield cache.stream_uri (item, fixture.resolution ());
    yield read_at (cache, uri, fixture, 0, 32);

    // A preload is waiting for a new block while foreground playback needs
    // bytes already on disk. Keep the server stalled until both peers finish.
    fixture.mode = "stalled";
    bool transfer_done = false; Error? transfer_error = null;
    read_at.begin (cache, uri, fixture, MusicCache.BLOCK_BYTES, 32, null, (o, r) => {
        try { read_at.end (r); } catch (Error e) { transfer_error = e; } transfer_done = true;
    });
    for (int i = 0; fixture.stalled == null && i < 100; i++) yield delay ();
    assert (fixture.stalled != null && !transfer_done);

    var cancel = new Cancellable ();
    bool cancelled_done = false; Error? cancelled_error = null;
    read_at.begin (cache, uri, fixture, MusicCache.BLOCK_BYTES * 2, 32, cancel, (o, r) => {
        try { read_at.end (r); } catch (Error e) { cancelled_error = e; } cancelled_done = true;
    });
    bool cached_done = false; Error? cached_error = null;
    read_at.begin (cache, uri, fixture, 0, 32, null, (o, r) => {
        try { read_at.end (r); } catch (Error e) { cached_error = e; } cached_done = true;
    });
    yield delay (100);
    cancel.cancel ();
    for (int i = 0; (!cached_done || !cancelled_done) && i < 100; i++) yield delay ();
    assert (cached_done && cached_error == null);
    assert (cancelled_done && cancelled_error is IOError.CANCELLED);
    assert (!transfer_done && fixture.requests == 2);

    // Cancelling a peer must leave the shared transfer and later reads usable.
    fixture.mode = "ok"; fixture.server.unpause_message (fixture.stalled); fixture.stalled = null;
    for (int i = 0; !transfer_done && i < 100; i++) yield delay ();
    assert (transfer_done && transfer_error == null);
    yield read_at (cache, uri, fixture, MusicCache.BLOCK_BYTES, 32);
    assert (fixture.requests == 2);
    yield read_at (cache, uri, fixture, MusicCache.BLOCK_BYTES * 2, 1234);
    assert ((yield cache.songs ()).length == 1 && fixture.requests == 3);
    cache.release_uri (uri); yield cache.configure (true, 0, true); yield cache.close ();
    fixture.server.disconnect ();
    FileUtils.unlink (Path.build_filename (root, ".lock")); assert (DirUtils.remove (root) == 0);
}

private async void caching () throws Error {
    string root = DirUtils.make_tmp ("anthology-audio-cache-XXXXXX");
    var fixture = new AudioFixture ();
    var cache = new MusicCache (root); yield cache.prepare ();
    assert (cache.available);
    var item = new MediaItem ("aaaaaaaaaaa", "song", "Audio fixture"); item.byline = "Fixture artist"; item.duration = 123;
    item.creators = {new MediaItem ("UCfixture", "artist", "Fixture artist")};
    string uri = yield cache.stream_uri (item, fixture.resolution ()); assert (uri != null);
    // Size/seek probing fetches block zero once. Random reads reuse the same blocks.
    yield read_at (cache, uri, fixture, 12, 100); assert (fixture.requests == 1);
    yield read_at (cache, uri, fixture, 0, 32); assert (fixture.requests == 1);
    assert ((yield cache.songs ()).length == 0 && (yield cache.local_uri (item.id)) == null);
    yield read_at (cache, uri, fixture, MusicCache.BLOCK_BYTES * 2, 1234); assert (fixture.requests == 2);
    yield read_at (cache, uri, fixture, MusicCache.BLOCK_BYTES, MusicCache.BLOCK_BYTES); assert (fixture.requests == 3);
    assert (fixture.sent == fixture.audio.length);
    assert ((yield cache.songs ()).length == 1);
    string local = yield cache.local_uri (item.id); assert (local != null);
    fixture.mode = "offline";
    yield read_at (cache, local, fixture, 0, fixture.audio.length); assert (fixture.requests == 3);
    cache.release_uri (local); cache.release_uri (uri);
    yield cache.close ();
    // Complete audio and display metadata survive restart with no network resolution.
    var restarted = new MusicCache (root); yield restarted.prepare ();
    assert ((yield restarted.songs ()).length == 1);
    local = yield restarted.local_uri (item.id);
    yield read_at (restarted, local, fixture, MusicCache.BLOCK_BYTES - 8, 32); assert (fixture.requests == 3);
    var songs = yield restarted.songs (); assert (songs[0].title == item.title && songs[0].byline == item.byline);
    assert (songs[0].creators.length == 1 && songs[0].creators[0].id == "UCfixture");
    // Clearing hides active audio immediately, retaining its bytes until release.
    yield restarted.configure (true, 1024, true);
    assert ((yield restarted.songs ()).length == 0);
    yield read_at (restarted, local, fixture, 0, 32);
    restarted.release_uri (local); yield restarted.configure (true, 1024);
    assert ((yield restarted.usage ()).bytes == 0);
    // Interrupted audio never becomes an offline song and is removed on restart.
    fixture.mode = "ok"; uri = yield restarted.stream_uri (item, fixture.resolution ());
    yield read_at (restarted, uri, fixture, 0, 12);
    restarted.release_uri (uri); yield restarted.close ();
    var recovered = new MusicCache (root); yield recovered.prepare ();
    assert ((yield recovered.songs ()).length == 0 && (yield recovered.usage ()).bytes == 0);
    // Broken ranges, redirects, truncation and changed representations cannot be committed.
    foreach (string mode in new string[] {"bad-range", "redirect", "truncated", "ignored"}) {
        fixture.mode = mode;
        uri = yield recovered.stream_uri (item, fixture.resolution ());
        bool failed = false;
        try { yield read_at (recovered, uri, fixture, 0, 20); } catch (Error expected) { failed = true; }
        Test.message ("Rejecting %s: %s", mode, failed.to_string ());
        assert (failed && (yield recovered.songs ()).length == 0);
        recovered.release_uri (uri); yield recovered.configure (true, 1024, true);
    }
    // Disabled writes retain existing audio and stream without storing new blocks.
    fixture.mode = "ok"; uri = yield recovered.stream_uri (item, fixture.resolution ());
    yield recovered.configure (false, 1024);
    yield read_at (recovered, uri, fixture, 0, 20);
    assert ((yield recovered.usage ()).bytes < MusicCache.BLOCK_BYTES);
    recovered.release_uri (uri); yield recovered.configure (true, 1024, true);
    // Cancellation is propagated and never marks incomplete audio available.
    uri = yield recovered.stream_uri (item, fixture.resolution ());
    var cancel = new Cancellable (); cancel.cancel ();
    bool cancelled = false;
    try { yield read_at (recovered, uri, fixture, 0, 20, cancel); } catch (Error expected) { cancelled = true; }
    assert (cancelled && (yield recovered.songs ()).length == 0);
    recovered.release_uri (uri); yield recovered.configure (true, 1, true);
    // Concurrent consumers share blocks, including an in-flight range transfer.
    fixture.mode = "ok"; uri = yield recovered.stream_uri (item, fixture.resolution ());
    bool peer_done = false; Error? peer_error = null;
    int before = fixture.requests;
    read_at.begin (recovered, uri, fixture, 0, 128, null, (o, r) => {
        try { read_at.end (r); } catch (Error e) { peer_error = e; } peer_done = true;
    });
    yield read_at (recovered, uri, fixture, 0, fixture.audio.length);
    while (!peer_done) { Timeout.add (1, () => { caching.callback (); return Source.REMOVE; }); yield; }
    assert (peer_error == null && fixture.requests == before + 3);
    // In-use songs may temporarily exceed the count, then prune on release.
    var second = new MediaItem ("bbbbbbbbbbb", "song", "Second fixture");
    string other = yield recovered.stream_uri (second, fixture.resolution (second.id));
    yield read_at (recovered, other, fixture, 0, fixture.audio.length);
    assert ((yield recovered.usage ()).songs == 2);
    string pinned = yield recovered.local_uri (item.id); assert (pinned != null); recovered.release_uri (pinned);
    recovered.release_uri (uri); yield recovered.configure (true, 1);
    assert ((yield recovered.usage ()).songs == 1);
    yield read_at (recovered, other, fixture, 0, fixture.audio.length);
    assert ((yield recovered.local_uri (item.id)) == null);
    pinned = yield recovered.local_uri (second.id); assert (pinned != null); recovered.release_uri (pinned);
    recovered.release_uri (other);
    yield recovered.configure (true, 0, true); yield recovered.close ();
    fixture.server.disconnect ();
    FileUtils.unlink (Path.build_filename (root, ".lock")); assert (DirUtils.remove (root) == 0);
}

private void put_int (uint8[] data, int at, uint32 value, int count) {
    for (int i = 0; i < count; i++) data[at + i] = (uint8) (value >> (8 * i));
}

private async void song_limits () throws Error {
    string root = DirUtils.make_tmp ("anthology-cache-count-XXXXXX");
    var fixture = new AudioFixture ();
    var cache = new MusicCache (root); yield cache.prepare (true, 2);
    var first = new MediaItem ("aaaaaaaaaaa", "song", "First counted song");
    var second = new MediaItem ("bbbbbbbbbbb", "song", "Second counted song");
    var third = new MediaItem ("ccccccccccc", "song", "Third counted song");
    foreach (var song in new MediaItem[] {first, second}) {
        string uri = yield cache.stream_uri (song, fixture.resolution (song.id));
        yield read_at (cache, uri, fixture, 0, fixture.audio.length);
        cache.release_uri (uri);
    }
    // Multiple formats of the same song use one song slot and one usage count.
    var alternate = fixture.resolution (first.id);
    alternate.get_array_member ("streams").get_object_element (0).set_string_member ("format_id", "140");
    string uri = yield cache.stream_uri (first, alternate);
    yield read_at (cache, uri, fixture, 0, fixture.audio.length); cache.release_uri (uri);
    assert ((yield cache.usage ()).songs == 2);
    // A failed first range for a third song must not evict either good song.
    fixture.mode = "offline";
    int64 before = (yield cache.usage ()).bytes;
    uri = yield cache.stream_uri (third, fixture.resolution (third.id));
    try { yield read_at (cache, uri, fixture, 0, 32); assert_not_reached (); }
    catch (IOError.INVALID_DATA expected) {}
    cache.release_uri (uri);
    yield cache.configure (true, 2);
    assert ((yield cache.usage ()).bytes == before && (yield cache.songs ()).length == 2);
    fixture.mode = "ok";
    // A larger third song still occupies exactly one slot. The recently reused
    // first song survives while the older second song is removed.
    fixture.audio = new uint8[MusicCache.BLOCK_BYTES * 6 + 10];
    uri = yield cache.stream_uri (third, fixture.resolution (third.id));
    yield read_at (cache, uri, fixture, 0, fixture.audio.length);
    cache.release_uri (uri); yield cache.configure (true, 2);
    assert ((yield cache.usage ()).songs == 2 && (yield cache.songs ()).length == 2);
    assert ((yield cache.local_uri (second.id)) == null);
    string kept = yield cache.local_uri (first.id); assert (kept != null); cache.release_uri (kept);
    yield cache.close ();
    cache = new MusicCache (root); yield cache.prepare (true, 2);
    assert ((yield cache.songs ()).length == 2);
    yield cache.configure (true, 1); assert ((yield cache.songs ()).length == 1);
    yield cache.configure (true, 0);
    assert ((yield cache.usage ()).songs == 0 && (yield cache.usage ()).bytes == 0);
    assert ((yield cache.stream_uri (third, fixture.resolution (third.id))) == null);
    yield cache.close (); fixture.server.disconnect ();
    FileUtils.unlink (Path.build_filename (root, ".lock")); assert (DirUtils.remove (root) == 0);
}

private async void native_playback () throws Error {
    string root = DirUtils.make_tmp ("anthology-native-cache-XXXXXX");
    var fixture = new AudioFixture ();
    // A real PCM WAV exercises libmpv's open/read/seek/size/cancel callbacks.
    Memory.copy (fixture.audio, "RIFF", 4); put_int (fixture.audio, 4, fixture.audio.length - 8, 4);
    Memory.copy ((void*) ((uint8*) fixture.audio + 8), "WAVEfmt ", 8);
    put_int (fixture.audio, 16, 16, 4); put_int (fixture.audio, 20, 1, 2); put_int (fixture.audio, 22, 2, 2);
    put_int (fixture.audio, 24, 44100, 4); put_int (fixture.audio, 28, 176400, 4);
    put_int (fixture.audio, 32, 4, 2); put_int (fixture.audio, 34, 16, 2);
    Memory.copy ((void*) ((uint8*) fixture.audio + 36), "data", 4); put_int (fixture.audio, 40, fixture.audio.length - 44, 4);
    var cache = new MusicCache (root); yield cache.prepare ();
    string uri = yield cache.stream_uri (new MediaItem ("aaaaaaaaaaa", "song", "Native audio"), fixture.resolution ());
    var native = new NativePlayer (); assert (native != null);
    assert (native.register_stream ((value) => { return cache.open_stream (value); }) >= 0);
    assert (native.command ({"set", "ao", "null"}) >= 0);
    assert (native.command ({"set", "pause", "yes"}) >= 0);
    assert (native.load (uri, null, {}) >= 0);
    bool loaded = false;
    int64 deadline = get_monotonic_time () + 10 * 1000000;
    while (get_monotonic_time () < deadline) {
        int events = native.poll ();
        assert ((events & 2) == 0);
        if ((events & 1) != 0) loaded = true;
        if (loaded && (yield cache.songs ()).length == 1) break;
        Timeout.add (10, () => { native_playback.callback (); return Source.REMOVE; }); yield;
    }
    assert (loaded && (yield cache.songs ()).length == 1 && fixture.sent == fixture.audio.length);
    assert (native.flag ("seekable"));
    yield MusicCache.run (() => { native.shutdown (); });
    cache.release_uri (uri);
    yield cache.configure (true, 0, true); yield cache.close ();
    fixture.server.disconnect (); FileUtils.unlink (Path.build_filename (root, ".lock")); assert (DirUtils.remove (root) == 0);
}

int main (string[] args) {
    string temporary;
    try { temporary = DirUtils.make_tmp ("anthology-music-cache-artwork-XXXXXX"); }
    catch (Error e) { return 1; }
    Environment.set_variable ("XDG_CACHE_HOME", temporary, true);
    Test.init (ref args);
    Test.add_func ("/music-cache/offline-covers", () => {
        var loop = new MainLoop ();
        offline_covers.begin ((o, r) => { try { offline_covers.end (r); } catch (Error e) { error ("Offline covers fixture: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/music-cache/lazy-verification-and-changed-blocks", () => {
        var loop = new MainLoop ();
        lazy_verification.begin ((o, r) => { try { lazy_verification.end (r); } catch (Error e) { error ("Verification fixture: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/music-cache/responsive-shared-readers", () => {
        var loop = new MainLoop ();
        responsive_reads.begin ((o, r) => { try { responsive_reads.end (r); } catch (Error e) { error ("Concurrent cache fixture: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/music-cache/song-count-and-lru", () => {
        var loop = new MainLoop ();
        song_limits.begin ((o, r) => { try { song_limits.end (r); } catch (Error e) { error ("Song-count fixture: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/music-cache/native-mpv-shared-stream", () => {
        var loop = new MainLoop ();
        native_playback.begin ((o, r) => { try { native_playback.end (r); } catch (Error e) { error ("Native cache fixture: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    Test.add_func ("/music-cache/ranges-reuse-offline-recovery", () => {
        var loop = new MainLoop ();
        caching.begin ((o, r) => { try { caching.end (r); } catch (Error e) { error ("Cache fixture: %s", e.message); } loop.quit (); });
        loop.run ();
    });
    int result = Test.run ();
    DirUtils.remove (ArtworkCache.directory ());
    DirUtils.remove (Path.build_filename (temporary, "anthology"));
    DirUtils.remove (temporary);
    return result;
}
