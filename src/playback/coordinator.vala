namespace Anthology {
    internal delegate MediaItem[] PrepareQueueBatch (Storage.Repositories repositories) throws Error;

    private class PreparedSelection : Object {
        public Json.Object? result;
        public Error? failure;
    }

    public class PlaybackCoordinator : Object {
        public signal void changed ();
        public signal void seeked (double seconds);
        public signal void message (string text);
        public signal void captions_changed (string[] labels);
        public signal void helper_diagnostics_requested ();
        public string playback_error { get; private set; default = ""; }
        public bool helper_error { get; private set; }
        public bool subtitles_enabled { get; private set; }
        public string subtitle_language { get; private set; default = ""; }
        public uint selected_subtitle { get; private set; }
        private int subtitle_writes;
        private string[] subtitle_languages = {};
        private bool local_playback;
        private string? local_fingerprint;
        private DownloadArtwork? active_download_artwork;
        private string? download_artwork_entry;
        internal DownloadArtwork? download_artwork { get {
            return download_artwork_entry == queue (mode).current ? active_download_artwork : null;
        } }
        private HashTable<string, bool> rejected_downloads = new HashTable<string, bool> (str_hash, str_equal);
        public PlaybackQueue video { get; private set; default = new PlaybackQueue (); }
        public PlaybackQueue music { get; private set; default = new PlaybackQueue (); }
        public string mode { get; private set; default = "video"; }
        public bool busy { get; private set; }
        public bool loaded { get; private set; }
        internal uint64 selection_revision { get { return selection_generation; } }
        public PlaybackBackend backend { get; private set; }
        public RecommendationService? recommendations { get; set; }
        public bool autoplay_video { get; private set; }
        public bool autoplay_music { get; private set; }
        public bool loading_suggestions { get; private set; }
        public MediaItem? video_suggestion { get; private set; }
        public int autoplay_countdown { get; private set; }
        private uint autoplay_timer;
        private string video_suggestion_key = "";
        private string music_suggestion_key = "";
        public const int AUTOPLAY_BATCH = 10;
        private const int SESSION_LIMIT = 32;
        private const int MAX_AUTOPLAY_SKIPS = 5;
        private string? autoplay_anchor_entry;
        private HomeCard[] autoplay_anchor_cards = {};
        private MediaItem? music_fallback;
        private string? music_fallback_key;
        private string? autoplay_failure_origin;
        private string[] unavailable_autoplay = {};
        private int consecutive_autoplay_skips;
        private bool automatic_music_selection;
        private MediaItem[] video_session = {};
        private MediaItem[] music_session = {};
        private string? session_entry;
        private string? session_mode;
        private Cancellable suggestion_cancel = new Cancellable ();
        public MediaItem? radio_seed { get; private set; }
        private bool personalized_radio;
        public int video_height { get; private set; default = 1080; }
        public const int[] VIDEO_HEIGHTS = {0, 144, 240, 360, 480, 720, 1080, 1440, 2160, 4320};
        private const uint AUTOMATIC_BUFFERING_SECONDS = 8;
        private const int AUTOMATIC_QUALITY_STEPS = 3;
        private const int METERED_VIDEO_HEIGHT = 720;
        private int automatic_height;
        private int automatic_steps;
        private int lowering_from = -1;
        private int last_video_height;
        private uint buffering_timer;
        private Cancellable? quality_request;
        private bool remote_on_demand_video;
        internal bool playback_ready { get { return loaded && playback_has_restart; } }
        public bool remember_playback { get; private set; default = true; }
        public bool remember_queue { get; private set; default = true; }
        public int music_preload { get; private set; default = 1; }
        public bool hardware_acceleration { get; private set; default = true; }
        public bool music_normalization { get; private set; }
        private uint64 normalization_generation;
        private int normalization_writes;
        private bool normalization_notice;
        public MusicCache music_cache { get; private set; }
        private bool cache_playback;
        private string? active_cache_uri;
        private string? rejected_cache_item;
        private SongPreloader preloader;
        private PreloadedSong? active_preload;
        private PreloadedSong? prepared_song;
        private string? prepared_entry;
        private uint recovery_timer;
        private double monitored_position;
        private int64 progress_time;
        private int progress_ticks;
        private int recovery_attempts;
        private string? decoder_entry;
        private DecoderFallback decoder_limit;
        private int handoff_writes;
        public CommunityService community { get; private set; }
        private Cancellable sponsor_cancel = new Cancellable ();
        public uint64 sponsor_revision { get; private set; }
        public SponsorSegment[] sponsor_segments { get; private set; default = {}; }
        public MediaItem? pending_item { get; private set; }
        public string? pending_mode { get; private set; }
        public string[] subtitle_labels { get; private set; default = {}; }
        public int recovery_count { get { return recovery_attempts; } }
        public bool recovering { get { return recovery_timer != 0 || awaiting_network ||
            (recovery_attempts > 0 && !loaded && playback_error == "" && !stopped_explicitly); } }
        public double highlight_position { get; private set; default = -1; }
        private string sponsor_identity = "";
        private string sponsor_options = "";
        private string manual_options = "";
        private SponsorSegment[] raw_segments = {};
        private double sponsor_duration;
        private uint sponsor_tick;
        private SponsorSegment[] automatic_segments = {};
        private SponsorSegment[] manual_segments = {};
        private string? sponsor_entry;
        private double suppress_until = -1;
        private double undo_position = -1;
        private double manual_target = -1;
        private uint64 sponsor_action_id;
        public signal void sponsor_action (uint64 serial, string? category, bool undo);
        public MediaItem? current_item { get {
            var q = queue (mode);
            int i = q.index ();
            return i < 0 ? null : q.tracks[i].item;
        } }
        public Storage.Library library { get; private set; }
        public string status_text { get; private set; default = ""; }
        public bool preparing_switch { get { return loaded && busy && resolution_cancel != null; } }
        public bool can_cancel_opening { get {
            return !closing && (opening || resolution_cancel != null || recovery_timer != 0 ||
                (loaded && !playback_has_restart) || (!loaded && busy && startup_started != 0));
        } }
        private string? activity_override_id;
        private string? activity_override_mode;
        private Provider provider;
        private bool trace_playback = Environment.get_variable ("ANTHOLOGY_PLAYBACK_TIMING") == "1";
        private int64 buffering_started;
        private int64 startup_started;
        private int64 startup_stage;
        private bool startup_ready;
        private bool startup_frame_seen;

        private void begin_startup () {
            startup_started = startup_stage = get_monotonic_time ();
            startup_ready = startup_frame_seen = false;
        }

        private void trace_startup (string stage) {
            if (startup_started == 0) return;
            int64 now = get_monotonic_time ();
            if (trace_playback)
                stderr.printf ("Playback startup: %s %.1f ms (total %.1f ms)\n", stage,
                    (now - startup_stage) / 1000.0, (now - startup_started) / 1000.0);
            startup_stage = now;
        }

        private void trace_buffering () {
            if (!trace_playback) return;
            if (backend.buffering && loaded && buffering_started == 0) {
                buffering_started = get_monotonic_time ();
                stderr.printf ("Playback buffering started (%.1f s ahead)\n", backend.buffered_seconds);
            } else if ((!backend.buffering || !loaded) && buffering_started != 0) {
                stderr.printf ("Playback buffering ended after %.1f ms (%.1f s ahead)\n",
                    (get_monotonic_time () - buffering_started) / 1000.0, backend.buffered_seconds);
                buffering_started = 0;
            }
        }

        private Cancellable cancel = new Cancellable ();
        private Cancellable? resolution_cancel;
        private uint64 selection_generation;
        private uint64 play_request_generation;
        private uint64 pending_play_selection;
        private string? pending_play_key;
        private uint waiting_selections;
        private bool closing;
        private bool saving;
        private bool opening;
        private uint64 load_selection;
        private bool playback_has_restart;
        private PlaybackFailure? pending_failure;
        private bool desired_paused;
        private bool suspended;
        private bool wake_playback;
        private bool wake_retry;
        private bool resolving_retry;
        private double retry_duration;
        private bool awaiting_network;
        private bool stopped_explicitly;
        private bool play_recorded;
        private MediaItem? pending_collection;
        private string? pending_collection_entry;
        private bool pending_end;
        private uint tick;
        private double resume;
        private double last_position;
        private string[] subtitles = {};
        private string chapter_identity = "";
        private Json.Array? chapters;

        internal void publish_chapters (string id, Json.Array available) {
            if (closing || current_item?.id != id || chapter_identity == id) return;
            chapter_identity = id;
            chapters = available;
            changed ();
        }

        public Json.Array? chapters_for (MediaItem item) {
            return chapter_identity == item.id ? chapters : null;
        }

        public PlaybackCoordinator (Storage.Library library, Provider provider, PlaybackBackend backend, SongPreloader? preloader = null,
                                    CommunityService? community = null) {
            this.library = library;
            this.provider = provider;
            this.backend = backend;
            music_cache = new MusicCache ();
            cache_playback = backend.attach_music_stream ((uri) => { return music_cache.open_stream (uri); });
            this.preloader = preloader ?? new SongPreloader (provider);
            this.preloader.prepared.connect (prepare_handoff);
            if (cache_playback) this.preloader.music_cache = music_cache;
            this.community = community ?? new CommunityService (library);
            this.community.changed.connect (() => {
                if (update_sponsors (true)) changed ();
            });
            backend.transport_changed.connect (update_sponsor_timer);
            backend.loaded.connect (() => {
                if (closing || !opening || load_selection != selection_generation || current_item == null) return;
                trace_startup ("file-loaded");
                opening = false;
                loaded = true;
                dismiss_playback_error ();
                apply_subtitle ();
                apply_resume ();
                reset_progress ();
                backend.set_paused (desired_paused || suspended);
                remember_video_height ();
                changed ();
            });
            backend.restarted.connect (() => {
                var item = current_item;
                if (closing || !loaded || load_selection != selection_generation || item == null) return;
                apply_resume ();
                if (playback_has_restart) update_sponsor_timer ();
                if (!playback_has_restart) {
                    playback_has_restart = true;
                    if (mode == "music") consecutive_autoplay_skips = 0;
                    status_text = "";
                    trace_startup ("playback-ready");
                    startup_ready = true;
                    if (!backend.tracks_video_frames || (mode == "music" && item.kind != "video") || startup_frame_seen)
                        startup_started = 0;
                    note_playback_started ();
                    changed ();
                }
            });
            backend.first_video_frame.connect (() => {
                if (closing || !loaded || load_selection != selection_generation || startup_frame_seen) return;
                trace_startup ("first-video-frame");
                startup_frame_seen = true;
                if (startup_ready) startup_started = 0;
            });
            backend.ended.connect (() => {
                if (closing || !loaded || interrupted_end ()) return;
                if (busy || waiting_selections > 0 || (loading_suggestions && ready_music_fallback () == null)) pending_end = true;
                else if (!busy) advance.begin (true);
            });
            backend.failed.connect (() => { handle_failure (backend.failure ()); });
            backend.normalization_failed.connect (normalization_unavailable);
            backend.handoff.connect (() => { if (!interrupted_end ()) accept_handoff (); });
            backend.buffer_changed.connect (() => { apply_resume (); note_playback_started (); changed (); });
            backend.video_dimensions_changed.connect (() => {
                if (!loaded || closing || load_selection != selection_generation) return;
                remember_video_height ();
                changed ();
            });
            changed.connect (() => {
                trace_buffering ();
                watch_buffering ();
                if (busy || closing || suspended) clear_handoff ();
                if (pending_failure != null && !busy) {
                    var failure = (!) pending_failure; pending_failure = null;
                    handle_failure (failure);
                }
                if (pending_end && !busy && waiting_selections == 0 && !closing && loaded &&
                    (!loading_suggestions || ready_music_fallback () != null)) {
                    pending_end = false; advance.begin (true);
                }
                if (!closing) update_sponsors ();
                if (!busy && !closing) { update_preloads (); prepare_handoff (); fill_autoplay.begin (); }
                update_sponsor_timer ();
            });
            backend.subtitle_failed.connect (() => { message (_("This subtitle track is unavailable")); });
            tick = Timeout.add_seconds (10, () => {
                check_progress ();
                if (loaded && !busy && !closing && !saving) checkpoint.begin (false, false, (obj, result) => {
                    try { checkpoint.end (result); } catch (Error e) { diagnostic (e); }
                });
                return Source.CONTINUE;
            });
        }

        private void recover_interruption () {
            bool cached = active_cache_uri != null || (active_preload != null && active_preload.path != "");
            handle_failure (cached ? PlaybackFailure.INVALID_MEDIA : PlaybackFailure.NETWORK);
        }

        private bool interrupted_end () {
            if (!loaded || current_item == null || current_item.live || local_playback ||
                waiting_selections > 0 || load_selection != selection_generation) return false;
            double duration = current_item.duration ?? 0;
            if (duration <= 0) duration = backend.duration;
            double position = playback_position ();
            // Allow for rounded metadata and the last time-pos notification.
            if (duration <= position + 5 || (position == 0 && !backend.uses_native_network && active_cache_uri == null))
                return false;
            if (trace_playback) stderr.printf ("Playback interrupted by early EOF\n");
            recover_interruption ();
            return true;
        }

        private void reset_progress () {
            monitored_position = backend.position;
            progress_time = get_monotonic_time ();
        }

        private void check_progress () {
            if (closing || (!loaded && !opening)) return;
            if (busy || suspended || pending_end || waiting_selections > 0 ||
                load_selection != selection_generation ||
                (loaded && (desired_paused || backend.paused))) {
                reset_progress ();
                return;
            }
            if (loaded && backend.position != monitored_position) {
                // Only sustained progress replenishes the automatic retry budget.
                if (recovery_attempts > 0 && ++progress_ticks >= 3) recovery_attempts = 0;
                reset_progress ();
                return;
            }
            progress_ticks = 0;
            if (get_monotonic_time () - progress_time >= (opening ? 45 : 20) * TimeSpan.SECOND) {
                if (trace_playback) stderr.printf ("Playback stalled during %s\n", opening ? "opening" : "playback");
                recover_interruption ();
            }
        }

        // mpv normally recovers within the stream. If output fails after a
        // hardware frame, reopen this occurrence at most once per lower tier.
        // hwdec-current can already be unavailable when END_FILE arrives.
        private bool lower_decoder () {
            if (!hardware_acceleration || !loaded || mode != "video" ||
                decoder_entry != video.current || decoder_limit == DecoderFallback.SOFTWARE) return false;
            string method = backend.hardware_decoder;
            if (method == "no" || method == "") return false;
            decoder_limit = method.has_suffix ("-copy") || decoder_limit == DecoderFallback.COPY ?
                DecoderFallback.SOFTWARE : DecoderFallback.COPY;
            return true;
        }

        private void handle_failure (PlaybackFailure reason) {
            if (closing || load_selection != selection_generation || (!loaded && !opening)) return;
            if (busy) { pending_failure = reason; return; }
            if (trace_playback) stderr.printf ("Playback failure %s (%.1f s ahead)\n",
                reason.to_string (), backend.buffered_seconds);
            if (loaded) {
                last_position = playback_position ();
                retry_duration = backend.seekable ? backend.duration : 0;
                desired_paused = backend.paused;
            }
            bool bad_local_source = (local_playback || active_cache_uri != null ||
                (active_preload != null && active_preload.path != "")) &&
                (reason == PlaybackFailure.INVALID_MEDIA || reason == PlaybackFailure.UNKNOWN);
            if (bad_local_source && local_fingerprint != null) {
                rejected_downloads[local_fingerprint] = true;
                local_playback = false;
            }
            if (bad_local_source && (active_cache_uri != null || active_preload != null))
                rejected_cache_item = current_item?.id;
            bool selected_download = current_download_job () != null;
            bool decoder_retry = reason == PlaybackFailure.VIDEO_OUTPUT && !suspended &&
                recovery_attempts < 3 && lower_decoder ();
            bool retryable = decoder_retry || (!selected_download && (bad_local_source || reason in new PlaybackFailure[] {
                PlaybackFailure.NETWORK, PlaybackFailure.EXPIRED_STREAM, PlaybackFailure.NORMALIZATION
            }));
            if (!suspended && recovery_attempts > 0 && recovery_attempts < 3 &&
                (reason == PlaybackFailure.NETWORK || reason == PlaybackFailure.EXPIRED_STREAM)) step_down_quality ();
            loaded = opening = false;
            playback_has_restart = false;
            startup_started = 0;
            backend.stop ();
            if (!suspended && retryable && recovery_attempts < 3) {
                schedule_recovery ();
                return;
            }
            if (reason == PlaybackFailure.UNAVAILABLE && skip_unavailable_autoplay ()) return;
            awaiting_network = !selected_download && reason == PlaybackFailure.NETWORK;
            status_text = "";
            if (!suspended) {
                playback_error = selected_download ? download_error_message () : failure_message (reason);
                helper_error = false;
            }
            changed ();
        }

        private bool skip_unavailable_autoplay () {
            var item = current_item;
            if (closing || suspended || mode != "music" || !autoplay_music || !automatic_music_selection || item == null ||
                consecutive_autoplay_skips >= MAX_AUTOPLAY_SKIPS) return false;
            consecutive_autoplay_skips++;
            string[] unavailable = {item.id};
            foreach (string id in unavailable_autoplay)
                if (id != item.id && unavailable.length < SESSION_LIMIT) unavailable += id;
            unavailable_autoplay = unavailable;

            var removed = new GenericSet<string> (str_hash, str_equal);
            QueueTrack[] tracks = {};
            for (int i = 0; i < music.tracks.length; i++) {
                var track = music.tracks[i];
                if (track.autoplay_origin != null && track.item.id == item.id && track.entry.id != music.current && !music.is_past (i))
                    removed.add (track.entry.id);
                else tracks += track;
            }
            apply_music_removals (tracks, removed);
            status_text = "";
            uint64 serial = selection_generation;
            Idle.add (() => {
                if (!closing && !busy && !suspended && autoplay_music && serial == selection_generation)
                    advance.begin (false, false, desired_paused);
                return Source.REMOVE;
            });
            return true;
        }

        private static string failure_message (PlaybackFailure reason) {
            switch (reason) {
                case PlaybackFailure.NETWORK: return _("Playback lost its network connection. Check the connection and try again.");
                case PlaybackFailure.UNAVAILABLE: return _("The media is no longer available. Try another item.");
                case PlaybackFailure.PROXY: return _("The playback proxy could not connect. Check its address and credentials.");
                case PlaybackFailure.CERTIFICATE: return _("The server’s security certificate could not be verified.");
                case PlaybackFailure.AUDIO_OUTPUT: return _("Could not open the audio device. Check the sound output and try again.");
                case PlaybackFailure.VIDEO_OUTPUT: return _("Could not open the video output. Check graphics support and try again.");
                case PlaybackFailure.INVALID_MEDIA: return _("This stream uses an unavailable format or codec. Try another quality or item.");
                case PlaybackFailure.CONFIGURATION: return _("The player could not apply its playback settings. Try reopening the item.");
                default: return _("Playback unavailable. Retry or choose another item.");
            }
        }

        private double playback_position () {
            // Until seeking becomes available, the backend still reports the
            // start of the file rather than the position selected by the user.
            if (resume > 0) return resume;
            double position = backend.position;
            return position.is_finite () && position >= 0 ? position : last_position;
        }

        private void apply_resume () {
            if (!loaded || (resume <= 0 && !pending_resume_seek)) return;
            if (starting_at_position) {
                resume = 0;
                return;
            }
            if (!backend.seekable) return;
            pending_resume_seek = false;
            double target = resume; resume = 0;
            backend.seek (target); seeked (target);
        }

        private void cancel_recovery () {
            if (recovery_timer != 0) { Source.remove (recovery_timer); recovery_timer = 0; }
            cancel_quality_change ();
        }

        private void cancel_quality_change () {
            if (buffering_timer != 0) { Source.remove (buffering_timer); buffering_timer = 0; }
            if (quality_request != null) {
                var token = quality_request;
                quality_request = null;
                token.cancel ();
            }
        }

        private void reset_automatic_quality () {
            automatic_height = automatic_steps = last_video_height = 0;
            lowering_from = -1;
            remote_on_demand_video = false;
        }

        private void remember_video_height () {
            if (remote_on_demand_video && backend.video_pixel_height > 0)
                last_video_height = backend.video_pixel_height;
        }

        private int resolution_height () {
            if (video_height != 0 || !remote_on_demand_video) return video_height;
            if (!backend.network_metered) return automatic_height;
            return automatic_height == 0 ? METERED_VIDEO_HEIGHT : int.min (METERED_VIDEO_HEIGHT, automatic_height);
        }

        private int lower_height () {
            if (closing || suspended || waiting_selections > 0 || load_selection != selection_generation ||
                !remote_on_demand_video || video_height != 0 || automatic_steps >= AUTOMATIC_QUALITY_STEPS) return 0;
            int ceiling = resolution_height ();
            if (last_video_height > 0) ceiling = ceiling == 0 ? last_video_height : int.min (last_video_height, ceiling);
            if (ceiling == 0) return METERED_VIDEO_HEIGHT;
            for (int i = VIDEO_HEIGHTS.length - 1; i > 0; i--)
                if (VIDEO_HEIGHTS[i] < ceiling) return VIDEO_HEIGHTS[i];
            return 0;
        }

        private bool step_down_quality () {
            int height = lower_height ();
            if (height == 0) return false;
            lowering_from = automatic_height;
            if (trace_playback) stderr.printf ("Playback lowering automatic quality to %dp\n", height);
            automatic_height = height;
            automatic_steps++;
            return true;
        }

        private bool quality_stalled () {
            return loaded && !busy && !desired_paused && !backend.paused && backend.buffering && lower_height () > 0;
        }

        private void watch_buffering () {
            if (!quality_stalled ()) {
                cancel_quality_change ();
            } else if (buffering_timer == 0 && quality_request == null) {
                buffering_timer = Timeout.add (AUTOMATIC_BUFFERING_SECONDS * 1000, () => {
                    buffering_timer = 0;
                    if (quality_stalled ()) prepare_lower_quality.begin ();
                    return Source.REMOVE;
                });
            }
        }

        // Keep the current demuxers and buffered packets alive while yt-dlp
        // looks for a lower format. A recovered stream wins the race.
        private async void prepare_lower_quality () {
            int height = lower_height ();
            var item = current_item;
            if (height == 0 || item == null) return;
            var token = new Cancellable ();
            quality_request = token;
            var prepared = new PreparedSelection ();
            try {
                prepared.result = yield request_stream (mode, item, "resolve_video", height, false,
                    recovery_attempts > 0, token);
            } catch (Error e) {
                // The current stream can still recover. Leave a frozen playhead
                // to the normal bounded interruption handler.
                if (!token.is_cancelled () && e is HelperError.UNAVAILABLE)
                    automatic_steps = AUTOMATIC_QUALITY_STEPS;
                return;
            } finally {
                if (quality_request == token) quality_request = null;
            }
            if (token.is_cancelled () || !quality_stalled () || lower_height () != height) return;
            if (step_down_quality ()) yield retry_media (true, null, prepared);
        }

        private void schedule_recovery () {
            if (closing || suspended || recovery_timer != 0 || recovery_attempts >= 3) return;
            uint delay = recovery_attempts == 0 ? 0 : recovery_attempts == 1 ? 1000 : 3000;
            recovery_attempts++;
            status_text = lowering_from >= 0 ? _("Trying a lower video quality…") : _("Playback interrupted. Reconnecting…");
            if (delay == 0 && !busy) { retry.begin (true); return; }
            recovery_timer = Timeout.add (uint.max (10, delay), () => {
                if (busy && !closing && !suspended) return Source.CONTINUE;
                recovery_timer = 0;
                if (!busy && !closing && !suspended) retry.begin (true);
                return Source.REMOVE;
            });
            changed ();
        }

        private void clear_handoff () {
            backend.clear_next (); prepared_entry = null; prepared_song = null;
        }

        private void prepare_handoff () {
            if (busy || closing || waiting_selections > 0 || suspended || !loaded || mode != "music" ||
                current_item == null || current_item.kind != "song" || current_item.live ||
                music_preload == 0 || music.repeat_mode == "one") { clear_handoff (); return; }
            int[] next = music.upcoming (1);
            if (next.length == 0) { clear_handoff (); return; }
            var track = music.tracks[next[0]];
            if (prepared_entry == track.entry.id) return;
            clear_handoff ();
            var song = preloader.lookup (track.item.id);
            if (track.entry.download_job != null || track.item.kind != "song" || song == null || song.path == "") return;
            if (backend.prepare_next (song.path)) { prepared_song = song; prepared_entry = track.entry.id; }
        }

        private void accept_handoff () {
            int target = music.next (true);
            if (closing || mode != "music") { clear_handoff (); return; }
            if (busy || target < 0 || music.tracks[target].entry.id != prepared_entry) {
                clear_handoff (); backend.stop (); opening = false;
                pending_end = true;
                if (!busy) { pending_end = false; advance.begin (true); }
                return;
            }
            var previous = music.tracks[music.index ()];
            bool overridden = activity_override_id == previous.item.id && activity_override_mode == "music";
            double duration = previous.item.duration ?? backend.duration;
            // A prepared song bypasses resolve_media, including its source reset.
            local_playback = false; local_fingerprint = null;
            active_download_artwork = null; download_artwork_entry = null;
            rejected_cache_item = null;
            active_preload = prepared_song; prepared_song = null; prepared_entry = null;
            if (active_cache_uri != null) { music_cache.release_uri (active_cache_uri); active_cache_uri = null; }
            bool previous_started = play_recorded;
            cancel_suggestions ();
            music.select (target); loaded = false;
            var selected = music.tracks[target];
            note_music_selection (selected, true);
            if (!selected.suggested) {
                GenericSet<string> removed;
                var tracks = retained_music_tracks (selected.entry.id, false, out removed);
                apply_music_removals (tracks, removed);
            }
            begin_startup ();
            begin_native_open (true);
            backend.set_media_title (current_item.title);
            resume = last_position = 0; play_recorded = false;
            awaiting_network = false; recovery_attempts = 0;
            activity_override_id = activity_override_mode = null;
            subtitles = {}; subtitle_languages = {}; selected_subtitle = 0;
            subtitle_labels = {_("Subtitles off")};
            captions_changed (subtitle_labels);
            finish_handoff.begin (previous, duration, music.snapshot (), overridden || !previous_started);
        }

        private async void finish_handoff (QueueTrack previous, double duration, Storage.QueueSnapshot snapshot, bool overridden) {
            handoff_writes++;
            try {
                yield library.run_timed ((r) => {
                    if (!overridden) r.activity.save_position (previous.entry.media_id, "music", double.max (0, duration), true, true);
                    r.state.save_queue ("music", snapshot);
                }, null, "playback");
                library.activity_changed (previous.item.id, "music");
            } catch (Error e) { diagnostic (e); }
            finally { handoff_writes--; }
        }

        public PlaybackQueue queue (string section) { return section == "music" ? music : video; }

        private bool starting_at_position;
        private bool pending_resume_seek;
        private void begin_native_open (bool handoff = false) {
            string? entry = queue (mode).current;
            if (entry != decoder_entry) {
                decoder_entry = entry;
                decoder_limit = DecoderFallback.NONE;
            }
            backend.decoder_fallback (decoder_limit);
            pending_resume_seek = false;
            starting_at_position = !handoff && backend.prepare_start (resume);
            load_selection = selection_generation;
            playback_has_restart = false;
            opening = true;
            progress_ticks = 0;
            reset_progress ();
            trace_startup ("native-open-requested");
        }

        private void note_playback_started () {
            if (closing || !loaded || !playback_has_restart || load_selection != selection_generation ||
                desired_paused || backend.paused || backend.buffering || suspended) return;
            remember_session ();
            if (!play_recorded) { play_recorded = true; record_play.begin (); }
        }

        private void remember_session () {
            var item = current_item;
            var q = queue (mode);
            if (!loaded || item == null || backend.paused || suspended ||
                (session_entry == q.current && session_mode == mode)) return;
            session_entry = q.current; session_mode = mode;
            MediaItem[] recent = {item};
            foreach (var previous in mode == "music" ? music_session : video_session)
                if (previous.id != item.id && recent.length < SESSION_LIMIT) recent += previous;
            if (mode == "music") music_session = recent; else video_session = recent;
        }

        private void cancel_suggestions () {
            suggestion_cancel.cancel (); suggestion_cancel = new Cancellable ();
            music_suggestion_key = video_suggestion_key = "";
            music_fallback = null; music_fallback_key = null;
        }

        private uint64 begin_selection () {
            cancel_suggestions ();
            cancel_recovery ();
            // The current backend remains active until a replacement commits.
            // A failed queue write must leave its callbacks and recovery usable.
            selection_generation++;
            if (loaded || opening) load_selection = selection_generation;
            return selection_generation;
        }

        private string[] video_seeds (string anchor) {
            string[] seeds = {anchor};
            foreach (var item in video_session)
                if (!(item.id in seeds) && seeds.length < RecommendationService.AUTOPLAY_SEEDS) seeds += item.id;
            return seeds;
        }

        private string[] session_exclusions (string section, string[] excluded = {}) {
            string[] result = excluded;
            foreach (var item in section == "music" ? music_session : video_session)
                if (!(item.id in result)) result += item.id;
            return result;
        }

        private MediaItem[] avoided_music_recordings () {
            var q = music;
            MediaItem[] avoided = music_session;
            int index = q.index ();
            // The recent session covers actual plays; include the current and
            // nearby queued choices without scanning a potentially huge queue.
            for (int i = int.max (0, index); i < int.min (q.tracks.length, int.max (0, index) + AUTOPLAY_BATCH + 1); i++)
                avoided += q.tracks[i].item;
            return avoided;
        }

        private QueueTrack[] retained_music_tracks (string? origin, bool replay_only, out GenericSet<string> removed) {
            removed = new GenericSet<string> (str_hash, str_equal);
            QueueTrack[] tracks = {};
            for (int i = 0; i < music.tracks.length; i++) {
                var track = music.tracks[i];
                bool discard = replay_only ? track.entry.autoplay_replay : track.autoplay_origin != origin;
                if (track.autoplay_origin != null && discard && track.entry.id != music.current && !music.is_past (i))
                    removed.add (track.entry.id);
                else tracks += track;
            }
            return tracks;
        }

        private void apply_music_removals (QueueTrack[] tracks, GenericSet<string> removed) {
            if (removed.length == 0) return;
            music.tracks = tracks;
            music.forget_removed (removed);
        }

        private void note_music_selection (QueueTrack track, bool automatic) {
            string origin = track.autoplay_origin ?? track.entry.id;
            if (autoplay_failure_origin != origin) {
                autoplay_failure_origin = origin;
                unavailable_autoplay = {};
                consecutive_autoplay_skips = 0;
            }
            automatic_music_selection = automatic && track.autoplay_origin != null;
        }

        public async void prepare_preloading () {
            bool enabled = true; int size = 250;
            try { yield library.run ((r) => {
                enabled = r.state.setting ("music_cache_enabled") == "true";
                size = int.parse (r.state.setting ("music_cache_songs"));
            }); } catch (Error e) { diagnostic (e); }
            try { if (cache_playback) yield music_cache.prepare (enabled, size); } catch (Error e) { diagnostic (e); }
            yield preloader.prepare ();
        }

        public async void configure_music_cache (bool enabled, int size, bool clear = false) throws Error {
            yield library.run ((r) => {
                r.state.set_setting ("music_cache_enabled", enabled ? "true" : "false");
                r.state.set_setting ("music_cache_songs", size.to_string ());
            });
            yield music_cache.configure (enabled, size, clear);
        }

        public async void restore () throws Error {
            yield community.restore ();
            Storage.QueueSnapshot? v = null;
            Storage.QueueSnapshot? m = null;
            QueueTrack[] vt = {};
            QueueTrack[] mt = {};
            yield library.run_timed ((r) => {
                v = r.state.queue ("video");
                m = r.state.queue ("music");
                autoplay_video = r.state.setting ("autoplay_video") == "true";
                autoplay_music = r.state.setting ("autoplay_music") == "true";
                video_height = int.parse (r.state.setting ("playback_height"));
                music_preload = int.parse (r.state.setting ("music_preload"));
                hardware_acceleration = r.state.setting ("hardware_decoding") == "true";
                music_normalization = r.state.setting ("music_normalization") == "true";
                subtitles_enabled = r.state.setting ("subtitle_enabled") == "true";
                subtitle_language = r.state.setting ("subtitle_language");
                remember_playback = r.state.setting ("remember_playback") == "true";
                remember_queue = r.state.setting ("remember_queue") == "true";
                if (remember_playback) {
                    mode = r.state.setting ("last_playback_mode");
                    // Older versions saved the section only after playback began.
                    if (mode == "video" && v.current_entry == null && m.current_entry != null) mode = "music";
                    else if (mode == "music" && m.current_entry == null && v.current_entry != null) mode = "video";
                }
                foreach (var e in v.entries) vt += new QueueTrack (e, LibraryService.load_item (r, r.catalog.get_media (e.media_id), "video"));
                foreach (var e in m.entries) mt += new QueueTrack (e, LibraryService.load_item (r, r.catalog.get_media (e.media_id), "music"));
            }, null, "playback");
            video.tracks = vt; music.tracks = mt;
            video.current = v.current_entry; music.current = m.current_entry;
            video.seconds = v.seconds; music.seconds = m.seconds;
            video.shuffle = v.shuffle; music.shuffle = m.shuffle;
            video.repeat_mode = v.repeat_mode; music.repeat_mode = m.repeat_mode;
            video.context = v.context; video.title = v.title;
            backend.hardware_decoding (hardware_acceleration);
            changed (); // Restoration never starts audio automatically.
        }

        public async void configure_memory (bool playback, bool queues) throws Error {
            var v = video.snapshot (); var m = music.snapshot ();
            var video_tracks = video.tracks; var music_tracks = music.tracks;
            string active_mode = mode;
            yield library.run ((r) => {
                r.state.set_setting ("remember_playback", playback ? "true" : "false");
                r.state.set_setting ("remember_queue", queues ? "true" : "false");
                v.entries = prepare_queue_entries (r, "video", v, video_tracks);
                m.entries = prepare_queue_entries (r, "music", m, music_tracks);
                r.state.save_queue ("video", v, active_mode == "video"); r.state.save_queue ("music", m, active_mode == "music");
            });
            apply_queue_entries (video, v.entries); apply_queue_entries (music, m.entries);
            remember_playback = playback; remember_queue = queues;
        }

        // Let the latest selection replace an extraction in flight, while
        // waiting for accepted queue writes to finish atomically.
        private async bool wait_for_selection (uint64 serial) {
            waiting_selections++;
            try {
                while (busy && !closing && serial == selection_generation) {
                    // Extraction can begin after an earlier checkpoint yields.
                    // Cancel that request too, without cancelling queue writes.
                    if (resolution_cancel != null) resolution_cancel.cancel ();
                    Timeout.add (10, () => { wait_for_selection.callback (); return Source.REMOVE; }); yield;
                }
                return !closing && serial == selection_generation;
            } finally {
                waiting_selections--;
            }
        }

        public async void add (MediaItem item, string section, bool play = false, double? start_seconds = null) {
            if (!play) { yield add_item (item, section, false, start_seconds, false); return; }
            yield add_playing (item, section, start_seconds, null);
        }

        internal async void play_download (MediaItem item, string section, string job) {
            yield add_playing (item, section, null, job);
        }

        private async void add_playing (MediaItem item, string section, double? start_seconds, string? download_job,
                                        bool start_paused = false) {
            // Repeated Play presses share the accepted selection instead of
            // cancelling its extraction and adding duplicate queue entries.
            string key = section + ":" + item.id + ":" + (start_seconds == null ? "" : start_seconds.to_string ()) +
                ":" + (download_job ?? "") + ":" + start_paused.to_string ();
            if (pending_play_key == key && pending_play_selection == selection_generation) return;
            uint64 serial = ++play_request_generation;
            pending_play_key = key;
            try { yield add_item (item, section, true, start_seconds, false, download_job, start_paused); }
            finally { if (serial == play_request_generation) pending_play_key = null; }
        }

        public async void enqueue_next (MediaItem item, string section) {
            yield add_item (item, section, false, null, true);
        }

        private async void add_item (MediaItem item, string section, bool play, double? start_seconds, bool next,
                                     string? download_job = null, bool start_paused = false) {
            if (closing || !item.playable) return;
            if (play && section == "video") {
                uint64 serial = begin_selection ();
                pending_play_selection = serial;
                cancel_video_autoplay ();
                if (busy && !(yield wait_for_selection (serial))) return;
                begin_startup (); busy = true; changed ();
                yield replace_collection ({item}, section, false, null, null, true, start_seconds, false, null, download_job, start_paused);
                return;
            }
            uint64 serial = play ? begin_selection () : selection_generation;
            if (play) pending_play_selection = serial;
            if (busy && (!play || !(yield wait_for_selection (serial)))) return;
            bool continue_queue = section == "video" && autoplay_countdown > 0;
            if (continue_queue) cancel_video_autoplay ();
            busy = true; changed ();
            bool added = false;
            var q = queue (section);
            QueueTrack[] previous = q.tracks;
            string previous_context = q.context;
            string[] previous_plan = q.copy_plan ();
            try {
                Storage.Entry? entry = null;
                yield library.run ((r) => {
                    var media = LibraryService.save_item (r, item, section);
                    entry = r.state.new_queue_entry (media.id);
                    entry.download_job = download_job;
                });
                QueueTrack[] tracks = {};
                bool inserted = false;
                for (int i = 0; i < q.tracks.length; i++) {
                    var track = q.tracks[i];
                    bool upcoming = i > q.index ();
                    // A manual choice takes precedence over generated Up next
                    // items, including a suggested copy of the same song.
                    if (!play && upcoming && track.suggested && track.item.id == item.id) continue;
                    if (!play && !inserted && upcoming && (next || track.suggested)) {
                        tracks += new QueueTrack (entry, item); inserted = true;
                    }
                    tracks += track;
                }
                if (!inserted) tracks += new QueueTrack (entry, item);
                q.tracks = tracks;
                if (section == "video" && q.context == "single") q.context = "queue";
                if ((section == "video" || next) && q.shuffle && q.repeat_mode != "one") {
                    int[] order = q.upcoming (q.tracks.length, true);
                    string[] plan = new string[order.length];
                    int position = 0;
                    if (next) plan[position++] = entry.id;
                    foreach (int index in order) if (q.tracks[index].entry.id != entry.id) plan[position++] = q.tracks[index].entry.id;
                    if (!next) plan[position] = entry.id;
                    q.restore_plan (plan);
                }
                yield persist (section);
                added = true;
                if (play && section == "music") radio_seed = null;
                if (!play) message (_("Added to queue"));
            } catch (Error e) {
                q.tracks = previous; q.context = previous_context; q.restore_plan (previous_plan);
                diagnostic (e); message (_("Could not save the queue"));
            }
            busy = false;
            if (play && added && !closing && serial == selection_generation) {
                pending_play_selection = selection_generation + 1;
                yield select (section, q.tracks.length - 1, false, start_paused, start_seconds);
            } else if (added && continue_queue && !closing) yield advance ();
            else changed ();
        }

        public async void add_collection (MediaItem[] items, string section) {
            if (busy || closing || items.length > Storage.QueueSnapshot.MAX_ENTRIES || !(section in new string[] {"video", "music"})) return;
            bool playable = false;
            foreach (var item in items) if (item.playable) { playable = true; break; }
            if (!playable) return;
            try { yield add_collection_checked (items, section); }
            catch (Error e) { diagnostic (e); message (_("Could not save the queue")); }
        }

        internal async string[] add_collection_checked (MediaItem[] items, string section, string? request_id = null,
                                                        string? fingerprint = null, Cancellable? caller = null,
                                                        owned PrepareQueueBatch? prepare = null) throws Error {
            if (busy || closing) {
                string? receipt = null;
                if (request_id != null) yield library.run ((r) => { receipt = r.mcp.receipt (request_id, fingerprint); }, caller);
                if (receipt != null) return receipt.split (",");
                throw new IOError.BUSY ("The queue is busy.");
            }
            bool continue_queue = section == "video" && autoplay_countdown > 0;
            busy = true; changed ();
            var q = queue (section);
            QueueTrack[] tracks = {};
            string[] ids = {};
            bool added = false;
            try {
                yield library.run ((r) => {
                    var collection = items;
                    if (request_id != null) {
                        string? receipt = r.mcp.receipt (request_id, fingerprint);
                        if (receipt != null) { ids = receipt.split (","); return; }
                        if (q.tracks.length + items.length > Storage.QueueSnapshot.MAX_ENTRIES)
                            throw new Storage.StorageError.INVALID ("The queue is full");
                        if (prepare != null) collection = prepare (r);
                    }
                    var identities = new HashTable<string, string> (str_hash, str_equal);
                    QueueTrack[] additions = {};
                    foreach (var item in collection) {
                        if (!item.playable) continue;
                        string? media_id = identities[item.id];
                        if (media_id == null) {
                            media_id = LibraryService.save_item (r, item, section).id;
                            identities[item.id] = media_id;
                        }
                        var entry = r.state.new_queue_entry (media_id);
                        additions += new QueueTrack (entry, item);
                        ids += entry.id;
                    }
                    bool inserted = false;
                    for (int i = 0; i < q.tracks.length; i++) {
                        var track = q.tracks[i];
                        bool suggested = i > q.index () && track.suggested;
                        if (suggested && identities.contains (track.item.id)) continue;
                        if (suggested && !inserted) {
                            foreach (var addition in additions) tracks += addition;
                            inserted = true;
                        }
                        tracks += track;
                    }
                    if (!inserted) foreach (var addition in additions) tracks += addition;
                    var snapshot = q.snapshot ();
                    if (section == "video" && snapshot.context == "single") snapshot.context = "queue";
                    Storage.Entry[] entries = {};
                    foreach (var track in tracks) entries += track.entry;
                    snapshot.entries = entries;
                    r.state.save_queue (section, snapshot);
                    if (request_id != null) r.mcp.save_receipt (request_id, fingerprint, string.joinv (",", ids));
                    added = true;
                }, caller ?? cancel);
                if (!added) return ids;
                if (continue_queue) cancel_video_autoplay ();
                q.tracks = tracks;
                if (section == "video" && q.context == "single") q.context = "queue";
                if (!closing) message (_("Added to queue"));
            } finally { busy = false; changed (); }
            if (continue_queue && !closing) yield advance ();
            return ids;
        }

        public async void select (string section, int index, bool from_start = false, bool start_paused = false,
                                  double? start_seconds = null) {
            yield select_track (section, index, from_start, start_paused, start_seconds, false);
        }

        private async void select_track (string section, int index, bool from_start, bool start_paused,
                                         double? start_seconds, bool automatic, bool previous = false) {
            var q = queue (section);
            if (closing || index < 0 || index >= q.tracks.length) return;
            string entry = q.tracks[index].entry.id;
            if (busy && !loaded && waiting_selections == 0 && resolution_cancel != null && mode == section && q.current == entry &&
                !from_start && start_seconds == null && desired_paused == start_paused) return;
            uint64 serial = begin_selection ();
            if (busy && !(yield wait_for_selection (serial))) return;
            index = -1;
            for (int i = 0; i < q.tracks.length; i++) if (q.tracks[i].entry.id == entry) { index = i; break; }
            if (index < 0) return;
            cancel_video_autoplay ();
            video_suggestion = null;
            cancel_recovery (); recovery_attempts = 0;
            preloader.suspend (section == "music" ? q.tracks[index].item.id : null);
            begin_startup ();
            busy = true; changed ();
            try {
                var prepared = yield prepare_switch (section, q.tracks[index].item, q.tracks[index].entry.download_job, start_paused);
                if (serial != selection_generation || closing) throw new IOError.CANCELLED ("Selection superseded");
                yield checkpoint (true);
                trace_startup ("previous-position-saved");
                loaded = false;
                opening = false;
                pending_end = false; pending_failure = null;
                reset_automatic_quality ();
                backend.stop ();
                mode = section;
                q.select (index, previous);
                clear_sponsor_action ();
                suppress_until = -1;
                var selected = q.tracks[index];
                if (section == "music") note_music_selection (selected, automatic);
                play_recorded = false;
                awaiting_network = false;
                stopped_explicitly = false;
                rejected_cache_item = null;
                desired_paused = start_paused;
                activity_override_id = activity_override_mode = null;
                resume = 0;
                bool explicit_position = start_seconds != null && start_seconds.is_finite () && start_seconds >= 0;
                double selected_seconds = explicit_position ? start_seconds : 0;
                bool fresh_song = section == "music" && selected.item.kind == "song";
                GenericSet<string>? removed = null;
                var tracks = q.tracks;
                if (section == "music" && !selected.suggested)
                    tracks = retained_music_tracks (selected.entry.id, false, out removed);
                var snapshot = q.snapshot ();
                yield library.run_timed ((r) => {
                    snapshot.entries = prepare_queue_entries (r, section, snapshot, tracks, snapshot.current_entry);
                    // Selecting a song starts a new listen. Restoring the active
                    // queue and timestamped links pass an explicit position.
                    if (!fresh_song && !explicit_position && !from_start) foreach (var saved in snapshot.entries) {
                        if (saved.id != snapshot.current_entry) continue;
                        selected_seconds = r.activity.resume_at (saved.media_id, section);
                        break;
                    }
                    snapshot.seconds = selected_seconds;
                    r.state.save_queue (section, snapshot, true);
                }, null, "playback");
                trace_startup ("library-selection");
                if (removed != null) apply_music_removals (tracks, removed);
                apply_queue_entries (q, snapshot.entries);
                resume = q.seconds = last_position = selected_seconds;
                if (serial != selection_generation) throw new IOError.CANCELLED ("Selection superseded");
                yield resolve (false, prepared);
            } catch (Error e) { report (e); }
            busy = false; changed ();
        }

        // Replace a collection in one transaction. The previous queue and audio
        // remain usable if validation or persistence fails; extraction errors keep
        // the accepted collection selected so Retry can resolve it again.
        public async void play_collection (MediaItem[] items, string section, bool shuffled = false, MediaItem? origin = null) {
            if (closing || !(section in new string[] {"video", "music"}) || items.length > Storage.QueueSnapshot.MAX_ENTRIES) return;
            MediaItem[] playable = {};
            foreach (var item in items) if (item.playable) playable += item;
            if (playable.length == 0) return;
            uint64 serial = begin_selection ();
            cancel_video_autoplay ();
            if (busy && !(yield wait_for_selection (serial))) return;
            begin_startup ();
            busy = true; changed ();
            yield replace_collection (playable, section, shuffled, null, origin);
        }

        // Both collection playback and radio hold busy from preparation through
        // commit, so another queue edit cannot interleave with a provider request.
        private async void replace_collection (MediaItem[] playable, string section, bool shuffled, MediaItem? seed = null, MediaItem? origin = null,
                                               bool single = false, double? start_seconds = null,
                                               bool personal = false, Cancellable? caller = null, string? download_job = null,
                                               bool start_paused = false) {
            cancel_video_autoplay ();
            uint64 serial = selection_generation;
            cancel_recovery (); recovery_attempts = 0;
            bool committed = false;
            var current = queue (section);
            var replacement = new PlaybackQueue ();
            replacement.context = single ? "single" : "playlist";
            replacement.title = origin == null ? "" : origin.title;
            replacement.shuffle = shuffled;
            replacement.repeat_mode = single || seed != null ? "off" : current.repeat_mode;
            int selected = shuffled ? Random.int_range (0, playable.length) : 0;
            try {
                var prepared = yield prepare_switch (section, playable[selected], download_job, start_paused);
                if (serial != selection_generation || closing) { startup_started = 0; return; }
                yield checkpoint (true);
                trace_startup ("previous-position-saved");
                yield library.run_timed ((r) => {
                    QueueTrack[] tracks = {};
                    var identities = new HashTable<string, string> (str_hash, str_equal);
                    foreach (var item in playable) {
                        string? media_id = identities[item.id];
                        if (media_id == null) {
                            media_id = LibraryService.save_item (r, item, section).id;
                            identities[item.id] = media_id;
                        }
                        var track = new QueueTrack (r.state.new_queue_entry (media_id), item);
                        track.entry.download_job = download_job;
                        track.suggested = seed != null && tracks.length > 0;
                        tracks += track;
                    }
                    replacement.tracks = tracks;
                    replacement.select (selected);
                    if (single) replacement.seconds = start_seconds != null && start_seconds.is_finite () && start_seconds >= 0 ? start_seconds :
                        r.activity.resume_at (tracks[selected].entry.media_id, section);
                    r.state.save_queue (section, replacement.snapshot (), true);
                }, caller ?? cancel, "playback");
                trace_startup ("library-selection");
                committed = true;
                // No queue edit can interleave while busy. Stop the old backend
                // before exposing the newly selected track to its callbacks.
                loaded = false;
                opening = false;
                pending_failure = null;
                pending_end = false;
                reset_automatic_quality ();
                backend.stop ();
                current.tracks = replacement.tracks;
                current.current = replacement.current;
                current.context = replacement.context; current.title = replacement.title;
                current.shuffle = shuffled;
                current.repeat_mode = replacement.repeat_mode;
                current.reset_shuffle ();
                current.select (selected);
                if (section == "music") note_music_selection (current.tracks[selected], false);
                current.seconds = replacement.seconds;
                video_suggestion = null;
                mode = section;
                pending_collection = origin;
                pending_collection_entry = current.current;
                if (section == "music") { radio_seed = seed; personalized_radio = personal; }
                play_recorded = false;
                desired_paused = start_paused;
                awaiting_network = false;
                stopped_explicitly = false;
                rejected_cache_item = null;
                activity_override_id = activity_override_mode = null;
                resume = last_position = replacement.seconds;
                if (!closing && serial == selection_generation) yield resolve (false, prepared);
                else startup_started = 0;
            } catch (Error e) {
                if (committed) report (e);
                else if (!closing) { startup_started = 0; diagnostic (e); message (_("Could not save the queue")); }
            } finally {
                busy = false; changed ();
            }
        }

        public async void start_radio (MediaItem seed) {
            if (busy || closing || seed.kind != "song" || seed.live || !seed.playable) return;
            cancel_suggestions ();
            busy = true; status_text = _("Finding songs for radio…"); changed ();
            try {
                var suggestions = yield radio_candidates (seed, {seed.id});
                cancel.set_error_if_cancelled ();
                if (suggestions.length == 0) {
                    message (_("No radio songs found. Start radio from another song."));
                    return;
                }
                MediaItem[] items = {seed};
                foreach (var item in suggestions) items += item;
                begin_startup ();
                yield replace_collection (items, "music", false, seed);
            } catch (Error e) {
                if (!closing && !(e is IOError.CANCELLED)) {
                    diagnostic (e);
                    message ((e is HelperError.NETWORK) ? _("Check the connection and try starting radio again") :
                        _("Could not start radio"));
                }
            } finally {
                busy = false;
                if (!opening && (!loaded || playback_has_restart)) status_text = "";
                changed ();
            }
        }

        public void stop_radio () {
            if (busy || closing || radio_seed == null) return;
            cancel_suggestions ();
            radio_seed = null; personalized_radio = false; changed ();
        }

        internal async bool start_personalized_radio (MediaItem seed, Cancellable caller) throws Error {
            if (busy || closing || seed.kind != "song" || seed.live || !seed.playable) return false;
            caller.set_error_if_cancelled ();
            uint64 selection = begin_selection ();
            begin_startup ();
            busy = true; changed ();
            yield replace_collection ({seed}, "music", false, seed, null, false, null, true, caller);
            if (closing || selection != selection_generation || radio_seed != seed || (!loaded && !opening)) return false;
            fill_personalized_radio.begin (seed, selection);
            return true;
        }

        private async void fill_personalized_radio (MediaItem seed, uint64 selection) {
            loading_suggestions = true;
            bool committing = false;
            try {
                var items = yield radio_candidates (seed, {seed.id});
                if (items.length == 0 || closing || busy || selection != selection_generation || mode != "music" || radio_seed != seed)
                    return;
                busy = true; committing = true;
                yield append_music_suggestions (items);
            } catch (Error e) { if (!closing && !(e is IOError.CANCELLED)) diagnostic (e); }
            finally {
                loading_suggestions = false;
                if (committing) busy = false;
                changed ();
            }
        }

        private async MediaItem[] radio_candidates (MediaItem seed, string[] excluded, bool continuing = false) throws Error {
            string[] blocked = session_exclusions ("music", excluded);
            MediaItem[] avoided = continuing ? avoided_music_recordings () : music_session;
            avoided += seed;
            if (personalized_radio) {
                var cards = yield RecommendationService.personalized_related (library, provider, seed.id, blocked,
                    AUTOPLAY_BATCH, false, suggestion_cancel, !continuing);
                MediaItem[] items = {};
                foreach (var card in cards) if (!duplicate_recording (card.item, avoided) && !duplicate_recording (card.item, items))
                    items += card.item;
                return items;
            }
            if (recommendations != null) {
                string anchor = continuing && current_item != null ? current_item.id : seed.id;
                var feed = yield recommendations.autoplay ("music", {anchor}, blocked, suggestion_cancel, avoided);
                MediaItem[] items = {};
                foreach (var card in feed.cards) { if (items.length == AUTOPLAY_BATCH) break; items += card.item; }
                return items;
            }
            var response = yield provider.request ("music", "related", seed.id, cancel);
            cancel.set_error_if_cancelled ();
            ResultValidator.validate (response, "related");
            var seen = new HashTable<string, bool> (str_hash, str_equal);
            foreach (string id in blocked) seen[id] = true;
            MediaItem[] candidates = {};
            foreach (var node in response.get_array_member ("items").get_elements ()) {
                var item = new MediaItem.from_json (node.get_object ());
                if (item.kind != "song" || item.live || !item.playable || seen.contains (item.id) ||
                    duplicate_recording (item, avoided) || duplicate_recording (item, candidates)) continue;
                seen[item.id] = true; candidates += item;
            }
            MediaItem[] accepted = {};
            yield library.run ((r) => {
                foreach (var item in candidates) {
                    var media = LibraryService.save_item (r, item, "music");
                    if (r.activity.is_dismissed (media.id, "music")) continue;
                    bool hidden = false;
                    foreach (var creator in r.catalog.creators_for_media (media.id))
                        if (creator.kind == "artist" && r.activity.is_hidden (creator.id, "music")) hidden = true;
                    if (!hidden) accepted += item;
                }
            }, cancel);
            return accepted;
        }

        private string suggestion_key (PlaybackQueue q) {
            var key = new StringBuilder ((q.current ?? "") + q.shuffle.to_string () + q.repeat_mode);
            foreach (var track in q.tracks) key.append (track.entry.id);
            return key.str;
        }

        private MediaItem? ready_music_fallback () {
            return mode == "music" && autoplay_music && radio_seed == null && music_fallback != null &&
                music_fallback_key == suggestion_key (music) ? music_fallback : null;
        }

        private async MediaItem? video_autoplay_candidate (string seed) throws Error {
            string[] excluded = {};
            foreach (var track in video.tracks) excluded += track.item.id;
            excluded = session_exclusions ("video", excluded);
            var token = suggestion_cancel;
            yield library.run ((r) => {
                foreach (var recent in r.activity.history ("video", 100))
                    excluded += r.catalog.get_media (recent.media_id).service_id;
            }, token);
            var feed = yield recommendations.autoplay ("video", video_seeds (seed), excluded, token);
            foreach (var card in feed.cards) if (card.item.playable) return card.item;
            return null;
        }

        private async HomeFeed? music_related (MediaItem seed, Cancellable token) throws Error {
            try { return yield recommendations.autoplay ("music", {seed.id}, {seed.id}, token, {seed}); }
            catch (Error e) {
                token.set_error_if_cancelled ();
                if (!closing) diagnostic (e);
                return null;
            }
        }

        private async MediaItem[] music_autoplay_candidates (bool allow_replay, out bool replaying) throws Error {
            replaying = false;
            var q = music;
            var current = q.tracks[q.index ()];
            var tracks = q.tracks;
            var unavailable = unavailable_autoplay;
            var token = suggestion_cancel;
            string origin = current.autoplay_origin ?? current.entry.id;
            int origin_index = q.entry_index (origin);
            var anchor = origin_index >= 0 ? tracks[origin_index].item : null;
            var excluded = new GenericSet<string> (str_hash, str_equal);
            foreach (var track in tracks) excluded.add (track.item.id);
            foreach (var item in music_session) excluded.add (item.id);
            var avoided = avoided_music_recordings ();
            yield library.run ((r) => {
                foreach (var history in r.activity.history ("music", 100))
                    excluded.add (r.catalog.get_media (history.media_id).service_id);
            }, token);

            var feed = yield music_related (current.item, token);
            if (anchor != null && (origin != autoplay_anchor_entry || anchor.id == current.item.id)) {
                var original = anchor.id == current.item.id ? feed : yield music_related (anchor, token);
                if (original != null) { autoplay_anchor_entry = origin; autoplay_anchor_cards = original.cards; }
            }
            HomeCard[] related = feed == null ? new HomeCard[0] : feed.cards;
            HomeCard[] anchored = origin == autoplay_anchor_entry ? autoplay_anchor_cards : new HomeCard[0];
            var anchor_ids = new GenericSet<string> (str_hash, str_equal);
            foreach (var card in anchored) anchor_ids.add (card.item.id);
            MediaItem[] fresh = {};
            // Keep the provider's ordering within each group. Direct links to
            // both the original and current song rank ahead of newer branches.
            foreach (bool connected in new bool[] {true, false}) foreach (var card in related) {
                var item = card.item;
                if (anchor_ids.contains (item.id) != connected || excluded.contains (item.id) || item.id in unavailable ||
                    duplicate_recording (item, avoided) || duplicate_recording (item, fresh)) continue;
                fresh += item;
                if (fresh.length == AUTOPLAY_BATCH) return fresh;
            }
            if (fresh.length == 0 && anchored.length > 0) yield library.run ((r) => {
                foreach (var card in anchored) {
                    var item = card.item;
                    if (excluded.contains (item.id) || item.id in unavailable || duplicate_recording (item, avoided) ||
                        !autoplay_replay_allowed (r, item)) continue;
                    fresh += item;
                    if (fresh.length == AUTOPLAY_BATCH) break;
                }
            }, token);
            if (fresh.length > 0 || !allow_replay) return fresh;

            var fallback = yield choose_music_replay (current, tracks, related, anchored, token);
            replaying = fallback != null;
            return fallback == null ? new MediaItem[0] : new MediaItem[] {fallback};
        }

        private async MediaItem? choose_music_replay (QueueTrack current, QueueTrack[] tracks, HomeCard[] related,
                                                     HomeCard[] anchored, Cancellable token) throws Error {
            // Recycle this song's related results and previously generated songs
            // descended from the same selection. The current song is the last resort.
            string origin = current.autoplay_origin ?? current.entry.id;
            var recent = music_session;
            var unavailable = unavailable_autoplay;
            var replay = new Queue<MediaItem> ();
            var seen = new GenericSet<string> (str_hash, str_equal);
            seen.add (current.item.id);
            foreach (var card in related) if (seen.add (card.item.id)) replay.push_tail (card.item);
            foreach (var card in anchored) if (seen.add (card.item.id)) replay.push_tail (card.item);
            foreach (var track in tracks) {
                var item = track.item;
                if ((track.entry.id == origin || track.autoplay_origin == origin) && item.playable && !item.live &&
                    !RecommendationService.same_recording (item, current.item) && seen.add (item.id)) replay.push_tail (item);
            }
            var ages = new HashTable<string, int> (str_hash, str_equal);
            for (int i = 0; i < recent.length; i++) ages[recent[i].id] = recent.length - i;
            replay.sort ((a, b) => ages[a.id] - ages[b.id]);
            replay.push_tail (current.item);
            MediaItem? fallback = null;
            yield library.run ((r) => {
                foreach (var item in replay.head) {
                    if (!(item.id in unavailable) && autoplay_replay_allowed (r, item)) { fallback = item; break; }
                }
            }, token);
            return fallback;
        }

        private static bool autoplay_replay_allowed (Storage.Repositories r, MediaItem item) throws Error {
            if (!item.playable || item.live) return false;
            var media = r.catalog.find_media (item.id);
            return media != null && !RecommendationService.feedback_blocks (r, media, "music");
        }

        private static bool duplicate_recording (MediaItem item, MediaItem[] avoided) {
            foreach (var previous in avoided) if (RecommendationService.same_recording (item, previous)) return true;
            return false;
        }

        // The caller owns busy only during the short storage commit. Failed
        // writes leave the existing queue intact, including its occurrence IDs.
        private async int append_music_suggestions (MediaItem[] items, bool autoplay = false, bool replaying = false) throws Error {
            if (items.length == 0) return -1;
            var q = music;
            QueueTrack[] tracks = q.tracks;
            string? origin = null;
            var removed = new GenericSet<string> (str_hash, str_equal);
            if (autoplay) {
                var current = tracks[q.index ()];
                origin = current.autoplay_origin ?? current.entry.id;
                var past = new Queue<string> ();
                for (int i = 0; i < tracks.length; i++)
                    if (tracks[i].autoplay_origin != null && q.is_past (i)) past.push_tail (tracks[i].entry.id);
                int trim = int.max ((int) past.length - SESSION_LIMIT, tracks.length + items.length - Storage.QueueSnapshot.MAX_ENTRIES);
                while (trim-- > 0 && !past.is_empty ()) removed.add (past.pop_head ());
                if (removed.length > 0) {
                    tracks = {};
                    foreach (var track in q.tracks) if (!removed.contains (track.entry.id)) tracks += track;
                }
            }
            int first = tracks.length;
            var seen = new HashTable<string, bool> (str_hash, str_equal);
            MediaItem[] avoided = {};
            if (!autoplay) {
                foreach (var track in tracks) seen[track.item.id] = true;
                foreach (var previous in music_session) seen[previous.id] = true;
                avoided = avoided_music_recordings ();
            }
            yield library.run ((r) => {
                foreach (var item in items) {
                    if (tracks.length >= Storage.QueueSnapshot.MAX_ENTRIES) break;
                    if (!item.playable || (!autoplay && (seen.contains (item.id) || duplicate_recording (item, avoided)))) continue;
                    if (personalized_radio && RecommendationService.music_taste (r, item, false).blocked) continue;
                    Storage.Media? media = autoplay ? r.catalog.find_media (item.id) : null;
                    if (media == null) media = LibraryService.save_item (r, item, "music");
                    if (autoplay && RecommendationService.feedback_blocks (r, media, "music")) continue;
                    if (!autoplay) { seen[item.id] = true; avoided += item; }
                    var entry = r.state.new_queue_entry (media.id);
                    entry.autoplay_origin = origin;
                    entry.autoplay_replay = replaying;
                    var track = new QueueTrack (entry, item);
                    track.suggested = true; tracks += track;
                }
                if (tracks.length == first) return;
                var snapshot = q.snapshot ();
                Storage.Entry[] entries = {};
                foreach (var track in tracks) entries += track.entry;
                snapshot.entries = entries;
                r.state.save_queue ("music", snapshot);
            }, cancel);
            if (tracks.length == first) return -1;
            q.tracks = tracks;
            q.forget_removed (removed);
            return first;
        }

        private async void fill_autoplay () {
            if (mode == "video") { yield fill_video_suggestion (); return; }
            if (busy || closing || suspended || loading_suggestions || !loaded || recommendations == null ||
                !autoplay_music || radio_seed != null) return;
            var q = music;
            if (q.repeat_mode != "off" || q.tracks.length >= Storage.QueueSnapshot.MAX_ENTRIES || current_item == null) return;
            int[] upcoming = q.upcoming (3);
            if (upcoming.length > 2) return;
            // Give the last manually queued song a chance to seed autoplay.
            foreach (int index in upcoming) if (!q.tracks[index].suggested) return;
            string key = suggestion_key (q);
            if (key == music_suggestion_key) return;
            music_suggestion_key = key;
            var token = suggestion_cancel;
            loading_suggestions = true;
            bool committing = false;
            try {
                if (upcoming.length == 0) {
                    var current = q.tracks[q.index ()];
                    string origin = current.autoplay_origin ?? current.entry.id;
                    HomeCard[] anchored = origin == autoplay_anchor_entry ? autoplay_anchor_cards : new HomeCard[0];
                    var fallback = yield choose_music_replay (current, q.tracks, {}, anchored, token);
                    if (closing || busy || !loaded || mode != "music" || token.is_cancelled () || suggestion_key (q) != key ||
                        q.repeat_mode != "off" || !autoplay_music || radio_seed != null) return;
                    if (fallback != null) {
                        music_fallback = fallback; music_fallback_key = key;
                        changed ();
                        token.set_error_if_cancelled ();
                    }
                }
                bool replaying;
                var items = yield music_autoplay_candidates (upcoming.length == 0, out replaying);
                if (closing || busy || !loaded || mode != "music" || token.is_cancelled () || suggestion_key (q) != key ||
                    q.repeat_mode != "off" || !autoplay_music || radio_seed != null) return;
                if (items.length > 0) {
                    busy = true; committing = true;
                    yield append_music_suggestions (items, true, replaying);
                    // An incomplete batch can leave room in the queue without
                    // changing the seed. Retry when playback or the queue changes.
                    if (!token.is_cancelled ()) music_suggestion_key = suggestion_key (q);
                }
            } catch (Error e) { if (!closing) diagnostic (e); }
            finally {
                if (music_fallback_key == key) { music_fallback_key = null; music_fallback = null; }
                loading_suggestions = false;
                if (committing) busy = false;
                changed ();
            }
        }

        // Video recommendations are a preview, never persistent queue entries.
        private async void fill_video_suggestion () {
            if (busy || closing || suspended || loading_suggestions || !loaded || recommendations == null || current_item == null) return;
            string key = suggestion_key (video);
            if (key == video_suggestion_key) return;
            video_suggestion_key = key;
            video_suggestion = null;
            if (video.repeat_mode != "off" || video.upcoming (1).length > 0) return;
            loading_suggestions = true;
            try {
                var item = yield video_autoplay_candidate (current_item.id);
                if (!closing && mode == "video" && suggestion_key (video) == key && item != null)
                    video_suggestion = item;
            } catch (Error e) { if (!closing) diagnostic (e); }
            finally { loading_suggestions = false; changed (); }
        }

        public void cancel_video_autoplay () {
            if (autoplay_timer != 0) { Source.remove (autoplay_timer); autoplay_timer = 0; }
            bool pending = autoplay_countdown > 0;
            autoplay_countdown = 0;
            if (pending) changed ();
        }

        private void begin_video_autoplay () {
            cancel_video_autoplay ();
            autoplay_countdown = 5;
            autoplay_timer = Timeout.add (1000, () => {
                if (closing || suspended || mode != "video" || !autoplay_video || video_suggestion == null) {
                    autoplay_timer = 0; autoplay_countdown = 0; changed (); return Source.REMOVE;
                }
                autoplay_countdown--;
                if (autoplay_countdown == 0) {
                    autoplay_timer = 0; play_video_next.begin (); return Source.REMOVE;
                }
                changed (); return Source.CONTINUE;
            });
            changed ();
        }

        public async void play_video_next (bool paused = false) {
            if (closing || busy || mode != "video" || video_suggestion == null) return;
            var item = video_suggestion;
            cancel_video_autoplay ();
            yield add_playing (item, "video", 0, null, paused);
        }

        private static string operation_for (string section, MediaItem item) {
            return item.live ? "resolve_live" : section == "music" && item.kind == "song" ? "resolve_music" : "resolve_video";
        }

        private async Json.Object request_stream (string section, MediaItem item, string operation, int height,
                                                  bool direct_audio, bool combined, Cancellable token) throws Error {
            var options = new Json.Object ();
            options.set_int_member ("height", height);
            if (combined) options.set_boolean_member ("prefer_combined", true);
            if (direct_audio || (cache_playback && operation == "resolve_music" && music_cache.available &&
                music_cache.enabled && music_cache.limit_songs > 0)) options.set_boolean_member ("direct_audio", true);
            var result = yield provider.request_page (section, operation, item.id, options, token);
            trace_startup ("helper-resolution");
            return result;
        }

        // Keep the outgoing track and its callbacks current until extraction finishes.
        // Checkpoint afterwards so returning resumes where the listener left off.
        private async PreparedSelection? prepare_switch (string section, MediaItem item, string? job, bool paused) {
            if (!loaded || mode == section || paused || backend.paused || suspended || job != null) return null;
            var token = new Cancellable ();
            pending_item = item; pending_mode = section;
            resolution_cancel = token;
            ulong handler = cancel.connect (() => { token.cancel (); });
            var prepared = new PreparedSelection ();
            status_text = _("Opening media…");
            changed ();
            try {
                string operation = operation_for (section, item);
                if (!item.live) {
                    // Leave local verification and any fallback to the normal open path.
                    bool saved = false;
                    yield library.run ((r) => {
                        var media = r.catalog.find_media (item.id);
                        bool audio = operation == "resolve_music";
                        if (media == null) return;
                        saved = r.downloads.suitable_file (media.id, audio ? "audio" : "video", audio ? 0 : video_height) != null;
                        if (!saved && section == "music" && !audio)
                            saved = r.downloads.suitable_file (media.id, "audio") != null;
                    }, token);
                    if (saved) return null;
                }
                if (operation == "resolve_music") {
                    if (preloader.lookup (item.id) != null) return null;
                    if (cache_playback) {
                        string? uri = yield music_cache.local_uri (item.id);
                        if (uri != null) { music_cache.release_uri (uri); return null; }
                    }
                }
                token.set_error_if_cancelled ();
                int height = operation == "resolve_video" && video_height == 0 && backend.network_metered ?
                    METERED_VIDEO_HEIGHT : video_height;
                prepared.result = yield request_stream (section, item, operation, height, false, false, token);
            } catch (Error e) {
                // Commit the selection before reporting failures so Retry targets the new item.
                prepared.failure = e;
            } finally {
                if (handler != 0) cancel.disconnect (handler);
                resolution_cancel = null;
                pending_item = null; pending_mode = null;
                status_text = "";
            }
            return prepared;
        }

        private async void resolve (bool direct_audio = false, PreparedSelection? prepared = null) throws Error {
            cancel.set_error_if_cancelled ();
            var token = new Cancellable ();
            resolution_cancel = token;
            ulong handler = cancel.connect (() => { token.cancel (); });
            try { yield resolve_media (direct_audio, token, prepared); }
            finally {
                if (handler != 0) cancel.disconnect (handler);
                if (resolution_cancel == token) resolution_cancel = null;
            }
        }

        private string? current_download_job () {
            var q = queue (mode);
            int index = q.index ();
            return index >= 0 ? q.tracks[index].entry.download_job : null;
        }

        private async void resolve_media (bool direct_audio, Cancellable cancel, PreparedSelection? prepared) throws Error {
            preloader.suspend (mode == "music" ? current_item.id : null);
            status_text = _("Opening media…");
            active_download_artwork = null; download_artwork_entry = null;
            changed ();
            selected_subtitle = 0;
            subtitle_languages = {};
            subtitle_labels = {_("Subtitles off")};
            captions_changed (subtitle_labels);
            subtitles = {};
            local_playback = false; local_fingerprint = null;
            remote_on_demand_video = false;
            var item = current_item;
            apply_music_normalization ();
            string operation = operation_for (mode, item);
            active_preload = mode == "music" && operation == "resolve_music" ? preloader.lookup (item.id) : null;
            if (active_cache_uri != null) { music_cache.release_uri (active_cache_uri); active_cache_uri = null; }
            // Saved downloads are available to every backend, including videos.
            // Candidate reads are short; fingerprint verification runs off the DB worker.
            string? job = current_download_job ();
            if (job != null || !item.live) {
                string variant = (job != null ? mode == "music" : operation == "resolve_music") ? "audio" : "video";
                while (true) {
                    var file = job != null ? yield DownloadManager.selected_download (library, job, item.id, variant, cancel) :
                        yield DownloadManager.local_download (library, item.id, variant, variant == "audio" ? 0 : video_height,
                            cancel, rejected_downloads);
                    trace_startup ("local-file-check");
                    cancel.set_error_if_cancelled ();
                    // Music playlists default to audio-only downloads, including
                    // video entries. Prefer a saved video, then its saved audio.
                    if (file == null && job == null && mode == "music" && variant == "video") {
                        variant = "audio";
                        continue;
                    }
                    if (file == null || file.fingerprint == null) break;
                    yield backend.prepare_network (null, cancel);
                    cancel.set_error_if_cancelled ();
                    try {
                        local_playback = true; local_fingerprint = file.fingerprint;
                        begin_native_open ();
                        active_download_artwork = new DownloadArtwork (file.id, file.path, file.fingerprint, file.variant);
                        download_artwork_entry = queue (mode).current;
                        changed ();
                        backend.set_media_title (item.title);
                        backend.load_local (file.path, desired_paused || suspended);
                        return;
                    } catch (Error e) {
                        if (e is IOError.CANCELLED || job != null) throw e;
                        rejected_downloads[file.fingerprint] = true;
                        local_playback = false; local_fingerprint = null; opening = false; backend.stop ();
                        active_download_artwork = null; download_artwork_entry = null;
                    }
                }
            }
            if (cache_playback && operation == "resolve_music" && rejected_cache_item != item.id) {
                active_cache_uri = yield music_cache.local_uri (item.id);
                trace_startup ("music-cache-check");
                cancel.set_error_if_cancelled ();
                if (active_cache_uri != null) {
                    if (item.creators.length == 0) {
                        MediaItem enriched = item;
                        try {
                            yield library.run ((r) => { enriched = LibraryService.restore_cached_artists (r, item); }, cancel);
                            cancel.set_error_if_cancelled ();
                            if (enriched != item) {
                                item.creators = enriched.creators;
                                item.byline = enriched.byline;
                                queue (mode).invalidate_display ();
                            }
                        } catch (IOError.CANCELLED e) { throw e; }
                        catch (Error e) { diagnostic (e); }
                    }
                    yield backend.prepare_network (null, cancel);
                    cancel.set_error_if_cancelled ();
                    begin_native_open ();
                    backend.set_media_title (item.title);
                    backend.load_cached (active_cache_uri, desired_paused || suspended); return;
                }
            }
            if (active_preload == null && operation == "resolve_music") {
                active_preload = yield preloader.take (item.id, cancel);
                trace_startup ("music-preload-check");
            }
            remote_on_demand_video = operation == "resolve_video";
            Json.Object result;
            if (active_preload != null) result = active_preload.resolution;
            else if (prepared != null && prepared.failure != null) throw prepared.failure.copy ();
            else if (prepared != null && prepared.result != null) result = prepared.result;
            else result = yield request_stream (mode, item, operation, resolution_height (), direct_audio,
                operation == "resolve_video" && recovery_attempts > 0, cancel);
            cancel.set_error_if_cancelled ();
            if (result.has_member ("is_live") && result.get_boolean_member ("is_live")) remote_on_demand_video = false;
            if (result.has_member ("id") && result.get_string_member ("id") != item.id)
                throw new HelperError.PROTOCOL ("Resolved media identity does not match the requested item");
            if (operation == "resolve_video" && result.has_member ("chapters")) {
                chapter_identity = item.id;
                chapters = result.get_array_member ("chapters");
            }
            if (result.has_member ("item")) {
                var metadata = new MediaItem.from_json (result.get_object_member ("item"));
                if (metadata.id != item.id || !metadata.playable)
                    throw new HelperError.PROTOCOL ("Invalid resolved display metadata");
                item.description = metadata.description ?? item.description;
                // YouTube's video title can differ from the Music catalogue
                // title. Only replace missing titles and pasted-link labels.
                if (operation != "resolve_music" || item.title.strip () == "" || item.title == item.id ||
                    item.title == _("YouTube Music track")) item.title = metadata.title;
                // Browse credits can include artists or multiple collaborating
                // channels. Extraction's single uploader must not replace them.
                bool known_artists = (operation == "resolve_music" && (item.byline != "" || item.creators.length > 0)) ||
                    item.creators.length > 1;
                if (!known_artists) {
                    if (metadata.byline != "") item.byline = metadata.byline;
                    if (metadata.creators.length > 0) item.creators = metadata.creators;
                } else if (item.byline == "") foreach (var creator in item.creators)
                    item.byline += (item.byline == "" ? "" : ", ") + creator.title;
                item.artwork_uri = metadata.artwork_uri ?? item.artwork_uri;
                item.duration = metadata.duration ?? item.duration;
                item.live = metadata.live;
                item.kind = metadata.kind;
                item.view_count_text = metadata.view_count_text ?? item.view_count_text;
                item.like_count_text = metadata.like_count_text;
                item.published_text = metadata.published_text ?? item.published_text;
                if (item.live) { resume = 0; queue (mode).seconds = 0; }
                queue (mode).invalidate_display ();
                // Only detached normalized display fields reach storage. The
                // accompanying expiring stream/caption URLs remain in memory.
                var metadata_queue = queue (mode).snapshot ();
                yield library.run_timed ((r) => {
                    LibraryService.save_item (r, item, mode);
                    if (item.live) r.state.save_queue (mode, metadata_queue);
                }, cancel, "playback");
                trace_startup ("library-metadata");
                cancel.set_error_if_cancelled ();
            }
            string[] labels = {_("Subtitles off")};
            var languages = new HashTable<string, bool> (str_hash, str_equal);
            // Prefer supplied captions to automatic captions for the same language.
            // If the preferred language is unavailable, keep captions off for this
            // item while retaining the preference for the next suitable item.
            foreach (bool automatic in new bool[] {false, true}) {
                foreach (var node in result.get_array_member ("subtitles").get_elements ()) {
                    var sub = node.get_object ();
                    string lang = sub.get_string_member ("language");
                    string key = lang.ascii_down ().replace ("_", "-");
                    if (sub.get_boolean_member ("automatic") != automatic ||
                        !(sub.get_string_member ("format") in new string[] {"vtt", "srt", "ass", "ttml"}) || languages.contains (key)) continue;
                    languages[key] = true;
                    subtitles += sub.get_string_member ("url");
                    subtitle_languages += lang;
                    labels += lang + (automatic ? _(" (automatic)") : "");
                }
            }
            selected_subtitle = preferred_subtitle ();
            subtitle_labels = labels;
            captions_changed (labels);
            if (cache_playback && !direct_audio && operation == "resolve_music" && active_preload == null && rejected_cache_item != item.id)
                active_cache_uri = yield music_cache.stream_uri (item, result);
            cancel.set_error_if_cancelled ();
            bool local_source = active_cache_uri != null || (active_preload != null && active_preload.path != "");
            yield backend.prepare_network (local_source ? null : result, cancel);
            cancel.set_error_if_cancelled ();
            apply_music_normalization ();
            begin_native_open ();
            backend.set_media_title (item.title);
            if (active_cache_uri != null) backend.load_cached (active_cache_uri, desired_paused || suspended);
            else if (active_preload != null && active_preload.path.has_prefix ("anthology://")) backend.load_cached (active_preload.path, desired_paused || suspended);
            else if (active_preload != null && active_preload.path != "") backend.load_preloaded (result, active_preload.path, desired_paused || suspended);
            else backend.load (result, desired_paused || suspended);
        }

        public async void retry (bool automatic = false, bool? paused = null) {
            yield retry_media (automatic, paused, null);
        }

        private async void retry_media (bool automatic, bool? paused, PreparedSelection? prepared) {
            if (busy || closing || current_item == null) return;
            uint64 serial = selection_generation;
            cancel_video_autoplay ();
            preloader.suspend ();
            preloader.forget (current_item.id);
            if (prepared == null) provider.invalidate_resolution (operation_for (mode, current_item), current_item.id);
            begin_startup ();
            cancel_recovery ();
            if (!automatic) {
                recovery_attempts = 0; rejected_cache_item = null;
                reset_automatic_quality ();
            }
            int previous_height = lowering_from;
            lowering_from = -1;
            busy = true;
            desired_paused = paused ?? (loaded ? backend.paused : desired_paused);
            if (loaded) last_position = playback_position ();
            resume = last_position;
            awaiting_network = false;
            loaded = false;
            opening = false;
            pending_end = false; pending_failure = null;
            backend.stop ();
            queue (mode).seconds = resume;
            resolving_retry = automatic;
            changed ();
            try {
                yield persist (mode);
                if (serial != selection_generation) throw new IOError.CANCELLED ("Selection superseded");
                trace_startup ("library-retry");
                try { yield resolve (automatic && mode == "music", prepared); }
                catch (HelperError.UNAVAILABLE e) {
                    // A strict ceiling may exclude every format offered for
                    // this clip. Restore the previous cap once for this item.
                    if (previous_height < 0 || serial != selection_generation || closing) throw e;
                    automatic_height = previous_height;
                    automatic_steps = AUTOMATIC_QUALITY_STEPS;
                    yield resolve (automatic && mode == "music");
                }
            }
            catch (Error e) { report (e); }
            resolving_retry = false;
            busy = false; changed ();
        }

        public async void advance (bool natural = false, bool previous = false, bool? pause_target = null) {
            if (busy || closing) return;
            bool start_paused = pause_target ?? (!natural && loaded && backend.paused);
            uint64 serial = selection_generation;
            while (loading_suggestions && !closing && serial == selection_generation && !previous && queue (mode).repeat_mode == "off" &&
                queue (mode).upcoming (1).length == 0 && (!natural || ready_music_fallback () == null)) {
                Timeout.add (10, () => { advance.callback (); return Source.REMOVE; }); yield;
            }
            if (busy || closing || serial != selection_generation) return;
            var q = queue (mode);
            int previous_target = previous ? q.previous () : -1;
            if (previous && (q.tracks.length == 0 || (q.shuffle && previous_target < 0))) return;
            busy = true; changed ();
            if (natural) {
                try { yield checkpoint (true, true); }
                catch (Error e) { diagnostic (e); }
                // A completed occurrence starts at zero even if the queue stops here.
                q.seconds = 0;
                loaded = false;
            }
            int target = previous ? int.max (0, previous_target) : q.next (natural);
            bool radio = mode == "music" && radio_seed != null;
            bool radio_failed = false;
            if (target < 0 && !previous && radio && q.tracks.length < Storage.QueueSnapshot.MAX_ENTRIES) {
                status_text = _("Finding more songs for radio…"); changed ();
                string[] excluded = {};
                foreach (var track in q.tracks) excluded += track.item.id;
                try {
                    var items = yield radio_candidates (radio_seed, excluded, true);
                    target = yield append_music_suggestions (items);
                } catch (Error e) { if (!closing) { diagnostic (e); radio_failed = true; } }
                status_text = "";
                if (closing || serial != selection_generation) { busy = false; changed (); return; }
            }
            if (target < 0 && !previous && mode == "video" && autoplay_video && recommendations != null) {
                if (natural) backend.stop ();
                if (video_suggestion == null) {
                    status_text = _("Finding suggestions…"); loading_suggestions = true;
                    busy = false; changed ();
                    MediaItem? item = null;
                    string key = suggestion_key (q);
                    try { if (current_item != null) item = yield video_autoplay_candidate (current_item.id); }
                    catch (Error e) { if (!closing) diagnostic (e); }
                    finally { loading_suggestions = false; }
                    while (busy && !closing && serial == selection_generation) {
                        Timeout.add (10, () => { advance.callback (); return Source.REMOVE; }); yield;
                    }
                    if (closing || serial != selection_generation) { changed (); return; }
                    busy = true;
                    if (suggestion_key (q) == key && item != null) video_suggestion = item;
                    target = q.next (natural);
                }
                if (target < 0 && autoplay_video && video_suggestion != null) {
                    status_text = ""; busy = false;
                    if (natural) begin_video_autoplay ();
                    else yield play_video_next (start_paused);
                    return;
                }
            }
            bool from_start = natural;
            if (target < 0 && !previous && mode == "music" && !radio && autoplay_music && recommendations != null) {
                // Explicit occurrences and repeat modes always take precedence.
                // Let a new song selection supersede a slow recommendation fetch.
                if (natural) backend.stop ();
                status_text = _("Finding suggestions…");
                MediaItem[] items = {};
                bool replaying = false;
                var fallback = natural && loading_suggestions ? ready_music_fallback () : null;
                if (fallback != null) {
                    cancel_suggestions ();
                    items = {fallback}; replaying = true;
                } else {
                    loading_suggestions = true;
                    busy = false; changed ();
                    try {
                        if (current_item != null) items = yield music_autoplay_candidates (true, out replaying);
                    } catch (Error e) { if (!closing) diagnostic (e); }
                    finally { loading_suggestions = false; }
                    while (busy && !closing && serial == selection_generation) {
                        Timeout.add (10, () => { advance.callback (); return Source.REMOVE; }); yield;
                    }
                    if (closing || serial != selection_generation) { changed (); return; }
                    busy = true;
                }
                target = q.next (natural);
                if (target < 0 && autoplay_music && radio_seed == null) {
                    try {
                        target = yield append_music_suggestions (items, true, replaying);
                        if (target >= 0) from_start = true;
                        // A full manual queue can replay the current occurrence
                        // without evicting a song that the user chose to keep.
                        var item = current_item;
                        if (target < 0 && q.tracks.length >= Storage.QueueSnapshot.MAX_ENTRIES && item != null && !(item.id in unavailable_autoplay)) {
                            bool eligible = false;
                            yield library.run ((r) => { eligible = autoplay_replay_allowed (r, item); }, cancel);
                            if (eligible) { target = q.index (); from_start = true; }
                        }
                    }
                    catch (Error e) { if (!closing) diagnostic (e); }
                }
            }
            if (target < 0) {
                if (!natural) {
                    try { yield checkpoint (true); } catch (Error e) { diagnostic (e); }
                }
                loaded = false; backend.stop ();
                try { yield persist (mode); } catch (Error e) { diagnostic (e); }
                busy = false;
                status_text = "";
                message (radio ? (radio_failed ? _("Could not load more songs. Choose Next to retry.") :
                    _("No more radio songs found. Choose Next to try again.")) : _("Queue finished"));
                changed (); return;
            }
            busy = false;
            if (serial == selection_generation)
                yield select_track (mode, target, from_start || q.tracks[target].autoplay_origin != null, start_paused, null, !previous, previous);
            else changed ();
        }

        public async void edit_entry (string section, string entry, int direction, bool remove = false, bool upcoming = false) {
            int index = queue (section).entry_index (entry);
            if (index >= 0) yield edit (section, index, direction, remove, upcoming);
        }

        public async void play_entry_next (string section, string entry) {
            if (closing || busy) return;
            var q = queue (section);
            int index = q.entry_index (entry);
            if (index < 0) return;
            int[] order = q.upcoming (q.tracks.length, true);
            if (index in order) {
                yield reorder_entry (section, entry, q.tracks[order[0]].entry.id);
                return;
            }
            // Keep the original occurrence in playback history when replaying it.
            var track = q.tracks[index];
            yield add_item (track.item, section, false, null, true, track.entry.download_job);
        }

        public async void reorder_entry (string section, string entry, string before) {
            if (closing || busy || entry == before) return;
            var q = queue (section);
            int[] order = q.upcoming (q.tracks.length, true);
            int source = -1, target = before == "" ? order.length : -1;
            for (int i = 0; i < order.length; i++) {
                if (q.tracks[order[i]].entry.id == entry) source = i;
                if (q.tracks[order[i]].entry.id == before) target = i;
            }
            if (source < 0 || target < 0) return;
            if (source < target) target--;
            if (source == target) return;
            busy = true; changed ();
            var previous = q.tracks.copy ();
            var plan = q.copy_plan ();
            try {
                q.move_upcoming_to (order, source, target);
                yield persist (section);
            } catch (Error e) {
                q.tracks = previous; q.restore_plan (plan);
                diagnostic (e); message (_("Could not save the queue"));
            }
            busy = false; changed ();
        }

        public async void edit (string section, int index, int direction, bool remove = false, bool upcoming = false) {
            var q = queue (section);
            if (closing || busy || index < 0 || index >= q.tracks.length) return;
            if (section == "video") cancel_video_autoplay ();
            int target = index + direction;
            if (!remove && !upcoming && (target < 0 || target >= q.tracks.length)) return;
            bool removing_current = remove && q.current == q.tracks[index].entry.id;
            bool removing_active = removing_current && section == mode;
            uint64 serial = selection_generation;
            busy = true; changed ();
            QueueTrack[] previous_tracks = q.tracks.copy ();
            string[] previous_plan = q.copy_plan ();
            string? previous_current = q.current;
            double previous_seconds = q.seconds;
            try {
                if (removing_active) {
                    yield checkpoint (true);
                    previous_seconds = q.seconds;
                    if (serial == selection_generation) begin_selection ();
                    recovery_attempts = 0;
                    resume = last_position = 0;
                    stop_backend ();
                    dismiss_playback_error ();
                }
                if (remove) {
                    QueueTrack[] kept = {};
                    for (int i = 0; i < q.tracks.length; i++) if (i != index) kept += q.tracks[i];
                    q.tracks = kept;
                    if (removing_current) { q.current = null; q.seconds = 0; }
                } else if (upcoming) {
                    if (!q.move_upcoming (q.tracks[index].entry.id, direction)) { busy = false; changed (); return; }
                } else {
                    q.swap_tracks (index, target);
                }
                yield persist (section);
            } catch (Error e) {
                q.tracks = previous_tracks; q.current = previous_current; q.seconds = previous_seconds;
                q.restore_plan (previous_plan);
                diagnostic (e); message (_("Could not save the queue"));
            }
            busy = false; changed ();
        }

        public async void options (string section, bool shuffle, string repeat_mode) {
            if (busy || closing) return;
            if (section == "video") cancel_video_autoplay ();
            busy = true; changed ();
            var q = queue (section);
            bool previous_shuffle = q.shuffle;
            string previous_repeat = q.repeat_mode;
            q.shuffle = shuffle; q.repeat_mode = repeat_mode;
            try {
                yield persist (section);
                q.reset_shuffle (false);
            } catch (Error e) {
                q.shuffle = previous_shuffle; q.repeat_mode = previous_repeat;
                diagnostic (e); message (_("Could not save the queue"));
            }
            busy = false; changed ();
        }

        public async void set_autoplay (string section, bool enabled) {
            if (busy || closing) return;
            if (section == mode) cancel_suggestions ();
            busy = true; changed ();
            try {
                GenericSet<string>? removed = null;
                var tracks = music.tracks;
                if (section == "music" && !enabled) tracks = retained_music_tracks (null, true, out removed);
                Storage.QueueSnapshot? snapshot = removed != null && removed.length > 0 ? music.snapshot () : null;
                yield library.run ((r) => {
                    r.state.set_setting ("autoplay_" + section, enabled ? "true" : "false");
                    if (snapshot != null) {
                        snapshot.entries = prepare_queue_entries (r, "music", snapshot, tracks);
                        r.state.save_queue ("music", snapshot);
                    }
                }, cancel);
                if (snapshot != null) {
                    apply_music_removals (tracks, removed);
                    apply_queue_entries (music, snapshot.entries);
                }
                if (section == "music") autoplay_music = enabled; else autoplay_video = enabled;
                if (section == "video" && !enabled) cancel_video_autoplay ();
                if (section == "music") music_suggestion_key = ""; else video_suggestion_key = "";
            } catch (Error e) { diagnostic (e); message (_("Could not save autoplay preference")); }
            busy = false; changed ();
        }

        public async void configure_video_quality (int height) {
            if (busy || closing || height == video_height || !(height in VIDEO_HEIGHTS)) return;
            uint64 serial = selection_generation;
            busy = true; changed ();
            try {
                yield library.run ((r) => { r.state.set_setting ("playback_height", height.to_string ()); }, cancel);
                video_height = height; busy = false;
                if (serial == selection_generation && current_item != null &&
                    (mode == "video" || current_item.kind == "video") && (loaded || opening)) yield retry ();
                changed ();
            } catch (Error e) { busy = false; diagnostic (e); message (_("Could not save playback quality")); changed (); }
        }

        public async void configure_music_preload (int count) throws Error {
            yield library.run ((r) => { r.state.set_setting ("music_preload", count.to_string ()); }, cancel);
            music_preload = count;
            update_preloads ();
            prepare_handoff ();
        }

        public async void configure_hardware (bool enabled) throws Error {
            yield library.run ((r) => { r.state.set_setting ("hardware_decoding", enabled ? "true" : "false"); }, cancel);
            hardware_acceleration = enabled; backend.hardware_decoding (enabled);
            // Disabling hardware already forces software in the backend.
            // Keep the pending tier so transport commands still target this
            // retry and re-enabling cannot repeat a failed decoder.
            if (!enabled && !decoder_recovering) {
                decoder_limit = DecoderFallback.NONE;
                backend.decoder_fallback (decoder_limit);
            }
            changed ();
        }

        public async void configure_music_normalization (bool enabled) throws Error {
            if (closing) throw new Storage.StorageError.CLOSED ("Playback is closing");
            uint64 serial = ++normalization_generation;
            normalization_writes++;
            try {
                yield library.run ((r) => { r.state.set_setting ("music_normalization", enabled ? "true" : "false"); }, cancel);
                if (closing || serial != normalization_generation) return;
                music_normalization = enabled;
                if (enabled) normalization_notice = false;
                apply_music_normalization ();
                changed ();
            } finally { normalization_writes--; }
        }

        private void apply_music_normalization () {
            var item = current_item;
            bool enabled = music_normalization && mode == "music" && item != null && item.kind == "song" && !item.live;
            if (!backend.set_normalization (enabled) && enabled) normalization_unavailable ();
        }

        private void normalization_unavailable () {
            if (!music_normalization) return;
            music_normalization = false; normalization_generation++;
            backend.set_normalization (false);
            if (!normalization_notice) {
                normalization_notice = true;
                message (_("Volume normalization is unavailable and has been turned off"));
            }
            save_disabled_normalization.begin ();
            changed ();
        }

        private async void save_disabled_normalization () {
            normalization_writes++;
            try { yield library.run ((r) => { r.state.set_setting ("music_normalization", "false"); }); }
            catch (Error e) { diagnostic (e); }
            finally { normalization_writes--; }
        }

        private void update_preloads () {
            MediaItem[] items = {};
            if ((loaded || mode == "video") && !suspended && music_preload > 0) {
                foreach (int index in music.upcoming (music_preload)) {
                    var track = music.tracks[index];
                    var item = track.item;
                    if (track.entry.download_job == null && item.kind == "song" && !item.live && item.playable) items += item;
                }
                var fallback = ready_music_fallback ();
                if (items.length == 0 && fallback != null && fallback.kind == "song") items += fallback;
            }
            preloader.update (items, mode == "music");
        }

        private bool update_sponsors (bool preferences = false) {
            if (!community.sponsorblock && sponsor_identity == "") return false;
            // Keep metadata across quality changes on the same occurrence.
            var item = current_item;
            string identity = community.sponsorblock && mode == "video" && item != null && !item.live &&
                (loaded || ((busy || opening || recovering) && video.current == sponsor_entry)) ? item.id : "";
            string? entry = identity == "" ? null : video.current;
            bool same = identity == sponsor_identity && sponsor_entry == entry;
            if (same && !preferences) {
                if (loaded && raw_segments.length > 0 && sponsor_duration != backend.duration) filter_segments ();
                return false;
            }
            string options = string.joinv (",", community.skip_categories) + ":" + community.highlights.to_string ();
            string manual = string.joinv (",", community.manual_categories);
            if (same && options == sponsor_options) {
                if (manual == manual_options) return false;
                manual_options = manual;
                clear_sponsor_action ();
                filter_segments ();
                return true;
            }
            sponsor_identity = identity; sponsor_options = options; sponsor_entry = entry; manual_options = manual;
            sponsor_cancel.cancel (); sponsor_cancel = new Cancellable ();
            raw_segments = {}; sponsor_segments = {}; automatic_segments = {}; manual_segments = {};
            sponsor_revision++;
            clear_sponsor_action ();
            suppress_until = highlight_position = -1;
            if (identity != "") load_sponsors.begin (identity, sponsor_cancel);
            return true;
        }

        private bool sponsor_media_current () {
            return !closing && !suspended && loaded && playback_has_restart && (!busy || preparing_switch) &&
                mode == "video" && sponsor_identity != "" && current_item?.id == sponsor_identity &&
                video.current == sponsor_entry && community.sponsorblock && backend.seekable;
        }

        private void clear_sponsor_action () {
            if (manual_target < 0 && undo_position < 0) return;
            manual_target = undo_position = -1;
            sponsor_action (++sponsor_action_id, null, false);
        }

        public void activate_sponsor_action (uint64 serial) {
            if (serial != sponsor_action_id || !sponsor_media_current ()) return;
            double target = undo_position;
            if (manual_target >= 0) {
                target = CommunityService.skip_target (manual_segments, backend.position, backend.duration);
                if (target <= backend.position || target != manual_target) return;
            }
            clear_sponsor_action ();
            if (target >= 0) seek_loaded (target);
        }

        public void jump_highlight () {
            if (!sponsor_media_current () || highlight_position < 0) return;
            double next = double.MAX;
            double position = backend.position;
            foreach (var segment in sponsor_segments)
                if (segment.action == "poi" && segment.start > position + 0.25) next = double.min (next, segment.start);
            seek (next == double.MAX ? highlight_position : next);
        }

        // Wake at the next boundary. A seek, speed change or buffering event
        // invalidates that prediction. Recheck mpv's clock before acting.
        private void update_sponsor_timer () {
            if (sponsor_tick != 0) { Source.remove (sponsor_tick); sponsor_tick = 0; }
            if (sponsor_segments.length == 0 || !sponsor_media_current () ||
                desired_paused || backend.paused || backend.buffering) return;
            double position = backend.position;
            if (!position.is_finite ()) return;
            double boundary = double.MAX;
            foreach (var segment in automatic_segments)
                if (segment.end > position && segment.end > suppress_until) boundary = double.min (boundary, segment.start);
            if (manual_target >= 0) boundary = double.min (boundary, manual_target);
            else foreach (var segment in manual_segments)
                if (segment.end > position) boundary = double.min (boundary, segment.start);
            if (boundary == double.MAX) return;
            double delay = (boundary - position) * 1000 / backend.playback_rate.clamp (0.25, 2);
            sponsor_tick = Timeout.add ((uint) delay.clamp (40, 86400000), check_sponsor);
        }

        private bool check_sponsor () {
            sponsor_tick = 0;
            if (!sponsor_media_current () || desired_paused || backend.paused || backend.buffering) return Source.REMOVE;
            double position = backend.position;
            double target = CommunityService.skip_target (automatic_segments, position, backend.duration);
            if (target > position && target > suppress_until) {
                clear_sponsor_action ();
                // A failed or imprecise seek must never issue the same skip again.
                suppress_until = target;
                undo_position = position;
                foreach (var segment in automatic_segments) {
                    if (segment.start <= position && position < segment.end) {
                        sponsor_action (++sponsor_action_id, segment.category, true);
                        break;
                    }
                }
                seek_loaded (target);
            } else {
                target = CommunityService.skip_target (manual_segments, position, backend.duration);
                if (manual_target >= 0 && target != manual_target) clear_sponsor_action ();
                if (target > position && manual_target < 0) {
                    clear_sponsor_action ();
                    manual_target = target;
                    foreach (var segment in manual_segments) {
                        if (segment.start <= position && position < segment.end) {
                            sponsor_action (++sponsor_action_id, segment.category, false);
                            break;
                        }
                    }
                }
                update_sponsor_timer ();
            }
            return Source.REMOVE;
        }

        private async void load_sponsors (string id, Cancellable token) {
            try {
                var segments = yield community.sponsors (id, token);
                if (closing || token.is_cancelled () || sponsor_identity != id) return;
                raw_segments = segments;
                filter_segments ();
                changed ();
            } catch (Error ignored) {}
        }

        private void filter_segments () {
            sponsor_duration = backend.duration;
            automatic_segments = {}; manual_segments = {};
            SponsorSegment[] valid = {};
            double first = -1;
            foreach (var segment in raw_segments) {
                if (sponsor_duration <= 0 || segment.end > sponsor_duration || segment.start >= sponsor_duration ||
                    (segment.duration > 0 && (segment.duration - sponsor_duration).abs () > 2)) continue;
                valid += segment;
                if (segment.action == "poi") {
                    if (first < 0 || segment.start < first) first = segment.start;
                } else if (segment.category in community.manual_categories) manual_segments += segment;
                else automatic_segments += segment;
            }
            highlight_position = first;
            sponsor_segments = valid;
            sponsor_revision++;
        }

        private uint preferred_subtitle () {
            if (!subtitles_enabled || subtitle_language == "") return 0;
            string language = subtitle_language.ascii_down ().replace ("_", "-");
            for (uint i = 0; i < subtitle_languages.length; i++)
                if (subtitle_languages[i].ascii_down ().replace ("_", "-") == language) return i + 1;
            // Regional variants may use the base language when an exact match
            // is absent; never silently switch to a different language.
            string primary = language.split ("-")[0];
            for (uint i = 0; i < subtitle_languages.length; i++)
                if (subtitle_languages[i].ascii_down ().replace ("_", "-") == primary) return i + 1;
            return 0;
        }

        private void apply_subtitle () {
            selected_subtitle = preferred_subtitle ();
            if (loaded) backend.subtitle (selected_subtitle == 0 ? null : subtitles[selected_subtitle - 1]);
        }

        public void subtitle (uint index) {
            if (closing || index > subtitles.length) return;
            selected_subtitle = index;
            subtitles_enabled = index > 0;
            if (index > 0) subtitle_language = subtitle_languages[index - 1];
            if (loaded) backend.subtitle (index == 0 ? null : subtitles[index - 1]);
            save_subtitle_preference.begin (subtitles_enabled, subtitle_language);
            changed ();
        }

        private async void save_subtitle_preference (bool enabled, string language) {
            subtitle_writes++;
            try { yield library.run ((r) => {
                r.state.set_setting ("subtitle_enabled", enabled ? "true" : "false");
                r.state.set_setting ("subtitle_language", language);
            }); } catch (Error e) { diagnostic (e); }
            finally { subtitle_writes--; }
        }

        public void dismiss_playback_error () {
            playback_error = ""; helper_error = false;
        }

        public void show_helper_diagnostics () { helper_diagnostics_requested (); }

        // A stopped mpv instance no longer reflects transport intent. Only
        // redirect commands while retrying the same occurrence.
        private bool retrying_current () {
            return !closing && !suspended && !loaded && !preparing_switch &&
                recovery_attempts > 0 && load_selection == selection_generation &&
                current_item != null && (recovery_timer != 0 || resolving_retry || opening);
        }

        public bool decoder_recovering { get {
            return decoder_limit != DecoderFallback.NONE && retrying_current () && decoder_entry == video.current;
        } }
        public bool transport_paused { get { return loaded ? backend.paused : !decoder_recovering || desired_paused; } }
        public double transport_duration { get { return loaded ? backend.duration : decoder_recovering ? retry_duration : 0; } }
        public double transport_position { get { return loaded ? backend.position : decoder_recovering ? last_position : 0; } }
        public bool can_seek { get { return !closing && (loaded ? !busy && backend.seekable : decoder_recovering && retry_duration > 0 && !current_item.live); } }

        public void pause () { set_paused (!(retrying_current () ? desired_paused : backend.paused)); }
        public void set_paused (bool value) {
            if (retrying_current ()) {
                desired_paused = value;
                changed ();
                return;
            }
            if (closing || suspended || !loaded) return;
            if (busy) {
                if (!value || !preparing_switch) return;
                // An explicit pause must also prevent the pending item from starting.
                begin_selection ();
                resolution_cancel.cancel ();
            }
            reset_progress ();
            desired_paused = value; backend.set_paused (value); note_playback_started (); changed ();
            if (value) checkpoint.begin (true, false, (obj, result) => {
                try { checkpoint.end (result); } catch (Error e) { diagnostic (e); }
            });
        }
        public void seek (double seconds) {
            if (!can_seek || !seconds.is_finite ()) return;
            clear_sponsor_action ();
            // An explicit seek into a skipped range means the viewer wants to watch it.
            double end = CommunityService.skip_target (automatic_segments, seconds, transport_duration);
            suppress_until = end > seconds ? end : -1;
            if (decoder_recovering) {
                double target = seconds.clamp (0, retry_duration);
                // A file-specific start offset may already be in flight.
                pending_resume_seek = opening;
                starting_at_position = false;
                resume = last_position = queue (mode).seconds = target;
                changed ();
                return;
            }
            seek_loaded (seconds);
        }

        // SponsorBlock may seek the outgoing item during resolution, after
        // validating both its media ID and queue occurrence. User seeks stay gated.
        private void seek_loaded (double seconds) {
            double target = double.max (0, seconds);
            if (backend.duration > 0) target = double.min (target, backend.duration);
            resume = 0; pending_resume_seek = false;
            cancel_quality_change ();
            backend.seek (target); seeked (target);
            reset_progress ();
            watch_buffering ();
            update_sponsor_timer ();
        }

        public async void play_pause () {
            if (decoder_recovering) { pause (); return; }
            if (closing || (busy && !preparing_switch) || suspended) return;
            if (loaded) { pause (); return; }
            yield play_queue (mode);
        }

        internal async void play_queue (string section) {
            if (closing || busy || suspended) return;
            var q = queue (section);
            if (q.tracks.length == 0) return;
            if (section == mode && opening) {
                // FILE_LOADED applies the requested transport state.
                desired_paused = false;
                return;
            }
            if (section == mode && !loaded && !stopped_explicitly &&
                (recovery_timer != 0 || playback_error != "")) {
                // Play during backoff should use the interruption position,
                // not the older queue checkpoint or a cached failed URL.
                yield retry (recovery_timer != 0, false);
                return;
            }
            int selected = q.index ();
            bool from_start = section == mode && stopped_explicitly;
            double? saved = selected >= 0 && !from_start ? (double?) q.seconds : null;
            yield select (section, int.max (0, selected), from_start, false, saved);
        }

        public async void stop () {
            if (closing) return;
            cancel_video_autoplay ();
            uint64 serial = begin_selection ();
            cancel_recovery (); recovery_attempts = 0;
            if (busy && !(yield wait_for_selection (serial))) return;
            busy = true; changed ();
            try { yield checkpoint (true); } catch (Error e) { diagnostic (e); }
            dismiss_playback_error ();
            stopped_explicitly = true;
            stop_backend ();
            busy = false; changed ();
        }

        private void stop_backend () {
            loaded = false; opening = false; awaiting_network = false; wake_playback = wake_retry = false;
            pending_end = false; pending_failure = null;
            playback_has_restart = false;
            startup_started = 0; status_text = "";
            backend.stop ();
            active_preload = null;
            if (active_cache_uri != null) { music_cache.release_uri (active_cache_uri); active_cache_uri = null; }
        }

        // Desktop Next/Previous keep paused and stopped transport states.
        public async void skip (bool previous) {
            if (busy || closing || suspended) return;
            cancel_video_autoplay ();
            bool was_loaded = loaded;
            bool was_paused = !loaded || backend.paused;
            if (!was_loaded) {
                cancel_recovery (); recovery_attempts = 0;
                reset_automatic_quality ();
                stopped_explicitly = true;
                stop_backend ();
                var q = queue (mode);
                int target = previous ? q.previous () : q.next ();
                if (target < 0 || target >= q.tracks.length) { changed (); return; }
                busy = true;
                q.select (target, previous);
                resume = last_position = 0;
                dismiss_playback_error ();
                try { yield persist (mode); } catch (Error e) { diagnostic (e); }
                busy = false; changed ();
                return;
            }
            yield advance (false, previous, was_paused);
        }

        public void network_changed (bool available) {
            if (available) { music_suggestion_key = video_suggestion_key = ""; fill_autoplay.begin (); }
            if (available && awaiting_network && !closing && !suspended && !busy) {
                cancel_recovery (); recovery_attempts = 0;
                retry.begin ();
            }
        }

        public async void prepare_for_sleep (bool sleeping) {
            if (closing || sleeping == suspended) return;
            suspended = sleeping;
            update_sponsor_timer ();
            if (sleeping) {
                cancel_video_autoplay ();
                wake_retry = recovery_timer != 0;
                wake_playback = wake_retry || (loaded && !backend.paused) || ((busy || opening) && !desired_paused);
                cancel_recovery (); clear_handoff ();
                desired_paused = loaded ? backend.paused : desired_paused;
                if (loaded) backend.set_paused (true);
                try { yield checkpoint (true); } catch (Error e) { diagnostic (e); }
            } else if (wake_playback) {
                uint64 serial = selection_generation;
                bool resume_retry = wake_retry;
                wake_playback = wake_retry = false;
                while (busy && !closing) {
                    Timeout.add (10, () => { prepare_for_sleep.callback (); return Source.REMOVE; }); yield;
                }
                if (!closing && !suspended && serial == selection_generation && current_item != null) {
                    // Re-resolve expired URLs after wake, preserving the last position.
                    yield retry (resume_retry, resume_retry && desired_paused);
                }
            }
            changed ();
        }

        // A queue can outlive its catalog rows when restart memory and history
        // are disabled. Cache cleanup must not make a later checkpoint or Play
        // action fail. Rebuild only metadata needed by the requested write.
        private static Storage.Entry prepare_queue_entry (Storage.Repositories r, string section, QueueTrack track) throws Error {
            var media = r.catalog.find_media (track.item.id);
            if (media != null && media.id == track.entry.media_id) return track.entry;
            media = LibraryService.save_item (r, track.item, section);
            var entry = new Storage.Entry (media.id, track.entry.upstream_id, track.entry.unavailable, track.entry.title);
            entry.id = track.entry.id; entry.ordinal = track.entry.ordinal;
            entry.autoplay_origin = track.entry.autoplay_origin;
            entry.autoplay_replay = track.entry.autoplay_replay;
            entry.download_job = track.entry.download_job;
            entry.created_at = track.entry.created_at; entry.modified_at = track.entry.modified_at;
            entry.revision = track.entry.revision;
            return entry;
        }

        private static Storage.Entry[] prepare_queue_entries (Storage.Repositories r, string section,
                Storage.QueueSnapshot snapshot, QueueTrack[] tracks, string? selected = null) throws Error {
            bool remember = r.state.setting ("remember_playback") == "true";
            bool queues = r.state.setting ("remember_queue") == "true";
            Storage.Entry[] entries = {};
            foreach (var track in tracks)
                entries += queues || (remember && track.entry.id == snapshot.current_entry) || track.entry.id == selected ?
                    prepare_queue_entry (r, section, track) : track.entry;
            return entries;
        }

        private static void apply_queue_entries (PlaybackQueue queue, Storage.Entry[] entries) {
            var prepared = new HashTable<string, Storage.Entry> (str_hash, str_equal);
            foreach (var entry in entries) prepared[entry.id] = entry;
            foreach (var track in queue.tracks) {
                var entry = prepared[track.entry.id];
                if (entry != null && entry.media_id != track.entry.media_id) track.entry = entry;
            }
        }

        private async void persist (string section) throws Error {
            var q = queue (section); var tracks = q.tracks; var saved = q.snapshot ();
            yield library.run_timed ((r) => {
                saved.entries = prepare_queue_entries (r, section, saved, tracks);
                r.state.save_queue (section, saved);
            }, null, "playback");
            apply_queue_entries (q, saved.entries);
        }

        private async void record_play () {
            var q = queue (mode);
            int index = q.index ();
            if (index < 0 || (activity_override_id == q.tracks[index].item.id && activity_override_mode == mode)) return;
            string id = q.tracks[index].entry.media_id;
            string service_id = q.tracks[index].item.id;
            string section = mode;
            var origin = pending_collection_entry == q.current ? pending_collection : null;
            pending_collection = null; pending_collection_entry = null;
            try {
                bool recorded = false;
                yield library.run_timed ((r) => {
                    recorded = r.activity.record_play (id, section);
                    if (recorded && origin != null && origin.kind in new string[] {"album", "playlist"})
                        r.activity.record_collection (origin.id, origin.kind, origin.title, section, origin.byline,
                            MediaItem.valid_artwork_uri (origin.artwork_uri) ? origin.artwork_uri : null, origin.local_playlist);
                }, null, "playback");
                library.activity_changed (service_id, section);
                if (recorded) library.history_changed ();
            }
            catch (Error e) { diagnostic (e); }
        }

        public async void checkpoint (bool flush = false, bool completed = false) throws Error {
            while (saving) {
                Timeout.add (10, () => { checkpoint.callback (); return Source.REMOVE; });
                yield;
            }
            if (!loaded) return;
            saving = true;
            string section = mode;
            var q = queue (section);
            int index = q.index ();
            bool overridden = activity_override_id == q.tracks[index].item.id && activity_override_mode == section;
            double position = playback_position ();
            last_position = position;
            q.seconds = overridden || completed || q.tracks[index].item.live ? 0 : position;
            var snapshot = q.snapshot ();
            string service_id = q.tracks[index].item.id;
            var track = q.tracks[index];
            var tracks = q.tracks;
            bool played = play_recorded;
            Storage.Entry? prepared = null;
            Storage.Entry[] repaired_entries = {};
            try {
                yield library.run_timed ((r) => {
                    if (played && !overridden && !r.activity.history_paused ()) {
                        prepared = prepare_queue_entry (r, section, track);
                        r.activity.save_position (prepared.media_id, section, position, completed, flush);
                    }
                    if (prepared != null && prepared != track.entry &&
                        (r.state.setting ("remember_playback") == "true" || r.state.setting ("remember_queue") == "true")) {
                        snapshot.entries = prepare_queue_entries (r, section, snapshot, tracks);
                        r.state.save_queue (section, snapshot);
                        repaired_entries = snapshot.entries;
                    } else r.state.save_queue_position (section, snapshot.current_entry, snapshot.seconds);
                }, null, "playback");
                if (repaired_entries.length > 0) apply_queue_entries (q, repaired_entries);
                else if (prepared != null && prepared != track.entry) track.entry = prepared;
                library.activity_changed (service_id, section);
            } finally { saving = false; }
        }

        public async bool edit_watch_state (MediaItem item, string section, string action, Cancellable? token = null) {
            if (closing || busy || item.kind != "video" || item.live || item.unavailable ||
                !(section in new string[] {"video", "music"}) || !(action in new string[] {"watched", "unwatched", "reset"})) return false;
            busy = true; changed ();
            try {
                yield checkpoint (true);
                yield library.run ((r) => {
                    var media = r.catalog.find_media (item.id) ?? LibraryService.save_item (r, item, section);
                    r.activity.edit_watch_state (media.id, section, action);
                }, token);
                var q = queue (section);
                int index = q.index ();
                if (index >= 0 && q.tracks[index].item.id == item.id) q.seconds = 0;
                if (mode == section && current_item != null && current_item.id == item.id) {
                    bool reset = action == "reset";
                    if (reset) resume = last_position = 0;
                    if (reset && (opening || (loaded && backend.seekable))) {
                        if (loaded) { backend.seek (0); seeked (0); }
                        activity_override_id = activity_override_mode = null;
                    } else { activity_override_id = item.id; activity_override_mode = section; }
                }
                library.activity_changed (item.id, section);
                library.history_changed ();
                if (recommendations != null) recommendations.changed ();
                return true;
            } catch (IOError.CANCELLED e) { return false; }
            catch (Error e) { diagnostic (e); message (_("Could not update watch status")); return false; }
            finally { busy = false; changed (); }
        }

        public async void clear_history () throws Error {
            if (closing || busy) throw new IOError.BUSY (_("Wait for playback to start, then try again"));
            busy = true; changed ();
            try {
                yield checkpoint (true);
                yield library.run ((r) => { r.activity.clear_history (); });
                video.seconds = music.seconds = 0;
                if (current_item != null) { activity_override_id = current_item.id; activity_override_mode = mode; }
                library.activity_changed ("*", "video"); library.activity_changed ("*", "music");
                library.history_changed ();
                if (recommendations != null) recommendations.changed ();
            } finally { busy = false; changed (); }
        }

        public async void close () {
            if (closing) return;
            cancel_suggestions ();
            closing = true; selection_generation++; cancel.cancel (); cancel_recovery (); clear_handoff ();
            cancel_video_autoplay ();
            sponsor_cancel.cancel (); update_sponsor_timer ();
            yield community.close ();
            yield preloader.close ();
            Source.remove (tick);
            if (recommendations != null) yield recommendations.close ();
            while (busy || saving || loading_suggestions || handoff_writes > 0 || waiting_selections > 0 || subtitle_writes > 0 || normalization_writes > 0) {
                Timeout.add (10, () => { close.callback (); return Source.REMOVE; });
                yield;
            }
            try { yield checkpoint (true); } catch (Error e) { diagnostic (e); }
            loaded = false;
            opening = false;
            yield backend.close ();
            if (active_cache_uri != null) { music_cache.release_uri (active_cache_uri); active_cache_uri = null; }
            active_preload = null;
            try { yield music_cache.close (); } catch (Error e) { diagnostic (e); }
        }

        private void report (Error e) {
            startup_started = 0;
            if (closing) return;
            if (e is IOError.CANCELLED) { status_text = ""; return; }
            bool selected_download = current_download_job () != null;
            awaiting_network = !selected_download && (e is HelperError.NETWORK || e is HelperError.TIMEOUT);
            loaded = false;
            opening = false;
            playback_has_restart = false;
            backend.stop ();
            diagnostic (e);
            if (e is HelperError.UNAVAILABLE && skip_unavailable_autoplay ()) return;
            status_text = "";
            playback_error = selected_download ? download_error_message () : error_message (e);
            helper_error = !selected_download && (e is HelperError.MISSING_DEPENDENCY || e is HelperError.PROTOCOL || e is HelperError.OUTPUT_LIMIT);
            if (awaiting_network) schedule_recovery ();
        }

        private static string download_error_message () {
            return _("Could not play this downloaded file. Check that it is accessible or retry the download.");
        }

        public static string error_message (Error e) {
            if (e is HelperError.MISSING_DEPENDENCY) return _("Update Anthology and its playback dependencies, then retry playback.");
            if (e is HelperError.NETWORK) return _("Could not connect. Check the connection and retry playback.");
            if (e is HelperError.TIMEOUT) return _("The playback request timed out. Check the connection or try again shortly.");
            if (e is HelperError.AGE_RESTRICTED) return _("This recording requires age confirmation. Try another upload of the song.");
            if (e is HelperError.UNAVAILABLE) return _("This item may be private, removed, or unavailable in this region. Try another item.");
            if (e is HelperError.PROTOCOL || e is HelperError.OUTPUT_LIMIT) return _("YouTube returned an unsupported response. Update Anthology.");
            if (e is IOError.NOT_SUPPORTED) return _("The player could not apply its playback settings. Check playback and proxy preferences.");
            return _("Could not open this item. Retry playback or update Anthology.");
        }

        public static void diagnostic (Error e) {
            // Fixed error categories only: messages can contain paths and provider text.
            stderr.printf ("Anthology operation failed (domain=%s, code=%d).\n", e.domain.to_string (), e.code);
        }
    }
}
