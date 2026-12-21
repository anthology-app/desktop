namespace Anthology {
    [CCode (cname = "AnthologyPlayerWakeup", cheader_filename = "playback/mpv-bridge.h")]
    public delegate void PlayerWakeup ();
    [CCode (cname = "AnthologyStreamOpen", cheader_filename = "playback/mpv-bridge.h")]
    public delegate GLib.InputStream? StreamOpen (string uri);
    [CCode (cname = "AnthologyPlaybackFailure", cprefix = "ANTHOLOGY_PLAYBACK_FAILURE_", has_type_id = false, cheader_filename = "playback/mpv-bridge.h")]
    public enum PlaybackFailure {
        UNKNOWN,
        NETWORK,
        EXPIRED_STREAM,
        UNAVAILABLE,
        PROXY,
        CERTIFICATE,
        AUDIO_OUTPUT,
        VIDEO_OUTPUT,
        INVALID_MEDIA,
        CONFIGURATION,
        NORMALIZATION
    }
    [Compact]
    [CCode (cname = "AnthologyPlayer", free_function = "anthology_player_free", lower_case_cprefix = "anthology_player_", cheader_filename = "playback/mpv-bridge.h")]
    public class NativePlayer {
        [CCode (cname = "anthology_player_new")]
        public NativePlayer (string? audio_output = null);
        [CCode (cname = "anthology_player_sample_new")]
        internal NativePlayer.playback_sample ();
        public int realize (Gtk.GLArea area);
        public void release_renderer (Gdk.GLContext context);
        public bool render (int width, int height);
        public bool needs_render ();
        public int command ([CCode (array_length = false, array_null_terminated = true)] string[] args);
        public int load (string url, string? audio, [CCode (array_length = false, array_null_terminated = true)] string[] headers, double start = 0, bool recording = false);
        public int configure_video_cache (bool enabled);
        public unowned string? video_cache_directory ();
        [CCode (cname = "anthology_video_cache_bytes")]
        public static int64 video_cache_bytes (string directory);
        public bool check_video_cache_budget (int64 bytes, int64 budget);
        public int configure_proxy (string? uri);
        public int configure_normalization (bool enabled);
        public bool normalization_active ();
        public int register_stream (owned StreamOpen callback);
        public int poll ();
        public PlaybackFailure failure ();
        public void set_wakeup (owned PlayerWakeup? callback);
        public double number (string property);
        public bool flag (string property);
        public bool has_subtitle_text ();
        public unowned string hwdec ();
        public unowned string? renderer ();
        public unowned string? video_codec ();
        public unowned string? audio_codec ();
        public unowned string decoder ();
        public void shutdown ();
    }
}
