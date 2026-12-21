using Anthology;

[CCode (cname = "anthology_test_ytdl_unavailable", cheader_filename = "normalization-faults.h")]
private extern void ytdl_unavailable (bool missing);

[CCode (cname = "anthology_test_late_http_error", cheader_filename = "normalization-faults.h")]
private extern void late_http_error (bool next_file);

[CCode (cname = "anthology_test_normalization_reset", cheader_filename = "normalization-faults.h")]
private extern void normalization_reset ();
[CCode (cname = "anthology_test_normalization_hold_enable", cheader_filename = "normalization-faults.h")]
private extern void normalization_hold_enable ();
[CCode (cname = "anthology_test_normalization_late_ready", cheader_filename = "normalization-faults.h")]
private extern bool normalization_late_ready ();
[CCode (cname = "anthology_test_normalization_release_failure", cheader_filename = "normalization-faults.h")]
private extern void normalization_release_failure ();
[CCode (cname = "anthology_test_normalization_fail_remove", cheader_filename = "normalization-faults.h")]
private extern void normalization_fail_remove ();
[CCode (cname = "anthology_test_normalization_deferred_failure", cheader_filename = "normalization-faults.h")]
private extern void normalization_deferred_failure ();
[CCode (cname = "anthology_test_normalization_filter_count", cheader_filename = "normalization-faults.h")]
private extern int normalization_filter_count (string label);
[CCode (cname = "anthology_test_normalization_rewrites", cheader_filename = "normalization-faults.h")]
private extern int normalization_rewrites ();
[CCode (cname = "anthology_test_normalization_diagnostics", cheader_filename = "normalization-faults.h")]
private extern string normalization_diagnostics ();

private async void wait_ms (uint milliseconds) {
    Timeout.add (milliseconds, () => { wait_ms.callback (); return Source.REMOVE; }); yield;
}

private int released_callbacks;
private class SelfRemovingCallback : Object {
    private unowned NativePlayer player;
    private bool running;
    public SelfRemovingCallback (NativePlayer player) { this.player = player; }
    public void invoke () {
        running = true;
        player.set_wakeup (null);
        assert (released_callbacks == 0);
        running = false;
    }
    ~SelfRemovingCallback () { assert (!running); released_callbacks++; }
}

private async void self_removal () throws Error {
    var player = new NativePlayer ("null");
    SelfRemovingCallback? target = new SelfRemovingCallback (player);
    player.set_wakeup (target.invoke); target = null;
    for (int i = 0; i < 100 && released_callbacks == 0; i++) yield wait_ms (10);
    assert (released_callbacks == 1);
    player.shutdown ();
}

private void write_wave (string path, int sample_rate = 8000, int seconds = 1, bool tone = false) throws Error {
    int samples = sample_rate * seconds;
    int data_length = samples * 2;
    var memory = new MemoryOutputStream.resizable ();
    var output = new DataOutputStream (memory);
    output.byte_order = DataStreamByteOrder.LITTLE_ENDIAN;
    output.put_string ("RIFF"); output.put_uint32 ((uint32) (data_length + 36)); output.put_string ("WAVEfmt ");
    output.put_uint32 (16); output.put_uint16 (1); output.put_uint16 (1);
    output.put_uint32 ((uint32) sample_rate); output.put_uint32 ((uint32) (sample_rate * 2)); output.put_uint16 (2); output.put_uint16 (16);
    output.put_string ("data"); output.put_uint32 ((uint32) data_length);
    uint8[] audio = new uint8[data_length]; size_t written;
    if (tone) for (int i = 0; i < samples; i++) {
        int16 sample = (int16) ((i * 880 / sample_rate) % 2 == 0 ? 6000 : -6000);
        audio[i * 2] = (uint8) (sample & 255); audio[i * 2 + 1] = (uint8) ((sample >> 8) & 255);
    }
    output.write_all (audio, out written); output.close ();
    FileUtils.set_data (path, memory.steal_as_bytes ().get_data ());
}

