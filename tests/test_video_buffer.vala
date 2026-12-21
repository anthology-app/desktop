using Anthology;

[CCode (cname = "anthology_test_player_number", cheader_filename = "playback-cache-properties.h")]
private extern double player_number (string name);
[CCode (cname = "anthology_test_player_flag", cheader_filename = "playback-cache-properties.h")]
private extern int player_flag (string name);
[CCode (cname = "anthology_test_video_driver", cheader_filename = "playback-cache-properties.h")]
private extern bool select_driver (string name);
[CCode (cname = "anthology_test_video_bounded_ranges", cheader_filename = "playback-cache-properties.h")]
private extern bool supports_bounded_ranges ();
[CCode (cname = "anthology_test_lavf_ranges", cheader_filename = "playback-cache-properties.h")]
private extern bool supports_lavf_ranges ();

private async void wait_ms (uint milliseconds = 10) {
    Timeout.add (milliseconds, () => { wait_ms.callback (); return Source.REMOVE; }); yield;
}

private class VideoFixture : Object {
    public Soup.Server server = new Soup.Server ("server-header", "Anthology fixture", null);
    public string url;
    public int requests;
    public int audio_requests;
    public bool unbounded;
    public bool inject_failure;
    public int video_attempts;
    public int audio_attempts;
    public int64 largest_range;
    private Bytes video;
    private Bytes audio;

    private static Bytes wave (int seconds) throws Error {
        var memory = new MemoryOutputStream.resizable ();
        var output = new DataOutputStream (memory);
        output.byte_order = DataStreamByteOrder.LITTLE_ENDIAN;
        int size = seconds * 16000;
        output.put_string ("RIFF"); output.put_uint32 (size + 36); output.put_string ("WAVEfmt ");
        output.put_uint32 (16); output.put_uint16 (1); output.put_uint16 (1);
        output.put_uint32 (8000); output.put_uint32 (16000); output.put_uint16 (2); output.put_uint16 (16);
        output.put_string ("data"); output.put_uint32 (size);
        size_t written; output.write_all (new uint8[size], out written); output.close ();
        return memory.steal_as_bytes ();
    }

    public VideoFixture (int seconds, int width = 64, int height = 36) throws Error {
        var memory = new MemoryOutputStream.resizable ();
        size_t written;
        string header = "YUV4MPEG2 W%d H%d F1:1 Ip A1:1 C420jpeg\n".printf (width, height);
        memory.write_all (header.data, out written);
        uint8[] frame = new uint8[width * height * 3 / 2];
        for (int i = 0; i < seconds; i++) {
            memory.write_all ("FRAME\n".data, out written);
            memory.write_all (frame, out written);
        }
        memory.close (); video = memory.steal_as_bytes (); audio = wave (seconds);
        var truncated = wave (1);
        server.add_handler (null, (s, message, path, query) => {
            requests++;
            if (path == "/missing.wav") { message.set_status (403, null); return; }
            bool audio_file = path == "/audio.wav" || path == "/short.wav";
            if (audio_file) audio_requests++;
            var content = path == "/short.wav" ? truncated : audio_file ? audio : video;
            int64 size = content.get_size (), start = 0, end = size - 1;
            string? range = message.get_request_headers ().get_one ("Range");
            bool partial = range != null && range.has_prefix ("bytes=");
            if (partial) {
                string[] bounds = range.substring (6).split ("-");
                start = int64.parse (bounds[0]);
                if (bounds[1] != "") {
                    end = int64.min (int64.parse (bounds[1]), end);
                    largest_range = int64.max (largest_range, int64.parse (bounds[1]) - start + 1);
                } else unbounded = true;
            } else unbounded = true;
            if (start >= size || end < start) { message.set_status (416, null); return; }
            // The second range fails once on each independent connection.
            if (inject_failure && start == 4 * 1024 * 1024) {
                int attempts = audio_file ? ++audio_attempts : ++video_attempts;
                if (attempts == 1) {
                    message.set_status (503, null);
                    return;
                }
            }
            message.set_status (partial ? 206 : 200, null);
            message.get_response_headers ().set_content_type (audio_file ? "audio/wav" : "application/octet-stream", null);
            message.get_response_headers ().replace ("Accept-Ranges", "bytes");
            if (partial) message.get_response_headers ().set_content_range (start, end, size);
            message.get_response_body ().append_bytes (new Bytes.from_bytes (content, (size_t) start, (size_t) (end - start + 1)));
            message.get_response_body ().complete ();
        });
        server.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
        url = server.get_uris ().data.to_string ();
    }
}

