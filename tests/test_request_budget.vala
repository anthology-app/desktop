using Anthology;

[CCode (cname = "anthology_test_reset_counters", cheader_filename = "performance-counters.h")]
private extern void reset_counters ();
[CCode (cname = "anthology_test_timers", cheader_filename = "performance-counters.h")]
private extern int timers ();

private int[] order;
private int64[] starts;
private int finished;

private async void queued (RequestBudget budget, int id, Cancellable? cancel = null, bool background = false) throws Error {
    try {
        var lease = yield budget.acquire (cancel, background);
        assert (id != 0);
        order += id; starts += get_monotonic_time ();
        lease.release (); lease.release ();
    } catch (IOError.CANCELLED expected) { assert (id == 0); }
    finished++;
}

private async void exercise_priority () throws Error {
    order = {}; starts = {}; finished = 0;
    var budget = new RequestBudget ();
    var refresh = yield budget.acquire (null, true);
    Cancellable? promoted = new Cancellable ();
    var token = WeakRef (promoted);
    queued.begin (budget, 1, null, true);
    queued.begin (budget, 2, promoted, true);
    budget.prioritize (promoted);
    queued.begin (budget, 3);
    while (finished < 2) { Timeout.add (10, () => { exercise_priority.callback (); return Source.REMOVE; }); yield; }
    assert (order.length == 2 && order[0] == 2 && order[1] == 3);
    refresh.release ();
    while (finished < 3) { Timeout.add (10, () => { exercise_priority.callback (); return Source.REMOVE; }); yield; }
    assert (order.length == 3 && order[2] == 1);
    promoted = null;
    assert (token.get () == null); // A completed waiter must release its caller.
    for (int i = 1; i < starts.length; i++) assert (starts[i] - starts[i - 1] >= 249000);
}

private async void exercise () throws Error {
    order = {}; starts = {}; finished = 0;
    var budget = new RequestBudget ();
    var first = yield budget.acquire ();
    int64 first_start = get_monotonic_time ();
    var second = yield budget.acquire ();
    assert (get_monotonic_time () - first_start >= 249000);
    var cancel = new Cancellable ();
    reset_counters ();
    for (int id = 0; id < 4; id++) {
        queued.begin (budget, id, id == 0 ? cancel : null, false, (o, r) => {
            try { queued.end (r); }
            catch (IOError.CANCELLED expected) {}
            catch (Error e) { error ("Budget request failed: %s", e.message); }
        });
    }
    Timeout.add (300, () => { exercise.callback (); return Source.REMOVE; }); yield;
    assert (order.length == 0 && timers () == 1); // Only this fixture's deadline, no polling.
    var worker = new Thread<void*> ("cancel-budget", () => { cancel.cancel (); return null; });
    worker.join ();
    while (finished == 0) { Idle.add (() => { exercise.callback (); return Source.REMOVE; }); yield; }
    assert (finished == 1); // Cancellation completes while every slot remains held.
    second.release ();
    while (finished < 4) { Timeout.add (10, () => { exercise.callback (); return Source.REMOVE; }); yield; }
    assert (order.length == 3 && order[0] == 1 && order[1] == 2 && order[2] == 3);
    for (int i = 1; i < starts.length; i++) assert (starts[i] - starts[i - 1] >= 249000);
    first.release ();
    var cancelled = new Cancellable (); cancelled.cancel ();
    try { yield budget.acquire (cancelled); assert_not_reached (); }
    catch (IOError.CANCELLED expected) {}

    // A cancelled wait must release the response and any retained texture.
    PendingBrowse? browse = new PendingBrowse ("fixture");
    ArtworkRequest? artwork = new ArtworkRequest ();
    var browse_ref = WeakRef (browse);
    var artwork_ref = WeakRef (artwork);
    try { yield browse.wait (cancelled); assert_not_reached (); }
    catch (IOError.CANCELLED expected) {}
    try { yield artwork.wait (cancelled); assert_not_reached (); }
    catch (IOError.CANCELLED expected) {}
    browse = null;
    artwork = null;
    Idle.add (() => { exercise.callback (); return Source.REMOVE; }); yield;
    assert (browse_ref.get () == null && artwork_ref.get () == null);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/requests/fifo-spacing-cancellation-and-wakeups", () => {
        var loop = new MainLoop ();
        exercise.begin ((o, r) => {
            try { exercise.end (r); } catch (Error e) { error ("Request budget fixture: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/requests/background-reservation-and-promotion", () => {
        var loop = new MainLoop ();
        exercise_priority.begin ((o, r) => {
            try { exercise_priority.end (r); } catch (Error e) { error ("Request budget fixture: %s", e.message); }
            loop.quit ();
        });
        loop.run ();
    });
    return Test.run ();
}
