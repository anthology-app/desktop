namespace Anthology {
    internal class ExtractorUpdates {
        private const string ASSETS = "https://github.com/";
        private const string FEED = "https://raw.githubusercontent.com/";
        private const int64 RETRY_INTERVAL = 60 * TimeSpan.MINUTE;
        private static int64 next_check;
        private static Cancellable? update_cancel;
        private static bool stopping;

        internal static async void provision (Cancellable cancel) throws Error {
            var options = yield NetworkProxy.helper_options (null, ASSETS, cancel);
            try {
                options.set_string_member ("feed_proxy", yield NetworkProxy.get_default ().proxy_for (FEED, cancel));
            } catch (IOError.CANCELLED e) { throw e; }
            catch (Error ignored) { }
            yield new HelperClient ().call (Config.music_command (), "provision_extractor", "", 35000, cancel, options);
        }

        internal static async void add_asset_proxy (Json.Object options, Cancellable? cancel) throws Error {
            if (Config.FLATPAK) return;
            try {
                options.set_string_member ("extractor_proxy", yield NetworkProxy.get_default ().proxy_for (ASSETS, cancel));
            } catch (IOError.CANCELLED e) { throw e; }
            catch (Error e) { options.set_null_member ("extractor_proxy"); }
        }

        internal static void check () {
            if (Config.FLATPAK) return;
            int64 now = get_monotonic_time ();
            if (stopping || update_cancel != null || now < next_check) return;
            next_check = now + RETRY_INTERVAL;
            var cancel = new Cancellable ();
            update_cancel = cancel;
            refresh.begin (cancel);
        }

        private static async void refresh (Cancellable cancel) {
            try {
                var options = yield NetworkProxy.helper_options (null, FEED, cancel);
                yield add_asset_proxy (options, cancel);
                yield new HelperClient ().call (Config.music_command (), "refresh_extractor", "", 35000, cancel, options);
            } catch (Error ignored) {
                // Feed availability has no bearing on a cached extractor.
            } finally { update_cancel = null; }
        }

        internal static async void stop () {
            stopping = true;
            if (update_cancel != null) update_cancel.cancel ();
            while (update_cancel != null) {
                Timeout.add (10, () => { stop.callback (); return Source.REMOVE; }); yield;
            }
        }
    }
}