private async void exercise (bool long_video, string driver, bool recovery) throws Error {
    if (recovery && !supports_lavf_ranges ()) { Test.skip ("FFmpeg lacks bounded HTTP requests"); return; }
    bool test_ranges = recovery || driver != "auto";
    var fixture = test_ranges ? new VideoFixture (400, 160, 90) : new VideoFixture (long_video ? 400 : 120);
    var player = new NativePlayer ("null"); assert (player != null);
    if (!select_driver (driver)) { Test.skip ("The installed libmpv has no curl transport"); return; }
    fixture.inject_failure = recovery;
    assert (player.command ({"set", "vo", "null"}) >= 0);
    assert (player.command ({"set", "pause", "yes"}) >= 0);
    assert (player.configure_proxy ("") >= 0);
    assert (player.configure_video_cache (true) >= 0);
    assert (player.load (fixture.url + "video.y4m", fixture.url + "audio.wav", {}, 0, recovery) >= 0);
    bool loaded = false;
    int64 deadline = get_monotonic_time () + 10 * 1000000;
    while (get_monotonic_time () < deadline) {
        int events = player.poll (); assert ((events & 2) == 0);
        if ((events & 1) != 0) loaded = true;
        // File loading and read-ahead can finish before the audio decoder is
        // initialized, particularly when other fixtures are running in CI.
        if (loaded && fixture.audio_requests > 0 && player_number ("audio-params/channel-count") == 1 &&
            (!recovery || (fixture.video_attempts >= 2 && fixture.audio_attempts >= 2)) &&
            (long_video ? player_number ("demuxer-cache-duration") >= 295 :
            player_flag ("demuxer-cache-state/eof-cached") != 0)) break;
        yield wait_ms ();
    }
    assert (loaded && player_flag ("cache-on-disk") != 0);
    assert (fixture.audio_requests > 0 && player_number ("audio-params/channel-count") == 1);
    assert (player_number ("demuxer-cache-state/file-cache-bytes") > 0);
    if (long_video) {
        yield wait_ms (200);
        double seconds = player_number ("demuxer-cache-duration");
        Test.message ("Long video read-ahead: %.1f seconds", seconds);
        assert (seconds >= 295 && seconds <= 305);
        assert (player_flag ("demuxer-cache-state/eof-cached") == 0);
        // Moving forward shifts the window and resumes read-ahead to the end.
        assert (player.command ({"seek", "120", "absolute+exact"}) >= 0);
        for (int i = 0; i < 500 && player_flag ("demuxer-cache-state/eof-cached") == 0; i++) yield wait_ms ();
        assert (player_flag ("demuxer-cache-state/eof-cached") != 0);
    } else {
        assert (player_flag ("demuxer-cache-state/bof-cached") != 0);
        assert (player_flag ("demuxer-cache-state/eof-cached") != 0);
        assert (player_number ("demuxer-cache-duration") > 100);
        yield wait_ms (100);
        int requests = fixture.requests;
        assert (player.command ({"seek", "60", "absolute+exact"}) >= 0);
        yield wait_ms (100);
        assert (fixture.requests == requests);
    }
    if (supports_bounded_ranges ()) {
        assert (!fixture.unbounded && fixture.largest_range <= 4 * 1024 * 1024);
        if (test_ranges) assert (fixture.requests > 2);
    }
    if (recovery) {
        Test.message ("Second range attempts: video %d, audio %d", fixture.video_attempts, fixture.audio_attempts);
        assert (fixture.video_attempts == 2 && fixture.audio_attempts == 2);
    }
    assert (player.command ({"stop"}) >= 0);
    for (int i = 0; i < 100 && player_number ("demuxer-cache-state/file-cache-bytes") > 0; i++) yield wait_ms ();
    assert (player_number ("demuxer-cache-state/file-cache-bytes") == 0);
    // Switching to music, local files, or live streams restores the small cache.
    assert (player.configure_video_cache (false) >= 0);
    for (int i = 0; i < 100 && (player_flag ("cache-on-disk") != 0 || player_number ("cache-secs") != 20); i++) yield wait_ms ();
    assert (player_flag ("cache-on-disk") == 0 && player_number ("cache-secs") == 20);
    player.shutdown (); fixture.server.disconnect ();
}

private void cache_accounting () throws Error {
    string root = DirUtils.make_tmp ("anthology-cache-XXXXXX");
    string directory = Path.build_filename (root, "video");
    string sibling = directory + "-other";
    assert (DirUtils.create (directory, 0700) == 0 && DirUtils.create (sibling, 0700) == 0);
    string first = Path.build_filename (directory, "video");
    string second = Path.build_filename (directory, "audio");
    string unrelated = Path.build_filename (sibling, "video");
    FileUtils.set_contents (first, "12345");
    FileUtils.set_contents (second, "123");
    FileUtils.set_contents (unrelated, "123456789");
    var video = FileStream.open (first, "r");
    var audio = FileStream.open (second, "r");
    var other = FileStream.open (unrelated, "r");
    assert (video != null && audio != null && other != null);
    foreach (string path in new string[] {first, second, unrelated}) FileUtils.unlink (path);
    assert (NativePlayer.video_cache_bytes (directory) == 8);
    audio = null;
    assert (NativePlayer.video_cache_bytes (directory) == 5);
    video = null;
    assert (NativePlayer.video_cache_bytes (directory) == 0);
    DirUtils.remove (sibling); DirUtils.remove (directory); DirUtils.remove (root);
}

