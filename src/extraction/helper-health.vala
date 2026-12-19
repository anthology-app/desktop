namespace Anthology {
    public enum PlaybackSampleResult {
        PLAYABLE, DEPENDENCY_FAILURE, PROVIDER_FAILURE, STREAM_FAILURE;

        public string description () {
            switch (this) {
                case PLAYABLE: return _("The public YouTube sample played successfully.");
                case DEPENDENCY_FAILURE:
                    return _("Playback dependencies are missing or incompatible. Check the helper results above and reinstall Anthology.");
                case PROVIDER_FAILURE:
                    return _("YouTube did not return a playable sample. Check your connection and proxy settings, then try again.");
                default:
                    return _("YouTube returned the sample, but playback could not start. Check your connection and proxy settings, then try again.");
            }
        }
    }

    public class HelperHealthResult : Object {
        public string video { get; internal set; default = ""; }
        public string music { get; internal set; default = ""; }
        public bool video_ready { get; internal set; }
        public bool music_ready { get; internal set; }
        public bool ready { get { return video_ready && music_ready; } }
    }

    // Capabilities inspect installed runtimes and packages without browsing providers.
    // Only known dependency names and validated versions enter the user-facing report.
    public class HelperHealth : Object {
        private const string SAMPLE_VIDEO = "jNQXAC9IVRw";
        private static HelperHealth? instance;
        public HelperHealthResult? cached_report { get; private set; }
        private bool checking;
        private uint sample_checks;
        internal bool working { get { return checking || sample_checks > 0; } }

        public static HelperHealth get_default () {
            if (instance == null) instance = new HelperHealth ();
            return instance;
        }

        public async HelperHealthResult check_cached (Cancellable? cancel = null) throws Error {
            while (checking) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                Timeout.add (10, () => { check_cached.callback (); return Source.REMOVE; }); yield;
            }
            if (cancel != null) cancel.set_error_if_cancelled ();
            if (cached_report != null) return cached_report;
            checking = true;
            try {
                cached_report = yield check (cancel);
                return cached_report;
            } finally { checking = false; }
        }

        public virtual async Json.Object probe (string mode, Cancellable? cancel = null) throws Error {
            return yield new HelperClient ().call (mode == "video" ? Config.video_command () : Config.music_command (),
                "capabilities", "", 20000, cancel);
        }

        protected virtual async Json.Object resolve_sample (Cancellable? cancel) throws Error {
            var options = new Json.Object ();
            options.set_int_member ("height", 360);
            return yield new HelperProvider ().request_page ("video", "resolve_video", SAMPLE_VIDEO, options, cancel);
        }

        protected virtual async void play_sample (Json.Object resolution, Cancellable? cancel) throws Error {
            MpvBackend backend;
            try { backend = new MpvBackend.playback_sample (); }
            catch (Error ignored) { throw new HelperError.MISSING_DEPENDENCY ("Playback backend is unavailable"); }
            try {
                yield backend.prepare_network (resolution, cancel);
                if (cancel != null) cancel.set_error_if_cancelled ();
                backend.load (resolution);
                yield wait_for_sample (backend, cancel);
            } finally { yield backend.close (); }
        }

        internal async void wait_for_sample (MpvBackend backend, Cancellable? cancel) throws Error {
            int64 deadline = get_monotonic_time () + 20 * (int64) 1000000;
            bool failed = false;
            ulong failure_handler = backend.failed.connect (() => { failed = true; });
            ulong end_handler = backend.ended.connect (() => { failed = true; });
            try {
                do {
                    if (cancel != null) cancel.set_error_if_cancelled ();
                    if (failed || get_monotonic_time () >= deadline)
                        throw new IOError.FAILED ("Playback sample did not start");
                    if (backend.video_pixel_height > 0 && backend.position >= 0.25) return;
                    Timeout.add (50, () => { wait_for_sample.callback (); return Source.REMOVE; }); yield;
                } while (true);
            } finally {
                backend.disconnect (failure_handler); backend.disconnect (end_handler);
            }
        }

        public async PlaybackSampleResult check_sample (Cancellable? cancel = null) throws Error {
            if (cancel != null) cancel.set_error_if_cancelled ();
            sample_checks++;
            try {
                Json.Object resolution;
                try { resolution = yield resolve_sample (cancel); }
                catch (IOError.CANCELLED e) { throw e; }
                catch (HelperError.MISSING_DEPENDENCY e) { return PlaybackSampleResult.DEPENDENCY_FAILURE; }
                catch (Error e) { return PlaybackSampleResult.PROVIDER_FAILURE; }
                if (cancel != null) cancel.set_error_if_cancelled ();
                try { yield play_sample (resolution, cancel); }
                catch (IOError.CANCELLED e) { throw e; }
                catch (HelperError.MISSING_DEPENDENCY e) { return PlaybackSampleResult.DEPENDENCY_FAILURE; }
                catch (Error e) { return PlaybackSampleResult.STREAM_FAILURE; }
                if (cancel != null) cancel.set_error_if_cancelled ();
                return PlaybackSampleResult.PLAYABLE;
            } finally { sample_checks--; }
        }

        private string versions (Json.Object result, string mode) throws Error {
            ResultValidator.validate (result, "capabilities");
            var installed = result.get_object_member ("versions");
            string[] expected = mode == "video" ? new string[] {"deno", "youtubei.js"} :
                new string[] {"deno", "yt-dlp", "ytmusicapi"};
            string[] descriptions = {};
            foreach (string name in expected) {
                if (!installed.has_member (name)) throw new HelperError.PROTOCOL ("Missing dependency version");
                string version = installed.get_string_member (name);
                descriptions += name == "yt-dlp" && result.has_member ("extractor_pending")
                    ? _("yt-dlp %s (managed by Anthology)").printf (version) : name + " " + version;
            }
            return string.joinv (" · ", descriptions);
        }

        private string failure (Error e) {
            if (e is HelperError.MISSING_DEPENDENCY)
                return _("Missing or incompatible playback dependencies. Reinstall Anthology, then restart the app.");
            if (e is HelperError.TIMEOUT)
                return _("Helper did not respond. Restart Anthology and try again.");
            return _("Could not check the helper. Update Anthology and its playback dependencies, then restart the app.");
        }

        public async HelperHealthResult check (Cancellable? cancel = null) throws Error {
            var report = new HelperHealthResult ();
            foreach (string mode in new string[] {"video", "music"}) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                string description;
                bool available = false;
                try {
                    var result = yield probe (mode, cancel);
                    if (cancel != null) cancel.set_error_if_cancelled ();
                    description = versions (result, mode); available = true;
                } catch (IOError.CANCELLED e) { throw e; }
                catch (Error e) { description = failure (e); }
                if (mode == "video") { report.video = description; report.video_ready = available; }
                else { report.music = description; report.music_ready = available; }
            }
            return report;
        }
    }
}
