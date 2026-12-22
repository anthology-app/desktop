namespace Anthology {
    [DBus (name = "org.mpris.MediaPlayer2")]
    public class MprisRoot : Object {
        [DBus (visible = false)] public signal void show_requested ();
        [DBus (visible = false)] public signal void quit_requested ();
        public bool can_quit { get { return true; } }
        public bool can_raise { get { return true; } }
        public bool has_track_list { get { return false; } }
        public string identity { owned get { return "Anthology"; } }
        public string desktop_entry { owned get { return "com.vysp3r.Anthology"; } }
        public string[] supported_uri_schemes { owned get { return {}; } }
        public string[] supported_mime_types { owned get { return {}; } }
        public void raise () throws DBusError, IOError { show_requested (); }
        public void quit () throws DBusError, IOError { quit_requested (); }
    }

    [DBus (name = "org.mpris.MediaPlayer2.Player")]
    public class MprisPlayer : Object {
        private PlaybackCoordinator coordinator;
        internal string? artwork_source;
        internal string? artwork_download_identity;
        internal string? artwork_file_uri;
        public MprisPlayer (PlaybackCoordinator coordinator) { this.coordinator = coordinator; }
        public string playback_status { owned get {
            if (!coordinator.loaded && !coordinator.decoder_recovering) return "Stopped";
            return coordinator.transport_paused ? "Paused" : "Playing";
        } }
        public string loop_status {
            owned get { return coordinator.queue (coordinator.mode).repeat_mode == "one" ? "Track" :
                coordinator.queue (coordinator.mode).repeat_mode == "all" ? "Playlist" : "None"; }
            set {
                if (value in new string[] {"None", "Track", "Playlist"})
                    coordinator.options.begin (coordinator.mode, shuffle, value == "Track" ? "one" : value == "Playlist" ? "all" : "off");
            }
        }
        public bool shuffle {
            get { return coordinator.queue (coordinator.mode).shuffle; }
            set { coordinator.options.begin (coordinator.mode, value, coordinator.queue (coordinator.mode).repeat_mode); }
        }
        public double rate {
            get { return coordinator.backend.playback_rate; }
            set {
                if (value == 0) { coordinator.set_paused (true); }
                else if (value.is_finite () && value >= minimum_rate && value <= maximum_rate) coordinator.backend.speed (value);
            }
        }
        public double volume {
            get { return coordinator.backend.volume; }
            set { if (value.is_finite ()) coordinator.backend.volume = double.max (0, value); }
        }
        public int64 position { get { return microseconds (coordinator.transport_position); } }
        public double minimum_rate { get { return 0.25; } }
        public double maximum_rate { get { return 2; } }
        public bool can_control { get { return true; } }
        public bool can_play { get { return coordinator.decoder_recovering ||
            (!coordinator.busy && coordinator.queue (coordinator.mode).tracks.length > 0); } }
        public bool can_pause { get { return can_play || coordinator.preparing_switch; } }
        public bool can_seek { get { return coordinator.can_seek; } }
        public bool can_go_next { get {
            var q = coordinator.queue (coordinator.mode);
            bool autoplay = coordinator.mode == "music" ? coordinator.autoplay_music : coordinator.autoplay_video;
            bool generated = coordinator.loaded && q.tracks.length < 10000 &&
                ((coordinator.recommendations != null && autoplay) || (coordinator.mode == "music" && coordinator.radio_seed != null));
            return !coordinator.busy && q.tracks.length > 0 && (q.has_next () || generated);
        } }
        public bool can_go_previous { get { return !coordinator.busy && coordinator.queue (coordinator.mode).previous () >= 0; } }
        public HashTable<string, Variant> metadata { owned get {
            var values = new HashTable<string, Variant> (str_hash, str_equal);
            var item = coordinator.current_item;
            if (item != null) {
                values["mpris:trackid"] = new Variant.object_path (track_path ());
                values["xesam:title"] = new Variant.string (item.title);
                if (artwork_file_uri != null && artwork_source == item.display_artwork_uri &&
                    artwork_download_identity == coordinator.download_artwork?.identity)
                    values["mpris:artUrl"] = new Variant.string (artwork_file_uri);
                if (item.byline != "") values["xesam:artist"] = new Variant.strv ({item.byline});
                double length = coordinator.loaded ? coordinator.backend.duration : item.duration ?? 0;
                if (!item.live && length > 0) values["mpris:length"] = new Variant.int64 (microseconds (length));
            }
            return values;
        } }
        [DBus (visible = false)] public string track_path () {
            var q = coordinator.queue (coordinator.mode);
            return q.current == null ? "/org/mpris/MediaPlayer2/TrackList/NoTrack" :
                "/com/vysp3r/Anthology/track/" + q.current.replace ("-", "_");
        }
        [DBus (visible = false)] public static int64 microseconds (double seconds) {
            return seconds.is_finite () ? (int64) (double.max (0, double.min (seconds, (double) (int64.MAX / 1000000))) * 1000000) : 0;
        }
        public async void next () throws DBusError, IOError { if (can_go_next) yield coordinator.skip (false); }
        public async void previous () throws DBusError, IOError { if (can_go_previous) yield coordinator.skip (true); }
        public void pause () throws DBusError, IOError { coordinator.set_paused (true); }
        public async void play_pause () throws DBusError, IOError { yield coordinator.play_pause (); }
        public async void play () throws DBusError, IOError {
            if (!coordinator.loaded && !coordinator.decoder_recovering) yield coordinator.play_pause ();
            else coordinator.set_paused (false);
        }
        public async void stop () throws DBusError, IOError { yield coordinator.stop (); }
        public async void seek (int64 offset) throws DBusError, IOError {
            if (!can_seek) return;
            double target = coordinator.transport_position + offset / 1000000.0;
            if (coordinator.transport_duration > 0 && target > coordinator.transport_duration) { yield next (); return; }
            coordinator.seek (double.max (0, target));
        }
        public void set_position (ObjectPath track_id, int64 position) throws DBusError, IOError {
            if (can_seek && track_id == track_path () && position >= 0 &&
                position / 1000000.0 <= coordinator.transport_duration) coordinator.seek (position / 1000000.0);
        }
        public void open_uri (string uri) throws DBusError, IOError { throw new DBusError.NOT_SUPPORTED ("URI opening is not supported"); }
        public signal void seeked (int64 position);
    }
}