private async void exercise_budget () throws Error {
    var fixture = new VideoFixture (240, 256, 144);
    var player = new NativePlayer ("null"); assert (player != null);
    assert (player.command ({"set", "vo", "null"}) >= 0);
    assert (player.command ({"set", "pause", "yes"}) >= 0);
    assert (player.configure_proxy ("") >= 0);
    assert (player.configure_video_cache (true) >= 0);
    assert (player.load (fixture.url + "video.y4m", fixture.url + "audio.wav", {}) >= 0);

    const int64 budget = 4 * 1024 * 1024;
    string directory = player.video_cache_directory ();
    bool writing = true;
    int64 peak = 0;
    for (int i = 0; i < 500 && writing; i++) {
        assert ((player.poll () & 2) == 0);
        int64 bytes = NativePlayer.video_cache_bytes (directory);
        peak = int64.max (peak, bytes);
        writing = player.check_video_cache_budget (bytes, budget);
        if (writing) yield wait_ms ();
    }
    assert (!writing && peak >= budget);
    for (int i = 0; i < 100 && (player_flag ("cache-on-disk") != 0 || player_number ("cache-secs") != 20); i++) yield wait_ms ();
    assert (player_flag ("cache-on-disk") == 0 && player_number ("cache-secs") == 20);
    yield wait_ms (100);
    peak = int64.max (peak, NativePlayer.video_cache_bytes (directory));
    Test.message ("Split-stream peak temporary cache: %.2f MiB", peak / (1024.0 * 1024.0));

    int stalls = 0;
    bool buffering = false;
    assert (player.command ({"set", "pause", "no"}) >= 0);
    foreach (int seconds in new int[] {100, 30, 180}) {
        int64 started = get_monotonic_time ();
        assert (player.command ({"seek", seconds.to_string (), "absolute+exact"}) >= 0);
        bool reached = false;
        double restart_position = -1;
        for (int i = 0; i < 200; i++) {
            int events = player.poll ();
            assert ((events & 2) == 0);
            double position = player.number ("time-pos");
            if ((events & 8) != 0) restart_position = double.max (seconds, position);
            bool next_buffering = player_flag ("paused-for-cache") != 0;
            if (next_buffering && !buffering) stalls++;
            buffering = next_buffering;
            if (restart_position >= 0 && !buffering && position > restart_position && position < seconds + 2) {
                reached = true;
                break;
            }
            yield wait_ms ();
        }
        assert (reached);
        Test.message ("Split-stream seek to %ds after the disk cutoff: %.1f ms", seconds, (get_monotonic_time () - started) / 1000.0);
        assert (NativePlayer.video_cache_bytes (directory) <= peak);
    }
    Test.message ("Split-stream rebuffering observed during seeks: %d", stalls);
    assert (player.command ({"stop"}) >= 0);
    for (int i = 0; i < 100 && NativePlayer.video_cache_bytes (directory) > 0; i++) yield wait_ms ();
    assert (NativePlayer.video_cache_bytes (directory) == 0);
    player.shutdown (); fixture.server.disconnect ();
}

private async void truncated_video () throws Error {
    string root = DirUtils.make_tmp ("anthology-truncated-video-XXXXXX");
    string video = Path.build_filename (root, "video.mp4");
    var encoder = new Subprocess.newv ({"ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i",
        "color=size=128x72:rate=10", "-t", "12", "-movflags", "+faststart", "-c:v", "mpeg4", video},
        SubprocessFlags.NONE);
    yield encoder.wait_check_async ();
    uint8[] data;
    FileUtils.get_data (video, out data);
    string partial = Path.build_filename (root, "partial.mp4");
    FileUtils.set_data (partial, data[0:data.length / 3]);
    var fixture = new VideoFixture (12);
    var player = new NativePlayer ("null");
    assert (player.configure_proxy ("") >= 0 && player.command ({"set", "vo", "null"}) >= 0);
    assert (player.command ({"set", "speed", "2"}) >= 0);
    foreach (string path in new string[] {partial, video}) {
        assert (player.load (path, fixture.url + "audio.wav", {}) >= 0);
        int events = 0;
        for (int i = 0; i < 900 && (events & 6) == 0; i++) {
            events = player.poll ();
            if ((events & 6) == 0) yield wait_ms ();
        }
        if (path == partial) {
            assert ((events & 2) != 0 && player.failure () == PlaybackFailure.NETWORK);
            assert (player.number ("time-pos") > 2 && player.number ("time-pos") < 10);
        } else assert ((events & 4) != 0);
    }
    player.shutdown (); fixture.server.disconnect ();
    FileUtils.unlink (partial); FileUtils.unlink (video); DirUtils.remove (root);
}

