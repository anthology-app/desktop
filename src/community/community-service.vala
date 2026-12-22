namespace Anthology {
    public class SponsorSegment : Object {
        public double start;
        public double end;
        public double duration;
        public string category;
        public string action;
        public SponsorSegment (double start, double end, double duration, string category = "sponsor", string action = "skip") {
            this.start = start; this.end = end; this.duration = duration;
            this.category = category; this.action = action;
        }
    }

    public class VideoBranding : Object {
        public string? title;
        public double timestamp = -1;
        public int64 checked_at = get_monotonic_time ();
        public string? thumbnail_uri (string id) {
            if (!Regex.match_simple ("^[A-Za-z0-9_-]{11}$", id) || timestamp < 0 || !timestamp.is_finite ()) return null;
            return "https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=" + id + "&time=" + timestamp.to_string ();
        }
    }

    public class VoteCounts : Object {
        public int64 likes = -1;
        public int64 dislikes;
    }

    // Share a request before acquiring its network slot. Each consumer has
    // its own wake source so one disappearing tile cannot cancel another.
    private class CommunityLookup : Object {
        public Cancellable token = new Cancellable ();
        public VideoBranding? branding;
        public VoteCounts? votes;
        public int64 checked_at;
        public int failures;
        public bool done;
        public int consumers;
        public signal void completed ();

        public bool fresh () {
            bool hit = votes != null || (branding != null && (branding.title != null || branding.timestamp >= 0));
            int ttl = hit ? 300 : 45;
            if (failures > 0) ttl = 15 << (failures - 1);
            return get_monotonic_time () - (branding != null ? branding.checked_at : checked_at) < ttl * TimeSpan.SECOND;
        }

        public async void wait (Cancellable caller) throws Error {
            consumers++;
            try {
                if (!done) {
                    var wake = new Cancellable ();
                    ulong finished = completed.connect (() => { wake.cancel (); });
                    ulong cancelled = caller.connect (() => { wake.cancel (); });
                    var source = new CancellableSource (wake);
                    source.set_callback (() => { wait.callback (); return Source.REMOVE; });
                    source.attach (MainContext.ref_thread_default ());
                    yield;
                    if (cancelled != 0) caller.disconnect (cancelled);
                    disconnect (finished);
                }
                caller.set_error_if_cancelled ();
                token.set_error_if_cancelled ();
            } finally {
                if (--consumers == 0 && !done) token.cancel ();
            }
        }
    }

    private class CommunityPool : Object {
        public RequestBudget budget = new RequestBudget ();
        public HashTable<string, CommunityLookup> pending = new HashTable<string, CommunityLookup> (str_hash, str_equal);
        public HashTable<string, CommunityLookup> cache = new HashTable<string, CommunityLookup> (str_hash, str_equal);
        private Queue<string> order = new Queue<string> ();
        private uint capacity;

        public CommunityPool (uint capacity) { this.capacity = capacity; }

        public void remember (string id, CommunityLookup request) {
            if (!cache.contains (id)) {
                if (order.length >= capacity) cache.remove (order.pop_head ());
                order.push_tail (id);
            }
            cache[id] = request;
        }

        public void clear () {
            foreach (var request in pending.get_values ()) request.token.cancel ();
            pending.remove_all ();
            cache.remove_all ();
            order.clear_full (GLib.free);
        }
    }

    // Optional, read-only community services. No accounts, votes, cookies,
    // telemetry, or persistent response cache are used.
    public class CommunityService : Object {
        public signal void changed ();
        public signal void dislikes_changed ();
        public signal void branding_changed ();
        private signal void drained ();
        public bool sponsorblock { get; private set; }
        public bool dislikes { get; private set; }
        public bool dearrow_titles { get; private set; }
        public bool dearrow_thumbnails { get; private set; }
        public bool highlights { get; private set; }
        public string[] skip_categories { get; private set; default = {"sponsor"}; }
        public string[] manual_categories { get; private set; default = {}; }
        public const string[] ALL_CATEGORIES = {"sponsor", "selfpromo", "interaction", "intro", "outro", "preview", "hook", "filler", "music_offtopic"};
        public const string[] EXTRA_CATEGORIES = {"selfpromo", "interaction", "intro", "outro", "preview", "hook", "filler", "music_offtopic"};
        private Storage.Library library;
        private Soup.Session session = new Soup.Session.with_options ("timeout", 10, "max-conns", 5, "max-conns-per-host", 3, "user-agent", "Anthology", null);
        private Cancellable lifetime = new Cancellable ();
        private Cancellable sponsor_requests = new Cancellable ();
        private CommunityPool branding_pool = new CommunityPool (128);
        private CommunityPool votes_pool = new CommunityPool (64);
        private int64 sponsor_retry;
        private int64 votes_retry;
        private int requests;
        private bool closing;

        public CommunityService (Storage.Library library) { this.library = library; }

        public async void restore () throws Error {
            string[] categories = {}, manual = {};
            bool sponsors = false, estimates = false, titles = false, thumbnails = false, points = false;
            yield library.run ((r) => {
                sponsors = r.state.setting ("sponsorblock") == "true";
                estimates = r.state.setting ("return_youtube_dislike") == "true";
                titles = r.state.setting ("dearrow_titles") == "true";
                thumbnails = r.state.setting ("dearrow_thumbnails") == "true";
                points = r.state.setting ("sponsorblock_highlights") == "true";
                foreach (string category in ALL_CATEGORIES) {
                    if (r.state.setting ("sponsorblock_" + category) != "true") continue;
                    categories += category;
                    if (r.state.setting ("sponsorblock_manual_" + category) == "true") manual += category;
                }
            });
            apply_preferences (sponsors, estimates, categories, manual, points, titles, thumbnails);
        }

        public async void configure (bool skip_sponsors, bool show_dislikes, string[]? categories = null,
                                     bool? show_highlights = null, bool? titles = null, bool? thumbnails = null,
                                     string[]? manual = null) throws Error {
            string[] selected = {}, prompted = {};
            foreach (string category in categories ?? skip_categories)
                if (!(category in ALL_CATEGORIES)) throw new IOError.INVALID_ARGUMENT ("Unknown SponsorBlock category");
            foreach (string category in manual ?? manual_categories)
                if (!(category in ALL_CATEGORIES)) throw new IOError.INVALID_ARGUMENT ("Unknown manual category");
            foreach (string category in ALL_CATEGORIES) {
                if (!(category in (categories ?? skip_categories))) continue;
                selected += category;
                if (category in (manual ?? manual_categories)) prompted += category;
            }
            bool next_highlights = show_highlights ?? highlights;
            bool next_titles = titles ?? dearrow_titles;
            bool next_thumbnails = thumbnails ?? dearrow_thumbnails;
            yield library.run ((r) => {
                r.state.set_setting ("sponsorblock", skip_sponsors ? "true" : "false");
                r.state.set_setting ("return_youtube_dislike", show_dislikes ? "true" : "false");
                r.state.set_setting ("dearrow_titles", next_titles ? "true" : "false");
                r.state.set_setting ("dearrow_thumbnails", next_thumbnails ? "true" : "false");
                r.state.set_setting ("sponsorblock_highlights", next_highlights ? "true" : "false");
                foreach (string category in ALL_CATEGORIES) {
                    r.state.set_setting ("sponsorblock_" + category, category in selected ? "true" : "false");
                    r.state.set_setting ("sponsorblock_manual_" + category, category in prompted ? "true" : "false");
                }
            });
            apply_preferences (skip_sponsors, show_dislikes, selected, prompted, next_highlights, next_titles, next_thumbnails);
        }

        private void apply_preferences (bool sponsors, bool estimates, string[] selected, string[] manual,
                                        bool points, bool titles, bool thumbnails) {
            bool segment_options = sponsorblock != sponsors || highlights != points ||
                string.joinv (",", skip_categories) != string.joinv (",", selected);
            bool actions = string.joinv (",", manual_categories) != string.joinv (",", manual);
            bool vote_options = dislikes != estimates;
            bool branding_options = dearrow_titles != titles || dearrow_thumbnails != thumbnails;
            if (segment_options) {
                sponsor_requests.cancel (); sponsor_requests = new Cancellable ();
            }
            if (vote_options) votes_pool.clear ();
            if (branding_options) branding_pool.clear ();
            if (dearrow_thumbnails && !thumbnails) ArtworkCache.cancel_community ();
            skip_categories = selected; manual_categories = manual; highlights = points;
            dearrow_titles = titles; dearrow_thumbnails = thumbnails;
            sponsorblock = sponsors; dislikes = estimates;
            if (vote_options) dislikes_changed ();
            if (branding_options) branding_changed ();
            if (segment_options || actions || vote_options || branding_options) changed ();
        }

        private async Json.Node scoped_request (string url, Cancellable cancel, Cancellable scope) throws Error {
            requests++;
            var token = new Cancellable ();
            ulong caller = cancel.connect (() => { token.cancel (); });
            ulong preference = scope.connect (() => { token.cancel (); });
            try {
                var result = yield get_json (url, token);
                token.set_error_if_cancelled ();
                return result;
            } finally {
                if (caller != 0) cancel.disconnect (caller);
                if (preference != 0) scope.disconnect (preference);
                request_finished ();
            }
        }

        private static bool valid_id (string id) {
            if (id.length != 11) return false;
            for (int i = 0; i < id.length; i++) {
                char c = id[i];
                if (!(c.isalnum () || c == '_' || c == '-')) return false;
            }
            return true;
        }

        internal static int64 retry_delay (string? header) {
            int64 seconds = 0;
            if (header != null && header != "") {
                if (header[0].isdigit () && int64.try_parse (header, out seconds, null, 10))
                    return seconds.clamp (1, 86400);
                var date = Soup.date_time_new_from_http_string (header);
                if (date != null) return (date.to_unix () - new DateTime.now_utc ().to_unix ()).clamp (1, 86400);
            }
            return 60;
        }

        private void request_finished () {
            if (--requests == 0 && closing) drained ();
        }

        // JSON-GLib exposes strings through NUL-terminated APIs. Reject an
        // escaped NUL before it can truncate IDs or member names. The default
        // parser also accepts nonstandard octal escapes. Skip escaped slashes
        // in pairs so literal backslash text is preserved.
        private static bool has_escaped_nul (string payload) {
            int offset = 0;
            while ((offset = payload.index_of ("\\", offset)) >= 0) {
                char escape = payload[offset + 1];
                if (escape == '\0') break;
                if (escape == '0' || payload.offset (offset).has_prefix ("\\u0000")) return true;
                offset += 2;
            }
            return false;
        }

        private static bool votes_endpoint (string url) {
            return url.has_prefix ("https://returnyoutubedislikeapi.com/");
        }

        internal bool rate_limited (string url) {
            return get_monotonic_time () < (votes_endpoint (url) ? votes_retry : sponsor_retry);
        }

        public virtual async Json.Node get_json (string url, Cancellable cancel) throws Error {
            if (closing) throw new IOError.CANCELLED ("Community service closed");
            if (rate_limited (url)) throw new IOError.BUSY ("Community service rate limited");
            var token = new Cancellable ();
            var scope = lifetime;
            ulong handler = cancel.connect (() => { token.cancel (); });
            ulong shutdown = scope.connect (() => { token.cancel (); });
            uint deadline = Timeout.add_seconds (15, () => { token.cancel (); return Source.REMOVE; });
            requests++;
            try {
                NetworkProxy.configure_session (session);
                var message = new Soup.Message ("GET", url);
                message.add_flags (Soup.MessageFlags.NO_REDIRECT | Soup.MessageFlags.COLLECT_METRICS);
                var input = yield session.send_async (message, Priority.LOW, token);
                try {
                    if (message.status_code == 404) return new Json.Node (Json.NodeType.NULL);
                    if (message.status_code == 429 || message.status_code == 503) {
                        int64 delay = retry_delay (message.response_headers.get_one ("Retry-After"));
                        int64 until = get_monotonic_time () + delay * TimeSpan.SECOND;
                        if (votes_endpoint (url)) votes_retry = int64.max (votes_retry, until);
                        else sponsor_retry = int64.max (sponsor_retry, until);
                    }
                    if (message.status_code != 200) throw new IOError.FAILED ("Community service unavailable");
                    var bytes = new ByteArray ();
                    while (true) {
                        var chunk = yield input.read_bytes_async (8192, Priority.LOW, token);
                        if (chunk.get_size () == 0) break;
                        if (bytes.len + chunk.get_size () > 512 * 1024)
                            throw new IOError.INVALID_DATA ("Community response exceeds limit");
                        bytes.append (chunk.get_data ());
                    }
                    // An orderly early EOF can leave a parseable JSON prefix.
                    // Content-Length counts transferred bytes before decompression.
                    if (message.response_headers.get_encoding () == Soup.Encoding.CONTENT_LENGTH &&
                        message.get_metrics ().get_response_body_bytes_received () <
                            message.response_headers.get_content_length ())
                        throw new IOError.PARTIAL_INPUT ("Incomplete community response");
                    bytes.append ({0});
                    if (has_escaped_nul ((string) bytes.data))
                        throw new IOError.INVALID_DATA ("Invalid community response string");
                    var parser = new Json.Parser ();
                    parser.load_from_data ((string) bytes.data, bytes.len - 1);
                    var root = parser.get_root ();
                    if (root == null) throw new IOError.INVALID_DATA ("Empty community response");
                    return root.copy ();
                } finally { try { yield input.close_async (Priority.LOW, null); } catch (Error ignored) {} }
            } finally {
                var source = MainContext.default ().find_source_by_id (deadline);
                if (source != null) source.destroy ();
                if (handler != 0) cancel.disconnect (handler);
                if (shutdown != 0) scope.disconnect (shutdown);
                request_finished ();
            }
        }

        private static string? string_field (Json.Object obj, string key) {
            var node = obj.get_member (key);
            return node != null && node.get_value_type () == typeof (string) ? node.get_string () : null;
        }

        private static double number (Json.Node? node) {
            if (node == null || !(node.get_value_type () in new Type[] {typeof (int64), typeof (double)})) return -1;
            return node.get_double ();
        }

        public static SponsorSegment[] parse_segments (Json.Node root, string id, string[]? categories = null, bool highlights = false) {
            SponsorSegment[] segments = {};
            if (root.get_node_type () != Json.NodeType.ARRAY) return segments;
            foreach (var entry in root.get_array ().get_elements ()) {
                if (entry.get_node_type () != Json.NodeType.OBJECT) continue;
                var video = entry.get_object ();
                if (string_field (video, "videoID") != id) continue;
                var rows = video.get_member ("segments");
                if (rows == null || rows.get_node_type () != Json.NodeType.ARRAY) continue;
                foreach (var row in rows.get_array ().get_elements ()) {
                    if (segments.length >= 200) break;
                    if (row.get_node_type () != Json.NodeType.OBJECT) continue;
                    var obj = row.get_object ();
                    string? category = string_field (obj, "category");
                    string? action = string_field (obj, "actionType");
                    bool highlight = highlights && category == "poi_highlight" && action == "poi";
                    if (!highlight && (action != "skip" || !(category in (categories ?? new string[] {"sponsor"})))) continue;
                    var times = obj.get_member ("segment");
                    if (times == null || times.get_node_type () != Json.NodeType.ARRAY || times.get_array ().get_length () != 2) continue;
                    double start = number (times.get_array ().get_element (0));
                    double end = number (times.get_array ().get_element (1));
                    double duration = number (obj.get_member ("videoDuration"));
                    if (start.is_finite () && end.is_finite () && start >= 0 && (highlight ? end == start : end > start) && end <= 86400)
                        segments += new SponsorSegment (start, end, duration, category, action);
                }
            }
            return segments;
        }

        public async SponsorSegment[] sponsors (string id, Cancellable cancel) throws Error {
            if (closing || !sponsorblock || !valid_id (id) || (skip_categories.length == 0 && !highlights)) return {};
            string hash = Checksum.compute_for_string (ChecksumType.SHA256, id).substring (0, 4);
            string query = skip_categories.length > 0 ?
                "?category=" + string.joinv ("&category=", skip_categories) + "&actionType=skip" : "";
            if (highlights) query += (query == "" ? "?" : "&") + "category=poi_highlight&actionType=poi";
            var root = yield scoped_request ("https://sponsor.ajay.app/api/skipSegments/" + hash + query, cancel, sponsor_requests);
            return sponsorblock ? parse_segments (root, id, skip_categories, highlights) : new SponsorSegment[0];
        }

        private static bool trusted (Json.Object obj) {
            var locked = obj.get_member ("locked");
            double votes = number (obj.get_member ("votes"));
            return (locked != null && locked.get_value_type () == typeof (bool) && locked.get_boolean ()) ||
                (votes.is_finite () && votes >= 0);
        }

        public static VideoBranding parse_branding (Json.Node root, string id) {
            var result = new VideoBranding ();
            if (root.get_node_type () != Json.NodeType.OBJECT) return result;
            var video = root.get_object ().get_member (id);
            if (video == null || video.get_node_type () != Json.NodeType.OBJECT) return result;
            var obj = video.get_object ();
            foreach (string key in new string[] {"titles", "thumbnails"}) {
                var rows = obj.get_member (key);
                if (rows == null || rows.get_node_type () != Json.NodeType.ARRAY || rows.get_array ().get_length () == 0) continue;
                var node = rows.get_array ().get_element (0);
                if (node.get_node_type () != Json.NodeType.OBJECT) continue;
                var row = node.get_object ();
                var original = row.get_member ("original");
                if (!trusted (row) || original == null || original.get_value_type () != typeof (bool) || original.get_boolean ()) continue;
                if (key == "titles") {
                    string? title = string_field (row, "title");
                    if (title != null && title.validate () && title.length <= 4096) {
                        title = title.replace (">", "").replace ("\r", " ").replace ("\n", " ").strip ();
                        if (title != "") result.title = title;
                    }
                } else {
                    double timestamp = number (row.get_member ("timestamp"));
                    double duration = number (obj.get_member ("videoDuration"));
                    if (timestamp.is_finite () && timestamp >= 0 && timestamp < 86400 && (duration <= 0 || timestamp < duration))
                        result.timestamp = timestamp;
                }
            }
            return result;
        }

        public static bool valid_thumbnail_uri (string? uri) {
            return uri != null && Regex.match_simple (
                "\\Ahttps://dearrow-thumb\\.ajay\\.app/api/v1/getThumbnail\\?videoID=[A-Za-z0-9_-]{11}&time=[0-9]+(?:\\.[0-9]+)?\\z", uri);
        }

        // Let a newly opened view use an already resolved title before its
        // first frame, without briefly presenting the provider's title.
        public VideoBranding? cached_branding (string id) {
            if (closing || !(dearrow_titles || dearrow_thumbnails) || !valid_id (id)) return null;
            var cached = branding_pool.cache[id];
            return cached != null && cached.fresh () ? cached.branding : null;
        }

        private async void fetch (CommunityPool pool, CommunityLookup request, string id, bool deferred) {
            requests++;
            try {
                var lease = yield pool.budget.acquire (request.token, deferred);
                try {
                    if (pool == branding_pool) {
                        string hash = Checksum.compute_for_string (ChecksumType.SHA256, id).substring (0, 4);
                        var root = yield get_json ("https://sponsor.ajay.app/api/branding/" + hash, request.token);
                        request.branding = parse_branding (root, id);
                    } else {
                        var root = yield get_json ("https://returnyoutubedislikeapi.com/votes?videoId=" + id, request.token);
                        if (root.get_node_type () != Json.NodeType.NULL) request.votes = parse_votes (root, id);
                    }
                } finally { lease.release (); }
            } catch (Error e) {
                var previous = pool.cache[id];
                request.failures = previous == null ? 1 : int.min (previous.failures + 1, 4);
                if (pool == branding_pool) request.branding = new VideoBranding ();
            } finally {
                if (pool.pending[id] == request) {
                    pool.pending.remove (id);
                    if (!request.token.is_cancelled ()) {
                        request.checked_at = get_monotonic_time ();
                        pool.remember (id, request);
                    }
                }
                request.done = true;
                request.completed ();
                request_finished ();
            }
        }

        private async CommunityLookup lookup (CommunityPool pool, string id, Cancellable cancel, bool deferred) throws Error {
            cancel.set_error_if_cancelled ();
            var cached = pool.cache[id];
            if (cached != null && cached.fresh ()) return cached;
            var request = pool.pending[id];
            if (request == null || request.token.is_cancelled ()) {
                request = new CommunityLookup ();
                pool.pending[id] = request;
                fetch.begin (pool, request, id, deferred);
            } else if (!deferred) pool.budget.prioritize (request.token);
            // Fetch completion wakes each consumer on its own source. Keep
            // shutdown pending until those sources have also disconnected.
            requests++;
            try {
                yield request.wait (cancel);
                if (closing || pool.cache[id] != request) throw new IOError.CANCELLED ("Community request superseded");
                return request;
            } finally { request_finished (); }
        }

        public async VideoBranding branding (string id, Cancellable cancel, bool deferred = false) throws Error {
            if (closing || !(dearrow_titles || dearrow_thumbnails) || !valid_id (id)) return new VideoBranding ();
            return (yield lookup (branding_pool, id, cancel, deferred)).branding;
        }

        public static int64 parse_dislikes (Json.Node root, string id) throws Error {
            if (root.get_node_type () != Json.NodeType.OBJECT) throw new IOError.INVALID_DATA ("Dislikes unavailable");
            var obj = root.get_object ();
            var value = obj.get_member ("dislikes");
            if (string_field (obj, "id") != id || value == null || value.get_value_type () != typeof (int64) || value.get_int () < 0)
                throw new IOError.INVALID_DATA ("Invalid dislike estimate");
            return value.get_int ();
        }

        public async int64 dislike_count (string id, Cancellable cancel) throws Error {
            return (yield vote_counts (id, cancel)).dislikes;
        }

        public static VoteCounts parse_votes (Json.Node root, string id) throws Error {
            var counts = new VoteCounts ();
            counts.dislikes = parse_dislikes (root, id);
            var likes = root.get_object ().get_member ("likes");
            if (likes != null && likes.get_value_type () == typeof (int64) && likes.get_int () >= 0)
                counts.likes = likes.get_int ();
            return counts;
        }

        public async VoteCounts vote_counts (string id, Cancellable cancel) throws Error {
            if (closing || !dislikes || !valid_id (id)) throw new IOError.NOT_SUPPORTED ("Dislike estimates disabled");
            var request = yield lookup (votes_pool, id, cancel, false);
            if (request.votes == null) throw new IOError.FAILED ("Dislike estimate unavailable");
            return request.votes;
        }

        public static double skip_target (SponsorSegment[] segments, double position, double duration) {
            double target = position;
            // Repeated passes combine overlapping segments without seeking twice.
            for (int pass = 0; pass < segments.length; pass++) {
                double previous = target;
                foreach (var segment in segments) {
                    if (segment.action != "skip") continue;
                    if (duration > 0 && (segment.end > duration ||
                        (segment.duration > 0 && (segment.duration - duration).abs () > 2))) continue;
                    if (target >= segment.start && target < segment.end) target = segment.end;
                }
                if (previous == target) break;
            }
            return target;
        }

        public async void close () {
            closing = true;
            lifetime.cancel (); sponsor_requests.cancel ();
            branding_pool.clear (); votes_pool.clear ();
            if (dearrow_thumbnails) ArtworkCache.cancel_community ();
            session.abort ();
            if (requests > 0) {
                // The last request emits drained from its finally block.
                // Resume after its cancellation has reached the caller.
                var context = MainContext.ref_thread_default ();
                ulong handler = drained.connect (() => {
                    var resume = new IdleSource ();
                    resume.set_callback (() => { close.callback (); return Source.REMOVE; });
                    resume.attach (context);
                });
                yield;
                disconnect (handler);
            }
        }
    }
}
