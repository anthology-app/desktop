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

    // Optional, read-only community services. No accounts, votes, cookies,
    // telemetry, or persistent response cache are used.
    public class CommunityService : Object {
        public signal void changed ();
        public bool sponsorblock { get; private set; }
        public bool dislikes { get; private set; }
        public bool dearrow_titles { get; private set; }
        public bool dearrow_thumbnails { get; private set; }
        public bool highlights { get; private set; }
        public string[] skip_categories { get; private set; default = {"sponsor"}; }
        public const string[] EXTRA_CATEGORIES = {"selfpromo", "interaction", "intro", "outro", "preview", "hook", "filler", "music_offtopic"};
        private Storage.Library library;
        private Soup.Session session = new Soup.Session.with_options ("timeout", 10, "user-agent", "Anthology", null);
        private Cancellable lifetime = new Cancellable ();
        private Cancellable sponsor_requests = new Cancellable ();
        private Cancellable dislike_requests = new Cancellable ();
        private Cancellable branding_requests = new Cancellable ();
        private RequestBudget branding_budget = new RequestBudget ();
        private HashTable<string, VideoBranding> branding_cache = new HashTable<string, VideoBranding> (str_hash, str_equal);
        private HashTable<string, bool> branding_pending = new HashTable<string, bool> (str_hash, str_equal);
        private int requests;
        private bool closing;

        public CommunityService (Storage.Library library) { this.library = library; }

        public async void restore () throws Error {
            yield library.run ((r) => {
                sponsorblock = r.state.setting ("sponsorblock") == "true";
                dislikes = r.state.setting ("return_youtube_dislike") == "true";
                dearrow_titles = r.state.setting ("dearrow_titles") == "true";
                dearrow_thumbnails = r.state.setting ("dearrow_thumbnails") == "true";
                highlights = r.state.setting ("sponsorblock_highlights") == "true";
                string[] categories = {"sponsor"};
                foreach (string category in EXTRA_CATEGORIES)
                    if (r.state.setting ("sponsorblock_" + category) == "true") categories += category;
                skip_categories = categories;
            });
        }

        public async void configure (bool skip_sponsors, bool show_dislikes, string[]? categories = null,
                                     bool? show_highlights = null, bool? titles = null, bool? thumbnails = null) throws Error {
            string[] selected = {"sponsor"};
            foreach (string category in categories ?? skip_categories)
                if (category != "sponsor" && !(category in EXTRA_CATEGORIES)) throw new IOError.INVALID_ARGUMENT ("Unknown SponsorBlock category");
            foreach (string category in EXTRA_CATEGORIES)
                if (category in (categories ?? skip_categories)) selected += category;
            bool next_highlights = show_highlights ?? highlights;
            bool next_titles = titles ?? dearrow_titles;
            bool next_thumbnails = thumbnails ?? dearrow_thumbnails;
            yield library.run ((r) => {
                r.state.set_setting ("sponsorblock", skip_sponsors ? "true" : "false");
                r.state.set_setting ("return_youtube_dislike", show_dislikes ? "true" : "false");
                r.state.set_setting ("dearrow_titles", next_titles ? "true" : "false");
                r.state.set_setting ("dearrow_thumbnails", next_thumbnails ? "true" : "false");
                r.state.set_setting ("sponsorblock_highlights", next_highlights ? "true" : "false");
                foreach (string category in EXTRA_CATEGORIES)
                    r.state.set_setting ("sponsorblock_" + category, category in selected ? "true" : "false");
            });
            // Changing one service must not cancel an in-flight request for the
            // other service: its current watch page may not request it again.
            if (sponsorblock != skip_sponsors || highlights != next_highlights ||
                string.joinv (",", skip_categories) != string.joinv (",", selected)) {
                sponsor_requests.cancel (); sponsor_requests = new Cancellable ();
            }
            if (dislikes != show_dislikes) {
                dislike_requests.cancel (); dislike_requests = new Cancellable ();
            }
            if (dearrow_titles != next_titles || dearrow_thumbnails != next_thumbnails) {
                branding_requests.cancel (); branding_requests = new Cancellable ();
                branding_cache.remove_all ();
            }
            skip_categories = selected; highlights = next_highlights;
            dearrow_titles = next_titles; dearrow_thumbnails = next_thumbnails;
            sponsorblock = skip_sponsors; dislikes = show_dislikes;
            changed ();
        }

        private async Json.Node scoped_request (string url, Cancellable cancel, Cancellable scope) throws Error {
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

        public virtual async Json.Node get_json (string url, Cancellable cancel) throws Error {
            var token = new Cancellable ();
            var scope = lifetime;
            ulong handler = cancel.connect (() => { token.cancel (); });
            ulong shutdown = scope.connect (() => { token.cancel (); });
            uint deadline = Timeout.add_seconds (15, () => { token.cancel (); return Source.REMOVE; });
            requests++;
            try {
                NetworkProxy.configure_session (session);
                var message = new Soup.Message ("GET", url);
                message.add_flags (Soup.MessageFlags.NO_REDIRECT);
                var input = yield session.send_async (message, Priority.LOW, token);
                try {
                    if (message.status_code == 404) return new Json.Node (Json.NodeType.NULL);
                    if (message.status_code != 200) throw new IOError.FAILED ("Community service unavailable");
                    var bytes = new ByteArray ();
                    while (true) {
                        var chunk = yield input.read_bytes_async (8192, Priority.LOW, token);
                        if (chunk.get_size () == 0) break;
                        if (bytes.len + chunk.get_size () > 512 * 1024)
                            throw new IOError.INVALID_DATA ("Community response exceeds limit");
                        bytes.append (chunk.get_data ());
                    }
                    bytes.append ({0});
                    var parser = new Json.Parser ();
                    parser.load_from_data ((string) bytes.data, bytes.len - 1);
                    return parser.get_root ().copy ();
                } finally { try { yield input.close_async (Priority.LOW, null); } catch (Error ignored) {} }
            } finally {
                var source = MainContext.default ().find_source_by_id (deadline);
                if (source != null) source.destroy ();
                if (handler != 0) cancel.disconnect (handler);
                if (shutdown != 0) scope.disconnect (shutdown);
                requests--;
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
            if (closing || !sponsorblock || !valid_id (id)) return {};
            string hash = Checksum.compute_for_string (ChecksumType.SHA256, id).substring (0, 4);
            string query = "?category=" + string.joinv ("&category=", skip_categories) + "&actionType=skip";
            if (highlights) query += "&category=poi_highlight&actionType=poi";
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
            var cached = branding_cache[id];
            return cached != null && get_monotonic_time () - cached.checked_at < 300000000 ? cached : null;
        }

        public async VideoBranding branding (string id, Cancellable cancel) throws Error {
            if (closing || !(dearrow_titles || dearrow_thumbnails) || !valid_id (id)) return new VideoBranding ();
            var scope = branding_requests;
            var token = new Cancellable ();
            ulong caller = cancel.connect (() => { token.cancel (); });
            ulong preference = scope.connect (() => { token.cancel (); });
            requests++;
            try {
                while (branding_pending.contains (id)) {
                    token.set_error_if_cancelled ();
                    Timeout.add (10, () => { branding.callback (); return Source.REMOVE; }); yield;
                }
                var cached = cached_branding (id);
                if (cached != null) return cached;
                var lease = yield branding_budget.acquire (token);
                try {
                    token.set_error_if_cancelled ();
                    while (branding_pending.contains (id)) {
                        token.set_error_if_cancelled ();
                        Timeout.add (10, () => { branding.callback (); return Source.REMOVE; }); yield;
                    }
                    cached = cached_branding (id);
                    if (cached != null) return cached;
                    branding_pending[id] = true;
                    try {
                        string hash = Checksum.compute_for_string (ChecksumType.SHA256, id).substring (0, 4);
                        VideoBranding result;
                        try { result = parse_branding (yield get_json ("https://sponsor.ajay.app/api/branding/" + hash, token), id); }
                        catch (Error e) { token.set_error_if_cancelled (); result = new VideoBranding (); }
                        token.set_error_if_cancelled ();
                        if (branding_cache.size () >= 128) branding_cache.remove_all ();
                        branding_cache[id] = result;
                        return result;
                    } finally { branding_pending.remove (id); }
                } finally { lease.release (); }
            } finally {
                if (caller != 0) cancel.disconnect (caller);
                if (preference != 0) scope.disconnect (preference);
                requests--;
            }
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
            var result = yield scoped_request ("https://returnyoutubedislikeapi.com/votes?videoId=" + id, cancel, dislike_requests);
            cancel.set_error_if_cancelled ();
            if (!dislikes) throw new IOError.CANCELLED ("Dislike estimates disabled");
            return parse_votes (result, id);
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
            closing = true; lifetime.cancel (); branding_requests.cancel (); session.abort ();
            branding_cache.remove_all ();
            while (requests > 0) { Timeout.add (10, () => { close.callback (); return Source.REMOVE; }); yield; }
        }
    }
}
