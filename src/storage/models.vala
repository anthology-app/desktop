namespace Anthology.Storage {
    public class SubscriptionCursor : Object {
        public string creator_id = "";
        public string follow_id = "";
        public string? continuation;
        public bool exhausted;
        public int64 oldest_at;
        public int64 checked_at;
        public int entry_count;
    }

    public class RefreshCheck : Object {
        public int64 checked_at;
        public int64 next_attempt;
        public int failures;
    }

    // Only canonical provider identities and normalized metadata enter storage.
    internal class Rules : Object {
        public static void token (string value) throws StorageError {
            if (value.length == 0 || value.length > 256)
                throw new StorageError.INVALID ("Invalid canonical identity");
            foreach (char c in value.to_utf8 ()) {
                if (!(c.isalnum () || c == '_' || c == '-' || c == '.' || c == '@'))
                    throw new StorageError.INVALID ("Invalid canonical identity");
            }
        }

        public static void text (string value) throws StorageError {
            if (!value.validate () || value.length > 4096)
                throw new StorageError.INVALID ("Invalid display text");
        }

        public static void mode (string value) throws StorageError {
            if (!(value in new string[] {"video", "music"}))
                throw new StorageError.INVALID ("Invalid media section");
        }

        public static void seconds (double value) throws StorageError {
            if (!value.is_finite () || value < 0)
                throw new StorageError.INVALID ("Invalid playback position");
        }

        public static void artwork (string? value) throws Error {
            if (value == null) return;
            Uri uri;
            try { uri = Uri.parse (value, UriFlags.NONE); }
            catch (Error ignored) { throw new StorageError.INVALID ("Invalid public artwork URI"); }
            string host = uri.get_host () ?? "";
            bool allowed = false;
            foreach (string domain in new string[] {"ytimg.com", "ggpht.com", "googleusercontent.com"})
                if (host == domain || host.has_suffix ("." + domain)) allowed = true;
            if (value.length > 4096 || uri.get_scheme () != "https" || uri.get_userinfo () != null ||
                (uri.get_port () != -1 && uri.get_port () != 443) || !allowed)
                throw new StorageError.INVALID ("Invalid public artwork URI");
        }

        public static string now () { return get_real_time ().to_string (); }
    }

    public class Record : Object {
        public string id { get; internal set; default = ""; }
        public int64 created_at { get; internal set; }
        public int64 modified_at { get; internal set; }
        public int64 revision { get; internal set; }

        internal void read_metadata (Sqlite.Statement row, int offset) {
            id = row.column_text (offset);
            created_at = row.column_int64 (offset + 1);
            modified_at = row.column_int64 (offset + 2);
            revision = row.column_int64 (offset + 3);
        }
    }

    public class Media : Record {
        public string service_id { get; internal set; }
        public string kind { get; internal set; }
        public string? music_kind { get; internal set; }
        public string? video_kind { get; internal set; }
        public string title { get; internal set; }
        public double? duration;
        public bool is_live { get; internal set; }
        public string? artwork_uri { get; internal set; }

        public string? view_count_text { get; internal set; }
        public string? published_text { get; internal set; }
        public int64 published_at { get; internal set; }
        public string? music_byline { get; internal set; }
        public string? video_byline { get; internal set; }

        internal Media (Sqlite.Statement row) {
            read_metadata (row, 0);
            service_id = row.column_text (4);
            kind = row.column_text (5);
            title = row.column_text (6);
            if (row.column_type (7) != Sqlite.NULL) duration = row.column_double (7);
            is_live = row.column_int (8) != 0;
            artwork_uri = row.column_text (9);
            view_count_text = row.column_text (10);
            published_text = row.column_text (11);
            published_at = row.column_int64 (12);
            music_byline = row.column_text (13);
            video_byline = row.column_text (14);
        }
    }

    public class Creator : Record {
        public string service_id { get; internal set; }
        public string kind { get; internal set; }
        public string name { get; internal set; }
        public string? artwork_uri { get; internal set; }

        internal Creator (Sqlite.Statement row) {
            read_metadata (row, 0);
            service_id = row.column_text (4);
            kind = row.column_text (5);
            name = row.column_text (6);
            artwork_uri = row.column_text (7);
        }
    }

    public class RecentCollection : Record {
        public string identity;
        public string kind;
        public bool is_local;
        public string title;
        public string byline;
        public string? artwork_uri;
        public int64 played_at;

        internal RecentCollection (Sqlite.Statement row) {
            read_metadata (row, 0);
            identity = row.column_text (4); kind = row.column_text (5); is_local = row.column_int (6) != 0;
            title = row.column_text (7); byline = row.column_text (8); artwork_uri = row.column_text (9);
            played_at = row.column_int64 (10);
        }
    }

    public class Playlist : Record {
        public string title { get; internal set; }
        public string mode { get; internal set; }
        public bool is_mirror { get; internal set; }
        public string? service_id { get; internal set; }
        public int64 snapshot_at { get; internal set; }
        public string refresh_state { get; internal set; }

        internal Playlist (Sqlite.Statement row) {
            read_metadata (row, 0);
            title = row.column_text (4);
            mode = row.column_text (5);
            is_mirror = row.column_text (6) == "mirror";
            service_id = row.column_text (7);
            snapshot_at = row.column_int64 (8);
            refresh_state = row.column_text (9);
        }
    }

    // Entry IDs identify occurrences, so repeated media can be reordered independently.
    public class Entry : Record {
        public string? media_id { get; internal set; }
        public string? upstream_id { get; internal set; }
        public string title { get; internal set; default = ""; }
        public bool unavailable { get; internal set; }
        public int ordinal { get; internal set; }
        internal string? autoplay_origin { get; set; }
        internal bool autoplay_replay { get; set; }
        internal string? download_job { get; set; }

        public Entry (string? media_id, string? upstream_id = null, bool unavailable = false, string title = "") {
            this.media_id = media_id;
            this.upstream_id = upstream_id;
            this.unavailable = unavailable;
            this.title = title;
        }

        internal Entry.from_row (Sqlite.Statement row) {
            read_metadata (row, 0);
            media_id = row.column_text (4);
            upstream_id = row.column_text (5);
            title = row.column_text (6);
            unavailable = row.column_int (7) != 0;
            ordinal = row.column_int (8);
        }
    }

    public class MirrorSnapshot : Object {
        public string title { get; set; }
        public Entry[] entries;
        public bool complete { get; set; }
        public bool available { get; set; default = true; }
        public string? continuation { get; set; }

        public MirrorSnapshot (string title, Entry[] entries, bool complete) {
            this.title = title;
            this.entries = entries;
            this.complete = complete;
        }
    }

    public class PlaybackPosition : Record {
        public double seconds { get; internal set; }
        public bool completed { get; internal set; }
        internal PlaybackPosition (Sqlite.Statement row) {
            read_metadata (row, 0);
            seconds = row.column_double (4);
            completed = row.column_int (5) != 0;
        }
    }

    public class HistoryItem : Record {
        public string media_id { get; internal set; }
        public string mode { get; internal set; }
        public int64 played_at { get; internal set; }
        public int64 plays { get; internal set; }
        internal HistoryItem (Sqlite.Statement row) {
            read_metadata (row, 0);
            media_id = row.column_text (4);
            mode = row.column_text (5);
            played_at = row.column_int64 (6);
            plays = row.column_int64 (7);
        }
    }

    public class QueueSnapshot : Object {
        public const int MAX_ENTRIES = 100000;
        public Entry[] entries = {};
        public string context = "queue";
        public string title = "";
        public string? current_entry { get; set; }
        public double seconds { get; set; }
        public bool shuffle { get; set; }
        public string repeat_mode { get; set; default = "off"; }
    }

    public class DownloadPlan : Object {
        public string playlist_id;
        public string variant;
        public int quality;
        public string destination;
        public DownloadPlan (string playlist_id, string variant, int quality, string destination) {
            this.playlist_id = playlist_id; this.variant = variant; this.quality = quality; this.destination = destination;
        }
    }

    public class Job : Record {
        public string media_id { get; internal set; }
        public string variant { get; internal set; }
        public int quality { get; internal set; }
        public string state { get; internal set; }
        public int64 downloaded_bytes { get; internal set; }
        public int64 total_bytes { get; internal set; }
        public string? file_id { get; internal set; }
        public string? staging_identity { get; internal set; }
        public string destination { get; internal set; }
        public string? final_path { get; internal set; }
        public string? fingerprint { get; internal set; }
        public string? failure { get; internal set; }
        internal Job (Sqlite.Statement row) {
            read_metadata (row, 0);
            media_id = row.column_text (4);
            variant = row.column_text (5);
            quality = row.column_int (6);
            state = row.column_text (7);
            downloaded_bytes = row.column_int64 (8);
            total_bytes = row.column_int64 (9);
            file_id = row.column_text (10);
            destination = row.column_text (11);
            final_path = row.column_text (12);
            fingerprint = row.column_text (13);
            staging_identity = row.column_text (14);
            failure = row.column_text (15);
        }
    }

    public class DownloadListEntry : Object {
        public Job job { get; private set; }
        public string title { get; private set; }
        public bool individual { get; private set; }
        internal string? file_path { get; private set; }
        internal DownloadArtworkEntry? artwork { get; private set; }

        internal DownloadListEntry (Sqlite.Statement row) {
            job = new Job (row);
            title = row.column_text (16);
            individual = row.column_int (17) != 0;
            file_path = row.column_text (19);
            if (file_path != null && row.column_text (20) != null) artwork = new DownloadArtworkEntry (row, 18);
        }
    }

    internal class DownloadArtworkEntry : Object {
        public string id;
        public string path;
        public string fingerprint;
        public string service_id;
        public string variant;
        public string? artwork_uri;

        internal DownloadArtworkEntry (Sqlite.Statement row, int offset = 0) {
            id = row.column_text (offset);
            path = row.column_text (offset + 1);
            fingerprint = row.column_text (offset + 2);
            service_id = row.column_text (offset + 3);
            variant = row.column_text (offset + 4);
            artwork_uri = row.column_text (offset + 5);
        }
    }

    public class PendingDeletion : Object {
        public string id { get; private set; }
        public string path { get; private set; }
        public string fingerprint { get; private set; }
        public string quarantine { get; private set; }
        internal PendingDeletion (Sqlite.Statement row) {
            id = row.column_text (0);
            path = row.column_text (1);
            fingerprint = row.column_text (2);
            quarantine = row.column_text (3);
        }
    }

    public class StoredFile : Record {
        public string media_id { get; internal set; }
        public string variant { get; internal set; }
        public int quality { get; internal set; }
        public string path { get; internal set; }
        public int64 bytes { get; internal set; }
        public bool anthology_owned { get; internal set; }
        public string? fingerprint { get; internal set; }
        internal StoredFile (Sqlite.Statement row) {
            read_metadata (row, 0);
            media_id = row.column_text (4);
            variant = row.column_text (5);
            quality = row.column_int (6);
            path = row.column_text (7);
            bytes = row.column_int64 (8);
            anthology_owned = row.column_int (9) != 0;
            fingerprint = row.column_text (10);
        }
    }
}
