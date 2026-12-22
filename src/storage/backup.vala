namespace Anthology.Storage {
    // A portable semantic archive. Files, provider responses and download ownership
    // are deliberately excluded; imported paths can never become managed files.
    public class BackupRepository : Object {
        public const int MAX_BYTES = 16 * 1024 * 1024;
        public const int MAX_RECORDS = 100000;
        private Database db;
        private CatalogRepository catalog;
        private StateRepository state;
        private int64 export_size;
        private const string[] SETTINGS = {
            "history_paused", "playback_history_paused", "search_history_paused", "autoplay_video", "autoplay_music", "close_to_tray",
            "sponsorblock", "return_youtube_dislike", "theater_mode", "navigation_rail",
            "dearrow_titles", "dearrow_thumbnails", "sponsorblock_highlights", "sponsorblock_selfpromo", "sponsorblock_interaction",
            "sponsorblock_intro", "sponsorblock_outro", "sponsorblock_preview", "sponsorblock_hook", "sponsorblock_filler", "sponsorblock_music_offtopic",
            "sponsorblock_sponsor", "sponsorblock_manual_sponsor", "sponsorblock_manual_selfpromo", "sponsorblock_manual_interaction",
            "sponsorblock_manual_intro", "sponsorblock_manual_outro", "sponsorblock_manual_preview", "sponsorblock_manual_hook",
            "sponsorblock_manual_filler", "sponsorblock_manual_music_offtopic",
            "video_previews", "music_cache_enabled", "remember_playback", "remember_queue",
            "hardware_decoding", "music_cache_songs", "music_preload", "artwork_cache_images",
            "metadata_cache_entries", "playback_height", "download_height", "download_audio",
            "subtitle_enabled", "subtitle_language"
        };

        internal BackupRepository (Database db, CatalogRepository catalog, StateRepository state) {
            this.db = db; this.catalog = catalog; this.state = state;
        }

        private static void nullable_text (Json.Object object, string key, string? value) {
            if (value == null) object.set_null_member (key); else object.set_string_member (key, value);
        }

        private static string encode (Json.Object object) {
            var root = new Json.Node (Json.NodeType.OBJECT); root.set_object (object);
            var generator = new Json.Generator (); generator.set_root (root); generator.pretty = true;
            return generator.to_data (null);
        }

        private void reserve_export (int64 bytes) throws Error {
            export_size += bytes;
            if (export_size > MAX_BYTES) throw new StorageError.INVALID ("Library exceeds backup size limit");
        }

        private void account_record (Json.Object object) throws Error {
            // Bound the JSON graph while building it, before the final generator
            // allocates its output. Allow room for enclosing pretty indentation.
            reserve_export (encode (object).length + 256);
        }

        private Json.Array export_recent_collections (Cancellable? cancel) throws Error {
            var activity = new ActivityRepository (db);
            var collections = new Json.Array ();
            foreach (string mode in new string[] {"video", "music"}) {
                foreach (var collection in activity.recent_collections (mode, ActivityRepository.RECENT_COLLECTION_LIMIT)) {
                    if (cancel != null) cancel.set_error_if_cancelled ();
                    var object = new Json.Object ();
                    object.set_string_member ("identity", collection.identity);
                    object.set_string_member ("kind", collection.kind);
                    object.set_string_member ("mode", mode);
                    object.set_boolean_member ("is_local", collection.is_local);
                    object.set_string_member ("title", collection.title);
                    object.set_string_member ("byline", collection.byline);
                    nullable_text (object, "artwork", collection.artwork_uri);
                    object.set_int_member ("played_at", collection.played_at);
                    account_record (object); collections.add_object_element (object);
                }
            }
            return collections;
        }

        private Json.Array export_feedback (Cancellable? cancel) throws Error {
            var feedback = new Json.Array ();
            var rows = db.prepare ("""
                SELECT f.mode,f.action,COALESCE(m.service_id,c.kind||':'||c.service_id) AS target
                FROM feedback f LEFT JOIN media m ON m.id=f.media_id LEFT JOIN creators c ON c.id=f.creator_id
                ORDER BY f.mode,f.action,target
                """);
            while (db.next (rows)) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                if (feedback.get_length () >= MAX_RECORDS) throw new StorageError.INVALID ("Library exceeds backup record limit");
                var object = new Json.Object ();
                object.set_string_member ("mode", rows.column_text (0));
                object.set_string_member ("action", rows.column_text (1));
                object.set_string_member ("target", rows.column_text (2));
                account_record (object); feedback.add_object_element (object);
            }
            return feedback;
        }

        public string export_data (bool include_history = false, Cancellable? cancel = null) throws Error {
            export_size = 1024;
            var root = new Json.Object ();
            root.set_string_member ("format", "anthology-library"); root.set_int_member ("version", 1);
            root.set_boolean_member ("includes_history", include_history);
            string selected = "SELECT media_id FROM likes UNION SELECT media_id FROM playlist_entries WHERE media_id IS NOT NULL" +
                " UNION SELECT media_id FROM feedback WHERE media_id IS NOT NULL";
            if (include_history) selected += " UNION SELECT media_id FROM history UNION SELECT media_id FROM positions";
            var media = new Json.Array ();
            var exported = new HashTable<string, string> (str_hash, str_equal);
            var needed_creators = new HashTable<string, bool> (str_hash, str_equal);
            var rows = db.prepare ("SELECT id FROM media WHERE id IN (" + selected + ") ORDER BY service_id");
            while (db.next (rows)) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                if (media.get_length () >= MAX_RECORDS) throw new StorageError.INVALID ("Library exceeds backup record limit");
                var item = catalog.get_media (rows.column_text (0));
                exported[item.id] = item.service_id;
                var object = new Json.Object ();
                object.set_string_member ("id", item.service_id); object.set_string_member ("kind", item.kind);
                object.set_string_member ("title", item.title); object.set_boolean_member ("live", item.is_live);
                if (item.duration == null) object.set_null_member ("duration"); else object.set_double_member ("duration", item.duration);
                nullable_text (object, "artwork", item.artwork_uri);
                nullable_text (object, "music_byline", item.music_byline); nullable_text (object, "video_byline", item.video_byline);
                nullable_text (object, "music_kind", item.music_kind); nullable_text (object, "video_kind", item.video_kind);
                var creators = new Json.Array ();
                foreach (var creator in catalog.creators_for_media (item.id)) {
                    if (cancel != null) cancel.set_error_if_cancelled ();
                    reserve_export (creator.service_id.length + creator.kind.length + 16);
                    creators.add_string_element (creator.kind + ":" + creator.service_id); needed_creators[creator.id] = true;
                }
                object.set_array_member ("creators", creators); account_record (object); media.add_object_element (object);
            }
            root.set_array_member ("media", media);
            var followed = new HashTable<string, bool> (str_hash, str_equal);
            foreach (string kind in new string[] {"channel", "artist"}) foreach (var creator in catalog.follows (kind)) {
                needed_creators[creator.id] = true; followed[creator.id] = true;
            }
            rows = db.prepare ("SELECT DISTINCT creator_id FROM feedback WHERE creator_id IS NOT NULL");
            while (db.next (rows)) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                needed_creators[rows.column_text (0)] = true;
            }
            var creators = new Json.Array ();
            foreach (string id in needed_creators.get_keys ()) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                if (creators.get_length () >= MAX_RECORDS) throw new StorageError.INVALID ("Library exceeds backup record limit");
                var creator = catalog.get_creator (id); var object = new Json.Object ();
                object.set_string_member ("id", creator.service_id); object.set_string_member ("kind", creator.kind);
                object.set_string_member ("name", creator.name); nullable_text (object, "artwork", creator.artwork_uri);
                object.set_boolean_member ("followed", followed.contains (id)); account_record (object); creators.add_object_element (object);
            }
            root.set_array_member ("creators", creators);
            root.set_array_member ("feedback", export_feedback (cancel));
            var likes = new Json.Array ();
            rows = db.prepare ("SELECT media_id,mode,created_at FROM likes ORDER BY mode,created_at,id");
            while (db.next (rows)) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                if (likes.get_length () >= MAX_RECORDS) throw new StorageError.INVALID ("Library exceeds backup record limit");
                var object = new Json.Object (); object.set_string_member ("media", exported[rows.column_text (0)]);
                object.set_string_member ("mode", rows.column_text (1));
                object.set_int_member ("created_at", rows.column_int64 (2));
                account_record (object); likes.add_object_element (object);
            }
            root.set_array_member ("likes", likes);
            var playlists = new Json.Array (); int entry_count = 0;
            rows = db.prepare ("SELECT id,title,mode,service_id,snapshot_at,refresh_state,created_at FROM playlists ORDER BY id");
            while (db.next (rows)) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                if (playlists.get_length () >= MAX_RECORDS) throw new StorageError.INVALID ("Library exceeds backup record limit");
                var object = new Json.Object (); object.set_string_member ("id", rows.column_text (0));
                object.set_string_member ("title", rows.column_text (1)); object.set_string_member ("mode", rows.column_text (2));
                nullable_text (object, "service_id", rows.column_text (3)); object.set_int_member ("snapshot_at", rows.column_int64 (4));
                object.set_string_member ("refresh_state", rows.column_text (5));
                object.set_int_member ("created_at", rows.column_int64 (6));
                var entries = new Json.Array ();
                var list = db.prepare ("SELECT media_id,upstream_id,title,unavailable FROM playlist_entries WHERE playlist_id=? ORDER BY ordinal", {rows.column_text (0)});
                while (db.next (list)) {
                    if (cancel != null) cancel.set_error_if_cancelled ();
                    if (++entry_count > MAX_RECORDS) throw new StorageError.INVALID ("Library exceeds backup entry limit");
                    var entry = new Json.Object ();
                    nullable_text (entry, "media", list.column_text (0) == null ? null : exported[list.column_text (0)]);
                    nullable_text (entry, "upstream_id", list.column_text (1)); entry.set_string_member ("title", list.column_text (2));
                    entry.set_boolean_member ("unavailable", list.column_int (3) != 0); account_record (entry); entries.add_object_element (entry);
                }
                // Entry contents have already been accounted for separately.
                reserve_export (object.get_string_member ("title").length * 6 + 512);
                object.set_array_member ("entries", entries); playlists.add_object_element (object);
            }
            root.set_array_member ("playlists", playlists);
            var settings = new Json.Object ();
            foreach (string key in SETTINGS) {
                rows = db.prepare ("SELECT value FROM settings WHERE id=?", {key});
                if (db.next (rows)) settings.set_string_member (key, rows.column_text (0));
            }
            root.set_object_member ("settings", settings);
            // Optional top-level fields still allow older version-1 readers to import the archive.
            rows = db.prepare ("SELECT value FROM settings WHERE id='music_normalization'");
            if (db.next (rows)) root.set_boolean_member ("music_normalization", rows.column_text (0) == "true");
            var history = new Json.Array (); var positions = new Json.Array ();
            if (include_history) {
                rows = db.prepare ("SELECT media_id,mode,played_at,plays FROM history ORDER BY mode,played_at,id");
                while (db.next (rows)) {
                    if (cancel != null) cancel.set_error_if_cancelled ();
                    if (history.get_length () >= MAX_RECORDS) throw new StorageError.INVALID ("Library exceeds backup record limit");
                    var object = new Json.Object (); object.set_string_member ("media", exported[rows.column_text (0)]);
                    object.set_string_member ("mode", rows.column_text (1)); object.set_int_member ("played_at", rows.column_int64 (2));
                    object.set_int_member ("plays", rows.column_int64 (3)); account_record (object); history.add_object_element (object);
                }
                rows = db.prepare ("SELECT media_id,mode,seconds,completed,created_at,modified_at FROM positions ORDER BY mode,id");
                while (db.next (rows)) {
                    if (cancel != null) cancel.set_error_if_cancelled ();
                    if (positions.get_length () >= MAX_RECORDS) throw new StorageError.INVALID ("Library exceeds backup record limit");
                    var object = new Json.Object (); object.set_string_member ("media", exported[rows.column_text (0)]);
                    object.set_string_member ("mode", rows.column_text (1)); object.set_double_member ("seconds", rows.column_double (2));
                    object.set_boolean_member ("completed", rows.column_int (3) != 0);
                    object.set_int_member ("created_at", rows.column_int64 (4));
                    object.set_int_member ("modified_at", rows.column_int64 (5));
                    account_record (object); positions.add_object_element (object);
                }
            }
            root.set_array_member ("history", history); root.set_array_member ("positions", positions);
            if (include_history) root.set_array_member ("recent_collections", export_recent_collections (cancel));
            string result = encode (root);
            if (result.length > MAX_BYTES) throw new StorageError.INVALID ("Library exceeds backup size limit");
            return result;
        }

        private static Json.Node member (Json.Object object, string key, Json.NodeType kind) throws Error {
            if (!object.has_member (key) || object.get_member (key).get_node_type () != kind)
                throw new StorageError.INVALID ("Invalid library backup field");
            return object.get_member (key);
        }
        private static Json.Object object_node (Json.Node? node) throws Error {
            if (node == null || node.get_node_type () != Json.NodeType.OBJECT) throw new StorageError.INVALID ("Invalid library backup record");
            return node.get_object ();
        }
        private static Json.Array array (Json.Object object, string key) throws Error {
            var result = member (object, key, Json.NodeType.ARRAY).get_array ();
            if (result.get_length () > MAX_RECORDS) throw new StorageError.INVALID ("Backup exceeds record limit");
            return result;
        }
        private static string text (Json.Object object, string key) throws Error {
            var node = member (object, key, Json.NodeType.VALUE);
            if (node.get_value_type () != typeof (string)) throw new StorageError.INVALID ("Invalid backup text");
            string value = node.get_string (); Rules.text (value); return value;
        }
        private static string? optional_text (Json.Object object, string key) throws Error {
            if (object.has_member (key) && object.get_null_member (key)) return null;
            return text (object, key);
        }
        private static bool boolean (Json.Object object, string key) throws Error {
            var node = member (object, key, Json.NodeType.VALUE);
            if (node.get_value_type () != typeof (bool)) throw new StorageError.INVALID ("Invalid backup boolean");
            return node.get_boolean ();
        }
        private static int64 integer (Json.Object object, string key, int64 minimum = 0) throws Error {
            var node = member (object, key, Json.NodeType.VALUE);
            if (node.get_value_type () != typeof (int64) || node.get_int () < minimum)
                throw new StorageError.INVALID ("Invalid backup number");
            return node.get_int ();
        }
        private static double number (Json.Object object, string key) throws Error {
            var node = member (object, key, Json.NodeType.VALUE);
            if (node.get_value_type () != typeof (int64) && node.get_value_type () != typeof (double))
                throw new StorageError.INVALID ("Invalid backup number");
            double value = node.get_double (); Rules.seconds (value); return value;
        }
        private static string resolve_media (HashTable<string, string> media, string? id) throws Error {
            if (id == null || !media.contains (id)) throw new StorageError.INVALID ("Backup references unknown media");
            return media[id];
        }

        private void restore_setting (string key, string value) throws Error {
            // Validate even when an existing preference wins the merge.
            bool existed = db.scalar ("SELECT count(*) FROM settings WHERE id=?", {key}) > 0;
            if (existed) db.exec ("SAVEPOINT backup_setting");
            state.set_setting (key, value);
            if (existed) db.exec ("ROLLBACK TO backup_setting; RELEASE backup_setting");
        }

        private void restore_feedback (Json.Array feedback, HashTable<string, string> media,
                                       HashTable<string, string> creators, Cancellable? cancel) throws Error {
            var activity = new ActivityRepository (db);
            foreach (var node in feedback.get_elements ()) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                var object = object_node (node);
                string mode = text (object, "mode"), action = text (object, "action"), target = text (object, "target");
                if (action == "not_interested") activity.dismiss_media (resolve_media (media, target), mode);
                else if (action == "hide_creator" && creators.contains (target)) activity.hide_creator (creators[target], mode);
                else throw new StorageError.INVALID ("Invalid backup recommendation feedback");
            }
        }

        private void restore_recent_collections (Json.Array collections, HashTable<string, string> playlists,
                                                 Cancellable? cancel) throws Error {
            if (collections.get_length () == 0) return;
            foreach (var node in collections.get_elements ()) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                var object = object_node (node);
                string identity = text (object, "identity"), kind = text (object, "kind"), mode = text (object, "mode");
                string title = text (object, "title"), byline = text (object, "byline");
                bool local = boolean (object, "is_local");
                string? artwork = optional_text (object, "artwork");
                int64 played_at = integer (object, "played_at");
                Rules.mode (mode); Rules.token (identity); Rules.artwork (artwork);
                if (!(kind in new string[] {"album", "playlist"}) || (local && (kind != "playlist" || !Uuid.string_is_valid (identity))))
                    throw new StorageError.INVALID ("Invalid backup collection identity");
                if (local) {
                    string? target = playlists[mode + ":" + identity];
                    if (target == null) continue;
                    identity = target;
                }
                string now = Rules.now ();
                db.write ("""
                    INSERT INTO recent_collections(id,identity,kind,mode,is_local,title,byline,artwork_uri,played_at,created_at,modified_at)
                    VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(identity,kind,mode,is_local) DO UPDATE SET
                    title=excluded.title,byline=excluded.byline,artwork_uri=COALESCE(excluded.artwork_uri,recent_collections.artwork_uri),
                    played_at=excluded.played_at,modified_at=MAX(recent_collections.modified_at+1,excluded.modified_at),
                    revision=recent_collections.revision+1 WHERE excluded.played_at>recent_collections.played_at
                    """, {Uuid.string_random (), identity, kind, mode, local ? "1" : "0", title, byline, artwork,
                        played_at.to_string (), now, now});
            }
            var activity = new ActivityRepository (db);
            activity.trim_recent_collections ("video"); activity.trim_recent_collections ("music");
        }

        // Call within Library.run: the existing worker transaction makes validation
        // failures and cancellation roll back the complete import.
        public int restore_data (string data, Cancellable? cancel = null) throws Error {
            if (data.length == 0 || data.length > MAX_BYTES || !data.validate ())
                throw new StorageError.INVALID ("Invalid library backup size or encoding");
            var parser = new Json.Parser ();
            try { parser.load_from_data (data); }
            catch (Error ignored) { throw new StorageError.INVALID ("Invalid library backup JSON"); }
            var root = object_node (parser.get_root ());
            if (text (root, "format") != "anthology-library" || integer (root, "version") != 1)
                throw new StorageError.INVALID ("Unsupported library backup format");
            bool includes_history = boolean (root, "includes_history");
            var creators = new HashTable<string, string> (str_hash, str_equal);
            var media = new HashTable<string, string> (str_hash, str_equal);
            int restored = 0;
            foreach (var node in array (root, "creators").get_elements ()) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                var object = object_node (node);
                string id = text (object, "id"), kind = text (object, "kind"), name = text (object, "name");
                string? artwork = optional_text (object, "artwork"); Rules.token (id); Rules.artwork (artwork);
                if (!(kind in new string[] {"channel", "artist"}) || creators.contains (kind + ":" + id))
                    throw new StorageError.INVALID ("Invalid or duplicate backup creator");
                var found = db.prepare ("SELECT id FROM creators WHERE provider='youtube' AND service_id=? AND kind=?", {id, kind});
                var creator = db.next (found) ? catalog.get_creator (found.column_text (0)) : catalog.save_creator (id, kind, name, artwork);
                creators[kind + ":" + id] = creator.id;
                if (boolean (object, "followed")) catalog.follow (creator.id);
            }
            foreach (var node in array (root, "media").get_elements ()) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                var object = object_node (node);
                string id = text (object, "id"), kind = text (object, "kind"), title = text (object, "title");
                Rules.token (id);
                if (id.length != 11 || id.contains (".") || id.contains ("@") || media.contains (id) || !(kind in new string[] {"video", "song", "live"}))
                    throw new StorageError.INVALID ("Invalid or duplicate backup media");
                bool live = boolean (object, "live");
                if (kind == "live" && !live) throw new StorageError.INVALID ("Invalid live backup media");
                double? duration = null;
                if (!object.has_member ("duration") || !object.get_null_member ("duration")) duration = number (object, "duration");
                string? artwork = optional_text (object, "artwork"); Rules.artwork (artwork);
                string? music_byline = optional_text (object, "music_byline"), video_byline = optional_text (object, "video_byline");
                var item = catalog.find_media (id);
                bool new_item = item == null;
                if (item == null) {
                    item = catalog.save_media (id, kind, title, duration, live, artwork);
                    db.write ("UPDATE media SET music_byline=?,video_byline=? WHERE id=?", {music_byline, video_byline, item.id}); restored++;
                }
                foreach (string mode in new string[] {"music", "video"}) {
                    string field = mode + "_kind";
                    if (!object.has_member (field) || object.get_null_member (field)) continue;
                    string context_kind = text (object, field);
                    if (!(context_kind in new string[] {"song", "video", "live"})) throw new StorageError.INVALID ("Invalid backup media context");
                    db.write ("INSERT INTO media_contexts(media_id,mode,kind) VALUES(?,?,?) ON CONFLICT(media_id,mode) " +
                        (new_item ? "DO UPDATE SET kind=excluded.kind" : "DO NOTHING"), {item.id, mode, context_kind});
                }
                media[id] = item.id;
                var linked = new HashTable<string, bool> (str_hash, str_equal);
                foreach (var creator_node in array (object, "creators").get_elements ()) {
                    if (creator_node.get_node_type () != Json.NodeType.VALUE || creator_node.get_value_type () != typeof (string))
                        throw new StorageError.INVALID ("Invalid backup creator reference");
                    string key = creator_node.get_string ();
                    if (!creators.contains (key) || linked.contains (key)) throw new StorageError.INVALID ("Unknown or duplicate backup creator reference");
                    linked[key] = true; catalog.link_creator (item.id, creators[key]);
                }
            }
            if (root.has_member ("feedback")) restore_feedback (array (root, "feedback"), media, creators, cancel);
            foreach (var node in array (root, "likes").get_elements ()) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                var object = object_node (node);
                int64? created_at = object.has_member ("created_at") ? (int64?) integer (object, "created_at") : null;
                catalog.insert_like (resolve_media (media, text (object, "media")), text (object, "mode"), created_at);
            }
            var playlist_ids = new HashTable<string, bool> (str_hash, str_equal);
            var playlist_targets = new HashTable<string, string> (str_hash, str_equal);
            int entry_count = 0;
            foreach (var node in array (root, "playlists").get_elements ()) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                var object = object_node (node); string id = text (object, "id"), mode = text (object, "mode"), title = text (object, "title");
                Rules.mode (mode);
                if (!Uuid.string_is_valid (id) || playlist_ids.contains (id)) throw new StorageError.INVALID ("Invalid or duplicate backup playlist identity");
                playlist_ids[id] = true;
                string? service_id = optional_text (object, "service_id");
                if (service_id != null) Rules.token (service_id);
                int64 snapshot_at = integer (object, "snapshot_at");
                string refresh_state = text (object, "refresh_state");
                if (!(refresh_state in new string[] {"never", "ok", "failed", "incomplete", "unavailable"}))
                    throw new StorageError.INVALID ("Invalid backup mirror state");
                var existing = db.prepare ("""
                    SELECT id,mode,service_id FROM playlists WHERE id=? OR (mode=? AND service_id=?)
                    ORDER BY (mode=? AND service_id=?) DESC LIMIT 1
                    """, {id, mode, service_id, mode, service_id});
                bool exists = db.next (existing);
                if (!exists) playlist_targets[mode + ":" + id] = id;
                else if (existing.column_text (1) == mode && existing.column_text (2) == service_id)
                    playlist_targets[mode + ":" + id] = existing.column_text (0);
                string now = Rules.now ();
                string created = object.has_member ("created_at") ? integer (object, "created_at").to_string () : now;
                if (!exists) db.write ("INSERT INTO playlists(id,title,mode,source,service_id,snapshot_at,refresh_state,created_at,modified_at) VALUES(?,?,?,?,?,?,?,?,?)",
                    {id, title, mode, service_id == null ? "local" : "mirror", service_id, snapshot_at.to_string (), refresh_state, created, now});
                var upstream = new HashTable<string, bool> (str_hash, str_equal); int ordinal = 0;
                foreach (var entry_node in array (object, "entries").get_elements ()) {
                    if (cancel != null) cancel.set_error_if_cancelled ();
                    if (++entry_count > MAX_RECORDS) throw new StorageError.INVALID ("Backup exceeds playlist entry limit");
                    var entry = object_node (entry_node);
                    string? service_media = optional_text (entry, "media"), upstream_id = optional_text (entry, "upstream_id");
                    string? media_id = service_media == null ? null : resolve_media (media, service_media);
                    string entry_title = text (entry, "title"); bool unavailable = boolean (entry, "unavailable");
                    if (media_id == null && !unavailable) throw new StorageError.INVALID ("Backup entry has no playable identity");
                    if (upstream_id != null) {
                        Rules.token (upstream_id);
                        if (upstream.contains (upstream_id)) throw new StorageError.INVALID ("Duplicate backup upstream entry");
                        upstream[upstream_id] = true;
                    }
                    if (!exists) db.write ("INSERT INTO playlist_entries(id,playlist_id,media_id,upstream_id,title,unavailable,ordinal,created_at,modified_at) VALUES(?,?,?,?,?,?,?,?,?)",
                        {Uuid.string_random (), id, media_id, upstream_id, entry_title, unavailable ? "1" : "0", ordinal.to_string (), now, now});
                    ordinal++;
                }
                if (!exists) restored++;
            }
            var settings = member (root, "settings", Json.NodeType.OBJECT).get_object ();
            foreach (string key in settings.get_members ()) {
                if (!(key in SETTINGS)) throw new StorageError.INVALID ("Unsupported backup setting");
                restore_setting (key, text (settings, key));
            }
            if (root.has_member ("music_normalization"))
                restore_setting ("music_normalization", boolean (root, "music_normalization") ? "true" : "false");
            var history = array (root, "history"); var positions = array (root, "positions");
            var collections = root.has_member ("recent_collections") ? array (root, "recent_collections") : new Json.Array ();
            if (!includes_history && (history.get_length () > 0 || positions.get_length () > 0 || collections.get_length () > 0))
                throw new StorageError.INVALID ("Backup history does not match declared contents");
            foreach (var node in history.get_elements ()) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                var object = object_node (node); string mode = text (object, "mode"); Rules.mode (mode);
                string media_id = resolve_media (media, text (object, "media"));
                int64 played_at = integer (object, "played_at"), plays = integer (object, "plays", 1);
                string now = Rules.now ();
                db.write ("""
                    INSERT INTO history(id,media_id,mode,played_at,plays,created_at,modified_at) VALUES(?,?,?,?,?,?,?)
                    ON CONFLICT(media_id,mode) DO UPDATE SET played_at=MAX(history.played_at,excluded.played_at),
                    plays=MAX(history.plays,excluded.plays),modified_at=MAX(history.modified_at+1,excluded.modified_at),revision=history.revision+1
                    """, {Uuid.string_random (), media_id, mode, played_at.to_string (), plays.to_string (), now, now});
            }
            foreach (var node in positions.get_elements ()) {
                if (cancel != null) cancel.set_error_if_cancelled ();
                var object = object_node (node); string mode = text (object, "mode"); Rules.mode (mode);
                string media_id = resolve_media (media, text (object, "media")); double seconds = number (object, "seconds");
                bool completed = boolean (object, "completed");
                string modified;
                if (object.has_member ("modified_at")) modified = integer (object, "modified_at").to_string ();
                else {
                    // Older archives kept the play time but omitted the checkpoint time.
                    int64 played = db.scalar ("SELECT COALESCE(MAX(played_at),0) FROM history WHERE media_id=? AND mode=?", {media_id, mode});
                    modified = played > 0 ? played.to_string () : Rules.now ();
                }
                string created = object.has_member ("created_at") ? integer (object, "created_at").to_string () : modified;
                if (db.scalar ("SELECT count(*) FROM positions WHERE media_id=? AND mode=?", {media_id, mode}) == 0)
                    new SyncRepository (db).begin_session (media_id, mode);
                db.write ("INSERT INTO positions(id,media_id,mode,seconds,completed,created_at,modified_at) VALUES(?,?,?,?,?,?,?) ON CONFLICT(media_id,mode) DO NOTHING",
                    {Uuid.string_random (), media_id, mode, seconds.to_string (), completed ? "1" : "0", created, modified});
            }
            restore_recent_collections (collections, playlist_targets, cancel);
            return restored;
        }
    }
}
