namespace Anthology.Storage {
    public class SidebarPin : Object {
        public string kind { get; private set; }
        public string target { get; private set; }
        public string title { get; private set; }

        internal SidebarPin (string kind, string target, string title) {
            this.kind = kind; this.target = target; this.title = title;
        }
    }

    public class StateRepository : Object {
        private Database db;
        public const int CACHE_LIMIT = 512;
        private bool collection_pending;
        internal StateRepository (Database db) { this.db = db; }

        public SidebarPin[] sidebar_pins (string mode) throws Error {
            Rules.mode (mode);
            var rows = db.prepare ("""
                SELECT 'playlist', p.id, p.title, s.id AS position
                FROM sidebar_pins s JOIN playlists p ON p.id=s.playlist_id WHERE p.mode=?
                UNION ALL
                SELECT c.kind, c.service_id, c.name, s.id
                FROM sidebar_pins s JOIN follows f ON f.id=s.follow_id
                JOIN creators c ON c.id=f.creator_id WHERE c.kind=?
                ORDER BY position
                """, {mode, mode == "music" ? "artist" : "channel"});
            SidebarPin[] pins = {};
            while (db.next (rows)) pins += new SidebarPin (rows.column_text (0), rows.column_text (1), rows.column_text (2));
            return pins;
        }

        public void set_sidebar_pin (string mode, string kind, string target, bool pinned) throws Error {
            Rules.mode (mode);
            string column;
            string lookup;
            if (kind == "playlist") {
                column = "playlist_id";
                lookup = "SELECT id FROM playlists WHERE id=? AND mode=?";
            } else {
                if (kind != (mode == "music" ? "artist" : "channel"))
                    throw new StorageError.INVALID ("Invalid sidebar pin kind");
                column = "follow_id";
                lookup = """
                    SELECT f.id FROM follows f JOIN creators c ON c.id=f.creator_id
                    WHERE c.service_id=? AND c.kind=? AND c.provider='youtube'
                    """;
            }
            string?[] values = {target, kind == "playlist" ? mode : kind};
            if (pinned) {
                var row = db.prepare (lookup, values);
                if (!db.next (row)) throw new StorageError.NOT_FOUND ("Sidebar pin target does not exist");
                db.write ("INSERT INTO sidebar_pins(" + column + ") VALUES(?) ON CONFLICT DO NOTHING", {row.column_text (0)});
            } else {
                db.write ("DELETE FROM sidebar_pins WHERE " + column + " IN (" + lookup + ")", values);
            }
        }

        private string default_value (string key) throws Error {
            switch (key) {
                // Each history preference inherits the former shared switch
                // until explicitly changed, preserving existing privacy choices.
                case "playback_history_paused": case "search_history_paused": return setting ("history_paused");
                case "history_paused": case "live_search_suggestions": case "music_normalization": case "proxy_auth": case "autoplay_video": case "autoplay_music": case "close_to_tray":
                case "sponsorblock": case "return_youtube_dislike": case "theater_mode": case "subtitle_enabled": case "window_maximized": return "false";
                case "dearrow_titles": case "dearrow_thumbnails": case "sponsorblock_highlights":
                case "sponsorblock_selfpromo": case "sponsorblock_interaction": case "sponsorblock_intro": case "sponsorblock_outro":
                case "sponsorblock_preview": case "sponsorblock_hook": case "sponsorblock_filler": case "sponsorblock_music_offtopic": return "false";
                case "sponsorblock_sponsor": return "true";
                case "sponsorblock_manual_sponsor": case "sponsorblock_manual_selfpromo": case "sponsorblock_manual_interaction":
                case "sponsorblock_manual_intro": case "sponsorblock_manual_outro": case "sponsorblock_manual_preview":
                case "sponsorblock_manual_hook": case "sponsorblock_manual_filler": case "sponsorblock_manual_music_offtopic": return "false";
                case "mcp_permissions": return "0";
                case "navigation_rail": case "mcp_enabled": case "welcome_seen": return "false";
                case "hardware_decoding": case "video_previews": case "music_cache_enabled": case "remember_playback": case "remember_queue": return "true";
                case "music_cache_mib": return "1024";
                case "music_cache_songs":
                    // Translate an explicitly saved byte budget once the new
                    // setting is saved. This estimate only seeds the control;
                    // the cache itself enforces a real, distinct-song count.
                    var legacy = db.prepare ("SELECT value FROM settings WHERE id='music_cache_mib'");
                    if (db.next (legacy)) return ((int.parse (legacy.column_text (0)) + 3) / 4).clamp (0, 10000).to_string ();
                    return "250";
                case "window_section": case "last_playback_mode": return "video";
                case "proxy_mode": return "system";
                case "proxy_endpoint": return "";
                case "video_queue_context": return "queue";
                case "video_queue_title": return "";
                case "subtitle_language": return "";
                case "window_width": return "1240";
                case "window_height": return "820";
                case "music_preload": return "1";
                case "artwork_cache_mib": return "128";
                case "artwork_cache_images":
                    var legacy_artwork = db.prepare ("SELECT value FROM settings WHERE id='artwork_cache_mib'");
                    // The old disk policy capped images at twice the MiB value.
                    if (db.next (legacy_artwork)) return (int.parse (legacy_artwork.column_text (0)) * 2).clamp (0, 10000).to_string ();
                    return "256";
                case "metadata_cache_entries": return "512";
                case "playback_height": case "download_height": return "1080";
                case "download_audio": return "best";
                case "download_music_directory": return Path.build_filename (Environment.get_user_data_dir (), "anthology", "downloads", "music");
                case "download_video_directory": return Path.build_filename (Environment.get_user_data_dir (), "anthology", "downloads", "videos");
                case "download_directory": return Path.build_filename (Environment.get_user_data_dir (), "anthology", "downloads");
                default: throw new StorageError.INVALID ("Unknown setting");
            }
        }

