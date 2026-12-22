private void check_seek () {
    var seek = new MeasurementSeek ();
    seek.restart (0, 1);
    assert (seek.try_begin (12, 2000));
    assert (!seek.sample (8.433, false, 3000));
    seek.restart (8.4, 4000);
    assert (!seek.sample (8.4, false, 5000));
    assert (!seek.sample (8.433, true, 6000));
    assert (seek.sample (8.433, false, 7000));
    assert (!seek.sample (8.5, false, 8000));
    assert (seek.restart_ms == 2 && seek.recovery_ms == 5);
    try { seek.validate (8.5); assert_not_reached (); }
    catch (Error e) { assert (e is IOError.FAILED); }
    try { seek.validate (11.967); }
    catch (Error e) { assert_not_reached (); }
}

private void check_short_clip () {
    var seek = new MeasurementSeek ();
    assert (!seek.try_begin (0, 500));
    assert (seek.try_begin (1, 1000));
    assert (!seek.try_begin (1, 1500));
    assert ((seek.target - 0.7).abs () < 0.000001);
    seek.restart (0.733, 2000);
    assert (!seek.sample (0.733, false, 3000));
    assert (seek.sample (0.767, false, 4000));
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/measurement/seek/rebuffer", check_seek);
    Test.add_func ("/measurement/seek/short", check_short_clip);
    return Test.run ();
}