private async void exercise (bool cancel_next) throws Error {
    string directory = DirUtils.make_tmp ("anthology-native-audio-XXXXXX");
    string first = Path.build_filename (directory, "first.wav");
    string second = Path.build_filename (directory, "second.wav");
    write_wave (first); write_wave (second);
    var player = new NativePlayer ("null");
    assert (player != null);
    int wakes = 0, loaded = 0, ended = 0, failures = 0;
    player.set_wakeup (() => {
        wakes++;
        int state = player.poll ();
        if ((state & 2) != 0) failures++;
        if ((state & 1) != 0) {
            assert (player.flag ("seekable") && player.number ("duration") > 0);
            loaded++;
            if (loaded == 1) {
                assert (player.command ({"loadfile", second, "append"}) >= 0);
                if (cancel_next) assert (player.command ({"playlist-clear"}) >= 0);
            }
        }
        if ((state & 4) != 0) ended++;
    });
    assert (player.load (first, null, {}) >= 0);
    int expected = cancel_next ? 1 : 2;
    for (int i = 0; i < 500 && ended < expected && failures == 0; i++) yield wait_ms (10);
    assert (failures == 0 && loaded == expected && ended == expected);
    yield wait_ms (100);
    int idle_wakes = wakes;
    yield wait_ms (500);
    stdout.printf ("Idle native wakeups in 500 ms: %d\n", wakes - idle_wakes);
    // mpv can send its own housekeeping notifications; a 16 ms application
    // polling timer would wake more than thirty times in this interval.
    assert (wakes - idle_wakes < 15);
    player.set_wakeup (null);
    player.shutdown ();
    int stopped_wakes = wakes;
    yield wait_ms (100);
    assert (wakes == stopped_wakes);
    FileUtils.unlink (first); FileUtils.unlink (second); DirUtils.remove (directory);
}

private async void replace_before_poll () throws Error {
    string directory = DirUtils.make_tmp ("anthology-native-replace-XXXXXX");
    string path = Path.build_filename (directory, "selected.wav");
    write_wave (path, 8000, 5);
    var player = new NativePlayer ("null");
    // Queue an error and a successful open without draining either event.
    assert (player.load (Path.build_filename (directory, "missing.wav"), null, {}) >= 0);
    yield wait_ms (100);
    assert (player.load (path, null, {}) >= 0);
    yield wait_ms (100);
    assert (player.command ({"seek", "3", "absolute+exact"}) >= 0);
    assert (player.command ({"stop"}) >= 0);
    assert (player.load (path, null, {}) >= 0);
    int loaded = 0, restarted = 0;
    for (int i = 0; i < 200 && restarted == 0; i++) {
        int events = player.poll ();
        assert ((events & (2 | 4)) == 0);
        if ((events & 1) != 0) loaded++;
        if ((events & 8) != 0) restarted++;
        yield wait_ms (10);
    }
    assert (loaded == 1 && restarted == 1 && player.number ("time-pos") < 1);
    player.shutdown ();
    FileUtils.unlink (path); DirUtils.remove (directory);
}

private async void seek_position () throws Error {
    string directory = DirUtils.make_tmp ("anthology-native-seek-XXXXXX");
    string path = Path.build_filename (directory, "seek.wav");
    write_wave (path, 8000, 12);
    var player = new NativePlayer ("null");
    int restarts = 0;
    player.set_wakeup (() => {
        int events = player.poll ();
        assert ((events & 2) == 0);
        if ((events & 8) != 0) restarts++;
    });
    assert (player.load (path, null, {}, 4.5) >= 0);
    for (int i = 0; i < 200 && restarts == 0; i++) yield wait_ms (10);
    assert (restarts > 0 && player.number ("time-pos") >= 4.4 && player.number ("time-pos") < 5.5);
    restarts = 0;
    assert (player.load (path, null, {}) >= 0);
    for (int i = 0; i < 200 && restarts == 0; i++) yield wait_ms (10);
    assert (restarts > 0 && player.number ("time-pos") < 1);
    assert (player.command ({"seek", "7", "absolute+exact"}) >= 0);
    assert (player.number ("time-pos") == 7);
    assert (player.command ({"seek", "0", "absolute+exact"}) >= 0);
    assert (player.number ("time-pos") == 0);
    for (int i = 0; i < 200 && player.number ("time-pos") <= 0.1; i++) yield wait_ms (10);
    assert (player.number ("time-pos") > 0.1 && player.number ("time-pos") < 2);
    player.set_wakeup (null);
    player.shutdown ();
    FileUtils.unlink (path); DirUtils.remove (directory);
}

private void run_case (bool cancel) {
    var loop = new MainLoop ();
    exercise.begin (cancel, (source, result) => {
        try { exercise.end (result); } catch (Error e) { error ("Native playback fixture: %s", e.message); }
        loop.quit ();
    }); loop.run ();
}