        public string setting (string key) throws Error {
            string fallback = default_value (key);
            var row = db.prepare ("SELECT value FROM settings WHERE id=?", {key});
            return db.next (row) ? row.column_text (0) : fallback;
        }

        public void set_setting (string key, string value) throws Error {
            default_value (key);
            if (key == "mcp_permissions") {
                int mask;
                if (!int.try_parse (value, out mask) || value != mask.to_string () || mask < 0 || mask > 15)
                    throw new StorageError.INVALID ("Invalid MCP permissions");
            } else if (key == "proxy_mode") {
                if (!(value in new string[] {"system", "direct", "custom"})) throw new StorageError.INVALID ("Invalid proxy mode");
            } else if (key == "proxy_endpoint") {
                if (value != "") {
                    Uri endpoint;
                    try { endpoint = Uri.parse (value, UriFlags.NONE); }
                    catch (Error e) { throw new StorageError.INVALID ("Invalid proxy endpoint"); }
                    if (value.length > 1024 || !value.validate () || endpoint.get_scheme () != "http" ||
                        (endpoint.get_host () ?? "") == "" || endpoint.get_userinfo () != null ||
                        endpoint.get_query () != null || endpoint.get_fragment () != null ||
                        !(endpoint.get_path () in new string[] {"", "/"}) || endpoint.get_port () == 0 || endpoint.get_port () > 65535)
                        throw new StorageError.INVALID ("Proxy requires an HTTP origin without credentials");
                }
            } else if (key == "download_directory" || key == "download_music_directory" || key == "download_video_directory") {
                if (!Path.is_absolute (value) || value.contains ("://") || value.length > 4096 || !value.validate ())
                    throw new StorageError.INVALID ("Download directory must be an absolute local path");
            } else if (key == "video_queue_context") {
                if (!(value in new string[] {"single", "queue", "playlist"}))
                    throw new StorageError.INVALID ("Invalid video queue context");
            } else if (key == "video_queue_title") {
                Rules.text (value);
            } else if (key == "subtitle_language") {
                if (value.length > 64 || !value.validate ()) throw new StorageError.INVALID ("Invalid subtitle language");
                foreach (char c in value.to_utf8 ())
                    if (!c.isalnum () && c != '-' && c != '_') throw new StorageError.INVALID ("Invalid subtitle language");
            } else if (key == "window_width" || key == "window_height") {
                int size;
                if (!int.try_parse (value, out size) || value != size.to_string () || size < (key == "window_width" ? 360 : 420) || size > 8192)
                    throw new StorageError.INVALID ("Invalid window dimension");
            } else if (key == "window_section" || key == "last_playback_mode") {
                Rules.mode (value);
            } else if (key == "music_cache_songs" || key == "artwork_cache_images") {
                int limit;
                if (!int.try_parse (value, out limit) || value != limit.to_string () || limit < 0 || limit > 10000)
                    throw new StorageError.INVALID ("Invalid cache item count");
            } else if (key == "music_cache_mib") {
                int limit;
                if (!int.try_parse (value, out limit) || value != limit.to_string () || limit < 0 || limit > 20480)
                    throw new StorageError.INVALID ("Invalid music cache size");
            } else if (key == "artwork_cache_mib" || key == "metadata_cache_entries") {
                int limit;
                if (!int.try_parse (value, out limit) || value != limit.to_string () ||
                    (key == "artwork_cache_mib" ? limit < 0 || limit > 2048 : limit < 128 || limit > 8192))
                    throw new StorageError.INVALID ("Invalid cache size");
            } else if (key == "music_preload") {
                if (!(value in new string[] {"0", "1", "2", "3", "4", "5"}))
                    throw new StorageError.INVALID ("Preload count must be between 0 and 5");
            } else if (key == "download_audio") {
                if (value != "best") throw new StorageError.INVALID ("Invalid audio preference");
            } else if (key == "playback_height" && value == "0") {
                // Auto selects the best available stream.
            } else if (key == "download_height" || key == "playback_height") {
                if (!(value in new string[] {"144", "240", "360", "480", "720", "1080", "1440", "2160", "4320"}))
                    throw new StorageError.INVALID ("Invalid download height");
            } else if (value != "true" && value != "false") {
                throw new StorageError.INVALID ("Setting requires a boolean");
            }
            string now = Rules.now ();
            db.write ("""
                INSERT INTO settings(id,value,created_at,modified_at) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET
                value=excluded.value,modified_at=MAX(settings.modified_at+1,excluded.modified_at),revision=settings.revision+1
                """, {key, value, now, now});
            if (key == "metadata_cache_entries") prune_cache ();
        }

