namespace Anthology {
    public class RequestLease : Object {
        private RequestBudget? budget;
        private bool background;
        internal RequestLease (RequestBudget budget, bool background) { this.budget = budget; this.background = background; }

        public void release () {
            if (budget == null) return;
            budget.release (background);
            budget = null;
        }

        ~RequestLease () { release (); }
    }

    private class BudgetWaiter : Object {
        public bool granted;
        public Cancellable? cancel;
        public bool background;
        public signal void ready ();

        public async void wait () throws Error {
            if (granted) return;
            var context = MainContext.ref_thread_default ();
            bool queued = false;
            SourceFunc? wake = () => {
                if (!queued) {
                    queued = true;
                    var idle = new IdleSource ();
                    idle.set_callback (() => { wait.callback (); return Source.REMOVE; });
                    idle.attach (context);
                }
                return Source.REMOVE;
            };
            ulong completion = ready.connect (() => { wake (); });
            CancellableSource? cancellation = null;
            if (cancel != null) {
                cancellation = new CancellableSource (cancel);
                cancellation.set_callback (() => { wake (); return Source.REMOVE; });
                cancellation.attach (context);
            }
            yield;
            disconnect (completion);
            if (cancellation != null) cancellation.destroy ();
            // The callbacks share a closure that also owns the wake delegate.
            // Break its self-reference before returning or raising cancellation.
            wake = null;
            if (cancel != null) cancel.set_error_if_cancelled ();
        }
    }

    // One main-context budget covers browsing helpers across the application.
    // Playback extraction never enters this queue.
    public class RequestBudget : Object {
        private static RequestBudget? shared;
        private const int MAX_ACTIVE = 2;
        private const int64 START_INTERVAL = 250000;
        private Queue<BudgetWaiter> foreground = new Queue<BudgetWaiter> ();
        private Queue<BudgetWaiter> background = new Queue<BudgetWaiter> ();
        private int active;
        private bool background_active;
        private int64 next_start;
        private uint start_timer;

        public static RequestBudget get_default () {
            if (shared == null) shared = new RequestBudget ();
            return shared;
        }

        public async RequestLease acquire (Cancellable? cancel = null, bool deferred = false) throws Error {
            if (cancel != null) cancel.set_error_if_cancelled ();
            if (foreground.length + background.length >= 128) throw new IOError.NO_SPACE ("Too many queued browsing requests");
            var waiter = new BudgetWaiter ();
            waiter.cancel = cancel; waiter.background = deferred;
            (deferred ? background : foreground).push_tail (waiter);
            dispatch ();
            try {
                yield waiter.wait ();
                if (cancel != null) cancel.set_error_if_cancelled ();
                return new RequestLease (this, waiter.background);
            } catch (Error e) {
                if (waiter.granted) release (waiter.background);
                else {
                    (waiter.background ? background : foreground).remove (waiter);
                    dispatch ();
                }
                throw e;
            }
        }

        internal void prioritize (Cancellable cancel) {
            for (unowned List<BudgetWaiter>? link = background.head; link != null; link = link.next) {
                var waiter = link.data;
                if (waiter.cancel != cancel) continue;
                background.remove (waiter);
                waiter.background = false;
                foreground.push_tail (waiter);
                dispatch ();
                return;
            }
        }

        private void dispatch () {
            if (start_timer != 0) { Source.remove (start_timer); start_timer = 0; }
            // Keep one slot available for foreground use even during a long refresh.
            bool deferred = foreground.is_empty ();
            if (active >= MAX_ACTIVE || (deferred && (background.is_empty () || background_active))) return;
            int64 remaining = next_start - get_monotonic_time ();
            if (remaining > 0) {
                start_timer = Timeout.add ((uint) ((remaining + 999) / 1000), () => {
                    start_timer = 0; dispatch (); return Source.REMOVE;
                });
                return;
            }
            var waiter = (deferred ? background : foreground).pop_head ();
            waiter.granted = true; active++;
            if (deferred) background_active = true;
            next_start = get_monotonic_time () + START_INTERVAL;
            waiter.ready ();
            dispatch ();
        }

        internal void release (bool deferred) {
            active--;
            if (deferred) background_active = false;
            dispatch ();
        }
    }
}
