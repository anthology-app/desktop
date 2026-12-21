using Anthology;

[CCode (cname = "anthology_test_reset_counters", cheader_filename = "performance-counters.h")]
private extern void reset_counters ();
[CCode (cname = "anthology_test_directory_scans", cheader_filename = "performance-counters.h")]
private extern int directory_scans ();
[CCode (cname = "anthology_test_timers", cheader_filename = "performance-counters.h")]
private extern int timers ();
[CCode (cname = "anthology_test_hold_decodes")]
private extern void hold_decodes (bool enabled);
[CCode (cname = "anthology_test_decodes")]
private extern int decodes ();
[CCode (cname = "anthology_test_textures")]
private extern int textures ();

private class FixtureTransport : ArtworkTransport {
    public int calls;
    public int cancellations;
    public uint delay_ms = 40;
    public bool unchanged;
    public bool fail;
    public string? received_etag;
    public string? received_modified;
    public Bytes bytes;

    public FixtureTransport () throws Error {
        var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 16, 9);
        pixbuf.fill (0x3584e4ff);
        uint8[] data; pixbuf.save_to_buffer (out data, "png"); bytes = new Bytes (data);
    }

    public override async ArtworkResponse fetch (string uri, string? etag, string? modified, Cancellable cancel) throws Error {
        calls++; received_etag = etag; received_modified = modified;
        Timeout.add (delay_ms, () => { fetch.callback (); return Source.REMOVE; }); yield;
        if (cancel.is_cancelled ()) { cancellations++; cancel.set_error_if_cancelled (); }
        if (fail) throw new IOError.NETWORK_UNREACHABLE ("Fixture unavailable");
        var response = new ArtworkResponse ();
        response.unchanged = unchanged; response.bytes = unchanged ? null : bytes;
        response.etag = "\"fixture-v1\""; response.modified = "Mon, 02 Nov 2026 00:00:00 GMT";
        return response;
    }
}

private async void delay () { Timeout.add (5, () => { delay.callback (); return Source.REMOVE; }); yield; }

private async void worker_cancellation () throws Error {
    var fixture = new FixtureTransport ();
    var running = new Cancellable ();
    var queued = new Cancellable ();
    int completed = 0, cancelled = 0;
    hold_decodes (true);
    for (int i = 0; i < 6; i++) {
        var token = i == 0 ? running : i == 4 ? queued : new Cancellable ();
        ArtworkCache.decode.begin (fixture.bytes, token, 512, (source, result) => {
            try { ArtworkCache.decode.end (result); completed++; }
            catch (IOError.CANCELLED expected) { cancelled++; }
            catch (Error e) { error ("Unexpected decode failure: %s", e.message); }
        });
    }
    // The main loop must still dispatch cancellation while all four slots are held.
    int64 deadline = get_monotonic_time () + 5000000;
    while (decodes () < 4 && completed == 0 && get_monotonic_time () < deadline) yield delay ();
    assert (decodes () == 4 && completed == 0);
    queued.cancel ();
    while (cancelled == 0 && get_monotonic_time () < deadline) yield delay ();
    assert (cancelled == 1 && decodes () == 4 && textures () == 0);
    running.cancel ();
    hold_decodes (false);
    while (completed + cancelled < 6 && get_monotonic_time () < deadline) yield delay ();
    assert (completed == 4 && cancelled == 2 && decodes () == 5 && textures () == 4);
}

