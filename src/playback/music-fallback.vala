namespace Anthology {
    private class MusicFallbackEntry : Object {
        public MediaItem source;
        public MediaItem? candidate;
        public int64 until;
        public MusicFallbackEntry (MediaItem source, MediaItem? candidate, int64 until) {
            this.source = source; this.candidate = candidate; this.until = until;
        }
    }

    // Playback-only substitutions. The queue, library, history and cached audio
    // keep the requested song identity; expiring stream URLs stay in memory.
    public class MusicFallbackProvider : Provider {
        public const int MAX_CANDIDATES = 2;
        private const int MAX_ENTRIES = 64;
        private const int SUCCESS_SECONDS = 86400;
        private const int FAILURE_SECONDS = 3600;
        public uint fallback_timeout_ms { get; set; default = 20000; }
        private Provider upstream;
        private Storage.Library library;
        private HashTable<string, MusicFallbackEntry> entries = new HashTable<string, MusicFallbackEntry> (str_hash, str_equal);
        private HashTable<string, bool> bypass = new HashTable<string, bool> (str_hash, str_equal);
        private uint64 generation;

        public MusicFallbackProvider (Storage.Library library, Provider upstream) {
            this.library = library; this.upstream = upstream;
        }

        public override void invalidate_resolution (string operation, string value) {
            upstream.invalidate_resolution (operation, value);
            if (operation != "resolve_music") return;
            var entry = entries[value];
            if (entry != null && entry.candidate != null)
                upstream.invalidate_resolution (operation, entry.candidate.id);
            else {
                if (bypass.size () >= MAX_ENTRIES) bypass.remove_all ();
                entries.remove (value); bypass[value] = true;
                upstream.invalidate_browsing ("music", "music_alternatives", value);
            }
        }

        public override void invalidate_browsing (string mode, string operation, string value) {
            upstream.invalidate_browsing (mode, operation, value);
        }

        public override int64 retry_available_at (string mode) { return upstream.retry_available_at (mode); }

        public override async Json.Object retry_page (string mode, string operation, string value,
                                                      Json.Object? options = null, Cancellable? cancel = null) throws Error {
            if (operation == "resolve_music") return yield request_page (mode, operation, value, options, cancel);
            return yield upstream.retry_page (mode, operation, value, options, cancel);
        }

        public override void clear_browsing_cache () {
            generation++; entries.remove_all (); bypass.remove_all ();
            upstream.clear_browsing_cache ();
        }

        private static string cache_key (string id) { return "music-fallback." + id; }

        private async MusicFallbackEntry? lookup (string id, uint64 serial, Cancellable cancel) throws Error {
            if (bypass.contains (id)) return null;
            var entry = entries[id];
            if (entry != null && entry.until > get_real_time ()) return entry;
            entries.remove (id);
            try {
                yield library.run ((r) => {
                    string? cached = r.state.cached_media (cache_key (id));
                    var original = r.catalog.find_media (id);
                    if (cached == null || original == null) return;
                    var candidate = r.catalog.get_media (cached);
                    if (candidate.service_id != id && (candidate.music_kind ?? candidate.kind) != "song") return;
                    entry = new MusicFallbackEntry (LibraryService.load_item (r, original, "music"),
                        candidate.service_id == id ? null : LibraryService.load_item (r, candidate, "music"),
                        r.state.cache_expiry (cache_key (id)));
                }, cancel);
                if (entry != null && serial == generation) keep (id, entry);
            } catch (Error e) { if (e is IOError.CANCELLED) throw e; }
            return entry;
        }

        private void keep (string id, MusicFallbackEntry entry) {
            entries.foreach_remove ((key, value) => { return value.until <= get_real_time (); });
            if (entries.size () >= MAX_ENTRIES) entries.remove_all ();
            entries[id] = entry;
        }

        private async MusicFallbackEntry remember (MediaItem source, MediaItem? candidate, uint64 serial, Cancellable cancel) throws Error {
            int64 until = get_real_time () + (candidate == null ? FAILURE_SECONDS : SUCCESS_SECONDS) * (int64) 1000000;
            var entry = new MusicFallbackEntry (source, candidate, until);
            try {
                yield library.run_browsing ((r) => {
                    cancel.set_error_if_cancelled ();
                    if (serial != generation) return;
                    var saved = r.catalog.find_media (source.id);
                    if (saved != null) {
                        var known = LibraryService.load_item (r, saved, "music");
                        if (known.title.strip () == "" || known.title == known.id || known.title == _("YouTube Music track")) known.title = source.title;
                        if (known.byline == "") known.byline = source.byline;
                        if (known.creators.length == 0) known.creators = source.creators;
                        known.duration = known.duration ?? source.duration;
                        known.artwork_uri = known.artwork_uri ?? source.artwork_uri;
                        entry.source = known;
                    }
                    var original = LibraryService.save_item (r, entry.source, "music");
                    var target = candidate == null ? original : LibraryService.save_item (r, candidate, "music");
                    r.state.cache (cache_key (source.id), target.id, until);
                }, cancel);
            } catch (Error e) { if (e is IOError.CANCELLED) throw e; }
            cancel.set_error_if_cancelled ();
            if (serial == generation) { keep (source.id, entry); bypass.remove (source.id); }
            return entry;
        }

        private static Json.Object metadata (MediaItem source) {
            var item = new Json.Object ();
            item.set_string_member ("id", source.id); item.set_string_member ("kind", "song");
            item.set_string_member ("title", source.title); item.set_string_member ("byline", source.byline);
            item.set_boolean_member ("is_live", false); item.set_string_member ("shorts_status", "unknown");
            if (source.duration != null) item.set_double_member ("duration_seconds", source.duration);
            if (source.artwork_uri != null) item.set_string_member ("artwork_uri", source.artwork_uri);
            var creators = new Json.Array ();
            foreach (var artist in source.creators) {
                var creator = new Json.Object (); creator.set_string_member ("id", artist.id);
                creator.set_string_member ("name", artist.title); creators.add_object_element (creator);
            }
            item.set_array_member ("creators", creators);
            return item;
        }

        private async Json.Object resolve_candidate (MediaItem source, MediaItem candidate, Json.Object? options, Cancellable cancel) throws Error {
            var resolved = yield upstream.request_page ("music", "resolve_music", candidate.id, options, cancel);
            cancel.set_error_if_cancelled ();
            ResultValidator.validate (resolved, "resolve_music");
            if (resolved.get_string_member ("id") != candidate.id || resolved.get_string_member ("kind") != "song" ||
                resolved.get_boolean_member ("is_live") || resolved.has_member ("source_id"))
                throw new HelperError.PROTOCOL ("Invalid alternative recording identity");
            if (source.duration != null && resolved.has_member ("duration_seconds") && !resolved.get_null_member ("duration_seconds")) {
                var length = resolved.get_member ("duration_seconds");
                if (!(length.get_value_type () in new Type[] {typeof (int64), typeof (double)}) ||
                    !length.get_double ().is_finite () ||
                    (length.get_double () - source.duration).abs () > double.min (3, source.duration * 0.02))
                    throw new HelperError.UNAVAILABLE ("Alternative recording duration differs");
            }
            // Detach shared provider results before assigning the catalogue ID.
            var result = new Json.Object ();
            foreach (string field in resolved.get_members ()) result.set_member (field, resolved.get_member (field).copy ());
            result.set_string_member ("source_id", candidate.id);
            result.set_string_member ("id", source.id);
            result.set_object_member ("item", metadata (source));
            return result;
        }

        private static bool candidate_unavailable (Error e) {
            return e is HelperError.AGE_RESTRICTED || e is HelperError.UNAVAILABLE || e is HelperError.PROVIDER;
        }

        public override async Json.Object request (string mode, string operation, string value, Cancellable? cancel = null) throws Error {
            return yield request_page (mode, operation, value, null, cancel);
        }

        public override async Json.Object request_background (string mode, string operation, string value,
                                                              Json.Object? options = null, Cancellable? cancel = null) throws Error {
            return yield upstream.request_background (mode, operation, value, options, cancel);
        }

        public override async Json.Object request_page (string mode, string operation, string value,
                                                       Json.Object? options = null, Cancellable? caller = null) throws Error {
            if (mode != "music" || operation != "resolve_music")
                return yield upstream.request_page (mode, operation, value, options, caller);
            if (!Regex.match_simple ("^[A-Za-z0-9_-]{11}$", value)) throw new HelperError.INVALID_REQUEST ("Invalid song identity");
            if (caller != null) caller.set_error_if_cancelled ();
            var cancel = new Cancellable ();
            ulong handler = caller == null ? 0 : caller.connect (() => { cancel.cancel (); });
            uint timer = 0;
            bool timed_out = false;
            uint64 serial = generation;
            try {
                var entry = yield lookup (value, serial, cancel);
                if (entry == null) {
                    try {
                        var result = yield upstream.request_page (mode, operation, value, options, cancel);
                        bypass.remove (value);
                        return result;
                    }
                    catch (HelperError.AGE_RESTRICTED restricted) {}
                } else if (entry.candidate == null) throw new HelperError.AGE_RESTRICTED ("No matching public recording is available");
                timer = Timeout.add (fallback_timeout_ms, () => {
                    timer = 0; timed_out = true; cancel.cancel (); return Source.REMOVE;
                });
                var tried = new HashTable<string, bool> (str_hash, str_equal);
                tried[value] = true;
                int attempts = 0;
                if (entry != null && entry.candidate != null) {
                    tried[entry.candidate.id] = true; attempts++;
                    try { return yield resolve_candidate (entry.source, entry.candidate, options, cancel); }
                    catch (Error e) { if (!candidate_unavailable (e)) throw e; }
                    upstream.invalidate_browsing ("music", "music_alternatives", value);
                }
                var alternatives = yield upstream.request ("music", "music_alternatives", value, cancel);
                cancel.set_error_if_cancelled ();
                ResultValidator.validate (alternatives, "music_alternatives");
                MediaItem? source = entry == null ? null : entry.source;
                if (alternatives.has_member ("metadata")) {
                    source = new MediaItem.from_json (alternatives.get_object_member ("metadata"));
                    if (source.id != value || source.kind != "song" || source.live)
                        throw new HelperError.PROTOCOL ("Invalid original song metadata");
                }
                if (source != null) foreach (var node in alternatives.get_array_member ("items").get_elements ()) {
                    if (attempts >= MAX_CANDIDATES) break;
                    var candidate = new MediaItem.from_json (node.get_object ());
                    if (!Regex.match_simple ("^[A-Za-z0-9_-]{11}$", candidate.id) || !candidate.playable || candidate.kind != "song" || candidate.live || tried.contains (candidate.id)) continue;
                    tried[candidate.id] = true; attempts++;
                    try {
                        var result = yield resolve_candidate (source, candidate, options, cancel);
                        var remembered = yield remember (source, candidate, serial, cancel);
                        result.set_object_member ("item", metadata (remembered.source));
                        return result;
                    } catch (Error e) { if (!candidate_unavailable (e)) throw e; }
                }
                if (source == null) source = new MediaItem (value, "song", value);
                yield remember (source, null, serial, cancel);
                throw new HelperError.AGE_RESTRICTED ("No matching public recording is available");
            } catch (IOError.CANCELLED e) {
                if (timed_out && (caller == null || !caller.is_cancelled ()))
                    throw new HelperError.AGE_RESTRICTED ("Alternative recording lookup exceeded its deadline");
                throw e;
            } finally {
                if (timer != 0) Source.remove (timer);
                if (handler != 0) caller.disconnect (handler);
            }
        }
    }
}