        public QueueSnapshot queue (string mode) throws Error {
            Rules.mode (mode);
            var result = new QueueSnapshot ();
            string autoplay_columns = db.queue_autoplay ? ",autoplay_origin,autoplay_replay" : "";
            string download_column = db.queue_downloads ? ",download_job" : ",NULL";
            var rows = db.prepare ("SELECT id,created_at,modified_at,revision,media_id,NULL,'',0,ordinal" + download_column + autoplay_columns + """
                FROM queue_entries WHERE mode=? ORDER BY ordinal
                """, {mode});
            Entry[] entries = {};
            while (db.next (rows)) {
                var entry = new Entry.from_row (rows);
                entry.download_job = rows.column_text (9);
                if (db.queue_autoplay) {
                    entry.autoplay_origin = rows.column_text (10);
                    entry.autoplay_replay = rows.column_int (11) != 0;
                }
                entries += entry;
            }
            result.entries = entries;
            if (mode == "video") {
                result.context = setting ("video_queue_context");
                result.title = setting ("video_queue_title");
            }
            var state = db.prepare ("SELECT current_entry,seconds,shuffle,repeat_mode FROM queue_state WHERE id=?", {mode});
            if (db.next (state)) {
                result.current_entry = state.column_text (0);
                result.seconds = state.column_double (1);
                result.shuffle = state.column_int (2) != 0;
                result.repeat_mode = state.column_text (3);
            }
            return result;
        }

        // For new occurrences use new_queue_entry; retained entry IDs survive edits and restart.
        public Entry new_queue_entry (string media_id) {
            var entry = new Entry (media_id);
            entry.id = Uuid.string_random ();
            return entry;
        }