private async void advanced_suite () throws Error {
    var transport = new FixtureTransport ();
    ArtworkCache.transport = transport; ArtworkCache.network_enabled = true;
    yield ArtworkCache.configure (256);
    string uri = "https://i.ytimg.com/vi/shared-image/hqdefault.jpg";
    int notifications = 0;
    ulong notification = ArtworkCache.events ().refreshed.connect ((identity, texture) => { if (identity == uri) notifications++; });
    bool first_done = false, second_done = false;
    Gdk.Texture? second = null;
    var cancel = new Cancellable ();
    ArtworkCache.load.begin (uri, cancel, (source, result) => {
        try { ArtworkCache.load.end (result); assert_not_reached (); }
        catch (IOError.CANCELLED expected) {}
        catch (Error e) { assert_not_reached (); }
        first_done = true;
    });
    ArtworkCache.load.begin (uri, null, (source, result) => {
        try { second = ArtworkCache.load.end (result); } catch (Error e) { assert_not_reached (); }
        second_done = true;
    });
    yield delay (); cancel.cancel ();
    for (int i = 0; i < 400 && (!first_done || !second_done); i++) yield delay ();
    assert (first_done && second_done && second != null && transport.calls == 1 && transport.cancellations == 0);
    assert (FileUtils.test (cache_path (uri), FileTest.EXISTS));
    assert ((yield ArtworkCache.usage ()).images == 1);
    assert (notifications == 1);

    // When every consumer cancels, the shared transfer is abandoned.
    string abandoned_uri = "https://i.ytimg.com/vi/abandoned-image/hqdefault.jpg";
    var abandoned_cancel = new Cancellable ();
    bool abandoned_done = false;
    ArtworkCache.load.begin (abandoned_uri, abandoned_cancel, (source, result) => {
        try { ArtworkCache.load.end (result); assert_not_reached (); }
        catch (IOError.CANCELLED expected) {}
        catch (Error e) { assert_not_reached (); }
        abandoned_done = true;
    });
    yield delay (); abandoned_cancel.cancel ();
    for (int i = 0; i < 400 && (!abandoned_done || transport.cancellations == 0); i++) yield delay ();
    assert (abandoned_done && transport.cancellations == 1 && !FileUtils.test (cache_path (abandoned_uri), FileTest.EXISTS));

    // Revalidate stale disk data conditionally while returning the image immediately.
    string meta_path = cache_path (uri).replace (".image", ".meta");
    var key = new KeyFile (); key.load_from_file (meta_path, KeyFileFlags.NONE);
    key.set_int64 ("image", "checked_at", get_real_time () - ArtworkCache.MAX_AGE - 1000000);
    FileUtils.set_contents (meta_path, key.to_data ());
    ArtworkCache.release_memory (); transport.unchanged = true;
    int revalidation_calls = transport.calls;
    var stale = yield ArtworkCache.load (uri);
    assert (stale != null && transport.calls == revalidation_calls + 1);
    bool refreshed = false;
    for (int i = 0; i < 400 && !refreshed; i++) {
        yield delay (); key.load_from_file (meta_path, KeyFileFlags.NONE);
        refreshed = get_real_time () - key.get_int64 ("image", "checked_at") < ArtworkCache.MAX_AGE;
    }
    assert (refreshed && transport.received_etag == "\"fixture-v1\"" && transport.received_modified != null);
    // Seeing the metadata rename does not mean its async save callback has
    // completed. Drain disk work before rewriting the same cache entry.
    yield ArtworkCache.prune ();
    int calls = transport.calls;
    ArtworkCache.release_memory (); yield ArtworkCache.load (uri);
    assert (transport.calls == calls);
    assert (notifications == 1); // HTTP 304 keeps the existing representation.

    // New content updates subscribers that are still displaying the stale image.
    key.set_int64 ("image", "checked_at", 0); FileUtils.set_contents (meta_path, key.to_data ());
    ArtworkCache.release_memory (); transport.unchanged = false;
    var previous = yield ArtworkCache.load (uri);
    int64 refresh_deadline = get_monotonic_time () + 10000000;
    while (notifications < 2 && get_monotonic_time () < refresh_deadline) yield delay ();
    assert (notifications == 2 && (yield ArtworkCache.load (uri)) != previous);
    calls = transport.calls;

    // Offline revalidation preserves usable artwork.
    key.set_int64 ("image", "checked_at", 0); FileUtils.set_contents (meta_path, key.to_data ());
    ArtworkCache.release_memory (); transport.fail = true;
    yield ArtworkCache.load (uri);
    for (int i = 0; i < 20; i++) yield delay ();
    yield ArtworkCache.load (uri); assert (transport.calls == calls + 1);
    transport.fail = false; transport.unchanged = false;

    // Clearing cancels in-flight writes; a later request can safely repopulate.
    bool cleared_request = false;
    string slow = "https://i.ytimg.com/vi/cleared-image/hqdefault.jpg";
    ArtworkCache.load.begin (slow, null, (source, result) => {
        try { ArtworkCache.load.end (result); assert_not_reached (); }
        catch (IOError.CANCELLED expected) {}
        catch (Error e) { assert_not_reached (); }
        cleared_request = true;
    });
    yield delay (); yield ArtworkCache.clear ();
    for (int i = 0; i < 400 && !cleared_request; i++) yield delay ();
    assert (cleared_request && !FileUtils.test (cache_path (slow), FileTest.EXISTS));
    assert ((yield ArtworkCache.usage ()).images == 0);

    // A stale community image returns immediately while revalidation runs.
    // Turning thumbnails off stops that unattended network request.
    string thumbnail = "https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=aaaaaaaaaaa&time=1";
    FileUtils.set_data (cache_path (thumbnail), transport.bytes.get_data ());
    int cancelled = transport.cancellations;
    assert ((yield ArtworkCache.load (thumbnail)) != null);
    ArtworkCache.cancel_community ();
    for (int i = 0; i < 400 && transport.cancellations == cancelled; i++) yield delay ();
    assert (transport.cancellations == cancelled + 1);
    yield ArtworkCache.clear ();

    // Zero disables disk caching while retaining a bounded memory cache.
    yield ArtworkCache.configure (0);
    var memory = yield ArtworkCache.load (uri);
    calls = transport.calls;
    var repeated = yield ArtworkCache.load (uri);
    assert (repeated == memory && transport.calls == calls);
    assert (!FileUtils.test (cache_path (uri), FileTest.EXISTS));
    // The order queue owns a reference in addition to the texture index.
    // Let the load callback unwind before checking its final release.
    var released = WeakRef (memory);
    memory = repeated = null;
    Idle.add (() => { advanced_suite.callback (); return Source.REMOVE; }); yield;
    assert (released.get () != null);
    ArtworkCache.release_memory ();
    assert (released.get () == null);
    yield ArtworkCache.clear (); yield ArtworkCache.configure (2);

    // Disk eviction follows access order and counts images regardless of their byte sizes.
    for (int i = 0; i < 3; i++) {
        string next = "https://i.ytimg.com/vi/disk-lru-%d/hqdefault.jpg".printf (i);
        FileUtils.set_data (cache_path (next), new uint8[600 * 1024]);
        var file = File.new_for_path (cache_path (next));
        file.set_attribute_uint64 ("time::modified", (uint64) (100 + i), FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
    }
    ArtworkCache.network_enabled = false;
    FileUtils.set_data (cache_path (uri), transport.bytes.get_data ());
    File.new_for_path (cache_path (uri)).set_attribute_uint64 ("time::modified", 50, FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
    ArtworkCache.release_memory (); yield ArtworkCache.load (uri);
    yield ArtworkCache.prune ();
    assert ((yield ArtworkCache.usage ()).images == 2);
    assert (!FileUtils.test (cache_path ("https://i.ytimg.com/vi/disk-lru-0/hqdefault.jpg"), FileTest.EXISTS));
    assert (FileUtils.test (cache_path (uri), FileTest.EXISTS));
    yield ArtworkCache.clear (); yield ArtworkCache.configure (256);

    // Frequently used textures survive browsing beyond both memory limits.
    ArtworkCache.network_enabled = false;
    FileUtils.set_data (cache_path (uri), transport.bytes.get_data ());
    var anchor = yield ArtworkCache.load (uri); FileUtils.unlink (cache_path (uri));
    for (int i = 0; i < ArtworkCache.MAX_MEMORY_IMAGES + 5; i++) {
        string next = "https://i.ytimg.com/vi/lru-%d/hqdefault.jpg".printf (i);
        FileUtils.set_data (cache_path (next), transport.bytes.get_data ());
        yield ArtworkCache.load (next);
        assert ((yield ArtworkCache.load (uri)) == anchor);
    }
    yield ArtworkCache.clear ();
    ArtworkCache.transport = null;
    ArtworkCache.events ().disconnect (notification);
    DirUtils.remove (ArtworkCache.directory ());
}

private async void batched_disk_maintenance () throws Error {
    var transport = new FixtureTransport (); transport.delay_ms = 0;
    ArtworkCache.transport = transport; ArtworkCache.network_enabled = true;
    yield ArtworkCache.clear (); yield ArtworkCache.configure (2);
    reset_counters ();
    for (int i = 0; i < 12; i++) {
        yield ArtworkCache.load ("https://i.ytimg.com/vi/burst-%d/hqdefault.jpg".printf (i));
    }
    assert (directory_scans () == 0); // Saving/evicting uses incremental accounting throughout the burst.
    assert ((yield ArtworkCache.usage ()).images == 2 && transport.calls == 12);
    string oldest = "https://i.ytimg.com/vi/burst-9/hqdefault.jpg";
    string newest = "https://i.ytimg.com/vi/burst-11/hqdefault.jpg";
    assert (!FileUtils.test (cache_path (oldest), FileTest.EXISTS));
    assert (FileUtils.test (cache_path (newest), FileTest.EXISTS));

    string orphan = Path.build_filename (ArtworkCache.directory (), string.nfill (64, '0') + ".meta");
    FileUtils.set_contents (orphan, "orphaned metadata");
    reset_counters ();
    int64 deadline = get_monotonic_time () + 3000000;
    while (FileUtils.test (orphan, FileTest.EXISTS) && get_monotonic_time () < deadline) yield delay ();
    assert (!FileUtils.test (orphan, FileTest.EXISTS) && directory_scans () == 1);
    Timeout.add (200, () => { batched_disk_maintenance.callback (); return Source.REMOVE; }); yield;
    assert (directory_scans () == 1); // The idle pass runs once after the whole burst.

    // Explicit maintenance still reconciles externally changed files and limits.
    FileUtils.set_data (cache_path ("https://i.ytimg.com/vi/external-image/hqdefault.jpg"), transport.bytes.get_data ());
    reset_counters ();
    ArtworkCache.prune.begin ();
    yield ArtworkCache.prune ();
    assert (timers () == 0);
    assert ((yield ArtworkCache.usage ()).images == 2);
    yield ArtworkCache.load ("https://i.ytimg.com/vi/clear-pending-prune/hqdefault.jpg");
    yield ArtworkCache.clear ();
    reset_counters ();
    Timeout.add (1100, () => { batched_disk_maintenance.callback (); return Source.REMOVE; }); yield;
    assert (directory_scans () == 0); // Clearing cancels the pending maintenance timer.
    assert ((yield ArtworkCache.usage ()).images == 0);
    ArtworkCache.transport = null; ArtworkCache.release_memory ();
    DirUtils.remove (ArtworkCache.directory ());
}

private string cache_path (string uri) {
    return Path.build_filename (ArtworkCache.directory (), Checksum.compute_for_string (ChecksumType.SHA256, uri) + ".image");
}

private async void suite () throws Error {
    yield worker_cancellation ();
    ArtworkCache.network_enabled = false;
    string uri = "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg";
    string broken = "https://i.ytimg.com/vi/bbbbbbbbbbb/hqdefault.jpg";
    string oversized = "https://i.ytimg.com/vi/ccccccccccc/hqdefault.jpg";
    assert (MediaItem.valid_artwork_uri (uri));
    var song = new MediaItem ("aaaaaaaaaaa", "song", "Sparse cached song");
    assert (song.display_artwork_uri == uri);
    song.artwork_uri = "https://lh3.googleusercontent.com/album-cover";
    assert (song.display_artwork_uri == song.artwork_uri);
    assert (new MediaItem ("UCfixture", "artist", "Artist").display_artwork_uri == null);
    assert (new MediaItem ("invalid", "song", "Invalid identity").display_artwork_uri == null);
    foreach (string invalid in new string[] {"file:///private", "http://i.ytimg.com/image", "https://example.invalid/image",
            "https://i.ytimg.com.evil.invalid/image", "https://user@i.ytimg.com/image"}) {
        assert (!MediaItem.valid_artwork_uri (invalid));
        try { yield ArtworkCache.load (invalid); assert_not_reached (); }
        catch (IOError.INVALID_ARGUMENT expected) {}
    }
    assert (DirUtils.create_with_parents (ArtworkCache.directory (), 0700) == 0);
    var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 16, 9);
    pixbuf.fill (0x3584e4ff);
    pixbuf.save (cache_path (uri), "png");
    FileUtils.set_contents (cache_path (broken), "This is not an image");
    uint8[] bytes = new uint8[ArtworkCache.MAX_IMAGE_BYTES + 1];
    FileUtils.set_data (cache_path (oversized), bytes);
    // Unrelated files are never deleted by the cache maintenance action.
    string unrelated = Path.build_filename (ArtworkCache.directory (), "unrelated.txt");
    FileUtils.set_contents (unrelated, "keep");
    var first = yield ArtworkCache.load (uri);
    assert (first.get_width () <= 512 && first.get_height () <= 512);
    FileUtils.unlink (cache_path (uri));
    var second = yield ArtworkCache.load (uri);
    assert (first == second);
    // Cached textures stay bounded even when browsing more images than fit.
    for (int i = 0; i < ArtworkCache.MAX_MEMORY_IMAGES; i++) {
        string next = "https://i.ytimg.com/vi/cache-fixture-%d/hqdefault.jpg".printf (i);
        pixbuf.save (cache_path (next), "png");
        yield ArtworkCache.load (next);
    }
    try { yield ArtworkCache.load (uri); assert_not_reached (); }
    catch (IOError.NETWORK_UNREACHABLE expected) {}
    foreach (string invalid in new string[] {broken, oversized}) {
        try { yield ArtworkCache.load (invalid); assert_not_reached (); }
        catch (IOError.NETWORK_UNREACHABLE expected) {}
    }
    var cancel = new Cancellable ();
    cancel.cancel ();
    try { yield ArtworkCache.load (uri, cancel); assert_not_reached (); }
    catch (IOError.CANCELLED expected) {}
    yield ArtworkCache.clear ();
    assert (!FileUtils.test (cache_path (broken), FileTest.EXISTS));
    assert (!FileUtils.test (cache_path (oversized), FileTest.EXISTS));
    assert (FileUtils.test (unrelated, FileTest.IS_REGULAR));
    try { yield ArtworkCache.load (uri); assert_not_reached (); }
    catch (IOError.NETWORK_UNREACHABLE expected) {}
    FileUtils.unlink (unrelated);
    DirUtils.remove (ArtworkCache.directory ());
}

int main (string[] args) {
    string temporary;
    try { temporary = DirUtils.make_tmp ("anthology-artwork-test-XXXXXX"); }
    catch (Error e) { return 1; }
    Environment.set_variable ("XDG_CACHE_HOME", temporary, true);
    Test.init (ref args);
    var loop = new MainLoop ();
    int result = 0;
    suite.begin ((source, res) => {
        try { suite.end (res); }
        catch (Error e) { stderr.printf ("Artwork cache test failed: %s\n", e.message); result = 1; }
        if (result != 0) { loop.quit (); return; }
        advanced_suite.begin ((source, res) => {
            try { advanced_suite.end (res); }
            catch (Error e) { stderr.printf ("Advanced artwork cache test failed: %s\n", e.message); result = 1; }
            if (result != 0) { loop.quit (); return; }
            batched_disk_maintenance.begin ((source, res) => {
                try { batched_disk_maintenance.end (res); }
                catch (Error e) { stderr.printf ("Batched artwork maintenance test failed: %s\n", e.message); result = 1; }
                loop.quit ();
            });
        });
    });
    loop.run ();
    DirUtils.remove (Path.build_filename (temporary, "anthology"));
    DirUtils.remove (temporary);
    return result;
}