private async void switch_video_audio () throws Error {
    var fixture = new VideoFixture (12);
    var player = new NativePlayer ("null");
    assert (player != null && player.configure_proxy ("") >= 0);
    assert (player.command ({"set", "vo", "null"}) >= 0);
    assert (player.command ({"set", "pause", "yes"}) >= 0);

    string video = fixture.url + "video.y4m";
    for (int i = 0; i < 3; i++) {
        int previous_audio_requests = fixture.audio_requests;
        bool split = i != 1;
        if (split)
            assert (player.load (video, fixture.url + "audio.wav?fixture=a:b,c&start=" + i.to_string (), {}) >= 0);
        else
            assert (player.command ({"loadfile", video, "replace"}) >= 0);
        bool restarted = false;
        for (int attempt = 0; attempt < 500 && !restarted; attempt++) {
            int events = player.poll ();
            assert ((events & 2) == 0);
            restarted = (events & 8) != 0;
            if (!restarted) yield wait_ms ();
        }
        assert (restarted);
        assert ((fixture.audio_requests > previous_audio_requests) == split);
        assert ((player_number ("audio-params/channel-count") == 1) == split);
    }
    // Valid audio can run out before the video. mpv still reports a channel.
    assert (player.command ({"set", "pause", "no"}) >= 0);
    assert (player.command ({"set", "speed", "2"}) >= 0);
    assert (player.load (video, fixture.url + "short.wav", {}) >= 0);
    bool interrupted = false, started = false;
    for (int attempt = 0; attempt < 650 && !interrupted; attempt++) {
        int events = player.poll ();
        if ((events & 8) != 0) started = true;
        assert ((events & 4) == 0);
        interrupted = (events & 2) != 0;
        if (!interrupted) yield wait_ms ();
    }
    assert (started && interrupted && player.failure () == PlaybackFailure.NETWORK);
    assert (player.number ("time-pos") >= 3 && player.number ("time-pos") < 10);
    // A working previous track must not mask a failed external audio load.
    assert (player.load (video, fixture.url + "missing.wav", {}) >= 0);
    bool failed = false;
    for (int attempt = 0; attempt < 500 && !failed; attempt++) {
        int events = player.poll ();
        assert ((events & 1) == 0);
        failed = (events & 2) != 0;
        if (!failed) yield wait_ms ();
    }
    assert (failed && player.failure () in new PlaybackFailure[] {PlaybackFailure.NETWORK, PlaybackFailure.EXPIRED_STREAM});
    player.shutdown (); fixture.server.disconnect ();
}

private void run_case (bool rolling, string driver = "auto", bool recovery = false) {
    var loop = new MainLoop ();
    exercise.begin (rolling, driver, recovery, (source, result) => {
        try { exercise.end (result); } catch (Error e) { error ("Video buffer fixture: %s", e.message); }
        loop.quit ();
    }); loop.run ();
}

int main (string[] args) {
    foreach (string name in new string[] {"http_proxy", "https_proxy", "all_proxy", "no_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY"})
        Environment.unset_variable (name);
    Test.init (ref args);
    Intl.setlocale (LocaleCategory.NUMERIC, "C");
    Test.add_func ("/video-buffer/short-video-complete", () => { run_case (false); });
    Test.add_func ("/video-buffer/five-minute-window", () => { run_case (true); });
    Test.add_func ("/video-buffer/ranges-ffmpeg", () => { run_case (true, "ffmpeg"); });
    Test.add_func ("/video-buffer/range-recovery", () => { run_case (true, "auto", true); });
    Test.add_func ("/video-buffer/ranges-curl", () => { run_case (true, "curl"); });
    Test.add_func ("/video-buffer/truncated-video", () => {
        if (Environment.find_program_in_path ("ffmpeg") == null) { Test.skip ("ffmpeg unavailable"); return; }
        var loop = new MainLoop ();
        truncated_video.begin ((source, result) => {
            try { truncated_video.end (result); } catch (Error e) { error ("Truncated video fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/video-buffer/audio-follows-video", () => {
        var loop = new MainLoop ();
        switch_video_audio.begin ((source, result) => {
            try { switch_video_audio.end (result); } catch (Error e) { error ("Video audio fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/video-buffer/cache-accounting", () => {
        try { cache_accounting (); } catch (Error e) { error ("Video cache accounting: %s", e.message); }
    });
    Test.add_func ("/video-buffer/disk-budget", () => {
        var loop = new MainLoop ();
        exercise_budget.begin ((source, result) => {
            try { exercise_budget.end (result); } catch (Error e) { error ("Video budget fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