        public void save_queue (string mode, QueueSnapshot input, bool active = false) throws Error {
            Rules.mode (mode);
            // Apply restart preferences at every write, including checkpoints.
            // Keep the caller's live queue intact while filtering persistent state.
            bool remember = setting ("remember_playback") == "true";
            bool keep_queue = setting ("remember_queue") == "true";
            if (mode == "video") {
                set_setting ("video_queue_context", keep_queue ? input.context : "single");
                set_setting ("video_queue_title", keep_queue ? input.title : "");
            }
            var snapshot = new QueueSnapshot ();
            Entry[] entries = {};
            foreach (var entry in input.entries)
                if (keep_queue || (remember && entry.id == input.current_entry)) entries += entry;
            snapshot.entries = entries;
            snapshot.current_entry = remember ? input.current_entry : null;
            snapshot.seconds = remember ? input.seconds : 0;
            snapshot.shuffle = input.shuffle; snapshot.repeat_mode = input.repeat_mode;
            Rules.seconds (snapshot.seconds);
            if (!(snapshot.repeat_mode in new string[] {"off", "all", "one"}) || snapshot.entries.length > QueueSnapshot.MAX_ENTRIES)
                throw new StorageError.INVALID ("Invalid queue state");
            var ids = new HashTable<string, bool> (str_hash, str_equal);
            foreach (var entry in snapshot.entries) {
                if (!Uuid.string_is_valid (entry.id) || ids.contains (entry.id) || entry.media_id == null)
                    throw new StorageError.INVALID ("Invalid or repeated queue entry identity");
                if ((entry.autoplay_origin != null && (mode != "music" || !Uuid.string_is_valid (entry.autoplay_origin))) ||
                    (entry.autoplay_replay && entry.autoplay_origin == null))
                    throw new StorageError.INVALID ("Invalid autoplay queue entry");
                ids.insert (entry.id, true);
                db.require ("media", entry.media_id);
                var existing = db.prepare ("SELECT mode,media_id FROM queue_entries WHERE id=?", {entry.id});
                if (db.next (existing) && (existing.column_text (0) != mode || existing.column_text (1) != entry.media_id))
                    throw new StorageError.INVALID ("Queue entry belongs to another item or section");
            }
            if (snapshot.current_entry != null && !ids.contains (snapshot.current_entry))
                throw new StorageError.INVALID ("Current item is not in queue");
            if (snapshot.current_entry == null && snapshot.seconds != 0)
                throw new StorageError.INVALID ("Empty selection cannot have a playback position");
            // Only move changed occurrences. Position checkpoints use save_queue_position;
            // even structural writes retain revision/timestamps for untouched entries.
            var previous = queue (mode);
            if (setting ("playback_history_paused") == "true")
                snapshot.seconds = snapshot.current_entry != null && snapshot.current_entry == previous.current_entry ? previous.seconds : 0;
            var ordinals = new HashTable<string, int> (str_hash, str_equal);
            int64 offset = snapshot.entries.length + previous.entries.length + 1;
            foreach (var entry in previous.entries) {
                ordinals[entry.id] = entry.ordinal;
                offset = int64.max (offset, entry.ordinal + snapshot.entries.length + 1);
                if (!ids.contains (entry.id)) db.write ("DELETE FROM queue_entries WHERE id=?", {entry.id});
            }
            for (int i = 0; i < snapshot.entries.length; i++) {
                var entry = snapshot.entries[i];
                if (ordinals.contains (entry.id) && ordinals[entry.id] != i)
                    db.write ("UPDATE queue_entries SET ordinal=ordinal+? WHERE id=?", {offset.to_string (), entry.id});
            }
            string now = Rules.now ();
            for (int i = 0; i < snapshot.entries.length; i++) {
                var entry = snapshot.entries[i];
                if (ordinals.contains (entry.id) && ordinals[entry.id] == i) continue;
                string columns = db.queue_autoplay ? ",autoplay_origin,autoplay_replay" : "";
                string parameters = db.queue_autoplay ? ",?,?" : "";
                string?[] values = {entry.id, mode, entry.media_id, i.to_string (), now, now};
                if (db.queue_autoplay) { values += entry.autoplay_origin; values += entry.autoplay_replay ? "1" : "0"; }
                if (db.queue_downloads) { columns += ",download_job"; parameters += ",?"; values += entry.download_job; }
                db.write ("INSERT INTO queue_entries(id,mode,media_id,ordinal,created_at,modified_at" + columns +
                    ") VALUES(?,?,?,?,?,?" + parameters + ")" + """
                    ON CONFLICT(id) DO UPDATE SET ordinal=excluded.ordinal,
                    modified_at=MAX(queue_entries.modified_at+1,excluded.modified_at),revision=queue_entries.revision+1
                    """, values);
            }
            db.write ("""
                INSERT INTO queue_state(id,current_entry,seconds,shuffle,repeat_mode,created_at,modified_at) VALUES(?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET current_entry=excluded.current_entry,seconds=excluded.seconds,
                shuffle=excluded.shuffle,repeat_mode=excluded.repeat_mode,
                modified_at=MAX(queue_state.modified_at+1,excluded.modified_at),revision=queue_state.revision+1
                """, {mode, snapshot.current_entry, snapshot.seconds.to_string (), snapshot.shuffle ? "1" : "0",
                    snapshot.repeat_mode, now, now});
            if (active && remember && snapshot.current_entry != null) set_setting ("last_playback_mode", mode);
        }

        // A playback tick changes transport state, never occurrence identity/order.
        // Queue structure and restart preferences are already committed before loading.
        public void save_queue_position (string mode, string? current_entry, double seconds) throws Error {
            Rules.mode (mode); Rules.seconds (seconds);
            if (setting ("playback_history_paused") == "true") return;
            bool remember = setting ("remember_playback") == "true";
            string? selected = remember ? current_entry : null;
            double position = remember && selected != null ? seconds : 0;
            if (selected != null && db.scalar ("SELECT count(*) FROM queue_entries WHERE id=? AND mode=?", {selected, mode}) != 1)
                throw new StorageError.INVALID ("Current item is not in queue");
            db.write ("""
                UPDATE queue_state SET current_entry=?,seconds=?,modified_at=MAX(modified_at+1,?),revision=revision+1
                WHERE id=? AND (current_entry IS NOT ? OR seconds!=?)
                """, {selected, position.to_string (), Rules.now (), mode, selected, position.to_string ()});
        }

