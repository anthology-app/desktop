namespace Anthology {
    // Detached display model. Provider JSON and expiring URLs never enter queue storage.
    public class MediaItem : Object {
        public string id;
        public string kind;
        public string title;
        public string byline = "";
        public string? view_count_text;
        public string? like_count_text;
        public string? published_text;
        public int64 published_at;
        public string? description;
        public string? artwork_uri;
        public string[] artwork_uris = {};
        public double? duration;
        public bool live;
        public bool unavailable;
        public MediaItem[] creators = {};
        public MediaItem? album;
        public bool local_playlist;
        internal string library_sources = "";
        internal string? library_download_id;
        public bool playable { get { return !unavailable && kind in new string[] {"video", "song", "live"}; } }
        public MediaItem? primary_creator { owned get {
            MediaItem? primary = creators.length > 0 ? creators[0] : null;
            int first = int.MAX;
            // Persistence sorts creators by name; the displayed credit keeps
            // the uploader first, including after a library/queue reload.
            foreach (var creator in creators) {
                if (creator.title == "") continue;
                int position = byline.index_of (creator.title);
                if (position >= 0 && (position < first || (position == first && creator.title.length > primary.title.length))) {
                    primary = creator; first = position;
                }
            }
            return primary;
        } }
        public string? display_artwork_uri { owned get {
            return valid_artwork_uri (artwork_uri) ? artwork_uri : canonical_thumbnail_uri;
        } }
        public string? canonical_thumbnail_uri { owned get {
            // Older cached songs and sparse provider rows may lack a cover.
            // A canonical public video thumbnail needs no extraction request.
            if (playable && Regex.match_simple ("^[A-Za-z0-9_-]{11}$", id))
                return "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg";
            return null;
        } }

        public MediaItem (string id, string kind, string title) {
            this.id = id;
            this.kind = kind;
            this.title = title;
            live = kind == "live";
        }

        public MediaItem.from_json (Json.Object item) {
            this (item.get_string_member ("id"), item.get_string_member ("kind"), item.get_string_member ("title"));
            live = item.get_boolean_member ("is_live");
            artwork_uri = read_artwork (item);
            view_count_text = read_display_text (item, "view_count_text");
            like_count_text = read_display_text (item, "like_count_text");
            published_text = read_display_text (item, "published_text");
            if (item.has_member ("album_id") && item.has_member ("album_title"))
                album = new MediaItem (item.get_string_member ("album_id"), "album", item.get_string_member ("album_title"));
            published_at = publication_time (published_text, get_real_time () / 1000000);
            published_text = publication_label (published_text, published_at);
            if (item.has_member ("description") && !item.get_null_member ("description") &&
                item.get_member ("description").get_value_type () == typeof (string))
                if (item.get_string_member ("description").char_count () <= 32768) description = item.get_string_member ("description");
            unavailable = item.has_member ("unavailable") && item.get_boolean_member ("unavailable");
            if (item.has_member ("duration_seconds") && !item.get_null_member ("duration_seconds")) {
                var node = item.get_member ("duration_seconds");
                if (node.get_value_type () == typeof (int64) || node.get_value_type () == typeof (double)) {
                    double value = node.get_double ();
                    if (value.is_finite () && value >= 0) duration = value;
                }
            }
            MediaItem[] parsed_creators = {};
            foreach (var node in item.get_array_member ("creators").get_elements ()) {
                var creator = node.get_object ();
                string name = creator.get_string_member ("name");
                if (creator.has_member ("id") && !creator.get_null_member ("id") && creator.get_string_member ("id") != "") {
                    var parsed = new MediaItem (creator.get_string_member ("id"), "channel", name);
                    parsed.artwork_uri = read_artwork (creator);
                    parsed_creators += parsed;
                }
                if (name != "") byline += (byline == "" ? "" : ", ") + name;
            }
            creators = parsed_creators;
            if (item.has_member ("byline") && !item.get_null_member ("byline") && item.get_string_member ("byline") != "")
                byline = item.get_string_member ("byline");
        }

        public MediaItem.from_media (Storage.Media media, string? mode = null) {
            this (media.service_id, media.kind, media.title);
            string section = mode ?? (media.kind == "song" ? "music" : "video");
            kind = section == "music" ? (media.music_kind ?? media.kind) :
                (media.video_kind ?? (media.kind == "song" ? "video" : media.kind));
            if (media.is_live) kind = "live";
            else if (kind == "live") kind = "video";
            duration = media.duration;
            live = media.is_live;
            artwork_uri = media.artwork_uri;
            view_count_text = media.view_count_text;
            published_text = media.published_text;
            published_at = media.published_at > 0 ? media.published_at : publication_time (published_text, media.modified_at / 1000000);
            published_text = publication_label (published_text, published_at);
            byline = (section == "music" ? media.music_byline : media.video_byline) ?? "";
        }

        private static string? publication_label (string? text, int64 timestamp) {
            if (text != null && timestamp > 0 && Regex.match_simple ("^[0-9]{4}-[0-9]{2}-[0-9]{2}T", text))
                return new DateTime.from_unix_local (timestamp).format ("%x");
            int64 now = get_real_time () / 1000000;
            // Relative provider labels describe the fetch time. Recompute
            // cached labels from their anchored publication time on each load.
            if (text != null && timestamp > 0 && timestamp <= now &&
                text.strip ().ascii_down ().has_suffix (" ago") && publication_time (text, now) > 0) {
                int64 age = now - timestamp;
                int64 count;
                if (age < 60) return ngettext ("%lld second ago", "%lld seconds ago", (ulong) age).printf (age);
                if (age < 3600) {
                    count = age / 60;
                    return ngettext ("%lld minute ago", "%lld minutes ago", (ulong) count).printf (count);
                }
                if (age < 86400) {
                    count = age / 3600;
                    return ngettext ("%lld hour ago", "%lld hours ago", (ulong) count).printf (count);
                }
                if (age < 604800) {
                    count = age / 86400;
                    return ngettext ("%lld day ago", "%lld days ago", (ulong) count).printf (count);
                }
                if (age < 2592000) {
                    count = age / 604800;
                    return ngettext ("%lld week ago", "%lld weeks ago", (ulong) count).printf (count);
                }
                if (age < 31536000) {
                    count = age / 2592000;
                    return ngettext ("%lld month ago", "%lld months ago", (ulong) count).printf (count);
                }
                count = age / 31536000;
                return ngettext ("%lld year ago", "%lld years ago", (ulong) count).printf (count);
            }
            return text;
        }

        // Channel listings expose English relative dates, not exact timestamps.
        // Anchor the estimate when fetched so cached ordering does not drift.
        public static int64 publication_time (string? text, int64 reference) {
            if (text == null || text.length > 256) return 0;
            try {
                var pattern = new Regex ("(?:^| )([0-9]+)\\s*(seconds?|secs?|s|minutes?|mins?|m|hours?|hrs?|h|days?|d|weeks?|w|months?|mo|years?|y) ago$", RegexCompileFlags.CASELESS);
                MatchInfo match;
                string normalized = text.strip ();
                if (pattern.match (normalized, 0, out match)) {
                    int64 amount;
                    if (!int64.try_parse (match.fetch (1), out amount) || amount < 0) return 0;
                    string unit = match.fetch (2).down ();
                    int64 seconds = unit.has_prefix ("mo") ? 2592000 : unit.has_prefix ("y") ? 31536000 :
                        unit.has_prefix ("w") ? 604800 : unit.has_prefix ("d") ? 86400 :
                        unit.has_prefix ("h") ? 3600 : unit.has_prefix ("m") ? 60 : 1;
                    if (amount <= reference / seconds) return reference - amount * seconds;
                }
                // Atom supplies exact timestamps with an explicit timezone.
                // Preserve those instants when sorting locally cached uploads.
                if (Regex.match_simple ("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,9})?(Z|[+-][0-9]{2}:[0-9]{2})$", normalized)) {
                    var date = new DateTime.from_iso8601 (normalized, null);
                    if (date != null) return int64.max (0, date.to_unix ());
                }
                // Extraction metadata may supply an ISO date instead.
                if (Regex.match_simple ("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", normalized)) {
                    var date = new DateTime.from_iso8601 (normalized + "T00:00:00Z", null);
                    if (date != null) return int64.max (0, date.to_unix ());
                }
            } catch (Error ignored) {}
            return 0; // Unknown dates sort after dated uploads.
        }

        public string display_signature () {
            var key = new StringBuilder ();
            foreach (string value in new string[] {id, kind, title, byline, artwork_uri ?? "", live.to_string (), unavailable.to_string (), description ?? ""}) {
                key.append_printf ("%d:", value.length); key.append (value);
            }
            key.append_printf ("covers:%d:", artwork_uris.length);
            foreach (string value in artwork_uris) {
                key.append_printf ("%d:", value.length); key.append (value);
            }
            foreach (var creator in creators) foreach (string value in new string[] {creator.id, creator.title, creator.artwork_uri ?? ""}) {
                key.append_printf ("%d:", value.length); key.append (value);
            }
            return key.str;
        }

        public static bool valid_artwork_uri (string? value) {
            if (value == null || value.length > 4096) return false;
            try {
                var uri = Uri.parse (value, UriFlags.NONE);
                if (uri.get_scheme () != "https" || uri.get_userinfo () != null || (uri.get_port () != -1 && uri.get_port () != 443)) return false;
                string host = uri.get_host () ?? "";
                foreach (string domain in new string[] {"ytimg.com", "ggpht.com", "googleusercontent.com"})
                    if (host == domain || host.has_suffix ("." + domain)) return true;
            } catch (Error ignored) {}
            return false;
        }

        private static string? read_display_text (Json.Object item, string field) {
            if (!item.has_member (field) || item.get_null_member (field) ||
                item.get_member (field).get_value_type () != typeof (string)) return null;
            string value = item.get_string_member (field).strip ();
            return value.length > 0 && value.length <= 256 ? value : null;
        }

        private static string? read_artwork (Json.Object value) {
            if (!value.has_member ("artwork_uri") || value.get_null_member ("artwork_uri") ||
                value.get_member ("artwork_uri").get_value_type () != typeof (string)) return null;
            string uri = value.get_string_member ("artwork_uri");
            return valid_artwork_uri (uri) ? uri : null;
        }
    }

    public abstract class Provider : Object {
        public virtual void invalidate_resolution (string operation, string value) {}
        public virtual void invalidate_browsing (string mode, string operation, string value) {}
        public virtual void clear_browsing_cache () {}
        public virtual async Json.Object request_page (string mode, string operation, string value,
                                                      Json.Object? options = null, Cancellable? cancel = null) throws Error {
            return yield request (mode, operation, value, cancel);
        }
        public virtual async Json.Object retry_page (string mode, string operation, string value,
                                                    Json.Object? options = null, Cancellable? cancel = null) throws Error {
            return yield request_page (mode, operation, value, options, cancel);
        }
        public virtual int64 retry_available_at (string mode) { return 0; }
        public virtual async Json.Object request_background (string mode, string operation, string value,
                                                            Json.Object? options = null, Cancellable? cancel = null) throws Error {
            return yield request_page (mode, operation, value, options, cancel);
        }
        public abstract async Json.Object request (string mode, string operation, string value,
                                                  Cancellable? cancel = null) throws Error;
    }

    internal class WarmResolution : Object {
        public Json.Object result;
        public int64 until;
        public WarmResolution (Json.Object result, int64 until) { this.result = result; this.until = until; }
    }

    internal class ProviderCompletion : Object {
        public bool done { get; private set; }
        private signal void completed ();

        public void mark_completed () { done = true; completed (); }

        public async void wait (Cancellable? cancel) throws Error {
            if (done) return;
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
            ulong completion = completed.connect (() => { wake (); });
            CancellableSource? cancellation = null;
            if (cancel != null) {
                cancellation = new CancellableSource (cancel);
                cancellation.set_callback (() => { wake (); return Source.REMOVE; });
                cancellation.attach (context);
            }
            yield;
            disconnect (completion);
            if (cancellation != null) cancellation.destroy ();
            // The wake delegate captures its own closure and the pending response.
            wake = null;
            if (cancel != null) cancel.set_error_if_cancelled ();
        }
    }

    internal class PendingResolution : ProviderCompletion {
        public Cancellable cancel = new Cancellable ();
        public Json.Object? result;
        public Error? error;
        public int users;
    }

    internal class BrowseReply : Object {
        public string scope;
        public string json;
        public int64 until;
        public uint64 used;
        public BrowseReply (string scope, string json, int64 until, uint64 used) {
            this.scope = scope; this.json = json; this.until = until; this.used = used;
        }
    }

    internal class BrowseFailure : Object {
        public string scope;
        public Error error;
        public int attempts;
        public int64 until;
        public BrowseFailure (string scope, Error error, int attempts, int64 until) {
            this.scope = scope; this.error = error.copy (); this.attempts = attempts; this.until = until;
        }
    }

    internal class PendingBrowse : ProviderCompletion {
        public string scope;
        public Cancellable cancel = new Cancellable ();
        public string? json;
        public Error? error;
        public bool invalidated;
        public int users;
        public PendingBrowse (string scope) { this.scope = scope; }
    }

    public class HelperProvider : Provider {
        public const int BROWSE_CACHE_LIMIT = 64;
        public const int BROWSE_CACHE_BYTES = 4 * 1024 * 1024;
        public const int BROWSE_FRESH_SECONDS = 1800;
        private string? dependency_stamp;
        private HashTable<string, WarmResolution> warm = new HashTable<string, WarmResolution> (str_hash, str_equal);
        private HashTable<string, PendingResolution> pending = new HashTable<string, PendingResolution> (str_hash, str_equal);
        private HashTable<string, BrowseReply> browse_cache = new HashTable<string, BrowseReply> (str_hash, str_equal);
        private HashTable<string, BrowseFailure> browse_failures = new HashTable<string, BrowseFailure> (str_hash, str_equal);
        private HashTable<string, PendingBrowse> browse_pending = new HashTable<string, PendingBrowse> (str_hash, str_equal);
        private uint64 browse_clock;
        public Storage.Library? snapshot_library { get; set; }
        private uint pending_removals;

        private async void discard_snapshots (string? scope) {
            if (snapshot_library == null) return;
            pending_removals++;
            string? hash = scope == null ? null : Checksum.compute_for_string (ChecksumType.SHA256, scope);
            try { yield snapshot_library.run ((r) => { r.state.forget_browse_snapshots (hash); }); }
            catch (Error e) { /* Best effort while closing. */ }
            finally { pending_removals--; }
        }

        // Extra provider fields can include transient data. Persist only
        // normalized metadata that the detail UI knows how to display.
        private const string[] SNAPSHOT_FIELDS = {
            "items", "metadata", "title", "id", "name", "kind", "byline", "creators",
            "artwork_uri", "is_live", "duration_seconds", "shorts_status", "view_count_text",
            "published_text", "description", "unavailable", "upstream_id", "album_id", "album_title",
            "complete", "continuation", "snapshot_safe", "source_count", "total_items", "release_type",
            "albums", "singles", "related_artists", "monthly_listeners", "songs_playlist", "handle",
            "subscriber_count_text", "video_count_text", "channel_tabs", "channel_sorts", "channel_tab", "channel_sort"
        };

        private static bool cacheable_metadata (Json.Node node, int depth = 0) {
            if (depth > 6) return false;
            if (node.get_node_type () == Json.NodeType.OBJECT) {
                var obj = node.get_object ();
                foreach (string field in obj.get_members ()) {
                    if (!(field in SNAPSHOT_FIELDS) || !cacheable_metadata (obj.get_member (field), depth + 1)) return false;
                }
            } else if (node.get_node_type () == Json.NodeType.ARRAY) {
                foreach (var child in node.get_array ().get_elements ())
                    if (!cacheable_metadata (child, depth + 1)) return false;
            }
            return true;
        }

        private async void save_snapshot (string key, string scope, string json, int seconds) {
            string hash = Checksum.compute_for_string (ChecksumType.SHA256, scope);
            int64 expiry = get_real_time () + seconds * (int64) 1000000;
            try { yield snapshot_library.run ((r) => { r.state.save_browse_snapshot (key, hash, json, expiry); }); }
            catch (Error e) { /* Cache writes cannot fail a provider request. */ }
        }

        private int64 video_retry_at;
        private int64 music_retry_at;

        public override int64 retry_available_at (string mode) {
            return mode == "video" ? video_retry_at : music_retry_at;
        }

        public override void clear_browsing_cache () {
            discard_snapshots.begin (null);
            browse_cache.remove_all ();
            foreach (var work in browse_pending.get_values ()) work.invalidated = true;
        }

        private static string browse_scope (string mode, string operation, string value) {
            return "%u:%s%u:%s%u:%s".printf (mode.length, mode, operation.length, operation, value.length, value);
        }

        public override void invalidate_browsing (string mode, string operation, string value) {
            string scope = browse_scope (mode, operation, value);
            discard_snapshots.begin (scope);
            browse_cache.foreach_remove ((key, entry) => { return entry.scope == scope; });
            browse_failures.foreach_remove ((key, entry) => { return entry.scope == scope; });
            // Existing consumers may finish, but a later request must get a new
            // snapshot and the older response must not repopulate the cache.
            foreach (string key in browse_pending.get_keys ()) if (browse_pending[key].scope == scope) {
                browse_pending[key].invalidated = true;
                browse_pending.remove (key);
            }
        }

        private static bool is_browsing (string operation) {
            return operation in new string[] {"video_search", "music_search", "search_suggestions", "related", "comments", "video_playlist", "music_playlist",
                "channel", "channel_profile", "channel_link", "artist", "album", "video_preview", "music_alternatives", "media_details"};
        }

        private static string options_key (Json.Object? options) {
            var normalized = new Json.Object ();
            if (options != null) {
                var keys = options.get_members ();
                keys.sort (strcmp);
                foreach (string key in keys) normalized.set_member (key, options.get_member (key).copy ());
            }
            var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (normalized);
            return Json.to_string (node, false);
        }

        private static Json.Object parse_reply (string json) throws Error {
            var parser = new Json.Parser (); parser.load_from_data (json);
            return parser.get_root ().get_object ();
        }

        private void trim_browsing () {
            int64 now = get_monotonic_time ();
            browse_cache.foreach_remove ((key, entry) => { return entry.until <= now; });
            int64 bytes = 0;
            foreach (var entry in browse_cache.get_values ()) bytes += entry.json.length;
            while (browse_cache.size () > BROWSE_CACHE_LIMIT || bytes > BROWSE_CACHE_BYTES) {
                string? oldest = null; uint64 used = uint64.MAX;
                foreach (string key in browse_cache.get_keys ()) if (browse_cache[key].used < used) {
                    oldest = key; used = browse_cache[key].used;
                }
                if (oldest == null) break;
                bytes -= browse_cache[oldest].json.length; browse_cache.remove (oldest);
            }
            // Retain recent failure counts for exponential cooldowns, with a
            // fixed bound even when repeated searches all fail independently.
            browse_failures.foreach_remove ((key, entry) => { return entry.until + 3600 * (int64) 1000000 < now; });
            while (browse_failures.size () > BROWSE_CACHE_LIMIT) {
                string? oldest = null; int64 until = int64.MAX;
                foreach (string key in browse_failures.get_keys ()) if (browse_failures[key].until < until) {
                    oldest = key; until = browse_failures[key].until;
                }
                if (oldest == null) break;
                browse_failures.remove (oldest);
            }
        }

        private async void browse_once (PendingBrowse work, string key, string mode, string operation,
                                       string value, Json.Object? options, bool background, bool retry) {
            RequestLease? lease = null;
            try {
                // Persist only public detail pages. Searches, watch activity,
                // continuation requests and playback resolutions stay transient.
                bool persist = snapshot_library != null && !background &&
                    operation in new string[] {"artist", "album", "channel", "music_playlist", "video_playlist"} &&
                    (options == null || !options.has_member ("continuation"));
                if (persist && !retry && pending_removals == 0) {
                    string? saved = null;
                    int64 expiry = 0;
                    try {
                        yield snapshot_library.run_read ((r) => {
                            saved = r.state.browse_snapshot (key, out expiry);
                        }, work.cancel, "browse-snapshot");
                        int64 remaining = expiry - get_real_time ();
                        if (!work.invalidated && saved != null && remaining > 0 && remaining <= BROWSE_FRESH_SECONDS * (int64) 1000000) {
                            ResultValidator.validate (parse_reply (saved), operation);
                            work.json = saved;
                            browse_cache[key] = new BrowseReply (work.scope, saved, get_monotonic_time () + remaining, ++browse_clock);
                            trim_browsing ();
                            return;
                        }
                    } catch (Error e) { /* Malformed or outdated entries are misses. */ }
                    work.cancel.set_error_if_cancelled ();
                }
                // A playback recovery lookup shares caching/coalescing, but
                // must not queue behind a subscription archive refresh.
                if (operation != "music_alternatives") lease = yield RequestBudget.get_default ().acquire (work.cancel, background);
                if (retry_available_at (mode) > get_monotonic_time ())
                    throw new HelperError.RATE_LIMITED ("Provider retry pending");
                var response = yield call_helper (mode, operation, value, options, work.cancel);
                work.cancel.set_error_if_cancelled ();
                ResultValidator.validate (response, operation);
                var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (response);
                work.json = Json.to_string (node, false);
                if (!work.invalidated) {
                    int seconds = operation in new string[] {"video_search", "music_search", "search_suggestions", "music_alternatives", "related", "comments", "video_playlist", "music_playlist"} ? 300 : BROWSE_FRESH_SECONDS;
                    browse_cache[key] = new BrowseReply (work.scope, work.json, get_monotonic_time () + seconds * (int64) 1000000, ++browse_clock);
                    browse_failures.remove (key); trim_browsing ();
                    if (persist && work.json.length <= 128 * 1024 && cacheable_metadata (node))
                        save_snapshot.begin (key, work.scope, work.json, seconds);
                }
            } catch (Error e) {
                work.error = e;
                if (e is HelperError.RATE_LIMITED) {
                    int64 seconds;
                    if (int64.try_parse (e.message, out seconds)) {
                        int64 until = get_monotonic_time () + seconds.clamp (1, 604800) * 1000000;
                        if (mode == "video") video_retry_at = int64.max (video_retry_at, until);
                        else music_retry_at = int64.max (music_retry_at, until);
                    }
                } else if (!(e is IOError.CANCELLED) && !work.invalidated) {
                    var previous = browse_failures[key];
                    int attempts = previous == null ? 1 : int.min (previous.attempts + 1, 7);
                    int seconds = int.min (BROWSE_FRESH_SECONDS, 30 * (1 << (attempts - 1)));
                    browse_failures[key] = new BrowseFailure (work.scope, e, attempts, get_monotonic_time () + seconds * (int64) 1000000);
                    trim_browsing ();
                }
            } finally {
                if (lease != null) lease.release ();
                work.mark_completed ();
                if (browse_pending[key] == work) browse_pending.remove (key);
            }
        }

        private async Json.Object browse (string mode, string operation, string value,
                                          Json.Object? options, Cancellable? cancel, bool background = false,
                                          bool explicit_retry = false) throws Error {
            if (cancel != null) cancel.set_error_if_cancelled ();
            trim_browsing ();
            string scope = browse_scope (mode, operation, value);
            string parameters = options_key (options);
            string key = Checksum.compute_for_string (ChecksumType.SHA256, scope + parameters);
            var cached = browse_cache[key];
            if (!explicit_retry && cached != null) { cached.used = ++browse_clock; return parse_reply (cached.json); }
            var work = browse_pending[key];
            if (work == null || work.cancel.is_cancelled ()) {
                int64 now = get_monotonic_time ();
                if (retry_available_at (mode) > now) throw new HelperError.RATE_LIMITED ("Provider retry pending");
                var failure = browse_failures[key];
                if (!explicit_retry && failure != null && failure.until > now) throw failure.error.copy ();
                if (browse_pending.size () >= 128) throw new HelperError.OUTPUT_LIMIT ("Too many pending browsing requests");
                work = new PendingBrowse (scope); browse_pending[key] = work;
                // Snapshot caller options; changing a channel tab must not alter
                // an earlier request which is still waiting for a network slot.
                var snapshot = parse_reply (parameters);
                browse_once.begin (work, key, mode, operation, value, snapshot, background, explicit_retry);
            } else if (!background) RequestBudget.get_default ().prioritize (work.cancel);
            work.users++;
            try {
                yield work.wait (cancel);
                if (cancel != null) cancel.set_error_if_cancelled ();
                if (work.error != null) throw work.error.copy ();
                // Every consumer owns detached JSON, including the first one.
                return parse_reply (work.json);
            } finally {
                work.users--;
                if (work.users == 0 && !work.done) work.cancel.cancel ();
            }
        }

        public override void invalidate_resolution (string operation, string value) {
            string prefix = operation + ":" + value + ":";
            warm.foreach_remove ((key, entry) => { return key.has_prefix (prefix); });
            foreach (string key in pending.get_keys ()) if (key.has_prefix (prefix)) pending[key].cancel.cancel ();
        }

        protected virtual async Json.Object call_helper (string mode, string operation, string value,
                                                         Json.Object? options, Cancellable? cancel) throws Error {
            bool uses_extractor = operation.has_prefix ("resolve_") || operation == "media_details" ||
                (mode != "video" && operation == "video_preview");
            bool video = mode == "video" && !uses_extractor;
            var params = new Json.Object ();
            if (options != null) foreach (string key in options.get_members ()) params.set_member (key, options.get_member (key).copy ());
            if (!video && dependency_stamp != null) params.set_string_member ("dependency_stamp", dependency_stamp);
            if (operation != "capabilities") params = yield NetworkProxy.helper_options (params,
                !video && !operation.has_prefix ("resolve_") && operation != "video_preview" && operation != "media_details" ?
                    "https://music.youtube.com/" : "https://www.youtube.com/", cancel);
            if (uses_extractor) yield ExtractorUpdates.add_asset_proxy (params, cancel);
            try {
                var result = yield new HelperClient ().call (video ? Config.video_command () : Config.music_command (),
                    operation, value, 45000, cancel, params);
                if (!video && result.has_member ("dependency_stamp") &&
                    result.get_member ("dependency_stamp").get_value_type () == typeof (string) &&
                    Regex.match_simple ("^[a-f0-9]{64}$", result.get_string_member ("dependency_stamp")))
                    dependency_stamp = result.get_string_member ("dependency_stamp");
                return result;
            } finally {
                if (uses_extractor && (cancel == null || !cancel.is_cancelled ())) ExtractorUpdates.check ();
            }
        }

        private async void resolve_once (PendingResolution work, string key, string mode, string operation,
                                         string value, Json.Object? options) {
            try {
                work.result = yield call_helper (mode, operation, value, options, work.cancel);
                work.cancel.set_error_if_cancelled ();
                ResultValidator.validate (work.result, operation);
                if (work.result.get_string_member ("id") != value)
                    throw new HelperError.PROTOCOL ("Resolved media identity does not match the requested item");
                // Keep at most 32 resolutions for ten minutes, and leave a
                // 30-second margin before any advertised stream expiry.
                int64 seconds = 600;
                foreach (var node in work.result.get_array_member ("streams").get_elements ()) {
                    try {
                        var uri = Uri.parse (node.get_object ().get_string_member ("url"), UriFlags.NONE);
                        bool known_expiry = false;
                        foreach (string part in (uri.get_query () ?? "").split ("&")) if (part.has_prefix ("expire=")) {
                            known_expiry = true;
                            int64 expiry;
                            if (!int64.try_parse (part.substring (7), out expiry)) seconds = 0;
                            else seconds = int64.min (seconds, expiry - get_real_time () / 1000000 - 30);
                        }
                        if (!known_expiry) seconds = int64.min (seconds, 90);
                    } catch (Error ignored) { seconds = 0; }
                }
                warm.foreach_remove ((cache_key, entry) => { return entry.until <= get_monotonic_time (); });
                if (warm.size () >= 32) {
                    string? earliest = null;
                    foreach (string candidate in warm.get_keys ())
                        if (earliest == null || warm[candidate].until < warm[earliest].until) earliest = candidate;
                    if (earliest != null) warm.remove (earliest);
                }
                if (seconds > 0 && !work.result.get_boolean_member ("is_live"))
                    warm[key] = new WarmResolution (work.result, get_monotonic_time () + seconds * 1000000);
            } catch (Error e) { work.error = e; }
            work.mark_completed ();
            if (pending[key] == work) pending.remove (key);
        }
        public override async Json.Object request (string mode, string operation, string value,
                                                  Cancellable? cancel = null) throws Error {
            return yield request_page (mode, operation, value, null, cancel);
        }

        public override async Json.Object request_background (string mode, string operation, string value,
                                                              Json.Object? options = null, Cancellable? cancel = null) throws Error {
            if (is_browsing (operation)) return yield browse (mode, operation, value, options, cancel, true);
            return yield request_page (mode, operation, value, options, cancel);
        }

        public override async Json.Object retry_page (string mode, string operation, string value,
                                                      Json.Object? options = null, Cancellable? cancel = null) throws Error {
            if (is_browsing (operation)) return yield browse (mode, operation, value, options, cancel, false, true);
            return yield request_page (mode, operation, value, options, cancel);
        }

        public override async Json.Object request_page (string mode, string operation, string value,
                                                       Json.Object? options = null, Cancellable? cancel = null) throws Error {
            if (is_browsing (operation)) return yield browse (mode, operation, value, options, cancel);
            if (!(operation in new string[] {"resolve_music", "resolve_video"}))
                return yield call_helper (mode, operation, value, options, cancel);
            if (cancel != null) cancel.set_error_if_cancelled ();
            int64 height = options != null && options.has_member ("height") ? options.get_int_member ("height") : 1080;
            bool direct = options != null && options.has_member ("direct_audio") && options.get_boolean_member ("direct_audio");
            string key = "%s:%s:%lld:%s".printf (operation, value, height, direct.to_string ());
            if (options != null && options.has_member ("prefer_combined") && options.get_boolean_member ("prefer_combined"))
                key += ":combined";
            var cached = warm[key];
            if (cached != null && cached.until > get_monotonic_time ()) return cached.result;
            var work = pending[key];
            if (work == null || work.cancel.is_cancelled ()) {
                work = new PendingResolution (); pending[key] = work;
                resolve_once.begin (work, key, mode, operation, value, options);
            }
            work.users++;
            try {
                yield work.wait (cancel);
                if (cancel != null) cancel.set_error_if_cancelled ();
                if (work.error != null) throw work.error.copy ();
                return work.result;
            } finally {
                work.users--;
                if (work.users == 0 && !work.done) work.cancel.cancel ();
            }
        }
    }

    public class QueueTrack : Object {
        public Storage.Entry entry;
        public MediaItem item;
        public bool suggested;
        internal string? autoplay_origin { get { return entry.autoplay_origin; } }
        public QueueTrack (Storage.Entry entry, MediaItem item) {
            this.entry = entry; this.item = item; suggested = entry.autoplay_origin != null;
        }
    }

    public class PlaybackQueue : Object {
        private QueueTrack[] entries = {};
        private int selected_index = -1;
        private bool index_known;
        private string? selected;
        private bool shuffled;
        private string repeat = "off";
        public uint64 display_revision { get; private set; }
        public QueueTrack[] tracks {
            get { return entries; }
            set { entries = value; index_known = false; invalidate_display (); }
        }
        public string context = "queue";
        public string title = "";
        public string? current {
            get { return selected; }
            set {
                if (selected == value) return;
                selected = value; index_known = false; invalidate_display ();
            }
        }
        public double seconds;
        public bool shuffle {
            get { return shuffled; }
            set { if (shuffled != value) { shuffled = value; invalidate_display (); } }
        }
        public string repeat_mode {
            get { return repeat; }
            set { if (repeat != value) { repeat = value; invalidate_display (); } }
        }
        private string[] planned = {};
        private HashTable<string, bool> visited = new HashTable<string, bool> (str_hash, str_equal);
        private GenericArray<string> playback_history = new GenericArray<string> ();

        public int index () {
            if (!index_known) {
                index_known = true;
                selected_index = current == null ? -1 : entry_index (current);
            }
            return selected_index;
        }

        public int entry_index (string entry) {
            for (int i = 0; i < entries.length; i++) if (entries[i].entry.id == entry) return i;
            return -1;
        }

        internal void invalidate_display () { display_revision++; }

        internal string[] copy_plan () { return planned.copy (); }
        internal void restore_plan (string[] order) { planned = order.copy (); invalidate_display (); }

        public bool move_upcoming (string entry, int direction) {
            if (direction != -1 && direction != 1) return false;
            int[] order = upcoming (tracks.length, true);
            int position = -1;
            for (int i = 0; i < order.length; i++) if (tracks[order[i]].entry.id == entry) { position = i; break; }
            int neighbor = position + direction;
            if (position < 0 || neighbor < 0 || neighbor >= order.length) return false;
            move_upcoming_to (order, position, neighbor);
            return true;
        }

        // The indices in order can wrap around the current item or follow a
        // shuffle plan. Shift only those slots and publish the edit once.
        internal void move_upcoming_to (int[] order, int source, int target) {
            if (source == target) return;
            var moved = entries[order[source]];
            int step = source < target ? 1 : -1;
            for (int i = source; i != target; i += step)
                entries[order[i]] = entries[order[i + step]];
            entries[order[target]] = moved;
            if (shuffle) {
                planned = new string[order.length];
                for (int i = 0; i < order.length; i++) planned[i] = entries[order[i]].entry.id;
            }
            index_known = false; invalidate_display ();
        }

        internal void swap_tracks (int source, int target) {
            var track = entries[source]; entries[source] = entries[target]; entries[target] = track;
            index_known = false; invalidate_display ();
        }

        public Storage.QueueSnapshot snapshot () {
            var saved = new Storage.QueueSnapshot ();
            saved.context = context; saved.title = title;
            Storage.Entry[] entries = {};
            foreach (var track in tracks) entries += track.entry;
            saved.entries = entries;
            saved.current_entry = current;
            saved.seconds = current == null ? 0 : seconds;
            saved.shuffle = shuffle;
            saved.repeat_mode = repeat_mode;
            return saved;
        }

        public void select (int index, bool previous = false) {
            string next_entry = tracks[index].entry.id;
            if (current != null && current != next_entry) {
                int slot = previous ? previous_slot () : -1;
                if (slot >= 0 && playback_history[slot] == next_entry) {
                    playback_history.remove_range ((uint) slot, playback_history.length - (uint) slot);
                    if (shuffle) {
                        // Next retraces the path before continuing through the shuffle plan.
                        visited.remove (current);
                        string[] remaining = {current};
                        foreach (string entry in planned) if (entry != current) remaining += entry;
                        planned = remaining;
                    }
                } else {
                    if (playback_history.length == 10000) playback_history.remove_index (0);
                    playback_history.add (current);
                }
            }
            current = next_entry;
            selected_index = index; index_known = true;
            seconds = 0;
            visited[current] = true;
        }

        private int previous_slot () {
            for (int i = (int) playback_history.length - 1; i >= 0; i--) {
                string entry = playback_history[i];
                if (entry != current && entry_index (entry) >= 0) return i;
            }
            return -1;
        }

        internal int previous () {
            if (index () < 0) return -1;
            if (!shuffle) return index () - 1;
            int slot = previous_slot ();
            return slot < 0 ? -1 : entry_index (playback_history[slot]);
        }

        private bool unplayed (string entry) {
            return entry != current && !visited.contains (entry);
        }

        internal bool has_next () {
            if (tracks.length == 0) return false;
            if (repeat_mode == "all") return true;
            if (!shuffle) return index () + 1 < tracks.length;
            foreach (var track in tracks) if (unplayed (track.entry.id)) return true;
            return false;
        }

        // One shuffle cycle visits every occurrence once, including duplicate media.
        public int next (bool natural = false) {
            int selected = index ();
            if (tracks.length == 0) return -1;
            if (natural && repeat_mode == "one" && selected >= 0) return selected;
            if (!shuffle) {
                if (selected + 1 < tracks.length) return selected + 1;
                return repeat_mode == "all" ? 0 : -1;
            }
            if (current != null) visited[current] = true;
            int[] eligible = {};
            for (int i = 0; i < tracks.length; i++) if (unplayed (tracks[i].entry.id)) eligible += i;
            if (eligible.length == 0 && repeat_mode == "all") {
                visited.remove_all ();
                for (int i = 0; i < tracks.length; i++) if (i != selected || tracks.length == 1) eligible += i;
            }
            if (eligible.length == 0) return -1;
            foreach (string id in planned) foreach (int index in eligible)
                if (tracks[index].entry.id == id) return index;
            return eligible[Random.int_range (0, eligible.length)];
        }

        // A read-only client must not generate or change the shuffle plan.
        internal int[] peek_upcoming (int count) {
            if (!shuffle) return upcoming (count);
            int[] result = {};
            if (repeat_mode == "one") return result;
            foreach (string id in planned) {
                if (result.length >= count) break;
                int i = entry_index (id);
                if (i >= 0 && id != current && (unplayed (id) || repeat_mode == "all")) result += i;
            }
            return result;
        }

        // Planning never marks an occurrence played. Shuffle Next consumes the
        // same ordering that background preloading has prepared.
        public int[] upcoming (int count, bool include_unselected = false) {
            int[] result = {};
            int selected = index ();
            if (selected < 0) {
                if (include_unselected) for (int i = 0; i < tracks.length && result.length < count; i++) result += i;
                return result;
            }
            if (repeat_mode == "one") return result;
            if (!shuffle) {
                for (int step = 1; step < tracks.length && result.length < count; step++) {
                    int target = selected + step;
                    if (target >= tracks.length && repeat_mode != "all") break;
                    result += target % tracks.length;
                }
                return result;
            }
            var indices = new HashTable<string, int> (str_hash, str_equal);
            for (int i = 0; i < tracks.length; i++) indices[tracks[i].entry.id] = i + 1;
            bool next_cycle = repeat_mode == "all";
            foreach (var track in tracks) if (track.entry.id != current && !visited.contains (track.entry.id)) next_cycle = false;
            var chosen = new HashTable<string, bool> (str_hash, str_equal);
            foreach (string id in planned) {
                int index = indices[id] - 1;
                if (index >= 0 && id != current && (!visited.contains (id) || next_cycle) && result.length < count) {
                    result += index; chosen[id] = true;
                }
            }
            int[] remaining = new int[tracks.length];
            int available = 0;
            for (int i = 0; i < tracks.length; i++) {
                string id = tracks[i].entry.id;
                if (id != current && (!visited.contains (id) || next_cycle) && !chosen.contains (id)) remaining[available++] = i;
            }
            while (available > 0 && result.length < count) {
                int choice = Random.int_range (0, available);
                result += remaining[choice];
                remaining[choice] = remaining[--available];
            }
            string[] next_plan = {};
            var retained = new HashTable<string, bool> (str_hash, str_equal);
            foreach (int index in result) {
                string id = tracks[index].entry.id;
                next_plan += id; retained[id] = true;
            }
            // A preloader asking for one item must not discard the remaining
            // order already displayed or explicitly edited in the queue.
            foreach (string id in planned) if (indices.contains (id) && id != current &&
                (!visited.contains (id) || next_cycle) && !retained.contains (id)) next_plan += id;
            planned = next_plan;
            return result;
        }

        public void reset_shuffle (bool clear_history = true) {
            visited.remove_all (); planned = {};
            if (clear_history) playback_history = new GenericArray<string> ();
            invalidate_display ();
        }

        internal bool is_past (int position) {
            return shuffle ? tracks[position].entry.id != current && visited.contains (tracks[position].entry.id) : position < index ();
        }

        internal void forget_removed (GenericSet<string> removed) {
            removed.foreach ((id) => { visited.remove (id); });
        }
    }
}
