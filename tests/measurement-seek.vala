// time-pos can be the requested position until libmpv finishes the seek.
// Even PLAYBACK_RESTART may precede a fresh paused-for-cache notification.
internal class MeasurementSeek : Object {
    public int64 started;
    public double duration;
    public double target;
    public double restart_ms;
    public double recovery_ms;
    private double restart_position;

    public bool try_begin (double seconds, int64 now) {
        if (started != 0 || !seconds.is_finite () || seconds <= 0) return false;
        started = now;
        duration = seconds;
        target = seconds * 0.7;
        return true;
    }

    public void restart (double position, int64 now) {
        if (started == 0 || restart_ms != 0) return;
        restart_position = double.max (target, position);
        restart_ms = (now - started) / 1000.0;
    }

    public bool sample (double position, bool buffering, int64 now) {
        if (restart_ms == 0 || recovery_ms != 0 || buffering ||
            position <= restart_position + 0.000001 || position > target + 1) return false;
        recovery_ms = (now - started) / 1000.0;
        return true;
    }

    public void validate (double position) throws Error {
        if (started == 0) throw new IOError.FAILED ("No seek issued");
        if (restart_ms == 0) throw new IOError.FAILED ("No restart after seek");
        if (recovery_ms == 0) throw new IOError.FAILED ("No unbuffered progress near seek target");
        if (position + 0.25 < duration) throw new IOError.FAILED ("Premature EOF after seek");
    }
}