        // A bounded candidate-reference cache. No stream URLs, headers, or provider blobs are accepted.
        public void cache (string key, string media_id, int64 expires_at) throws Error {
            Rules.token (key);
            if (expires_at <= get_real_time ()) throw new StorageError.INVALID ("Cache expiry must be in the future");
            string now = Rules.now ();
            db.write ("""
                INSERT INTO cache_entries(id,media_id,expires_at,created_at,modified_at) VALUES(?,?,?,?,?) ON CONFLICT(id)
                DO UPDATE SET media_id=excluded.media_id,expires_at=excluded.expires_at,
                modified_at=MAX(cache_entries.modified_at+1,excluded.modified_at),revision=cache_entries.revision+1
                """, {key, media_id, expires_at.to_string (), now, now});
            trim_cache ();
            collection_pending = true;
        }

        public int cache_limit () throws Error {
            return int.parse (setting ("metadata_cache_entries"));
        }

        public int cache_count () throws Error {
            return (int) db.scalar ("SELECT count(*) FROM cache_entries WHERE expires_at>?", {Rules.now ()});
        }

        public void forget_cached_media (string service_id) throws Error {
            Rules.token (service_id);
            db.write ("DELETE FROM cache_entries WHERE media_id IN (SELECT id FROM media WHERE provider='youtube' AND service_id=?)", {service_id});
            // Removing an older upload invalidates its durable page prefix.
            prune_subscription_groups ();
            collection_pending = true;
        }

        private static void validate_subscription_cursor (string? cursor) throws Error {
            if (cursor != null && (cursor.length == 0 || cursor.length > 16000 || !cursor.validate () ||
                cursor.contains ("\r") || cursor.contains ("\n")))
                throw new StorageError.INVALID ("Invalid subscription continuation");
        }

        public void reset_subscription_cursor (string creator_id) throws Error {
            Rules.token (creator_id);
            db.write ("DELETE FROM cache_entries WHERE id GLOB ?", {"older." + creator_id + ".*"});
            db.write ("DELETE FROM subscription_cursors WHERE creator_id=?", {creator_id});
            collection_pending = true;
        }

        // All persisted pages form one contiguous prefix. A missing row,
        // expired provider checkpoint, or new follow occurrence invalidates the
        // whole group, rather than skipping an unseen gap on the next visit.
        private void prune_subscription_groups () throws Error {
            var invalid = db.prepare ("""
                SELECT sc.creator_id FROM subscription_cursors sc WHERE
                    sc.checked_at<=? OR sc.checked_at>? OR
                    NOT EXISTS(SELECT 1 FROM follows f JOIN creators c ON c.id=f.creator_id
                        WHERE f.creator_id=sc.creator_id AND f.id=sc.follow_id AND c.kind='channel') OR
                    sc.entry_count!=(SELECT count(*) FROM cache_entries ce
                        WHERE ce.id GLOB 'older.'||sc.creator_id||'.*' AND ce.expires_at>?)
                """, {(get_real_time () - 86400000000).to_string (), (get_real_time () + 60000000).to_string (), Rules.now ()});
            string[] ids = {};
            while (db.next (invalid)) ids += invalid.column_text (0);
            foreach (string id in ids) reset_subscription_cursor (id);
            // Clear references whose checkpoint was explicitly removed or
            // whose creator disappeared during a synced unsubscribe.
            db.exec ("""
                DELETE FROM cache_entries WHERE id GLOB 'older.*' AND NOT EXISTS(
                    SELECT 1 FROM subscription_cursors sc WHERE cache_entries.id GLOB 'older.'||sc.creator_id||'.*')
                """);
            if (db.scalar ("SELECT changes()") > 0) collection_pending = true;
        }

        private int subscription_budget () throws Error { return cache_limit () / 4; }

        private void trim_subscription_groups (string? retain = null, int required = 0) throws Error {
            int budget = subscription_budget ();
            while (db.scalar ("SELECT count(*) FROM cache_entries WHERE id GLOB 'older.*'") + required > budget ||
                db.scalar ("SELECT count(*) FROM subscription_cursors") > budget) {
                var row = db.prepare ("SELECT creator_id FROM subscription_cursors WHERE creator_id IS NOT ? ORDER BY used_at,creator_id LIMIT 1", {retain});
                if (!db.next (row)) break;
                reset_subscription_cursor (row.column_text (0));
            }
        }

