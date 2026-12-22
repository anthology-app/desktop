namespace Anthology {
    // The receipt names the exact committed operation. Undo is accepted only
    // while that operation still owns the saved state, including after sync.
    public class LibraryActionReceipt : Object {
        public string message { get; private set; }
        internal string entity;
        internal string key;
        internal string version;
        internal string record_id;
        internal string service_id;
        internal string mode;
        internal bool previous;
        internal bool enabled;
        internal bool used;
        internal bool busy;

        internal LibraryActionReceipt (string message, string entity, string key, string version,
                                       string record_id, string service_id, string mode, bool previous, bool enabled) {
            this.message = message; this.entity = entity; this.key = key; this.version = version;
            this.record_id = record_id; this.service_id = service_id; this.mode = mode;
            this.previous = previous; this.enabled = enabled;
        }
    }

    public class RefreshJob : Object {
        public string id;
        public string mode;
        public string service_id;
        public bool mirror;
        public Storage.RefreshCheck state = new Storage.RefreshCheck ();
        public string? follow_identity;
        public Cancellable cancel = new Cancellable ();
        public bool force;
        internal ProviderCompletion? home_wait;
        public RefreshJob (string id, string mode, string service_id, bool mirror) {
            this.id = id; this.mode = mode; this.service_id = service_id; this.mirror = mirror;
        }

        internal void finish_home_wait () {
            var pending = home_wait;
            home_wait = null;
            pending?.mark_completed ();
        }
    }

    // One scheduler per application. At most two provider requests run concurrently;
    // each mirror accumulates a bounded snapshot in memory before one transaction.
    public class LibraryService : Object {
        public Storage.Library library { get; private set; }
        public signal void changed ();
        // Keep generic observers, but let views ignore unrelated refreshes.
        internal string? change_mode;
        internal int change_category = -1;
        internal string? change_playlist;

        private void publish (string section, int category, string? playlist = null) {
            var previous_mode = change_mode;
            var previous_category = change_category;
            var previous_playlist = change_playlist;
            change_mode = section;
            change_category = category;
            change_playlist = playlist;
            changed ();
            change_mode = previous_mode;
            change_category = previous_category;
            change_playlist = previous_playlist;
        }

        public signal void sidebar_pins_changed ();
        public signal void playlist_changed (string mode, string id);
        public signal void playlist_refresh_started (string id);
        public signal void creator_follow_changed (string service_id, string kind, bool followed);
        public signal void media_like_changed (string service_id, string mode, bool liked);
        public signal void action_completed (LibraryActionReceipt receipt);
        public signal void action_failed (string message);
        public DownloadManager? downloads { get; set; }
        private Provider provider;
        private HashTable<string, RefreshJob> jobs = new HashTable<string, RefreshJob> (str_hash, str_equal);
        private HashTable<string, RefreshJob> active = new HashTable<string, RefreshJob> (str_hash, str_equal);
        private Cancellable cancel = new Cancellable ();
        private uint timer;
        private bool scanning;
        private ProviderCompletion? scan_completion;
        private bool scan_pending;
        private bool manual_pending;
        private bool closing;
        private uint pump_timer;
        private int64 next_start;
        private string preferred_mode = "video";
        private int follow_operations;
        private int like_operations;
        private Storage.SidebarPin[] video_pins = {};
        private Storage.SidebarPin[] music_pins = {};
        private bool reading_pins;
        private bool pins_dirty;
        private int pin_operations;
        public bool working { get { return scanning || pump_timer != 0 || active.size () > 0 || follow_operations > 0 ||
            like_operations > 0 || reading_pins || pin_operations > 0; } }
        public const int MAX_PAGES = 100;

        public const int FRESH_SECONDS = 1800;

        public LibraryService (Storage.Library library, Provider provider) {
            this.library = library;
            this.provider = provider;
            changed.connect (refresh_sidebar_pin_targets);
            playlist_changed.connect ((mode, id) => {
                if (reading_pins || sidebar_has_pin (mode, "playlist", id)) refresh_sidebar_pins.begin ();
            });
            refresh_sidebar_pins.begin ();
        }

        private void refresh_sidebar_pin_targets () {
            if (video_pins.length > 0 || music_pins.length > 0 || reading_pins) refresh_sidebar_pins.begin ();
        }

        public unowned Storage.SidebarPin[] sidebar_pins (string mode) {
            return mode == "music" ? music_pins : video_pins;
        }

        public bool sidebar_has_pin (string mode, string kind, string target) {
            foreach (var pin in sidebar_pins (mode)) {
                if (pin.kind == kind && pin.target == target) return true;
            }
            return false;
        }

        private async void refresh_sidebar_pins () {
            if (closing) return;
            pins_dirty = true;
            if (reading_pins) return;
            reading_pins = true;
            try {
                do {
                    pins_dirty = false;
                    Storage.SidebarPin[] video_items = {}, music_items = {};
                    yield library.run_read ((r) => {
                        video_items = r.state.sidebar_pins ("video");
                        music_items = r.state.sidebar_pins ("music");
                    }, cancel, "sidebar-pins");
                    if (closing) return;
                    if (pins_dirty) continue;
                    video_pins = (owned) video_items;
                    music_pins = (owned) music_items;
                    sidebar_pins_changed ();
                } while (pins_dirty);
            } catch (Error e) {
                if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e);
            } finally { reading_pins = false; }
        }

        public async void set_sidebar_pin (string mode, string kind, string target, bool pinned) throws Error {
            if (closing) throw new IOError.CANCELLED ("Library service is closing");
            pin_operations++;
            try {
                yield library.run ((r) => { r.state.set_sidebar_pin (mode, kind, target, pinned); }, cancel);
                yield refresh_sidebar_pins ();
            } finally { pin_operations--; }
        }

        public SubscriptionPager create_subscription_pager () {
            var pager = new SubscriptionPager (library, provider);
            pager.observe (this);
            return pager;
        }

        public void notify_remote_commit () {
            // A wildcard asks visible controls to read their actual committed state.
            // No player or active queue is touched by remote library changes.
            foreach (string mode in new string[] {"video", "music"}) media_like_changed ("", mode, false);
            foreach (string kind in new string[] {"channel", "artist"}) creator_follow_changed ("", kind, false);
            changed ();
            refresh.begin ();
        }

        public async bool media_is_liked (MediaItem item, string mode, Cancellable? token = null) throws Error {
            if (closing) throw new IOError.CANCELLED ("Library service is closing");
            like_operations++;
            try {
                bool liked = false;
                yield library.run_read ((r) => {
                    var media = r.catalog.find_media (item.id);
                    liked = r.catalog.is_liked (media == null ? "" : media.id, mode);
                }, token ?? cancel);
                return liked;
            } finally { like_operations--; }
        }

        public async void set_media_liked (MediaItem item, string mode, bool enabled, Cancellable? token = null) throws Error {
            if (closing) throw new IOError.CANCELLED ("Library service is closing");
            if (!item.playable) throw new IOError.INVALID_ARGUMENT ("Only playable media can be liked");
            like_operations++;
            try {
                LibraryActionReceipt? receipt = null;
                yield library.run ((r) => {
                    var media = LibraryService.save_item (r, item, mode);
                    bool previous = r.catalog.is_liked (media.id, mode);
                    r.catalog.like (media.id, mode, enabled);
                    if (previous != enabled) {
                        string key = mode + ":youtube:" + media.service_id;
                        receipt = new LibraryActionReceipt (enabled ? _("Liked") : _("Like removed"),
                            "likes", key, action_version (r, "likes", key), media.id, media.service_id, mode, previous, enabled);
                    }
                }, token);
                if (!closing) {
                    media_like_changed (item.id, mode, enabled);
                    publish (mode, 1);
                    if (receipt != null) action_completed (receipt);
                }
            } finally { like_operations--; }
        }

        public async bool creator_is_followed (MediaItem item, Cancellable? token = null) throws Error {
            if (closing) throw new IOError.CANCELLED ("Library service is closing");
            follow_operations++;
            try {
                bool followed = false;
                yield library.run_read ((r) => { followed = r.catalog.is_followed (item.id, item.kind); }, token ?? cancel);
                return followed;
            } finally { follow_operations--; }
        }

        public async void set_creator_followed (MediaItem item, bool enabled, Cancellable? token = null) throws Error {
            if (closing) throw new IOError.CANCELLED ("Library service is closing");
            follow_operations++;
            try {
                LibraryActionReceipt? receipt = null;
                yield library.run ((r) => {
                    var creator = r.catalog.save_creator (item.id, item.kind, item.title, item.artwork_uri);
                    bool previous = r.catalog.follow_identity (creator.id) != null;
                    r.catalog.follow (creator.id, enabled);
                    if (previous != enabled) {
                        string key = "youtube:" + creator.kind + ":" + creator.service_id;
                        string text = creator.kind == "channel" ?
                            (enabled ? _("Subscribed") : _("Unsubscribed")) :
                            (enabled ? _("Followed") : _("Unfollowed"));
                        receipt = new LibraryActionReceipt (text, "follows", key, action_version (r, "follows", key),
                            creator.id, creator.service_id, creator.kind, previous, enabled);
                    }
                }, token);
                if (!closing) {
                    notify_follow (item.id, item.kind, enabled);
                    if (receipt != null) action_completed (receipt);
                }
            } catch (Error e) {
                if (!closing && !(e is IOError.CANCELLED)) action_failed (_("Could not update the follow or subscription"));
                throw e;
            } finally { follow_operations--; }
        }

        private static string action_version (Storage.Repositories r, string entity, string key) throws Error {
            var row = r.database.prepare ("SELECT op_id FROM sync_state WHERE entity=? AND record_key=?", {entity, key});
            return r.database.next (row) ? row.column_text (0) : "";
        }

        private void notify_follow (string id, string kind, bool enabled) {
            if (!enabled) foreach (var job in active.get_values ())
                if (!job.mirror && job.service_id == id && job.mode == (kind == "artist" ? "music" : "video")) job.cancel.cancel ();
            creator_follow_changed (id, kind, enabled); publish (kind == "artist" ? "music" : "video", 0); refresh.begin ();
        }

        public async bool undo_action (LibraryActionReceipt receipt) throws Error {
            if (closing) throw new IOError.CANCELLED ("Library service is closing");
            if (receipt.used || receipt.busy || receipt.version == "") return false;
            receipt.busy = true;
            bool follows = receipt.entity == "follows";
            if (follows) follow_operations++; else like_operations++;
            try {
                bool restored = false;
                yield library.run ((r) => {
                    if (action_version (r, receipt.entity, receipt.key) != receipt.version) return;
                    if (r.database.scalar ("SELECT count(*) FROM " + (follows ? "creators" : "media") + " WHERE id=?", {receipt.record_id}) != 1) return;
                    if (follows) {
                        bool current = r.catalog.follow_identity (receipt.record_id) != null;
                        if (current != receipt.enabled) return;
                        r.catalog.follow (receipt.record_id, receipt.previous);
                    } else {
                        if (r.catalog.is_liked (receipt.record_id, receipt.mode) != receipt.enabled) return;
                        r.catalog.like (receipt.record_id, receipt.mode, receipt.previous);
                    }
                    restored = true;
                });
                receipt.used = true;
                if (!closing && restored) {
                    if (follows) notify_follow (receipt.service_id, receipt.mode, receipt.previous);
                    else { media_like_changed (receipt.service_id, receipt.mode, receipt.previous); publish (receipt.mode, 1); }
                }
                return restored;
            } finally {
                receipt.busy = false;
                if (follows) follow_operations--; else like_operations--;
            }
        }

        public void start () {
            if (timer != 0 || closing) return;
            timer = Timeout.add_seconds (30, () => { refresh.begin (); return Source.CONTINUE; });
            refresh.begin ();
        }

        public async void refresh (bool manual = false) {
            if (closing) return;
            if (scanning) { scan_pending = true; manual_pending = manual_pending || manual; return; }
            scanning = true;
            var completion = new ProviderCompletion ();
            scan_completion = completion;
            RefreshJob[] found = {};
            try {
                yield library.run ((r) => {
                    foreach (string mode in new string[] {"video", "music"}) {
                        foreach (var p in r.playlists.list (mode))
                            if (p.is_mirror) found += new RefreshJob (p.id, mode, p.service_id, true);
                        foreach (var creator in r.catalog.follows (mode == "video" ? "channel" : "artist"))
                            found += new RefreshJob (creator.id, mode, creator.service_id, false);
                    }
                    foreach (var job in found) {
                        job.state = r.state.refresh_check (job.id);
                        if (!job.mirror) job.follow_identity = r.catalog.follow_identity (job.id);
                    }
                }, cancel);
                var retained = new HashTable<string, bool> (str_hash, str_equal);
                foreach (var job in found) {
                    retained[job.id] = true;
                    var previous = jobs[job.id];
                    if (previous == null || previous.follow_identity != job.follow_identity) {
                        previous?.finish_home_wait ();
                        jobs[job.id] = job;
                    } else if (!active.contains (job.id)) previous.state = job.state;
                    var retained_job = jobs[job.id];
                    if (manual && !active.contains (job.id)) retained_job.force = true;
                }
                jobs.foreach_remove ((key, job) => {
                    if (retained.contains (key)) return false;
                    job.finish_home_wait ();
                    return true;
                });
                foreach (var job in active.get_values ())
                    if (jobs[job.id] != job) job.cancel.cancel ();
            } catch (Error e) { if (!closing) PlaybackCoordinator.diagnostic (e); }
            scanning = false;
            if (scan_pending && !closing) {
                bool again = manual_pending; scan_pending = manual_pending = false;
                yield refresh (again);
            } else pump ();
            completion.mark_completed ();
        }

        internal async void refresh_home_follows (Storage.Creator[] follows, Cancellable token) throws Error {
            if (scanning) yield scan_completion.wait (token);
            else yield refresh ();
            token.set_error_if_cancelled ();
            if (closing) return;

            var candidates = new GenericArray<RefreshJob> ();
            int64 now = get_real_time ();
            foreach (var creator in follows) {
                var job = jobs[creator.id];
                if (job != null && (job.state.failures > 0 || job.state.next_attempt <= now || active[job.id] == job))
                    candidates.add (job);
            }
            candidates.sort_with_data ((a, b) => {
                int by_failures = b.state.failures - a.state.failures;
                return by_failures != 0 ? by_failures : strcmp (a.service_id, b.service_id);
            });
            // Keep Home's foreground creator budget and share any in-flight work.
            ProviderCompletion[] pending = {};
            for (uint i = 0; i < candidates.length && i < 2; i++) {
                var job = candidates[i];
                if (job.home_wait == null) job.home_wait = new ProviderCompletion ();
                pending += job.home_wait;
                if (active[job.id] != job) job.force = true;
            }
            if (pending.length == 0) return;
            pump ();
            foreach (var attempt in pending) yield attempt.wait (token);
        }

        public void prioritize (string mode) {
            preferred_mode = mode;
            pump ();
        }

        public bool playlist_refreshing (string id) {
            var job = jobs[id];
            return active.contains (id) || (job != null && job.mirror &&
                (job.force || job.state.next_attempt <= get_real_time ()));
        }

        public async void refresh_playlist (string id, bool manual = false, Cancellable? token = null) {
            if (closing || active.contains (id)) return;
            try {
                RefreshJob? target = null;
                yield library.run ((r) => {
                    var p = r.playlists.get_playlist (id);
                    if (p.is_mirror) {
                        target = new RefreshJob (p.id, p.mode, p.service_id, true);
                        target.state = r.state.refresh_check (p.id);
                        target.force = manual;
                    }
                }, token ?? cancel);
                if (target != null && (token == null || !token.is_cancelled ()) && !closing && !active.contains (id)) {
                    var previous = jobs[id];
                    if (previous != null) target.force = target.force || previous.force;
                    jobs[id] = target;
                    if (playlist_refreshing (id)) playlist_refresh_started (id);
                    pump ();
                }
            } catch (Error e) { if (!closing && !(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e); }
        }

        private void pump () {
            if (closing) return;
            if (pump_timer != 0) { Source.remove (pump_timer); pump_timer = 0; }
            var ordered = new GenericArray<RefreshJob> ();
            foreach (var job in jobs.get_values ()) ordered.add (job);
            ordered.sort_with_data ((a, b) => {
                if ((a.home_wait == null) != (b.home_wait == null)) return a.home_wait != null ? -1 : 1;
                int priority_a = (a.mode == preferred_mode ? 0 : 2) + (a.mirror ? 1 : 0);
                int priority_b = (b.mode == preferred_mode ? 0 : 2) + (b.mirror ? 1 : 0);
                if (priority_a != priority_b) return priority_a - priority_b;
                if (a.state.next_attempt != b.state.next_attempt) return a.state.next_attempt < b.state.next_attempt ? -1 : 1;
                return strcmp (a.id, b.id);
            });
            foreach (var job in ordered) {
                if (active.size () >= 2) break;
                if (active.contains (job.id) || (!job.force && job.state.next_attempt > get_real_time ())) continue;
                if (next_start > get_monotonic_time ()) {
                    pump_timer = Timeout.add ((uint) ((next_start - get_monotonic_time ()) / 1000 + 1), () => {
                        pump_timer = 0; pump (); return Source.REMOVE;
                    });
                    break;
                }
                next_start = get_monotonic_time () + 250000;
                active[job.id] = job;
                if (job.mirror) playlist_refresh_started (job.id);
                run_job.begin (job);
            }
        }

        private async void run_job (RefreshJob job) {
            bool success = false;
            try {
                success = job.mirror ? yield refresh_mirror (job) : yield refresh_feed (job);
            } catch (Error e) {
                if (!closing) {
                    PlaybackCoordinator.diagnostic (e);
                    if (job.mirror) {
                        string state = (e is HelperError.UNAVAILABLE) ? "unavailable" : "failed";
                        try { yield library.run ((r) => { r.playlists.refresh_failed (job.id, state); }, cancel); }
                        catch (Error ignored) {}
                    }
                }
            }
            if (!success) job.state.failures = int.min (job.state.failures + 1, 7);
            else { job.state.failures = 0; job.state.checked_at = get_real_time (); }
            int seconds = success ? FRESH_SECONDS : int.min (3600, 30 * (1 << job.state.failures));
            job.state.next_attempt = get_real_time () + seconds * (int64) 1000000;
            job.force = false;
            if (!closing && !job.cancel.is_cancelled ()) {
                try { yield library.run ((r) => { if (valid_job (r, job)) r.state.save_refresh_check (job.id, job.state); }, cancel); }
                catch (Error e) { if (!closing) PlaybackCoordinator.diagnostic (e); }
            }
            active.remove (job.id);
            job.finish_home_wait ();
            if (!closing) { publish (job.mode, job.mirror ? 3 : 0, job.mirror ? job.id : null); pump (); }
        }

        private static bool valid_job (Storage.Repositories r, RefreshJob job) throws Error {
            if (job.cancel.is_cancelled ()) return false;
            if (!job.mirror) return job.follow_identity != null && r.catalog.follow_identity (job.id) == job.follow_identity;
            try { return r.playlists.get_playlist (job.id).is_mirror; }
            catch (Storage.StorageError.NOT_FOUND e) { return false; }
        }

        public static string playlist_id (string input) throws Error {
            string identity = input.strip ();
            if (identity.contains ("://")) {
                var uri = Uri.parse (identity, UriFlags.ENCODED_QUERY);
                if (uri.get_scheme () != "https" || !(uri.get_host () in new string[] {"youtube.com", "www.youtube.com", "music.youtube.com"}) ||
                    uri.get_userinfo () != null || uri.get_query () == null)
                    throw new HelperError.INVALID_REQUEST ("Expected a public playlist URL or ID");
                var parameters = Uri.parse_params (uri.get_query ());
                identity = parameters["list"] ?? "";
            }
            if (identity.has_prefix ("VL")) identity = identity.substring (2);
            if (identity.length < 2 || identity.length > 256)
                throw new HelperError.INVALID_REQUEST ("Invalid playlist ID");
            for (int i = 0; i < identity.length; i++) {
                if (!identity[i].isalnum () && identity[i] != '_' && identity[i] != '-')
                    throw new HelperError.INVALID_REQUEST ("Invalid playlist ID");
            }
            return identity;
        }

        public static MediaItem load_item (Storage.Repositories r, Storage.Media media, string mode) throws Error {
            return from_creators (media, mode, r.catalog.creators_for_media (media.id));
        }

        internal static MediaItem from_creators (Storage.Media media, string mode, Storage.Creator[] linked) {
            var item = new MediaItem.from_media (media, mode);
            MediaItem[] creators = {};
            string linked_byline = "";
            foreach (var creator in linked) {
                if (creator.kind != (mode == "music" ? "artist" : "channel")) continue;
                var display_creator = new MediaItem (creator.service_id, creator.kind, creator.name);
                display_creator.artwork_uri = creator.artwork_uri;
                creators += display_creator;
                linked_byline += (linked_byline == "" ? "" : ", ") + creator.name;
            }
            item.creators = creators;
            if (item.byline == "") item.byline = linked_byline;
            return item;
        }

        internal static MediaItem restore_cached_artists (Storage.Repositories r, MediaItem item) throws Error {
            if (item.creators.length > 0) return item;
            var stored = r.catalog.find_media (item.id);
            if (stored == null) return item;
            var enriched = load_item (r, stored, "music");
            if (enriched.creators.length == 0) return item;
            enriched.kind = item.kind;
            enriched.title = item.title;
            enriched.artwork_uri = item.artwork_uri ?? enriched.artwork_uri;
            enriched.duration = item.duration ?? enriched.duration;
            return enriched;
        }

        public static Storage.Media save_item (Storage.Repositories r, MediaItem item, string mode) throws Error {
            var media = r.catalog.save_media (item.id, item.kind, item.title, item.duration, item.live, item.artwork_uri, item.view_count_text, item.published_text,
                item.published_at > 0 ? item.published_at : MediaItem.publication_time (item.published_text, get_real_time () / 1000000), item.byline, mode);
            foreach (var creator in item.creators) {
                var saved = r.catalog.save_creator (creator.id, mode == "music" ? "artist" : "channel", creator.title, creator.artwork_uri);
                r.catalog.link_creator (media.id, saved.id);
            }
            return media;
        }

        public static MediaItem[] newest_uploads (MediaItem[] items) {
            var sorted = new GenericArray<MediaItem> ();
            foreach (var item in items) sorted.add (item);
            sorted.sort ((a, b) => {
                if (a.published_at != b.published_at) return a.published_at > b.published_at ? -1 : 1;
                return strcmp (a.id, b.id);
            });
            MediaItem[] result = {};
            foreach (var item in sorted) result += item;
            return result;
        }

        private async bool refresh_feed (RefreshJob job) throws Error {
            string operation = job.mode == "video" ? "channel" : "artist";
            if (job.force) provider.invalidate_browsing (job.mode, operation, job.service_id);
            var page = job.force ? yield provider.request_page (job.mode, operation, job.service_id, null, job.cancel) :
                yield provider.request_background (job.mode, operation, job.service_id, null, job.cancel);
            yield store_feed (job, page);
            return true;
        }

        private async void store_feed (RefreshJob job, Json.Object page) throws Error {
            ResultValidator.validate (page, "feed");
            MediaItem[] items = {};
            string[] unavailable = {};
            foreach (var node in page.get_array_member ("items").get_elements ()) {
                var item = new MediaItem.from_json (node.get_object ());
                if (item.playable) items += item;
                else if (item.unavailable) unavailable += item.id;
            }
            yield library.run_browsing ((r) => {
                if (!valid_job (r, job)) return;
                foreach (string id in unavailable) r.state.forget_cached_media (id);
                var creator = r.catalog.get_creator (job.id);
                string name = page.has_member ("title") && page.get_string_member ("title").strip () != "" ?
                    page.get_string_member ("title") : creator.name;
                string? artwork_uri = page.has_member ("artwork_uri") && !page.get_null_member ("artwork_uri") ?
                    page.get_string_member ("artwork_uri") : creator.artwork_uri;
                r.catalog.save_creator (creator.service_id, creator.kind, name, artwork_uri);
                for (int index = items.length - 1; index >= 0; index--) {
                    var item = items[index];
                    var known = r.catalog.find_media (item.id);
                    if (known != null) {
                        if (item.duration == null) item.duration = known.duration;
                    }
                    var media = save_item (r, item, job.mode);
                    r.catalog.link_creator (media.id, job.id);
                    r.state.cache ("feed." + job.id + "." + item.id, media.id, get_real_time () + 90 * (int64) 86400000000);
                }
            }, job.cancel);
        }

        private async bool refresh_mirror (RefreshJob job) throws Error {
            Json.Object[] rows = {};
            string? continuation = null;
            string? title = null;
            bool complete = false;
            bool safe = true;
            int64 total = -1;
            int64 count = 0;
            var seen = new HashTable<string, bool> (str_hash, str_equal);
            for (int page_number = 0; page_number < MAX_PAGES; page_number++) {
                var options = new Json.Object ();
                if (continuation != null) options.set_string_member ("continuation", continuation);
                bool album = job.mode == "music" && job.service_id.has_prefix ("MPRE");
                if (job.force && page_number == 0) provider.invalidate_browsing (job.mode, album ? "album" : job.mode + "_playlist", job.service_id);
                string operation = album ? "album" : job.mode + "_playlist";
                var page = job.force ? yield provider.request_page (job.mode, operation, job.service_id, options, job.cancel) :
                    yield provider.request_background (job.mode, operation, job.service_id, options, job.cancel);
                ResultValidator.validate (page, operation);
                if (page.has_member ("total_items")) {
                    int64 reported = page.get_int_member ("total_items");
                    if (total >= 0 && total != reported) safe = false;
                    total = reported;
                }
                count += page.has_member ("source_count") ? page.get_int_member ("source_count") : page.get_array_member ("items").get_length ();
                if (page.has_member ("title") && title == null) title = page.get_string_member ("title");
                if (page.has_member ("snapshot_safe") && !page.get_boolean_member ("snapshot_safe")) safe = false;
                foreach (var node in page.get_array_member ("items").get_elements ()) rows += node.get_object ();
                continuation = page.get_null_member ("continuation") ? null : page.get_string_member ("continuation");
                if (continuation == null) { complete = page.get_boolean_member ("complete") && safe && (total < 0 || total == count); break; }
                if (seen.contains (continuation)) break;
                seen[continuation] = true;
            }
            if (!complete) {
                yield library.run ((r) => { r.playlists.refresh_failed (job.id, "incomplete"); }, cancel);
                return false;
            }
            yield library.run_timed ((r) => {
                if (!valid_job (r, job)) return;
                Storage.Entry[] entries = {};
                foreach (var row in rows) {
                    var item = new MediaItem.from_json (row);
                    string? upstream = row.has_member ("upstream_id") && !row.get_null_member ("upstream_id") ? row.get_string_member ("upstream_id") : null;
                    if (item.unavailable) entries += new Storage.Entry (null, upstream, true, item.title);
                    else if (item.playable) entries += new Storage.Entry (save_item (r, item, job.mode).id, upstream);
                    else throw new HelperError.PROTOCOL ("Unexpected playlist item");
                }
                var previous = r.playlists.get_playlist (job.id);
                r.playlists.apply_snapshot (job.id, new Storage.MirrorSnapshot (title ?? previous.title, entries, true));
            }, job.cancel, "playlist-refresh");
            return true;
        }

        public async void close () {
            closing = true;
            if (timer != 0) { Source.remove (timer); timer = 0; }
            if (pump_timer != 0) { Source.remove (pump_timer); pump_timer = 0; }
            cancel.cancel ();
            foreach (var job in jobs.get_values ()) job.finish_home_wait ();
            foreach (var job in active.get_values ()) job.cancel.cancel ();
            while (working) {
                Timeout.add (10, () => { close.callback (); return Source.REMOVE; });
                yield;
            }
        }
    }
}