private async void loudness_normalization () throws Error {
    normalization_reset ();
    string directory = DirUtils.make_tmp ("anthology-normalized-audio-XXXXXX");
    string first = Path.build_filename (directory, "first.wav");
    string second = Path.build_filename (directory, "second.wav");
    write_wave (first, 48000, 4, true); write_wave (second, 48000, 1, true);
    var player = new NativePlayer ("null"); assert (player != null);
    int loaded = 0, ended = 0, restarted = 0, failures = 0, normalization_failures = 0;
    player.set_wakeup (() => {
        int events = player.poll ();
        if ((events & 2) != 0) failures++;
        if ((events & 32) != 0) normalization_failures++;
        if ((events & 8) != 0) restarted++;
        if ((events & 1) != 0) {
            loaded++;
            if (loaded == 1) assert (player.command ({"loadfile", second, "append"}) >= 0);
        }
        if ((events & 4) != 0) ended++;
    });
    // Another labeled filter must survive both enabling and disabling the
    // application's filter. Everything stays local and uses a null audio sink.
    assert (player.command ({"af", "add", "@fixture-volume:lavfi=[volume=0.5]"}) >= 0);
    assert (player.configure_normalization (true) >= 0);
    assert (player.load (first, null, {}) >= 0);
    for (int attempt = 0; attempt < 500 && (loaded == 0 || restarted == 0 || !player.normalization_active ()) &&
        failures == 0 && normalization_failures == 0; attempt++) yield wait_ms (10);
    assert (loaded > 0 && restarted > 0 && player.normalization_active ());
    assert (failures == 0 && normalization_failures == 0);
    // Disable during audible output, before EOF/draining or prepared handoff.
    // A one-second 8 kHz silence fixture can already be fully buffered here.
    for (int attempt = 0; attempt < 100 && player.number ("time-pos") < 0.1 && ended == 0; attempt++) yield wait_ms (10);
    assert (loaded == 1 && ended == 0 && player.number ("time-pos") >= 0.1 && player.number ("time-pos") < player.number ("duration") - 1);
    assert (player.configure_normalization (false) >= 0);
    for (int attempt = 0; attempt < 100 && player.normalization_active (); attempt++) yield wait_ms (10);
    assert (!player.normalization_active ());
    assert (normalization_filter_count ("fixture-volume") == 1);
    for (int attempt = 0; attempt < 500 && ended < 2 && failures == 0 && normalization_failures == 0; attempt++) yield wait_ms (10);
    yield wait_ms (100);
    Test.message ("Normalization playback: loaded=%d ended=%d restarts=%d failures=%d normalization_failures=%d position=%.3f",
        loaded, ended, restarted, failures, normalization_failures, player.number ("time-pos"));
    Test.message ("%s", normalization_diagnostics ());
    assert (failures == 0 && normalization_failures == 0 && loaded == 2 && ended == 2);
    assert (!player.normalization_active ());
    assert (normalization_filter_count ("fixture-volume") == 1);
    assert (player.command ({"af", "remove", "@fixture-volume"}) >= 0);
    yield wait_ms (100);
    assert (failures == 0 && normalization_filter_count ("fixture-volume") == 0);
    player.set_wakeup (null); player.shutdown ();
    FileUtils.unlink (first); FileUtils.unlink (second); assert (DirUtils.remove (directory) == 0);
}

private async void normalization_reply_generation () throws Error {
    normalization_reset ();
    var player = new NativePlayer ("null"); assert (player != null);
    assert (player.command ({"af", "add", "@fixture-volume:lavfi=[volume=0.5]"}) >= 0);
    normalization_hold_enable ();
    assert (player.configure_normalization (true) >= 0);
    assert (player.configure_normalization (false) >= 0);
    assert (player.configure_normalization (true) >= 0);
    int events = 0;
    for (int attempt = 0; attempt < 200 && !normalization_late_ready (); attempt++) {
        events |= player.poll (); yield wait_ms (5);
    }
    assert (normalization_late_ready () && (events & (2 | 32)) == 0);
    assert (player.normalization_active () && normalization_filter_count ("anthology-normalize") == 1);
    normalization_release_failure ();
    events |= player.poll ();
    assert ((events & (2 | 32)) == 0 && player.normalization_active ());
    // Fail both the asynchronous removal and the direct retry. Rewriting the
    // graph must remove only the owned filter, retaining unrelated parameters.
    normalization_fail_remove ();
    assert (player.configure_normalization (false) >= 0);
    events |= player.poll ();
    assert ((events & (2 | 32)) == 0 && !player.normalization_active ());
    assert (normalization_filter_count ("fixture-volume") == 1 && normalization_rewrites () == 1);
    player.shutdown ();
    normalization_reset ();
}