        public SubscriptionCursor? subscription_cursor (string creator_id) throws Error {
            Rules.token (creator_id);
            prune_subscription_groups ();
            trim_subscription_groups ();
            var row = db.prepare ("SELECT creator_id,follow_id,continuation,exhausted,oldest_at,checked_at,entry_count FROM subscription_cursors WHERE creator_id=?", {creator_id});
            if (!db.next (row)) return null;
            var result = new SubscriptionCursor ();
            result.creator_id = row.column_text (0); result.follow_id = row.column_text (1);
            result.continuation = row.column_text (2); result.exhausted = row.column_int (3) != 0;
            result.oldest_at = row.column_int64 (4); result.checked_at = row.column_int64 (5); result.entry_count = row.column_int (6);
            db.write ("UPDATE subscription_cursors SET used_at=? WHERE creator_id=?", {Rules.now (), creator_id});
            return result;
        }

        public string[] subscription_history_ids (string creator_id) throws Error {
            if (subscription_cursor (creator_id) == null) return {};
            var rows = db.prepare ("SELECT m.service_id FROM cache_entries ce JOIN media m ON m.id=ce.media_id WHERE ce.id GLOB ? AND ce.expires_at>? ORDER BY m.service_id",
                {"older." + creator_id + ".*", Rules.now ()});
            string[] result = {};
            while (db.next (rows)) result += rows.column_text (0);
            return result;
        }

        // The caller has saved normalized media in this transaction. Returning
        // false leaves its session free to continue in memory; the durable
        // checkpoint remains at the last fully retained page.
        public bool cache_subscription_page (string creator_id, string follow_id, string? previous_cursor,
                                             string? next_cursor, bool complete, string[] media_ids,
                                             int64 oldest_at) throws Error {
            Rules.token (creator_id); Rules.token (follow_id);
            validate_subscription_cursor (previous_cursor); validate_subscription_cursor (next_cursor);
            if (media_ids.length > 50 || oldest_at < 0 || (complete && next_cursor != null) ||
                (previous_cursor != null && next_cursor == previous_cursor))
                throw new StorageError.INVALID ("Invalid subscription page");
            collection_pending = true;
            if (!complete && next_cursor == null) return false;
            if (db.scalar ("""
                SELECT EXISTS(SELECT 1 FROM follows f JOIN creators c ON c.id=f.creator_id
                    WHERE f.creator_id=? AND f.id=? AND c.kind='channel')
                """, {creator_id, follow_id}) == 0) return false;
            var previous = subscription_cursor (creator_id);
            if (previous == null ? previous_cursor != null : previous.exhausted || previous.continuation != previous_cursor)
                return false;
            var unique = new HashTable<string, string> (str_hash, str_equal);
            int required = 0;
            foreach (string id in media_ids) {
                Rules.token (id);
                var row = db.prepare ("SELECT service_id FROM media WHERE id=?", {id});
                if (!db.next (row)) throw new StorageError.NOT_FOUND ("Media does not exist");
                string key = "older." + creator_id + "." + row.column_text (0);
                if (unique.contains (key)) continue;
                unique[key] = id;
                if (db.scalar ("SELECT EXISTS(SELECT 1 FROM cache_entries WHERE id=?)", {key}) == 0) required++;
            }
            int entry_count = (previous == null ? 0 : previous.entry_count) + required;
            if (entry_count > subscription_budget ()) return false;
            trim_subscription_groups (creator_id, required);
            string now = Rules.now ();
            string expiry = (get_real_time () + 90 * (int64) 86400000000).to_string ();
            foreach (string key in unique.get_keys ()) db.write ("""
                INSERT INTO cache_entries(id,media_id,expires_at,created_at,modified_at) VALUES(?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET media_id=excluded.media_id,expires_at=excluded.expires_at,
                    modified_at=MAX(cache_entries.modified_at+1,excluded.modified_at),revision=cache_entries.revision+1
                """, {key, unique[key], expiry, now, now});
            db.write ("""
                INSERT INTO subscription_cursors(creator_id,follow_id,continuation,exhausted,oldest_at,checked_at,used_at,entry_count)
                VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(creator_id) DO UPDATE SET follow_id=excluded.follow_id,
                    continuation=excluded.continuation,exhausted=excluded.exhausted,oldest_at=excluded.oldest_at,
                    checked_at=excluded.checked_at,used_at=excluded.used_at,entry_count=excluded.entry_count
                """, {creator_id, follow_id, next_cursor, complete ? "1" : "0", oldest_at.to_string (), now, now, entry_count.to_string ()});
            trim_cache ();
            return db.scalar ("SELECT EXISTS(SELECT 1 FROM subscription_cursors WHERE creator_id=?)", {creator_id}) != 0;
        }

