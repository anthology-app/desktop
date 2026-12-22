namespace Anthology {
    private class SubscriptionProgress : Object {
        public Storage.Creator creator;
        public string follow_id;
        public string? continuation;
        public bool exhausted;
        public int64 oldest_at = int64.MAX;
        public int64 due;
        public int failures;
        public int pages;
        public int resets;
        public bool durable;
        public uint64 used;
        public HashTable<string, bool> seen = new HashTable<string, bool> (str_hash, str_equal);
        public HashTable<string, bool> prefix = new HashTable<string, bool> (str_hash, str_equal);
        public SubscriptionProgress (Storage.Creator creator, string follow_id) {
            this.creator = creator; this.follow_id = follow_id;
        }
    }

    private class SubscriptionRow : Object {
        public string creator_id;
        public string follow_id;
        public MediaItem item;
        public SubscriptionRow (string creator_id, string follow_id, MediaItem item) {
            this.creator_id = creator_id; this.follow_id = follow_id; this.item = item;
        }
    }

    private class SubscriptionScope : Object {
        public Cancellable token = new Cancellable ();
        private Cancellable lifetime;
        private Cancellable? caller;
        private ulong lifetime_handler;
        private ulong caller_handler;
        public SubscriptionScope (Cancellable lifetime, Cancellable? caller) {
            this.lifetime = lifetime; this.caller = caller;
            var linked = token;
            lifetime_handler = lifetime.connect (() => { linked.cancel (); });
            if (caller != null) caller_handler = caller.connect (() => { linked.cancel (); });
        }
        public void close () {
            if (lifetime_handler != 0) { lifetime.disconnect (lifetime_handler); lifetime_handler = 0; }
            if (caller != null && caller_handler != 0) { caller.disconnect (caller_handler); caller_handler = 0; }
        }
    }

    private class SubscriptionBatch : Object {
        public Cancellable cancel = new Cancellable ();
        public int users;
        public bool done;
        public bool added;
        public Error? error;
        public string? channel;
    }

    // One visit owns its loaded rows and provider positions. Durable checkpoints
    // advance only over whole pages retained by the bounded local archive.
    public class SubscriptionPager : Object {
        public const int MAX_SESSION_ITEMS = 2000;
        public const int MAX_CHANNEL_PAGES = 100;
        public const int BATCH_REQUESTS = 2;
        private Storage.Library library;
        private Provider provider;
        private Cancellable lifetime = new Cancellable ();
        private HashTable<string, SubscriptionProgress> progress = new HashTable<string, SubscriptionProgress> (str_hash, str_equal);
        private HashTable<string, SubscriptionRow> session = new HashTable<string, SubscriptionRow> (str_hash, str_equal);
        private SubscriptionBatch? pending;
        private int operations;
        private uint64 sequence;
        private int page_limit = 50;
        private weak LibraryService? service;
        private ulong follow_handler;
        public bool working { get { return operations > 0; } }
        public bool has_more { get; private set; default = true; }
        public bool automatic { get; private set; default = true; }

        public SubscriptionPager (Storage.Library library, Provider provider) {
            this.library = library; this.provider = provider;
        }

        internal void observe (LibraryService service) {
            this.service = service;
            follow_handler = service.creator_follow_changed.connect ((id, kind, followed) => {
                if (kind != "channel") return;
                has_more = true;
                if (followed) return;
                if (pending != null && (id == "" || pending.channel == id)) pending.cancel.cancel ();
                foreach (var state in progress.get_values ()) if (id == "" || state.creator.service_id == id) {
                    string creator_id = state.creator.id;
                    session.foreach_remove ((key, row) => { return row.creator_id == creator_id; });
                }
            });
        }

        private static bool matches (MediaItem item, string query) {
            if (query == "" || Storage.SearchRepository.fold (item.title).contains (query) ||
                Storage.SearchRepository.fold (item.byline).contains (query)) return true;
            foreach (var creator in item.creators) if (Storage.SearchRepository.fold (creator.title).contains (query)) return true;
            return false;
        }

        private static int compare (MediaItem a, MediaItem b, string sort) {
            int order = 0;
            if (sort == "recent") {
                if (a.published_at != b.published_at) return a.published_at > b.published_at ? -1 : 1;
            } else {
                order = strcmp (Storage.SearchRepository.fold (sort == "creator" ? a.byline : a.title),
                    Storage.SearchRepository.fold (sort == "creator" ? b.byline : b.title));
                if (order == 0) order = strcmp (Storage.SearchRepository.fold (a.title), Storage.SearchRepository.fold (b.title));
            }
            return order == 0 ? strcmp (a.id, b.id) : order;
        }

        private static void rewind (SubscriptionProgress state) {
            state.continuation = null; state.exhausted = false; state.oldest_at = int64.MAX;
            state.pages = 0; state.durable = false; state.seen.remove_all ();
            state.prefix.remove_all ();
        }

        private void lose_checkpoint (SubscriptionProgress state) {
            // An evicted prefix may contain pages the user never displayed.
            // Keep a completed in-memory archive when all of its rows survive;
            // otherwise restart without losing the rows already on screen.
            foreach (string id in state.prefix.get_keys ()) if (!session.contains (state.creator.id + ":" + id)) {
                rewind (state); return;
            }
            state.durable = false;
        }

        // Reading a page never contacts YouTube. Session rows survive eviction
        // of their durable cache references and remain guarded by follow IDs.
        public async MediaItem[] page (string query = "", string sort = "recent", int limit = 100,
                                       int offset = 0, Cancellable? token = null) throws Error {
            if (limit < 1 || limit > 10000 || offset < 0 || offset > 100000 ||
                !(sort in new string[] {"recent", "title", "creator"}) || query.length > 4096 || !query.validate ())
                throw new IOError.INVALID_ARGUMENT ("Invalid subscription page");
            operations++;
            var scope = new SubscriptionScope (lifetime, token);
            try {
                var memberships = new HashTable<string, string> (str_hash, str_equal);
                var items = new HashTable<string, MediaItem> (str_hash, str_equal);
                var owners = new HashTable<string, GenericArray<SubscriptionRow>> (str_hash, str_equal);
                string[] durable = {};
                foreach (var state in progress.get_values ()) if (state.durable) durable += state.creator.id;
                var retained = new HashTable<string, bool> (str_hash, str_equal);
                // The initial recent page already has the SQL ordering. Only a
                // detached session or creator sort needs the full merge.
                bool first_window = session.size () == 0 && sort != "creator" && offset == 0;
                // Checking a persisted prefix also expires invalid groups and
                // touches its LRU timestamp. Keep that part on the writer.
                if (durable.length > 0) yield library.run ((r) => {
                    foreach (string id in durable) if (r.state.subscription_cursor (id) != null) retained[id] = true;
                }, scope.token);
                yield library.run_read ((r) => {
                    memberships = r.catalog.channel_memberships ();
                    var ownership = r.catalog.upload_owners ();
                    // Legacy relative dates are reconstructed after the SQL
                    // query and may sort ahead of rows with absolute dates.
                    if (first_window && sort == "recent" && r.catalog.has_relative_uploads ()) first_window = false;
                    int wanted = first_window ? int.min (limit, r.state.cache_limit ()) : r.state.cache_limit ();
                    for (int loaded = 0; loaded < wanted; loaded += 500) {
                        scope.token.set_error_if_cancelled ();
                        int count = int.min (500, wanted - loaded);
                        var cached = r.catalog.library_page ("video", "following", query, sort, count, loaded);
                        string[] ids = {};
                        foreach (var media in cached) ids += media.id;
                        var links = r.catalog.page_creators (ids);
                        foreach (var media in cached) {
                            var item = LibraryService.from_creators (media, "video",
                                links.contains (media.id) ? links[media.id].data : new Storage.Creator[0]);
                            items[item.id] = item;
                            var sources = new GenericArray<SubscriptionRow> ();
                            if (ownership.contains (media.id)) foreach (string owner in ownership[media.id]) {
                                string? follow = memberships[owner];
                                if (follow != null) sources.add (new SubscriptionRow (owner, follow, item));
                            }
                            owners[item.id] = sources;
                        }
                        if (cached.length < count) break;
                    }
                }, scope.token);
                foreach (string id in durable) {
                    var state = progress[id];
                    if (state != null && state.durable && !retained.contains (id)) lose_checkpoint (state);
                }
                session.foreach_remove ((key, row) => { return memberships[row.creator_id] != row.follow_id; });
                string folded = Storage.SearchRepository.fold (query);
                foreach (var row in session.get_values ()) if (matches (row.item, folded) && !items.contains (row.item.id))
                    items[row.item.id] = row.item;
                var sorted = new GenericArray<MediaItem> ();
                foreach (var item in items.get_values ()) sorted.add (item);
                sorted.sort_with_data ((a, b) => { return compare (a, b, sort); });
                MediaItem[] result = {};
                for (int i = offset; i < int.min ((int) sorted.length, offset + limit); i++) {
                    var item = sorted[i]; result += item;
                    var sources = owners[item.id];
                    if (sources != null) foreach (var row in sources) {
                        string key = row.creator_id + ":" + item.id;
                        if (session.size () < MAX_SESSION_ITEMS || session.contains (key)) session[key] = row;
                    }
                }
                has_more = memberships.size () > 0 && session.size () < MAX_SESSION_ITEMS;
                if (progress.size () > 0) {
                    bool unfinished = false;
                    foreach (var state in progress.get_values ()) if (memberships[state.creator.id] == state.follow_id && !state.exhausted) unfinished = true;
                    // A newly followed creator has no progress object yet.
                    foreach (string id in memberships.get_keys ()) if (progress[id] == null || progress[id].follow_id != memberships[id]) unfinished = true;
                    has_more = has_more && unfinished;
                }
                scope.token.set_error_if_cancelled ();
                return result;
            } finally { scope.close (); operations--; }
        }

        private async void synchronize (Cancellable token) throws Error {
            Storage.Creator[] creators = {};
            var memberships = new HashTable<string, string> (str_hash, str_equal);
            var checkpoints = new HashTable<string, Storage.SubscriptionCursor> (str_hash, str_equal);
            var prefixes = new HashTable<string, GenericArray<string>> (str_hash, str_equal);
            var frontiers = new HashTable<string, int64?> (str_hash, str_equal);
            int requested = 50;
            yield library.run ((r) => {
                requested = int.min (50, r.state.cache_limit () / 4);
                creators = r.catalog.follows ("channel");
                foreach (var creator in creators) {
                    token.set_error_if_cancelled ();
                    string? follow = r.catalog.follow_identity (creator.id);
                    if (follow == null) continue;
                    memberships[creator.id] = follow;
                    var checkpoint = r.state.subscription_cursor (creator.id);
                    if (checkpoint != null) {
                        checkpoints[creator.id] = checkpoint;
                        var ids = new GenericArray<string> ();
                        foreach (string id in r.state.subscription_history_ids (creator.id)) ids.add (id);
                        prefixes[creator.id] = ids;
                    }
                    int64 oldest = int64.MAX;
                    foreach (var media in r.state.feed (creator.id)) if (media.published_at > 0) oldest = int64.min (oldest, media.published_at);
                    frontiers[creator.id] = oldest;
                }
            }, token);
            page_limit = requested;
            progress.foreach_remove ((key, state) => { return memberships[key] != state.follow_id; });
            session.foreach_remove ((key, row) => { return memberships[row.creator_id] != row.follow_id; });
            foreach (var creator in creators) {
                string? follow = memberships[creator.id];
                if (follow == null) continue;
                var existing = progress[creator.id];
                if (existing != null) {
                    if (existing.durable && checkpoints[creator.id] == null) lose_checkpoint (existing);
                    continue;
                }
                var state = new SubscriptionProgress (creator, follow);
                var checkpoint = checkpoints[creator.id];
                if (checkpoint != null) {
                    state.continuation = checkpoint.continuation; state.exhausted = checkpoint.exhausted;
                    state.oldest_at = checkpoint.oldest_at > 0 ? checkpoint.oldest_at : 0;
                    state.durable = true;
                    foreach (string id in prefixes[creator.id]) state.prefix[id] = true;
                } else state.oldest_at = frontiers[creator.id] ?? int64.MAX;
                progress[creator.id] = state;
            }
            update_more ();
        }

        private void update_more () {
            has_more = false;
            if (session.size () >= MAX_SESSION_ITEMS) return;
            foreach (var state in progress.get_values ()) if (!state.exhausted) { has_more = true; break; }
        }

        private SubscriptionProgress? next_channel () {
            SubscriptionProgress? next = null;
            foreach (var state in progress.get_values ()) {
                if (state.exhausted || state.due > get_monotonic_time ()) continue;
                if (next == null || state.oldest_at > next.oldest_at ||
                    (state.oldest_at == next.oldest_at && (state.used < next.used ||
                        state.used == next.used && strcmp (state.creator.service_id, next.creator.service_id) < 0))) next = state;
            }
            return next;
        }

        private async bool fetch_page (SubscriptionProgress state, Cancellable token) throws Error {
            var options = new Json.Object (); options.set_int_member ("limit", page_limit);
            string? previous = state.continuation;
            if (previous != null) options.set_string_member ("continuation", previous);
            state.used = ++sequence;
            var response = yield provider.request_page ("video", "channel", state.creator.service_id, options, token);
            token.set_error_if_cancelled ();
            ResultValidator.validate (response, "channel");
            var values = response.get_array_member ("items");
            if (values.get_length () > 50) throw new HelperError.PROTOCOL ("Subscription page exceeds limit");
            string? next = response.get_null_member ("continuation") ? null : response.get_string_member ("continuation");
            bool complete = response.get_boolean_member ("complete") && next == null;
            bool broken = next == null && !complete || next != null && (next == previous || state.seen.contains (next));
            string? durable_next = broken ? null : next;
            MediaItem[] parsed = {};
            string[] unavailable = {};
            int64 oldest = state.oldest_at == int64.MAX ? 0 : state.oldest_at;
            foreach (var node in values.get_elements ()) {
                var item = new MediaItem.from_json (node.get_object ());
                if (item.unavailable) unavailable += item.id;
                if (!item.playable) continue;
                if (item.published_at > 0) oldest = oldest == 0 ? item.published_at : int64.min (oldest, item.published_at);
                parsed += item;
            }
            var existing = new HashTable<string, bool> (str_hash, str_equal);
            MediaItem[] saved_items = {};
            bool current = false;
            bool persisted = false;
            yield library.run_browsing ((r) => {
                if (r.catalog.follow_identity (state.creator.id) != state.follow_id) return;
                current = true;
                foreach (string id in unavailable) r.state.forget_cached_media (id);
                // Include all retained uploads in duplicate detection, even if
                // the UI currently filters them out or has not paged them yet.
                for (int offset = 0; ; offset += 500) {
                    var cached = r.catalog.library_page ("video", "following", "", "recent", 500, offset);
                    foreach (var media in cached) existing[media.service_id] = true;
                    if (cached.length < 500) break;
                }
                string[] ids = {};
                var seen = new HashTable<string, bool> (str_hash, str_equal);
                foreach (var item in parsed) {
                    token.set_error_if_cancelled ();
                    if (seen.contains (item.id)) continue;
                    seen[item.id] = true;
                    var known = r.catalog.find_media (item.id);
                    if (item.duration == null && known != null) item.duration = known.duration;
                    var media = LibraryService.save_item (r, item, "video");
                    r.catalog.link_creator (media.id, state.creator.id);
                    ids += media.id;
                    saved_items += LibraryService.load_item (r, media, "video");
                }
                // A broken continuation stops this visit, but cannot claim a
                // complete durable archive or skip an unretained page.
                persisted = r.state.cache_subscription_page (state.creator.id, state.follow_id, previous, durable_next, complete, ids, oldest);
            }, token);
            token.set_error_if_cancelled ();
            if (!current) { state.exhausted = true; return false; }
            string[] removed = {};
            foreach (var key in session.get_keys ()) if (session[key].item.id in unavailable) removed += key;
            foreach (string key in removed) session.remove (key);
            bool added = false;
            foreach (var row in session.get_values ()) existing[row.item.id] = true;
            foreach (var item in saved_items) {
                string key = state.creator.id + ":" + item.id;
                if (session.size () >= MAX_SESSION_ITEMS && !session.contains (key)) break;
                if (!existing.contains (item.id)) added = true;
                session[key] = new SubscriptionRow (state.creator.id, state.follow_id, item);
            }
            state.continuation = next; state.exhausted = complete || broken;
            state.durable = state.durable || persisted;
            if (persisted) foreach (var item in saved_items) state.prefix[item.id] = true;
            state.oldest_at = oldest; state.pages++; state.failures = 0;
            if (next != null) state.seen[next] = true;
            if (state.pages >= MAX_CHANNEL_PAGES) state.exhausted = true;
            update_more ();
            return added;
        }

        private async void run_batch (SubscriptionBatch work) {
            operations++;
            var scope = new SubscriptionScope (lifetime, work.cancel);
            try {
                yield synchronize (scope.token);
                automatic = true;
                SubscriptionProgress? recovery = null;
                for (int count = 0; count < BATCH_REQUESTS && has_more; count++) {
                    var state = recovery ?? next_channel (); recovery = null;
                    if (state == null) throw new IOError.WOULD_BLOCK ("Subscription requests are cooling down");
                    try {
                        work.channel = state.creator.service_id;
                        bool added = yield fetch_page (state, scope.token);
                        work.added = work.added || added;
                        if (added) break;
                    } catch (Error e) {
                        scope.token.set_error_if_cancelled ();
                        if (e is HelperError.INVALID_REQUEST && state.continuation != null && state.resets == 0) {
                            yield library.run ((r) => {
                                if (r.catalog.follow_identity (state.creator.id) == state.follow_id)
                                    r.state.reset_subscription_cursor (state.creator.id);
                            }, scope.token);
                            provider.invalidate_browsing ("video", "channel", state.creator.service_id);
                            state.continuation = null; state.exhausted = false; state.seen.remove_all ();
                            state.pages = 0; state.resets++; state.oldest_at = int64.MAX; recovery = state;
                            continue;
                        }
                        state.failures = int.min (state.failures + 1, 7);
                        state.due = get_monotonic_time () + int.min (1800, 30 * (1 << (state.failures - 1))) * (int64) 1000000;
                        throw e;
                    }
                }
                automatic = work.added && has_more;
            } catch (Error e) { work.error = e; automatic = false; }
            finally {
                scope.close (); update_more (); work.done = true;
                if (pending == work) pending = null;
                operations--;
            }
        }

        public async bool load_more (Cancellable? cancel = null) throws Error {
            lifetime.set_error_if_cancelled ();
            if (cancel != null) cancel.set_error_if_cancelled ();
            var work = pending;
            if (work == null || work.cancel.is_cancelled ()) {
                work = new SubscriptionBatch (); pending = work;
                run_batch.begin (work);
            }
            work.users++; operations++;
            try {
                while (!work.done) {
                    lifetime.set_error_if_cancelled ();
                    if (cancel != null) cancel.set_error_if_cancelled ();
                    Timeout.add (10, () => { load_more.callback (); return Source.REMOVE; }); yield;
                }
                lifetime.set_error_if_cancelled ();
                if (cancel != null) cancel.set_error_if_cancelled ();
                if (work.error != null) throw work.error.copy ();
                return work.added;
            } finally {
                work.users--; operations--;
                if (work.users == 0 && !work.done) work.cancel.cancel ();
            }
        }

        public void stop () {
            lifetime.cancel ();
            if (pending != null) pending.cancel.cancel ();
            if (service != null && follow_handler != 0) { service.disconnect (follow_handler); follow_handler = 0; }
        }

        public override void dispose () { stop (); base.dispose (); }
    }
}
