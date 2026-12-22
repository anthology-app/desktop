namespace Anthology {
    internal class PersonalizedSong : Object {
        public MediaItem item;
        public Storage.MusicTaste taste;
        public int score;
        public uint order;

        public PersonalizedSong (MediaItem item, Storage.MusicTaste taste, int score, uint order) {
            this.item = item;
            this.taste = taste;
            this.score = score;
            this.order = order;
        }
    }

    public class HomeCard : Object {
        public MediaItem item;
        public string reason;
        public bool discovery;
        public HomeCard (MediaItem item, string reason) { this.item = item; this.reason = reason; }
    }

    public class HomeFeed : Object {
        public HomeCard[] cards = {};
        public bool offline;
    }

    private class AutoplayCandidate : Object {
        public MediaItem item;
        public double score;
        public int order;
        public AutoplayCandidate (MediaItem item, double score, int order) {
            this.item = item; this.score = score; this.order = order;
        }
    }

    public class RecommendationService : Object {
        public signal void changed ();
        public Storage.Library library { get; private set; }
        public LibraryService? subscriptions { get; set; }
        private Provider provider;
        private Cancellable cancel = new Cancellable ();
        private bool closing;
        private int operations;
        private bool fetching;
        private int64 video_due;
        private int64 music_due;
        private bool video_offline;
        private bool music_offline;
        private string? video_seed;
        private string? music_seed;
        private uint64 generation;
        private int artwork_requests;
        private HashTable<string, bool> artwork_pending = new HashTable<string, bool> (str_hash, str_equal);
        private HashTable<string, string> creator_images = new HashTable<string, string> (str_hash, str_equal);
        private HashTable<string, int64?> artwork_due = new HashTable<string, int64?> (str_hash, str_equal);
        public const int REQUEST_LIMIT = 4;
        public const int AUTOPLAY_SEEDS = 3;
        public const int64 CACHE_AGE = 7 * 86400000000;
        private const int64 HOME_REFRESH_INTERVAL = 1800 * (int64) 1000000;
        private const int64 HOME_RETRY_INTERVAL = 60 * (int64) 1000000;

        public RecommendationService (Storage.Library library, Provider provider) {
            this.library = library; this.provider = provider;
        }

        public async string? creator_artwork (MediaItem creator, Cancellable? visibility = null) throws Error {
            if (closing) throw new IOError.CANCELLED ("Recommendations closed");
            if (MediaItem.valid_artwork_uri (creator.artwork_uri)) return creator.artwork_uri;
            if (!(creator.kind in new string[] {"artist", "channel"})) return null;
            string key = creator.kind + ":" + creator.id;
            operations++;
            try {
                while (artwork_pending.contains (key) || artwork_requests >= 2) {
                    cancel.set_error_if_cancelled ();
                    if (visibility != null) visibility.set_error_if_cancelled ();
                    Timeout.add (10, () => { creator_artwork.callback (); return Source.REMOVE; }); yield;
                }
                cancel.set_error_if_cancelled ();
                if (visibility != null) visibility.set_error_if_cancelled ();
                if (creator_images.contains (key)) return creator_images[key];
                if (artwork_due.contains (key) && artwork_due[key] > get_monotonic_time ()) return null;
                if (artwork_due.size () >= 128) { artwork_due.remove_all (); creator_images.remove_all (); }
                artwork_pending[key] = true; artwork_requests++;
                artwork_due[key] = get_monotonic_time () + 60 * (int64) 1000000;
                try {
                    string operation = creator.kind == "artist" ? "artist" : "channel_profile";
                    var response = yield provider.request (creator.kind == "artist" ? "music" : "video", operation, creator.id, cancel);
                    ResultValidator.validate (response, operation);
                    if (response.has_member ("id") && response.get_string_member ("id") != creator.id)
                        throw new HelperError.PROTOCOL ("Creator identity does not match request");
                    string? uri = response.has_member ("artwork_uri") && !response.get_null_member ("artwork_uri") ?
                        response.get_string_member ("artwork_uri") : null;
                    if (!MediaItem.valid_artwork_uri (uri)) return null;
                    yield library.run_browsing ((r) => { r.catalog.save_creator (creator.id, creator.kind, creator.title, uri); }, cancel);
                    creator_images[key] = uri;
                    return uri;
                } finally { artwork_pending.remove (key); artwork_requests--; }
            } finally { operations--; }
        }

        public async HomeFeed local_feed (string mode, string[] excluded = {}) throws Error {
            if (closing) throw new IOError.CANCELLED ("Recommendations closed");
            operations++;
            try {
                var result = new HomeFeed ();
                HomeCard[] cards = {};
                bool follow_failed = false;
                bool using_subscriptions = subscriptions != null;
                yield library.run_read ((r) => {
                    if (using_subscriptions) follow_failed = r.state.followed_refresh_failed (mode);
                    foreach (var suggestion in r.recommendations.rank (mode, excluded, 30, true)) {
                        var card = new HomeCard (LibraryService.load_item (r, suggestion.media, mode), suggestion.reason);
                        card.discovery = suggestion.discovery;
                        cards += card;
                    }
                }, cancel);
                result.cards = cards;
                result.offline = follow_failed || (mode == "music" ? music_offline : video_offline);
                return result;
            } finally { operations--; }
        }

        // Compare only well-described songs. Presentation labels do not define
        // a recording; live/remix/acoustic/version words remain in the title.
        public static bool same_recording (MediaItem first, MediaItem second) {
            double first_duration = first.duration ?? 0, second_duration = second.duration ?? 0;
            if (first.kind != "song" || second.kind != "song" || first.live || second.live ||
                first_duration <= 0 || second_duration <= 0 || !first_duration.is_finite () || !second_duration.is_finite () ||
                (first_duration - second_duration).abs () > double.min (3, double.min (first_duration, second_duration) * 0.02)) return false;
            bool shared_artist = false;
            foreach (var artist in first.creators) {
                if (!artist.id.has_prefix ("UC") || artist.id.length < 3) continue;
                foreach (var other in second.creators) if (artist.id == other.id) { shared_artist = true; break; }
                if (shared_artist) break;
            }
            if (!shared_artist) return false;
            string title = recording_title (first.title);
            return title != "" && title == recording_title (second.title);
        }

        private static string recording_title (string title) {
            string value = title.normalize (-1, NormalizeMode.NFKC).casefold ();
            try {
                value = new Regex ("[\\[(]\\s*(?:official\\s+(?:music\\s+)?(?:video|audio)|lyric(?:s|\\s+video)?|audio)\\s*[\\])]").replace (value, -1, 0, " ");
                value = new Regex ("[\\p{P}\\p{S}\\s]+").replace (value, -1, 0, " ");
            } catch (RegexError ignored) {}
            return value.strip ();
        }

        private static bool repeated_recording (MediaItem item, MediaItem[] avoided) {
            foreach (var previous in avoided) if (same_recording (item, previous)) return true;
            return false;
        }

        internal static async HomeCard[] personalized_related (Storage.Library library, Provider provider, string seed,
                                                                string[] excluded, int limit, bool exclude_recent,
                                                                Cancellable cancel, bool background = false) throws Error {
            var options = new Json.Object ();
            options.set_int_member ("limit", 40);
            var response = background ? yield provider.request_background ("music", "related", seed, options, cancel) :
                yield provider.request_page ("music", "related", seed, options, cancel);
            return yield rank_music_page (library, response, "related", excluded, limit, exclude_recent, false, cancel);
        }

        internal static async HomeCard[] rank_music_page (Storage.Library library, Json.Object response, string operation,
                                                         string[] excluded, int limit, bool exclude_recent,
                                                         bool require_taste, Cancellable cancel) throws Error {
            ResultValidator.validate (response, operation);
            var skip = new GenericSet<string> (str_hash, str_equal);
            foreach (string id in excluded) skip.add (id);
            var source = response.get_array_member ("items");
            var tracks = new Queue<PersonalizedSong> ();
            yield library.run ((r) => {
                bool use_history = !r.activity.history_paused ();
                for (uint i = 0; i < source.get_length () && i < 50; i++) {
                    var item = new MediaItem.from_json (source.get_object_element (i));
                    if (!item.playable || item.kind != "song" || item.live || !skip.add (item.id)) continue;
                    var taste = music_taste (r, item, use_history);
                    if (taste.blocked || (exclude_recent && taste.recent) ||
                        (require_taste && (taste.reason () == "related" || taste.score () < 15))) continue;
                    int score = 30 - (int) (i / 2) + taste.score ();
                    tracks.push_tail (new PersonalizedSong (item, taste, score, i));
                }
            }, cancel);
            tracks.sort ((a, b) => a.score == b.score ? (int) a.order - (int) b.order : b.score - a.score);
            HomeCard[] result = {};
            MediaItem[] selected = {};
            while (!tracks.is_empty () && result.length < limit) {
                var song = tracks.pop_head ();
                if (repeated_recording (song.item, selected)) continue;
                selected += song.item;
                result += new HomeCard (song.item, song.taste.reason ());
            }
            return result;
        }

        internal static Storage.MusicTaste music_taste (Storage.Repositories r, MediaItem item, bool use_history) throws Error {
            string[] artists = {};
            foreach (var creator in item.creators) {
                if (artists.length >= 24) break;
                artists += creator.id;
            }
            return r.mcp.music_taste (item.id, artists, use_history);
        }

        internal static bool feedback_blocks (Storage.Repositories r, Storage.Media media, string mode) throws Error {
            if (r.activity.is_dismissed (media.id, mode)) return true;
            foreach (var creator in r.catalog.creators_for_media (media.id))
                if (creator.kind == (mode == "music" ? "artist" : "channel") && r.activity.is_hidden (creator.id, mode)) return true;
            return false;
        }

        // Each request carries one public seed ID. Music stays with the current
        // seed, while Video can also draw from recent plays and the local library.
        public async HomeFeed autoplay (string mode, string[] seeds, string[] excluded = {},
                                        Cancellable? caller = null, MediaItem[] avoided = {}) throws Error {
            if (closing) throw new IOError.CANCELLED ("Recommendations closed");
            if (mode != "music" && mode != "video") throw new Storage.StorageError.INVALID ("Invalid recommendation mode");
            operations++;
            var request_cancel = new Cancellable ();
            ulong lifetime = cancel.connect (() => { request_cancel.cancel (); });
            ulong cancellation = caller == null ? 0 : caller.connect (() => { request_cancel.cancel (); });
            try {
                request_cancel.set_error_if_cancelled ();
                var result = new HomeFeed ();
                var candidates = new HashTable<string, AutoplayCandidate> (str_hash, str_equal);
                var visited = new HashTable<string, bool> (str_hash, str_equal);
                var blocked = new HashTable<string, bool> (str_hash, str_equal);
                foreach (string id in excluded) blocked[id] = true;
                Error? failure = null;
                int seed_limit = mode == "music" ? 1 : int.min (REQUEST_LIMIT, AUTOPLAY_SEEDS);
                int requests = 0, order = 0;
                foreach (string seed in seeds) {
                    if (requests >= seed_limit) break;
                    if (visited.contains (seed) || !Regex.match_simple ("^[A-Za-z0-9_-]{11}$", seed)) continue;
                    visited[seed] = true;
                    double weight = requests == 0 ? 120 : requests == 1 ? 60 : 30;
                    requests++;
                    try {
                        var response = yield provider.request (mode, "related", seed, request_cancel);
                        request_cancel.set_error_if_cancelled ();
                        ResultValidator.validate (response, "related");
                        var seen = new HashTable<string, bool> (str_hash, str_equal);
                        int position = 0;
                        foreach (var node in response.get_array_member ("items").get_elements ()) {
                            var item = new MediaItem.from_json (node.get_object ());
                            double score = weight / (1 + position++ * 0.1);
                            if (!item.playable || (mode == "music" && (item.kind != "song" || item.live)) ||
                                blocked.contains (item.id) || seen.contains (item.id) || repeated_recording (item, avoided)) continue;
                            seen[item.id] = true;
                            var existing = candidates[item.id];
                            if (existing == null) candidates[item.id] = new AutoplayCandidate (item, score, order++);
                            else existing.score += score;
                        }
                    } catch (Error e) {
                        request_cancel.set_error_if_cancelled ();
                        result.offline = true;
                        if (failure == null) failure = e.copy ();
                        PlaybackCoordinator.diagnostic (e);
                    }
                }
                var ranked = candidates.get_values ();
                ranked.sort ((a, b) => { return a.score > b.score ? -1 : a.score < b.score ? 1 : a.order - b.order; });
                HomeCard[] cards = {};
                MediaItem[] accepted = {};
                yield library.run_browsing ((r) => {
                    foreach (var candidate in ranked) {
                        var item = candidate.item;
                        if (repeated_recording (item, accepted)) continue;
                        var media = LibraryService.save_item (r, item, mode);
                        if (feedback_blocks (r, media, mode)) continue;
                        cards += new HomeCard (item, "related"); accepted += item;
                        if (cards.length == 30) break;
                    }
                    if (mode == "video" && cards.length == 0) foreach (var suggestion in r.recommendations.rank (mode, excluded, 50, true)) {
                        var item = LibraryService.load_item (r, suggestion.media, mode);
                        if (repeated_recording (item, avoided) || repeated_recording (item, accepted)) continue;
                        cards += new HomeCard (item, suggestion.reason); accepted += item;
                        if (cards.length == 30) break;
                    }
                }, request_cancel);
                request_cancel.set_error_if_cancelled ();
                if (cards.length == 0 && failure != null) throw failure;
                result.cards = cards;
                return result;
            } finally {
                if (cancellation != 0) caller.disconnect (cancellation);
                if (lifetime != 0) cancel.disconnect (lifetime);
                operations--;
            }
        }

        public async HomeFeed feed (string mode, bool refresh = false, string[] excluded = {}, string? seed = null) throws Error {
            if (closing) throw new IOError.CANCELLED ("Recommendations closed");
            operations++;
            try {
                // Serialize requests across both Home panes and autoplay.
                while (fetching && !closing) {
                    Timeout.add (10, () => { feed.callback (); return Source.REMOVE; }); yield;
                }
                cancel.set_error_if_cancelled ();
                fetching = true;
                try {
                    int64 due = mode == "music" ? music_due : video_due;
                    if (due == 0 && seed == null) {
                        Storage.RefreshCheck saved = null;
                        yield library.run ((r) => {
                            saved = r.state.refresh_check ("home." + mode);
                        }, cancel);
                        // Older builds recorded a one-minute retry without setting failures.
                        bool offline = saved.failures > 0 || saved.next_attempt - saved.checked_at == HOME_RETRY_INTERVAL;
                        int64 interval = offline ? HOME_RETRY_INTERVAL : HOME_REFRESH_INTERVAL;
                        int64 remaining = (saved.next_attempt - get_real_time ()).clamp (0, interval);
                        due = get_monotonic_time () + remaining;
                        if (mode == "music") { music_due = due; music_offline = offline; }
                        else { video_due = due; video_offline = offline; }
                    }
                    bool new_seed = seed != null && seed != (mode == "music" ? music_seed : video_seed);
                    if (refresh || new_seed || due <= get_monotonic_time ()) {
                        uint64 version = generation;
                        bool offline = yield fetch (mode, seed, refresh || new_seed, refresh);
                        if (version == generation) {
                            int64 interval = offline ? HOME_RETRY_INTERVAL : HOME_REFRESH_INTERVAL;
                            int64 next = get_monotonic_time () + interval;
                            if (mode == "music") { music_due = next; music_offline = offline; music_seed = seed; }
                            else { video_due = next; video_offline = offline; video_seed = seed; }
                            if (seed == null) yield library.run ((r) => {
                                var saved = new Storage.RefreshCheck ();
                                saved.checked_at = get_real_time ();
                                saved.next_attempt = saved.checked_at + interval;
                                saved.failures = offline ? 1 : 0;
                                r.state.save_refresh_check ("home." + mode, saved);
                            }, cancel);
                        }
                    }
                    return yield local_feed (mode, excluded);
                } finally { fetching = false; }
            } finally { operations--; }
        }

        private async bool fetch (string mode, string? anchor, bool foreground, bool refresh) throws Error {
            MediaItem[] seeds = {};
            Storage.Creator[] follows = {};
            var saved_content = subscriptions;
            yield library.run ((r) => {
                if (saved_content == null || refresh) {
                    foreach (var creator in r.catalog.follows (mode == "music" ? "artist" : "channel"))
                        if (!r.activity.is_hidden (creator.id, mode)) follows += creator;
                }
                foreach (var candidate in r.recommendations.rank (mode, {}, 10)) {
                    if (seeds.length == 2) break;
                    seeds += LibraryService.load_item (r, candidate.media, mode);
                }
            }, cancel);
            if (anchor != null) {
                MediaItem[] anchored = {new MediaItem (anchor, mode == "music" ? "song" : "video", "")};
                foreach (var item in seeds) if (item.id != anchor && anchored.length < 2) anchored += item;
                seeds = anchored;
            }
            uint64 version = generation;
            int requests = 0;
            bool offline = false;
            if (saved_content != null) {
                if (refresh) yield saved_content.refresh_home_follows (follows, cancel);
                else saved_content.refresh.begin ();
            } else foreach (var creator in follows) {
                if (requests >= 2 || version != generation) break;
                requests++;
                try { yield candidates (mode, mode == "music" ? "artist" : "channel", creator.service_id, foreground, creator); }
                catch (Error e) { cancel.set_error_if_cancelled (); offline = true; PlaybackCoordinator.diagnostic (e); }
            }
            // Newly followed libraries obtain seeds without history or likes.
            if (seeds.length == 0) yield library.run ((r) => {
                foreach (var suggestion in r.recommendations.rank (mode, {}, 2))
                    seeds += LibraryService.load_item (r, suggestion.media, mode);
            }, cancel);
            foreach (var item in seeds) {
                if (requests >= REQUEST_LIMIT || version != generation) break;
                requests++;
                try { yield candidates (mode, "related", item.id, foreground); }
                catch (Error e) { cancel.set_error_if_cancelled (); offline = true; PlaybackCoordinator.diagnostic (e); }
            }
            return offline;
        }

        private async void candidates (string mode, string operation, string id, bool foreground, Storage.Creator? creator = null) throws Error {
            uint64 version = generation;
            var response = foreground ? yield provider.request (mode, operation, id, cancel) :
                yield provider.request_background (mode, operation, id, null, cancel);
            if (version != generation) return;
            // The helper rejects recognized Shorts; validate again at this boundary.
            ResultValidator.validate (response, operation);
            MediaItem[] items = {};
            string[] unavailable = {};
            foreach (var node in response.get_array_member ("items").get_elements ()) {
                var item = new MediaItem.from_json (node.get_object ());
                if (item.playable) items += item;
                else if (item.unavailable) unavailable += item.id;
            }
            yield library.run_browsing ((r) => {
                foreach (string unavailable_id in unavailable) r.state.forget_cached_media (unavailable_id);
                foreach (var item in items) {
                    var media = LibraryService.save_item (r, item, mode);
                    if (creator != null) r.catalog.link_creator (media.id, creator.id);
                    r.state.cache ("home." + mode + "." + item.id, media.id, get_real_time () + CACHE_AGE);
                }
            }, cancel);
        }

        public async void feedback (MediaItem item, string mode, bool hide = false) throws Error {
            if (closing) return;
            operations++;
            try {
                yield library.run ((r) => {
                    var media = LibraryService.save_item (r, item, mode);
                    if (!hide) r.activity.dismiss_media (media.id, mode);
                    else if (mode == "video") {
                        var primary = item.primary_creator;
                        if (primary != null) {
                            var creator = r.catalog.save_creator (primary.id, "channel", primary.title, primary.artwork_uri);
                            r.activity.hide_creator (creator.id, mode);
                        }
                    } else foreach (var creator in r.catalog.creators_for_media (media.id))
                        if (creator.kind == "artist") r.activity.hide_creator (creator.id, mode);
                }, cancel);
                changed ();
            } finally { operations--; }
        }

        public async void reset () throws Error {
            if (closing) return;
            operations++;
            try {
                generation++;
                yield library.run ((r) => { r.activity.reset_feedback (); r.state.clear_recommendations (); }, cancel);
                video_due = music_due = 0;
                video_offline = music_offline = false;
                changed ();
            } finally { operations--; }
        }

        public async void clear_cache () throws Error {
            if (closing) return;
            operations++;
            try {
                generation++;
                provider.clear_browsing_cache ();
                yield library.run ((r) => { r.state.clear_cache (); }, cancel);
                video_due = music_due = 0;
                video_offline = music_offline = false;
                changed ();
            } finally { operations--; }
        }

        public async void close () {
            closing = true; cancel.cancel ();
            while (operations > 0) {
                Timeout.add (10, () => { close.callback (); return Source.REMOVE; }); yield;
            }
        }
    }
}