        private void trim_cache () throws Error {
            db.write ("DELETE FROM cache_entries WHERE expires_at<=?", {Rules.now ()});
            prune_subscription_groups ();
            trim_subscription_groups ();
            int reserved = db.scalar ("SELECT count(*) FROM cache_entries WHERE id GLOB 'older.*'") > 0 ? subscription_budget () : 0;
            int share = (cache_limit () - reserved) / 4;
            // A single creator cannot consume its entire mode's feed allowance.
            db.write ("""
                DELETE FROM cache_entries WHERE id IN (
                    SELECT id FROM (SELECT ce.id, ROW_NUMBER() OVER (PARTITION BY c.id ORDER BY m.published_at DESC,ce.created_at DESC,ce.id) AS n
                    FROM cache_entries ce JOIN media m ON m.id=ce.media_id JOIN creators c ON ce.id GLOB 'feed.'||c.id||'.*') WHERE n>CAST(? AS INTEGER))
                """, {int.min (50, share / 2).to_string ()});
            // Reserve equal shares for Video/Music Home and followed feeds.
            foreach (string mode in new string[] {"video", "music"}) {
                db.write ("DELETE FROM cache_entries WHERE id IN (SELECT id FROM cache_entries WHERE id LIKE ? ORDER BY modified_at DESC,id LIMIT -1 OFFSET ?)",
                    {"home." + mode + ".%", share.to_string ()});
                string kind = mode == "music" ? "artist" : "channel";
                db.write ("""
                    DELETE FROM cache_entries WHERE id IN (SELECT id FROM (
                        SELECT ce.id,m.published_at,ce.created_at,ROW_NUMBER() OVER
                            (PARTITION BY c.id ORDER BY m.published_at DESC,ce.created_at DESC,ce.id) AS n
                        FROM cache_entries ce JOIN media m ON m.id=ce.media_id JOIN creators c
                        ON ce.id GLOB 'feed.'||c.id||'.*' WHERE c.kind=?)
                        ORDER BY n,published_at DESC,created_at DESC,id LIMIT -1 OFFSET ?)
                    """, {kind, share.to_string ()});
            }
            db.write ("DELETE FROM cache_entries WHERE id IN (SELECT id FROM cache_entries ORDER BY modified_at DESC,id LIMIT -1 OFFSET ?)",
                {cache_limit ().to_string ()});
            prune_subscription_groups ();
        }

        // Called once per library transaction, after all candidates have been saved.
        internal void collect_pending () throws Error {
            if (!collection_pending) return;
            collect_unused_metadata ();
            collection_pending = false;
        }

        public string? cached_media (string key) throws Error {
            var row = db.prepare ("SELECT media_id FROM cache_entries WHERE id=? AND expires_at>?", {key, Rules.now ()});
            return db.next (row) ? row.column_text (0) : null;
        }

        public int64 cache_expiry (string key) throws Error {
            Rules.token (key);
            return db.scalar ("SELECT COALESCE(MAX(expires_at),0) FROM cache_entries WHERE id=?", {key});
        }

        public Media[] feed (string creator_id) throws Error {
            Rules.token (creator_id);
            var rows = db.prepare ("SELECT ce.media_id FROM cache_entries ce JOIN media m ON m.id=ce.media_id WHERE ce.id GLOB ? AND ce.expires_at>? ORDER BY m.published_at DESC,ce.created_at DESC,ce.id LIMIT 50",
                {"feed." + creator_id + ".*", Rules.now ()});
            Media[] result = {};
            var catalog = new CatalogRepository (db);
            while (db.next (rows)) result += catalog.get_media (rows.column_text (0));
            return result;
        }

        public string? browse_snapshot (string key, out int64 expiry) throws Error {
            expiry = 0;
            var row = db.prepare ("SELECT payload,expires_at FROM browse_snapshots WHERE id=? AND expires_at>?",
                {key, Rules.now ()});
            if (!db.next (row)) return null;
            expiry = row.column_int64 (1);
            return row.column_text (0);
        }

        public void save_browse_snapshot (string key, string scope, string payload, int64 expiry) throws Error {
            // At most 32 first pages of 128 KiB each. Reads never extend the TTL.
            if (payload.length > 128 * 1024 || expiry <= get_real_time ()) return;
            db.write ("INSERT OR REPLACE INTO browse_snapshots VALUES(?,?,?,?)",
                {key, scope, expiry.to_string (), payload});
            db.exec ("DELETE FROM browse_snapshots WHERE id IN (SELECT id FROM browse_snapshots " +
                "ORDER BY expires_at DESC,rowid DESC LIMIT -1 OFFSET 32)");
        }

