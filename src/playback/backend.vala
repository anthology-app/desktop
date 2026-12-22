namespace Anthology {
    public enum DecoderFallback { NONE, COPY, SOFTWARE }

    public abstract class PlaybackBackend : Object {
        public signal void ready ();
        public signal void loaded ();
        public signal void restarted ();
        public signal void first_video_frame ();
        public signal void video_dimensions_changed ();
        public signal void failed ();
        public signal void ended ();
        public signal void subtitle_failed ();
        public signal void handoff ();
        public signal void buffer_changed ();
        public signal void transport_changed ();
        public signal void normalization_failed ();
        public virtual bool buffering { get { return false; } }
        public virtual double buffered_seconds { get { return 0; } }
        public virtual double buffer_percent { get { return 0; } }
        public virtual bool tracks_video_frames { get { return false; } }
        public virtual int video_pixel_width { get { return 0; } }
        public virtual int video_pixel_height { get { return 0; } }
        public virtual bool network_metered { get { return NetworkMonitor.get_default ().network_metered; } }
        public virtual PlaybackFailure failure () { return PlaybackFailure.UNKNOWN; }
        public virtual Json.Object statistics () { return new Json.Object (); }
        public virtual void hardware_decoding (bool enabled) {}
        public virtual string hardware_decoder { owned get { return "no"; } }
        public virtual void decoder_fallback (DecoderFallback fallback) {}
        public virtual bool set_normalization (bool enabled) { return !enabled; }
        public virtual bool uses_native_network { get { return false; } }
        public virtual async void prepare_network (Json.Object? resolution, Cancellable? cancel = null) throws Error {}
        public virtual bool prepare_start (double seconds) { return false; }
        public virtual void set_media_title (string title) {}
        public virtual bool prepare_next (string uri) { return false; }
        public virtual void clear_next () {}
        public virtual bool attach_music_stream (owned StreamOpen callback) { return false; }
        public virtual void load_cached (string uri, bool paused = false) throws Error { throw new IOError.NOT_SUPPORTED ("Music cache unsupported"); }
        public virtual void load_local (string path, bool paused = false) throws Error { throw new IOError.NOT_SUPPORTED ("Local playback unsupported"); }
        public abstract void load (Json.Object resolution, bool paused = false) throws Error;
        public virtual void load_preloaded (Json.Object resolution, string path, bool paused = false) throws Error {
            load (resolution, paused);
        }
        public abstract void pause ();
        public virtual void set_paused (bool value) { if (paused != value) pause (); }
        public abstract void stop ();
        public abstract bool paused { get; }
        public virtual double playback_rate { get { return 1; } }
        public virtual double volume { get; set; default = 1; }
        public abstract void seek (double seconds);
        public abstract void speed (double rate);
        public abstract void subtitle (string? url);
        public abstract double position { get; }
        public abstract double duration { get; }
        public abstract bool seekable { get; }
        public abstract async void close ();
    }

    public class MpvBackend : PlaybackBackend {
        private const int64 VIDEO_CACHE_MAX_BYTES = 512 * 1024 * 1024;
        private const uint64 VIDEO_CACHE_MIN_BYTES = 64 * 1024 * 1024;
        private const uint64 VIDEO_CACHE_FREE_RESERVE = 1024 * (uint64) 1024 * 1024;
        private NativePlayer? native;
        private Gdk.GLContext? render_context;
        private int buffer_width;
        private int buffer_height;
        private bool queued;
        private bool last_buffering;
        private bool last_seekable;
        private bool last_paused;
        private double last_volume;
        private double last_speed;
        private bool native_file_loaded;
        private bool video_frame_reported;
        private bool hardware_enabled = true;
        private bool prefer_copy;
        private DecoderFallback fallback;
        internal bool copy_only {
            get { return prefer_copy; }
            set {
                if (prefer_copy == value) return;
                prefer_copy = value;
                if (hardware_enabled) apply_decoder ();
            }
        }
        private int last_video_width;
        private int last_video_height;
        private PlaybackFailure failure_reason;
        private bool live;
        private bool closing;
        private bool native_network;
        private bool network_prepared;
        private bool prepared_remote;
        private uint64 proxy_generation;
        private uint64 playback_generation;
        private string network_route = "";
        private string[] prepared_urls = {};
        private Cancellable subtitle_cancel = new Cancellable ();
        private NetworkMonitor network_monitor = NetworkMonitor.get_default ();
        private int64 prepared_video_cache_budget;
        private uint video_cache_timer;
        private int64 next_cache_space_check;
        private Cancellable? cache_space_cancel;
        public override bool uses_native_network { get { return native_network; } }
        public Gtk.GLArea view { get; private set; }
        public override double position { get { return native == null ? 0 : native.number ("time-pos"); } }
        public override double duration { get { return native == null ? 0 : native.number ("duration"); } }
        public override bool paused { get { return native == null || native.flag ("pause"); } }
        public override bool seekable { get { return !live && native != null && native.flag ("seekable"); } }
        public override double playback_rate { get { return current_speed; } }
        public override double volume {
            get { return native == null ? 1 : native.number ("volume") / 100; }
            set { if (value.is_finite ()) command ({"set", "volume", (double.max (0, double.min (1, value)) * 100).to_string ()}); }
        }
        public double current_speed { get { return native == null ? 0 : native.number ("speed"); } }
        public double subtitle_id { get { return native == null ? 0 : native.number ("sid"); } }
        public double audio_tracks { get { return native == null ? 0 : native.number ("audio-params/channel-count"); } }
        public double video_width { get { return native == null ? 0 : native.number ("video-params/w"); } }
        public override int video_pixel_width { get { return native_file_loaded ? last_video_width : 0; } }
        public override int video_pixel_height { get { return native_file_loaded ? last_video_height : 0; } }
        public override bool network_metered { get { return network_monitor.network_metered; } }
        public bool has_subtitle_text { get { return native != null && native.has_subtitle_text (); } }
        public override string hardware_decoder { owned get { return native == null ? "no" : native.decoder (); } }
        public double dropped_frames { get { return native == null ? 0 : native.number ("frame-drop-count"); } }
        public double decoder_dropped_frames { get { return native == null ? 0 : native.number ("decoder-frame-drop-count"); } }
        public override bool buffering { get { return native != null && native.flag ("paused-for-cache"); } }
        public override double buffered_seconds { get { return native == null ? 0 : native.number ("demuxer-cache-duration"); } }
        public override double buffer_percent { get { return native == null ? 0 : native.number ("cache-buffering-state"); } }
        public override bool tracks_video_frames { get { return true; } }
        public override PlaybackFailure failure () { return failure_reason; }

        public MpvBackend (string? audio_output = null) throws Error {
            this.with_player (new NativePlayer (audio_output), true);
        }

        internal MpvBackend.playback_sample () throws Error {
            this.with_player (new NativePlayer.playback_sample (), false);
        }

        private MpvBackend.with_player (owned NativePlayer? player, bool display) throws Error {
            native = (owned) player;
            if (native == null) throw new IOError.FAILED ("Cannot initialize libmpv");
            hardware_enabled = display;
            if (display) setup_view ();
            native.set_wakeup (poll_player);
        }

        private void setup_view () {
            view = new Gtk.GLArea ();
            view.set_allowed_apis (Gdk.GLAPI.GL);
            view.set_required_version (3, 2);
            view.set_auto_render (false);
            view.hexpand = true;
            view.vexpand = true;
            // Adaptive split views unparent their content when changing layout.
            // Keep the same GL context: freeing mpv's renderer disables video.
            view.create_context.connect (() => { return render_context; });
            view.realize.connect (() => {
                if (closing || native == null) return;
                if (render_context != null) { view.queue_render (); return; }
                if (native.realize (view) < 0) { emit_failure (PlaybackFailure.VIDEO_OUTPUT); return; }
                render_context = view.get_context ();
                if (hardware_enabled) apply_decoder ();
                ready ();
            });
            // GtkGLArea supplies the actual framebuffer size in device
            // pixels, including after an output or fractional scale change.
            view.resize.connect ((width, height) => {
                buffer_width = width;
                buffer_height = height;
            });
            view.render.connect (() => {
                if (native != null && native.render (buffer_width, buffer_height) && native_file_loaded && !video_frame_reported && video_width > 0) {
                    video_frame_reported = true;
                    first_video_frame ();
                }
                return true;
            });
        }

        private void poll_player () {
            if (closing) return;
            if (view != null && native.needs_render ()) view.queue_render ();
            int events = native.poll ();
            if ((events & (2 | 4)) != 0) stop_video_cache_checks ();
            bool file_opened = (events & 1) != 0;
            if (file_opened) { native_file_loaded = true; video_frame_reported = false; }
            int width = native_file_loaded ? (int) video_width : 0;
            int height = native_file_loaded ? (int) native.number ("video-params/h") : 0;
            bool dimensions_changed = last_video_width != width || last_video_height != height;
            last_video_width = width;
            last_video_height = height;
            if (file_opened) loaded ();
            if (closing) return;
            if ((events & 8) != 0) restarted ();
            if (closing) return;
            // Optional-filter failure must disable normalization before a
            // combined playback error schedules its recovery attempt.
            if ((events & 32) != 0) normalization_failed ();
            if (closing) return;
            if ((events & 2) != 0) emit_failure (native.failure ());
            if (closing) return;
            if ((events & 4) != 0) {
                native_file_loaded = false;
                if (queued) {
                    queued = false;
                    try { prepare_local_network (); }
                    catch (Error e) { emit_failure (PlaybackFailure.CONFIGURATION); return; }
                    handoff ();
                }
                else ended ();
            }
            if (closing) return;
            if ((events & 16) != 0) subtitle_failed ();
            if (closing) return;
            bool pause_changed = last_paused != paused;
            bool transport_modified = pause_changed || last_volume != volume || last_speed != playback_rate;
            last_paused = paused; last_volume = volume; last_speed = playback_rate;
            if (last_buffering != buffering || last_seekable != seekable || pause_changed) {
                last_buffering = buffering; last_seekable = seekable; buffer_changed ();
            }
            if (!closing && !file_opened && dimensions_changed)
                video_dimensions_changed ();
            if (!closing && transport_modified) transport_changed ();
        }

        public override void hardware_decoding (bool enabled) {
            if (hardware_enabled == enabled) return;
            hardware_enabled = enabled;
            apply_decoder ();
        }

        public override void decoder_fallback (DecoderFallback fallback) {
            if (this.fallback == fallback) return;
            this.fallback = fallback;
            apply_decoder ();
        }

        private void apply_decoder () {
            if (closing || native == null) return;
            string method = fallback == DecoderFallback.SOFTWARE ? "no" :
                (copy_only || fallback == DecoderFallback.COPY) ? "vaapi-copy,nvdec-copy" : native.hwdec ();
            command ({"set", "hwdec", hardware_enabled ? method : "no"});
        }

        // Only cached mpv properties. Never query files, stream names or
        // provider metadata here, even when the caller is the local UI.
        public override Json.Object statistics () {
            var result = new Json.Object ();
            if (native == null || closing) return result;
            result.set_boolean_member ("hardware_enabled", hardware_enabled);
            if (native.renderer () != null) result.set_string_member ("renderer", native.renderer ());
            if (!native_file_loaded) return result;
            result.set_double_member ("buffered_seconds", double.max (0, buffered_seconds));
            if (native.audio_codec () != null) result.set_string_member ("audio_codec", native.audio_codec ());
            double audio_rate = native.number ("audio-bitrate");
            if (audio_rate > 0) result.set_double_member ("audio_bitrate", audio_rate);
            if (last_video_width <= 0 || last_video_height <= 0) return result;
            result.set_int_member ("width", last_video_width);
            result.set_int_member ("height", last_video_height);
            if (native.video_codec () != null) result.set_string_member ("video_codec", native.video_codec ());
            double video_rate = native.number ("video-bitrate");
            if (video_rate > 0) result.set_double_member ("video_bitrate", video_rate);
            double fps = native.number ("container-fps");
            if (fps > 0) result.set_double_member ("fps", fps);
            result.set_int_member ("renderer_dropped_frames", (int64) dropped_frames);
            result.set_int_member ("decoder_dropped_frames", (int64) decoder_dropped_frames);
            if (video_frame_reported) {
                string active = hardware_decoder;
                bool software = active == "no" || active == "";
                result.set_string_member ("decoder", software ? "software" : active);
                result.set_boolean_member ("hardware_fallback", hardware_enabled && (software || (!copy_only && active.has_suffix ("-copy"))));
            }
            return result;
        }
        public override bool set_normalization (bool enabled) {
            return native != null && !closing && native.configure_normalization (enabled) >= 0;
        }
        public override async void prepare_network (Json.Object? resolution, Cancellable? cancel = null) throws Error {
            network_prepared = false;
            prepared_video_cache_budget = 0;
            var configuration = NetworkProxy.get_default ().snapshot ();
            string route = "";
            string[] urls = {};
            bool first = true;
            bool has_video = false;
            if (resolution != null) {
                if (!NetworkProxy.environment_ready ()) throw new IOError.NOT_SUPPORTED ("Playback network settings were not initialized");
                ResultValidator.validate (resolution, "resolve_video");
                foreach (var node in resolution.get_array_member ("streams").get_elements ()) {
                    var stream = node.get_object ();
                    if (stream.get_string_member ("video_codec") != "none") has_video = true;
                    string url = stream.get_string_member ("url");
                    if (url in urls) continue;
                    string next = yield NetworkProxy.get_default ().proxy_for (url, cancel);
                    if (configuration.generation != NetworkProxy.get_default ().snapshot ().generation)
                        throw new IOError.CANCELLED ("Playback proxy settings changed");
                    if (!first && route != next) throw new IOError.NOT_SUPPORTED ("Split streams require conflicting proxy routes");
                    first = false; route = next; urls += url;
                }
            }
            int64 cache_budget = 0;
            string? directory = native == null ? null : native.video_cache_directory ();
            if (has_video && !resolution.get_boolean_member ("is_live") && !network_monitor.network_metered && directory != null)
                cache_budget = yield available_video_cache (directory, cancel);
            if (cancel != null) cancel.set_error_if_cancelled ();
            if (closing || native == null) throw new IOError.CANCELLED ("Playback is closing");
            if (configuration.generation != NetworkProxy.get_default ().snapshot ().generation)
                throw new IOError.CANCELLED ("Playback proxy settings changed");
            if (native.configure_proxy (resolution == null ? null : route) < 0)
                throw new IOError.NOT_SUPPORTED ("Cannot configure the native playback proxy");
            proxy_generation = configuration.generation; network_route = route; prepared_urls = urls;
            prepared_video_cache_budget = cache_budget;
            prepared_remote = resolution != null; network_prepared = true;
        }

        private void require_prepared_network (Json.Object resolution) throws Error {
            if (!network_prepared || !prepared_remote || proxy_generation != NetworkProxy.get_default ().snapshot ().generation)
                throw new IOError.CANCELLED ("Playback proxy settings must be prepared again");
            foreach (var node in resolution.get_array_member ("streams").get_elements ())
                if (!(node.get_object ().get_string_member ("url") in prepared_urls))
                    throw new IOError.CANCELLED ("Playback streams changed after proxy preparation");
        }

        private static bool local_source (string uri) {
            if (uri.has_prefix ("anthology://")) return true;
            if (uri.has_prefix ("file://")) return File.new_for_uri (uri).is_native ();
            return !Regex.match_simple ("^[A-Za-z][A-Za-z0-9+.-]*:", uri);
        }

        private void begin_load (bool remote) {
            playback_generation++; subtitle_cancel.cancel (); subtitle_cancel = new Cancellable ();
            native_file_loaded = video_frame_reported = false;
            native_network = remote;
        }

        private void prepare_local_network () throws Error {
            if (native == null || closing) throw new IOError.CANCELLED ("Playback is closing");
            if (native.configure_proxy (null) < 0) throw new IOError.NOT_SUPPORTED ("Cannot clear the native playback proxy");
            network_route = ""; prepared_urls = {}; prepared_remote = false; network_prepared = true;
            proxy_generation = NetworkProxy.get_default ().snapshot ().generation;
            begin_load (false);
        }
        private double next_start;
        public override bool prepare_start (double seconds) {
            next_start = seconds;
            return true;
        }

        private double take_start () {
            double start = next_start;
            next_start = 0;
            return live ? 0 : start;
        }

        public override void set_media_title (string title) {
            // Keep titles literal: mpv expands the title template, not this value.
            command ({"set", "force-media-title", title.strip () == "" ? "Anthology" : title});
        }
        public override bool prepare_next (string uri) {
            if (native == null || closing || queued || !local_source (uri)) return false;
            // Remove already played entries while retaining the current stream.
            command ({"playlist-clear"});
            if (native.command ({"loadfile", uri, "append"}) < 0) return false;
            queued = true; return true;
        }
        public override void clear_next () {
            if (queued) { queued = false; command ({"playlist-clear"}); }
        }

        public override bool attach_music_stream (owned StreamOpen callback) {
            return native.register_stream ((owned) callback) >= 0;
        }

        public override void load_local (string path, bool paused = false) throws Error {
            if (!local_source (path)) throw new IOError.INVALID_ARGUMENT ("Saved media must use a local path");
            prepare_local_network ();
            configure_video_cache (false);
            live = false; set_paused (paused);
            if (native.load (path, null, {}, take_start ()) < 0) throw new IOError.FAILED ("Cannot load saved media");
        }

        public override void load_cached (string uri, bool paused = false) throws Error {
            if (!local_source (uri)) throw new IOError.INVALID_ARGUMENT ("Invalid cached song URI");
            prepare_local_network ();
            configure_video_cache (false);
            live = false; set_paused (paused);
            if (native.load (uri, null, {}, take_start ()) < 0) throw new IOError.FAILED ("Cannot load cached song");
        }

        // Only the synthetic playback benchmark uses this fixed loopback origin.
        internal void load_loopback_fixture (uint16 port) throws Error {
            if (native == null || closing || port == 0 || native.configure_proxy ("") < 0)
                throw new IOError.FAILED ("Cannot set up local benchmark transport");
            configure_video_cache (false);
            live = false; set_paused (false);
            begin_load (false);
            if (native.load ("http://127.0.0.1:%u/fixture.mp4".printf (port), null, {}, 0, true) < 0)
                throw new IOError.FAILED ("Cannot open local benchmark stream");
        }

        public override void load (Json.Object resolution, bool paused = false) throws Error {
            ResultValidator.validate (resolution, "resolve_video");
            require_prepared_network (resolution);
            var streams = resolution.get_array_member ("streams");
            string? video = null;
            string? audio = null;
            var headers = new HashTable<string, string> (str_hash, str_equal);
            foreach (var node in streams.get_elements ()) {
                var stream = node.get_object ();
                string url = stream.get_string_member ("url");
                if (stream.get_string_member ("video_codec") != "none") video = url;
                else audio = url;
                var fields = stream.get_object_member ("headers");
                foreach (string key in fields.get_members ()) {
                    string value = fields.get_string_member (key);
                    string lower = key.ascii_down ();
                    if (headers.contains (lower) && headers[lower] != value)
                        throw new HelperError.PROTOCOL ("Split streams require conflicting headers");
                    headers[lower] = value;
                }
            }
            string[] fields = {};
            headers.foreach ((key, value) => { fields += key + ": " + value; });
            live = resolution.get_boolean_member ("is_live");
            configure_video_cache (video != null && !live && prepared_video_cache_budget > 0 && !network_monitor.network_metered);
            set_paused (paused);
            begin_load (true);
            if (native.load (video ?? audio, video == null ? null : audio, fields, take_start (), video != null && !live) < 0) {
                native_network = false;
                stop_video_cache_checks ();
                throw new IOError.FAILED ("Cannot load resolved media");
            }
        }

        public override void load_preloaded (Json.Object resolution, string path, bool paused = false) throws Error {
            ResultValidator.validate (resolution, "resolve_music");
            if (!local_source (path)) throw new IOError.INVALID_ARGUMENT ("Preloaded songs must use a local path");
            prepare_local_network ();
            configure_video_cache (false);
            live = false;
            set_paused (paused);
            if (native.load (path, null, {}, take_start ()) < 0)
                throw new IOError.FAILED ("Cannot load preloaded song");
        }

        internal static int64 video_cache_budget (uint64 available) {
            if (available < VIDEO_CACHE_FREE_RESERVE + VIDEO_CACHE_MIN_BYTES) return 0;
            return (int64) uint64.min ((uint64) VIDEO_CACHE_MAX_BYTES, available - VIDEO_CACHE_FREE_RESERVE);
        }

        private static async int64 available_video_cache (string directory, Cancellable? cancel) {
            try {
                var info = yield Storage.FileSafety.local_file (directory).query_filesystem_info_async (FileAttribute.FILESYSTEM_FREE, Priority.LOW, cancel);
                return video_cache_budget (info.get_attribute_uint64 (FileAttribute.FILESYSTEM_FREE));
            } catch (Error ignored) {} // A smaller memory buffer remains available.
            return 0;
        }

        private void stop_video_cache_checks () {
            if (video_cache_timer != 0) { Source.remove (video_cache_timer); video_cache_timer = 0; }
            if (cache_space_cancel != null) { cache_space_cancel.cancel (); cache_space_cancel = null; }
        }
        private async void check_video_cache_space (string directory, Cancellable token) {
            int64 available = yield available_video_cache (directory, token);
            if (token.is_cancelled () || closing) return;
            if (available <= 0) {
                stop_video_cache_checks ();
                native.configure_video_cache (false);
            } else next_cache_space_check = get_monotonic_time () + 5 * 1000000;
        }
        private async void sample_video_cache (string directory, int64 budget, Cancellable token) {
            if (network_monitor.network_metered) {
                stop_video_cache_checks ();
                native.configure_video_cache (false);
                return;
            }
            int64 bytes = -1;
            try { yield Storage.FileSafety.run (() => { bytes = NativePlayer.video_cache_bytes (directory); }, token); }
            catch (Error ignored) {} // Use the bounded memory buffer if measurement is unavailable.
            if (token.is_cancelled () || closing) return;
            if (!native.check_video_cache_budget (bytes, budget)) {
                stop_video_cache_checks ();
                return;
            }
            if (get_monotonic_time () >= next_cache_space_check) {
                next_cache_space_check = int64.MAX;
                check_video_cache_space.begin (directory, token);
            }
            schedule_video_cache_check (directory, budget, token);
        }
        private void schedule_video_cache_check (string directory, int64 budget, Cancellable token) {
            video_cache_timer = Timeout.add (250, () => {
                video_cache_timer = 0;
                sample_video_cache.begin (directory, budget, token);
                return Source.REMOVE;
            });
        }
        private void configure_video_cache (bool enabled) throws Error {
            stop_video_cache_checks ();
            string? directory = native.video_cache_directory ();
            bool disk = enabled && directory != null;
            if (native.configure_video_cache (disk) < 0)
                throw new IOError.FAILED ("Cannot configure playback cache");
            if (!disk) return;
            // Leave room for packets written before the next measurement.
            int64 budget = prepared_video_cache_budget - int64.min (64 * 1024 * 1024, prepared_video_cache_budget / 4);
            var token = new Cancellable (); cache_space_cancel = token;
            next_cache_space_check = get_monotonic_time () + 5 * 1000000;
            schedule_video_cache_check (directory, budget, token);
        }

        private void emit_failure (PlaybackFailure reason) {
            failure_reason = reason;
            failed ();
        }
        private void command (string[] args) {
            if (native != null && !closing && native.command (args) < 0) emit_failure (PlaybackFailure.CONFIGURATION);
        }
        public override void pause () { set_paused (!paused); }
        public override void set_paused (bool value) { command ({"set", "pause", value ? "yes" : "no"}); }
        public override void stop () {
            playback_generation++; subtitle_cancel.cancel (); native_network = network_prepared = false;
            native_file_loaded = false;
            stop_video_cache_checks ();
            clear_next (); command ({"stop"});
        }
        public override void seek (double seconds) {
            if (seekable) command ({"seek", double.max (0, seconds).to_string (), "absolute+exact"});
        }
        public override void speed (double rate) {
            if (rate >= 0.25 && rate <= 2) command ({"set", "speed", rate.to_string ()});
        }
        public override void subtitle (string? url) {
            subtitle_cancel.cancel (); subtitle_cancel = new Cancellable ();
            if (url == null) command ({"set", "sid", "no"});
            else if (url.has_prefix ("https://") || url.has_prefix ("http://")) load_subtitle.begin (url, subtitle_cancel);
            else if (local_source (url)) command ({"sub-add", url, "select"});
            else subtitle_failed ();
        }
        private async void load_subtitle (string url, Cancellable cancel) {
            uint64 serial = playback_generation;
            uint64 configuration = NetworkProxy.get_default ().snapshot ().generation;
            try {
                if (!NetworkProxy.environment_ready ()) throw new IOError.NOT_SUPPORTED ("Playback network settings were not initialized");
                string route = yield NetworkProxy.get_default ().proxy_for (url, cancel);
                cancel.set_error_if_cancelled ();
                if (closing || native == null || serial != playback_generation) return;
                if (configuration != NetworkProxy.get_default ().snapshot ().generation)
                    throw new IOError.CANCELLED ("Subtitle proxy settings changed");
                // libmpv shares one protocol route across its current video,
                // separate audio and captions. Keep those routes consistent.
                if (native_network && route != network_route) throw new IOError.NOT_SUPPORTED ("Caption proxy route conflicts with media");
                if (native.configure_proxy (route) < 0) throw new IOError.NOT_SUPPORTED ("Cannot configure the subtitle proxy");
                command ({"sub-add", url, "select"});
            } catch (Error e) { if (!(e is IOError.CANCELLED) && !closing) subtitle_failed (); }
        }
        public override async void close () {
            if (closing) return;
            closing = true;
            stop_video_cache_checks ();
            playback_generation++; subtitle_cancel.cancel (); native_network = network_prepared = false;
            native.set_wakeup (null);
            // The view may already be unrealized; the retained context still
            // owns mpv's GL resources and must be current for their release.
            if (render_context != null) native.release_renderer (render_context);
            render_context = null;
            // Joining network/decoder threads must not block the GTK main loop.
            new Thread<void*> ("playback-shutdown", () => {
                native.shutdown ();
                Idle.add (() => { close.callback (); return Source.REMOVE; });
                return null;
            });
            yield;
            native = null;
        }
    }
}