private async void normalization_deferred_recovery () throws Error {
    normalization_reset ();
    var player = new NativePlayer ("null"); assert (player != null);
    assert (player.command ({"af", "add", "@fixture-volume:lavfi=[volume=0.5]"}) >= 0);
    assert (player.configure_normalization (true) >= 0);
    for (int attempt = 0; attempt < 200 && !player.normalization_active (); attempt++) { player.poll (); yield wait_ms (5); }
    assert (player.normalization_active ());
    normalization_deferred_failure ();
    int events = player.poll ();
    assert ((events & 32) != 0 && (events & 2) != 0);
    assert (!player.normalization_active () && normalization_filter_count ("fixture-volume") == 1);
    // The coordinator's normal retry uses this same load path after observing
    // normalization-unavailable. Verify that real unprocessed audio can finish.
    string directory = DirUtils.make_tmp ("anthology-normalization-recovery-XXXXXX");
    string path = Path.build_filename (directory, "recovered.wav"); write_wave (path);
    int loaded = 0, ended = 0, failed = 0;
    player.set_wakeup (() => {
        int state = player.poll ();
        if ((state & 1) != 0) loaded++;
        if ((state & 4) != 0) ended++;
        if ((state & (2 | 32)) != 0) failed++;
    });
    assert (player.configure_normalization (false) >= 0 && player.load (path, null, {}) >= 0);
    for (int attempt = 0; attempt < 300 && ended == 0 && failed == 0; attempt++) yield wait_ms (10);
    assert (failed == 0 && loaded == 1 && ended == 1 && !player.normalization_active ());
    player.set_wakeup (null); player.shutdown ();
    FileUtils.unlink (path); assert (DirUtils.remove (directory) == 0);
    normalization_reset ();
}

int main (string[] args) {
    Test.init (ref args);
    Intl.setlocale (LocaleCategory.NUMERIC, "C");
    Test.add_func ("/native-playback/flatpak-without-lua", () => {
        ytdl_unavailable (true);
        var player = new NativePlayer ("null");
        assert (player != null && player.hwdec () == "vaapi-copy,nvdec-copy");
        player.shutdown ();
        // An existing hook that fails to turn off must still fail closed.
        ytdl_unavailable (false);
        var rejected = new NativePlayer ("null");
        assert (rejected == null);
    });
    Test.add_func ("/native-playback/late-http-error", () => {
        var player = new NativePlayer ("null");
        late_http_error (false);
        assert ((player.poll () & 2) != 0 && player.failure () == PlaybackFailure.EXPIRED_STREAM);
        assert ((player.poll () & 2) != 0 && player.failure () == PlaybackFailure.UNKNOWN);
        late_http_error (true);
        assert ((player.poll () & 2) != 0 && player.failure () == PlaybackFailure.UNKNOWN);
        assert ((player.poll () & 2) != 0 && player.failure () == PlaybackFailure.EXPIRED_STREAM);
        player.shutdown ();
    });
    Test.add_func ("/native-playback/cancel-next", () => { run_case (true); });
    Test.add_func ("/native-playback/prepared-audio", () => { run_case (false); });
    Test.add_func ("/native-playback/replace-before-poll", () => {
        var loop = new MainLoop ();
        replace_before_poll.begin ((source, result) => {
            try { replace_before_poll.end (result); } catch (Error e) { error ("Replacement fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/native-playback/seek-position", () => {
        var loop = new MainLoop ();
        seek_position.begin ((source, result) => {
            try { seek_position.end (result); } catch (Error e) { error ("Seek fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/native-playback/normalization-prepared-audio", () => {
        var loop = new MainLoop ();
        loudness_normalization.begin ((source, result) => {
            try { loudness_normalization.end (result); } catch (Error e) { error ("Normalization fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/native-playback/normalization-stale-reply-owned-cleanup", () => {
        var loop = new MainLoop ();
        normalization_reply_generation.begin ((source, result) => {
            try { normalization_reply_generation.end (result); } catch (Error e) { error ("Normalization reply fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/native-playback/normalization-deferred-init-recovery", () => {
        var loop = new MainLoop ();
        normalization_deferred_recovery.begin ((source, result) => {
            try { normalization_deferred_recovery.end (result); } catch (Error e) { error ("Normalization recovery fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    Test.add_func ("/native-playback/self-removing-callback", () => {
        var loop = new MainLoop ();
        self_removal.begin ((source, result) => {
            try { self_removal.end (result); } catch (Error e) { error ("Callback lifetime fixture: %s", e.message); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
