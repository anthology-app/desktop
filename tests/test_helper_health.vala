using Anthology;

private class FixtureHealth : HelperHealth {
    public int video_calls;
    public int music_calls;
    public bool missing_video;
    public bool unsafe_music;
    public bool missing_music_version;
    public bool cancel_during_probe;
    public int resolve_calls;
    public int play_calls;
    public PlaybackSampleResult sample_result;

    protected override async Json.Object resolve_sample (Cancellable? cancel) throws Error {
        assert (working);
        resolve_calls++;
        if (sample_result == PlaybackSampleResult.DEPENDENCY_FAILURE)
            throw new HelperError.MISSING_DEPENDENCY ("private executable path");
        if (sample_result == PlaybackSampleResult.PROVIDER_FAILURE)
            throw new HelperError.PROVIDER ("https://private.invalid/?credential=unsuitable");
        return new Json.Object ();
    }

    protected override async void play_sample (Json.Object resolution, Cancellable? cancel) throws Error {
        assert (working);
        play_calls++;
        if (sample_result == PlaybackSampleResult.STREAM_FAILURE)
            throw new IOError.FAILED ("https://private.invalid/?credential=unsuitable");
    }

    public override async Json.Object probe (string mode, Cancellable? cancel = null) throws Error {
        if (mode == "video") video_calls++; else music_calls++;
        if (cancel_during_probe) {
            cancel.cancel ();
            throw new IOError.CANCELLED ("fixture cancellation");
        }
        if (mode == "video" && missing_video) throw new HelperError.MISSING_DEPENDENCY ("private fixture error");
        var result = new Json.Object ();
        result.set_boolean_member ("account_free", true);
        result.set_array_member ("operations", new Json.Array ());
        var versions = new Json.Object ();
        versions.set_string_member ("deno", "2.9.8");
        if (mode == "video") versions.set_string_member ("youtubei.js", "18.3.0");
        else {
            versions.set_string_member ("yt-dlp", unsafe_music ? "https://private.invalid/fixture" : "2026.10.29.232701");
            if (!missing_music_version) versions.set_string_member ("ytmusicapi", "1.12.3");
        }
        versions.set_string_member ("unrecognized-private-name", "1.0");
        result.set_object_member ("versions", versions);
        return result;
    }
}

private async void exercise () throws Error {
    var check = new FixtureHealth ();
    var report = yield check.check ();
    assert (report.ready && report.video_ready && report.music_ready);
    assert (report.video == "deno 2.9.8 · youtubei.js 18.3.0");
    assert (report.music == "deno 2.9.8 · yt-dlp 2026.10.29.232701 · ytmusicapi 1.12.3");
    assert (!report.video.contains ("unrecognized") && !report.music.contains ("private"));
    assert (check.resolve_calls == 0 && check.play_calls == 0);
    foreach (var expected in new PlaybackSampleResult[] {
        PlaybackSampleResult.DEPENDENCY_FAILURE, PlaybackSampleResult.PROVIDER_FAILURE,
        PlaybackSampleResult.STREAM_FAILURE, PlaybackSampleResult.PLAYABLE
    }) {
        check.sample_result = expected;
        var sample = yield check.check_sample ();
        assert (!check.working && sample == expected && !sample.description ().contains ("private.invalid"));
    }
    assert (check.resolve_calls == 4 && check.play_calls == 2);
    var sample_cancel = new Cancellable ();
    sample_cancel.cancel ();
    try { yield check.check_sample (sample_cancel); assert_not_reached (); }
    catch (IOError.CANCELLED e) {}
    assert (check.resolve_calls == 4 && check.play_calls == 2);

    check.missing_video = true;
    report = yield check.check ();
    assert (!report.ready && !report.video_ready && report.music_ready);
    assert (check.video_calls == 2 && check.music_calls == 2);
    assert (!report.video.contains ("private fixture error") && report.video.contains ("Reinstall Anthology"));

    check.missing_video = false; check.unsafe_music = true;
    report = yield check.check ();
    assert (!report.ready && report.video_ready && !report.music_ready);
    assert (!report.music.contains ("private.invalid") && !report.music.contains ("https://"));

    check.unsafe_music = false; check.missing_music_version = true;
    report = yield check.check ();
    assert (!report.ready && !report.music_ready);

    var cancel = new Cancellable (); cancel.cancel ();
    int calls = check.video_calls;
    try { yield check.check (cancel); assert_not_reached (); }
    catch (IOError.CANCELLED e) {}
    assert (check.video_calls == calls);

    cancel = new Cancellable (); check.cancel_during_probe = true;
    calls = check.music_calls;
    try { yield check.check (cancel); assert_not_reached (); }
    catch (IOError.CANCELLED e) {}
    assert (check.music_calls == calls);

    var cached = new FixtureHealth ();
    var first = yield cached.check_cached ();
    cached.missing_video = true;
    report = yield cached.check_cached ();
    assert (report == first && report.ready && cached.video_calls == 1 && cached.music_calls == 1);
    // Unavailable helpers are also cached for the lifetime of the application.
    var failed = new FixtureHealth (); failed.missing_video = true;
    first = yield failed.check_cached (); failed.missing_video = false;
    report = yield failed.check_cached ();
    assert (report == first && !report.video_ready && failed.video_calls == 1);
    // An unfinished, cancelled check must not poison the next dialog opening.
    var cancelled = new FixtureHealth (); cancelled.cancel_during_probe = true;
    cancel = new Cancellable ();
    try { yield cancelled.check_cached (cancel); assert_not_reached (); }
    catch (IOError.CANCELLED e) {}
    cancelled.cancel_during_probe = false;
    report = yield cancelled.check_cached ();
    assert (report.ready && cancelled.video_calls == 2 && cancelled.music_calls == 1);
}

private async void exercise_sample_backend () throws Error {
    string directory = DirUtils.make_tmp ("anthology-playback-sample-XXXXXX");
    string path = Path.build_filename (directory, "sample.mp4");
    try {
        var ffmpeg = new Subprocess.newv ({"ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi",
            "-i", "color=c=blue:s=160x90:r=24", "-t", "1.5", "-c:v", "mpeg4", path}, SubprocessFlags.STDERR_SILENCE);
        yield ffmpeg.wait_check_async ();
        var backend = new MpvBackend.playback_sample ();
        try {
            backend.load_local (path);
            yield new HelperHealth ().wait_for_sample (backend, null);
            assert (backend.position >= 0.25 && backend.video_pixel_height == 90);
        } finally { yield backend.close (); }
    } finally { FileUtils.unlink (path); DirUtils.remove (directory); }
}

private async void verify () throws Error {
    yield exercise ();
    yield exercise_sample_backend ();
}

int main (string[] args) {
    var loop = new MainLoop (); int status = 0;
    verify.begin ((source, result) => {
        try { verify.end (result); }
        catch (Error e) { stderr.printf ("Helper health fixture failed (code=%d).\n", e.code); status = 1; }
        loop.quit ();
    });
    loop.run (); return status;
}