        public void forget_browse_snapshots (string? scope = null) throws Error {
            if (scope == null) db.exec ("DELETE FROM browse_snapshots");
            else db.write ("DELETE FROM browse_snapshots WHERE scope=?", {scope});
        }

        public void clear_cache () throws Error {
            if (db.browse_snapshots) forget_browse_snapshots ();
            db.exec ("DELETE FROM cache_entries");
            db.exec ("DELETE FROM refresh_checks");
            db.exec ("DELETE FROM subscription_cursors");
            collect_unused_metadata ();
        }

        public RefreshCheck refresh_check (string id) throws Error {
            var result = new RefreshCheck ();
            // Legacy feed-specific columns remain in schema 11 for compatibility.
            var row = db.prepare ("SELECT checked_at,next_attempt,failures FROM refresh_checks WHERE id=?", {id});
            if (db.next (row)) {
                result.checked_at = row.column_int64 (0); result.next_attempt = row.column_int64 (1);
                result.failures = row.column_int (2);
                // Persisted wall-clock times must recover from a backward clock
                // adjustment without delaying normal refreshes indefinitely.
                int64 now = get_real_time ();
                result.checked_at = int64.min (result.checked_at, now);
                result.next_attempt = int64.min (result.next_attempt,
                    now + (result.failures > 0 ? 3600 : 1800) * (int64) 1000000);
            }
            return result;
        }

        public bool followed_refresh_failed (string mode) throws Error {
            return db.scalar ("""
                SELECT EXISTS(SELECT 1 FROM follows f JOIN creators c ON c.id=f.creator_id
                    JOIN refresh_checks r ON r.id=c.id
                    WHERE c.kind=? AND r.failures>0 AND NOT EXISTS(
                        SELECT 1 FROM feedback WHERE creator_id=c.id AND mode=? AND action='hide_creator'))
                """, {mode == "music" ? "artist" : "channel", mode}) != 0;
        }

        public void save_refresh_check (string id, RefreshCheck state) throws Error {
            Rules.token (id);
            if (state.checked_at < 0 || state.next_attempt < 0 || state.failures < 0 || state.failures > 7)
                throw new StorageError.INVALID ("Invalid refresh state");
            db.write ("""
                INSERT INTO refresh_checks(id,checked_at,next_attempt,failures)
                VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET checked_at=excluded.checked_at,
                next_attempt=excluded.next_attempt,failures=excluded.failures
                """, {id, state.checked_at.to_string (), state.next_attempt.to_string (), state.failures.to_string ()});
        }

        public void clear_recommendations () throws Error {
            db.exec ("DELETE FROM cache_entries WHERE id LIKE 'home.%'");
            db.exec ("DELETE FROM refresh_checks WHERE id LIKE 'home.%'");
            collect_unused_metadata ();
        }

        public void prune_cache () throws Error {
            if (db.browse_snapshots) db.write ("DELETE FROM browse_snapshots WHERE expires_at<=?", {Rules.now ()});
            db.exec ("DELETE FROM refresh_checks WHERE id NOT LIKE 'home.%' AND id NOT IN (SELECT creator_id FROM follows) AND id NOT IN (SELECT id FROM playlists WHERE source='mirror')");
            trim_cache ();
            collect_unused_metadata ();
            collection_pending = false;
        }

        private void collect_unused_metadata () throws Error {
            // Keep every user-state/download reference. These statements never touch files.
            db.exec ("""
                CREATE TEMP TABLE unused_media AS SELECT id FROM media WHERE
                    id NOT IN (SELECT media_id FROM playlist_entries WHERE media_id IS NOT NULL) AND
                    id NOT IN (SELECT media_id FROM queue_entries) AND
                    id NOT IN (SELECT media_id FROM likes) AND id NOT IN (SELECT media_id FROM history) AND
                    id NOT IN (SELECT media_id FROM positions) AND
                    id NOT IN (SELECT media_id FROM feedback WHERE media_id IS NOT NULL) AND
                    id NOT IN (SELECT media_id FROM download_jobs) AND
                    id NOT IN (SELECT media_id FROM download_files) AND id NOT IN (SELECT media_id FROM cache_entries);
                DELETE FROM media_creators WHERE media_id IN (SELECT id FROM unused_media);
                DELETE FROM media WHERE id IN (SELECT id FROM unused_media);
                DROP TABLE unused_media;
                DELETE FROM creators WHERE id NOT IN (SELECT creator_id FROM media_creators) AND
                    id NOT IN (SELECT creator_id FROM follows) AND
                    id NOT IN (SELECT creator_id FROM feedback WHERE creator_id IS NOT NULL);
                """);
        }
    }
}
