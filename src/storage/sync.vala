namespace Anthology.Storage {
    public errordomain SyncError {
        INVALID,
        VERSION,
        GROUP,
        LIMIT
    }

    // Transport-independent protocol engine. All calls belong to Library.run's
    // serialized transaction. The same materialization SQL runs on Android.
    public class SyncRepository : Object {
        public const int PROTOCOL = 1;
        public const int BATCH_LIMIT = 128;
        public const int PAYLOAD_LIMIT = 1048576;
        public const int BATCH_BYTES = 512 * 1024;
        private Database db;
        internal SyncRepository (Database db) { this.db = db; }

        public Json.Object status () throws Error {
            var row = db.prepare ("SELECT actor,enabled,share_history,share_resume,group_id,epoch,host_cursor,(SELECT count(*) FROM sync_ops WHERE acked=0 AND actor=sync_meta.actor) FROM sync_meta WHERE singleton=1");
            db.next (row);
            var result = new Json.Object ();
            result.set_int_member ("version", PROTOCOL);
            result.set_string_member ("actor", row.column_text (0));
            result.set_boolean_member ("enabled", row.column_int (1) != 0);
            result.set_boolean_member ("share_history", row.column_int (2) != 0);
            result.set_boolean_member ("share_resume", row.column_int (3) != 0);
            result.set_string_member ("group_id", row.column_text (4));
            result.set_string_member ("epoch", row.column_text (5));
            result.set_int_member ("cursor", row.column_int64 (6));
            result.set_int_member ("pending", row.column_int64 (7));
            return result;
        }

        public void set_enabled (bool enabled, bool history, bool resume) throws Error {
            db.write ("UPDATE sync_devices SET cursor=0 WHERE revoked=0 AND " +
                "EXISTS(SELECT 1 FROM sync_meta WHERE share_history<>? OR share_resume<>?)",
                {history ? "1" : "0", resume ? "1" : "0"});
            db.write ("UPDATE sync_meta SET epoch=CASE WHEN share_history<>? OR share_resume<>? THEN lower(hex(randomblob(16))) ELSE epoch END,enabled=?,share_history=?,share_resume=? WHERE singleton=1",
                {history ? "1" : "0", resume ? "1" : "0", enabled ? "1" : "0", history ? "1" : "0", resume ? "1" : "0"});
        }

        private static bool integer (Json.Object object, string field, out int64 value, int64 fallback = -1) {
            value = fallback;
            var node = object.get_member (field);
            if (node == null) return fallback >= 0;
            if (node.get_node_type () != Json.NodeType.VALUE || node.get_value_type () != typeof (int64)) return false;
            value = node.get_int ();
            return value >= 0 && value <= 9007199254740991L;
        }

        private static string required_text (Json.Object object, string field, int max = 512) throws Error {
            var node = object.get_member (field);
            if (node == null || node.get_node_type () != Json.NodeType.VALUE || node.get_value_type () != typeof (string))
                throw new SyncError.INVALID ("Sync field is missing or invalid: %s", field);
            string value = node.get_string ();
            if (value.length < 1 || value.length > max || !value.validate () || value.contains ("\n") || value.contains ("\r"))
                throw new SyncError.INVALID ("Sync field exceeds its allowed bounds: %s", field);
            return value;
        }

        private static bool option (Json.Object object, string field, bool fallback = false) throws Error {
            var node = object.get_member (field);
            if (node == null) return fallback;
            if (node.get_node_type () != Json.NodeType.VALUE || node.get_value_type () != typeof (bool))
                throw new SyncError.INVALID ("Invalid sync option");
            return node.get_boolean ();
        }

        private static string serialize (Json.Object object) {
            var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (object);
            return Json.to_string (node, false);
        }

        private static Json.Object parse_object (string data) throws Error {
            var parser = new Json.Parser (); parser.load_from_data (data);
            if (parser.get_root ().get_node_type () != Json.NodeType.OBJECT)
                throw new SyncError.INVALID ("Sync record must be an object");
            return parser.get_root ().get_object ();
        }

        private static bool is_history (string entity) { return entity in new string[] {"plays", "history_clear", "recent_collections"}; }
        private static bool is_resume (string entity) { return entity in new string[] {"positions", "sessions", "resume_reset"}; }

        private static bool shared (string entity, bool history, bool resume) {
            return (!is_history (entity) || history) && (!is_resume (entity) || resume);
        }

        private static void validate (Json.Object operation) throws Error {
            string id = required_text (operation, "id", 128);
            string origin = required_text (operation, "actor", 128);
            if (!hex_identity (id) || !hex_identity (origin)) throw new SyncError.INVALID ("Invalid sync operation identity");
            string entity = required_text (operation, "entity", 64);
            if (!(entity in new string[] {"media", "creators", "media_creators", "follows", "playlists", "playlist_entries", "likes", "feedback", "recent_collections", "plays", "sessions", "positions", "history_clear", "resume_reset"}))
                throw new SyncError.INVALID ("Unsupported sync record kind");
            required_text (operation, "key", 2048);
            int64 counter = 0, clock = 0;
            if (!integer (operation, "counter", out counter) || counter == 0 || !integer (operation, "clock", out clock) || clock == 0)
                throw new SyncError.INVALID ("Invalid sync logical version");
            option (operation, "deleted");
            foreach (string field in new string[] {"data", "context"}) {
                var node = operation.get_member (field);
                if (node == null || node.get_node_type () != Json.NodeType.OBJECT)
                    throw new SyncError.INVALID ("Sync record lacks its causal context or payload");
            }
            var context = operation.get_object_member ("context");
            if (context.get_size () > 128) throw new SyncError.LIMIT ("Too many sync origins");
            foreach (string actor in context.get_members ()) {
                int64 count;
                if (!hex_identity (actor) ||
                        !integer (context, actor, out count)) throw new SyncError.INVALID ("Invalid sync causal context");
            }
            var data = operation.get_object_member ("data");
            if (serialize (data).length > 32768 || serialize (operation).length > 65536 || data.get_size () > 32)
                throw new SyncError.LIMIT ("Sync record is too large");
            foreach (string field in data.get_members ()) {
                if (!(field in new string[] {"id", "provider", "service_id", "kind", "title", "duration", "is_live", "created_at", "modified_at", "revision", "artwork_uri", "view_count_text", "published_text", "published_at", "music_byline", "video_byline", "name", "media_id", "creator_id", "mode", "source", "snapshot_at", "refresh_state", "playlist_id", "upstream_id", "unavailable", "ordinal", "action", "identity", "is_local", "byline", "played_at", "amount", "seconds", "completed", "session", "sequence", "resume"}))
                    throw new SyncError.INVALID ("Sync record contains unsupported fields");
                var value = data.get_member (field);
                if (value.get_node_type () == Json.NodeType.NULL) continue;
                if (value.get_node_type () != Json.NodeType.VALUE) throw new SyncError.INVALID ("Sync record contains a nested value");
                if (value.get_value_type () == typeof (string)) {
                    if (value.get_string ().length > 16384 || !value.get_string ().validate ())
                        throw new SyncError.INVALID ("Sync text exceeds its limit");
                } else if (value.get_value_type () == typeof (int64) || value.get_value_type () == typeof (double)) {
                    if (!value.get_double ().is_finite ()) throw new SyncError.INVALID ("Invalid numeric sync value");
                } else if (value.get_value_type () != typeof (bool)) throw new SyncError.INVALID ("Invalid sync value");
            }
            if (data.has_member ("artwork_uri") && data.get_member ("artwork_uri").get_node_type () != Json.NodeType.NULL)
                Rules.artwork (required_text (data, "artwork_uri", 4096));
            if (entity == "plays") {
                int64 amount;
                if (!integer (data, "amount", out amount) || amount < 1 || amount > 1000000000)
                    throw new SyncError.INVALID ("Invalid playback count");
            }
            if (is_resume (entity) || entity == "plays" || entity == "likes" || entity == "feedback") {
                if (data.has_member ("mode") && data.get_member ("mode").get_node_type () != Json.NodeType.NULL)
                    Rules.mode (required_text (data, "mode", 16));
            }
            if (entity == "positions") {
                var seconds = data.get_member ("seconds");
                if (seconds == null || seconds.get_node_type () != Json.NodeType.VALUE ||
                    !(seconds.get_value_type () == typeof (double) || seconds.get_value_type () == typeof (int64)))
                    throw new SyncError.INVALID ("Invalid resume position");
                double position = seconds.get_double ();
                if (position.is_nan () || position.is_infinity () != 0 || position < 0 || position > 31536000)
                    throw new SyncError.INVALID ("Invalid resume position");
            }
            validate_key (entity, operation.get_string_member ("key"), data);
            if (entity in new string[] {"plays", "sessions", "history_clear", "resume_reset"} && option (operation, "deleted"))
                throw new SyncError.INVALID ("Immutable sync events cannot be deleted");
        }

        private static string media_key (Json.Object data, string field = "media_id") throws Error {
            string value = required_text (data, field, 512);
            if (!value.has_prefix ("youtube:"))
                throw new SyncError.INVALID ("Invalid media reference");
            string service = value.substring (8); Rules.token (service);
            return value;
        }

        private static string creator_key (Json.Object data) throws Error {
            string value = required_text (data, "creator_id", 512);
            string[] fields = value.split (":");
            if (fields.length != 3 || fields[0] != "youtube" || !(fields[1] in new string[] {"channel", "artist"}))
                throw new SyncError.INVALID ("Invalid creator reference");
            Rules.token (fields[2]); return value;
        }

        private static string data_mode (Json.Object data) throws Error {
            string value = required_text (data, "mode", 16); Rules.mode (value); return value;
        }

        private static void validate_key (string entity, string key, Json.Object data) throws Error {
            string? expected = null;
            switch (entity) {
                case "media":
                    if (required_text (data, "provider") != "youtube") throw new SyncError.INVALID ("Invalid media provider");
                    var reference = new Json.Object (); reference.set_string_member ("media_id", "youtube:" + required_text (data, "service_id", 256));
                    expected = media_key (reference); break;
                case "creators":
                    if (required_text (data, "provider") != "youtube") throw new SyncError.INVALID ("Invalid creator provider");
                    var creator_reference = new Json.Object (); creator_reference.set_string_member ("creator_id", "youtube:" + required_text (data, "kind", 16) + ":" + required_text (data, "service_id", 256));
                    expected = creator_key (creator_reference); break;
                case "media_creators": expected = media_key (data) + "/" + creator_key (data); break;
                case "follows": expected = creator_key (data); break;
                case "likes": expected = data_mode (data) + ":" + media_key (data); break;
                case "feedback":
                    string action = required_text (data, "action", 32);
                    if (!(action in new string[] {"not_interested", "hide_creator"})) throw new SyncError.INVALID ("Invalid feedback kind");
                    expected = data_mode (data) + ":" + (action == "not_interested" ? media_key (data) : creator_key (data)); break;
                case "playlists":
                    string mode = data_mode (data); string source = required_text (data, "source", 16);
                    if (source == "local") expected = required_text (data, "id", 256);
                    else if (source == "mirror") {
                        string service = required_text (data, "service_id", 256); Rules.token (service); expected = mode + ":" + service;
                    } else throw new SyncError.INVALID ("Invalid playlist source");
                    break;
                case "playlist_entries":
                    string parent = required_text (data, "playlist_id", 512);
                    if (parent.has_prefix ("video:") || parent.has_prefix ("music:")) {
                        if (data.has_member ("upstream_id") && data.get_member ("upstream_id").get_node_type () != Json.NodeType.NULL)
                            expected = parent + "/upstream:" + required_text (data, "upstream_id", 256);
                        else if (data.has_member ("media_id") && data.get_member ("media_id").get_node_type () != Json.NodeType.NULL) {
                            string prefix = parent + "/media:" + media_key (data) + "/occurrence:";
                            int64 rank = 0;
                            if (!key.has_prefix (prefix) || !int64.try_parse (key.substring (prefix.length), out rank) ||
                                rank < 1 || rank.to_string () != key.substring (prefix.length))
                                throw new SyncError.INVALID ("Playlist occurrence identity does not match its payload");
                            expected = key;
                        } else expected = required_text (data, "id", 256);
                    } else expected = required_text (data, "id", 256);
                    break;
                case "recent_collections":
                    int64 local = 0;
                    if (!integer (data, "is_local", out local) || local > 1) throw new SyncError.INVALID ("Invalid collection source");
                    expected = data_mode (data) + ":" + required_text (data, "kind", 16) + ":" + local.to_string () + ":" + required_text (data, "identity", 512); break;
                case "sessions": expected = required_text (data, "session", 256); media_key (data); data_mode (data); break;
                case "positions": expected = data_mode (data) + ":" + media_key (data) + ":" + required_text (data, "session", 256); break;
                case "plays": media_key (data); data_mode (data); break;
                case "history_clear": case "resume_reset":
                    if (data.has_member ("media_id") && data.get_member ("media_id").get_node_type () != Json.NodeType.NULL) media_key (data);
                    if (data.has_member ("mode") && data.get_member ("mode").get_node_type () != Json.NodeType.NULL) data_mode (data);
                    break;
            }
            if (expected != null && expected != key) throw new SyncError.INVALID ("Sync identity does not match its payload");
            if (!(entity in new string[] {"sessions", "history_clear", "resume_reset"})) required_text (data, "id", 256);
        }

        private static string identity_signature (string entity, string key, Json.Object data) throws Error {
            if (entity == "playlists") return key + "\n" + data_mode (data) + "\n" + required_text (data, "source", 16);
            if (entity == "playlist_entries") return key + "\n" + required_text (data, "playlist_id", 512);
            if (entity in new string[] {"plays", "positions"}) return data_mode (data) + ":" + media_key (data);
            if (entity == "sessions") return key + "\n" + data_mode (data) + ":" + media_key (data);
            return key;
        }

        private string? physical_signature (string entity, string id) throws Error {
            string? query = null;
            string media = "'youtube:'||m.service_id";
            string creator = "'youtube:'||c.kind||':'||c.service_id";
            string playlist = "CASE WHEN p.source='local' THEN p.id ELSE p.mode||':'||p.service_id END";
            switch (entity) {
                case "media": query = "SELECT 'youtube:'||service_id FROM media WHERE id=?"; break;
                case "creators": query = "SELECT 'youtube:'||kind||':'||service_id FROM creators WHERE id=?"; break;
                case "media_creators": query = "SELECT " + media + "||'/'||" + creator + " FROM media_creators r JOIN media m ON m.id=r.media_id JOIN creators c ON c.id=r.creator_id WHERE r.id=?"; break;
                case "follows": query = "SELECT " + creator + " FROM follows r JOIN creators c ON c.id=r.creator_id WHERE r.id=?"; break;
                case "likes": query = "SELECT r.mode||':'||" + media + " FROM likes r JOIN media m ON m.id=r.media_id WHERE r.id=?"; break;
                case "feedback": query = "SELECT r.mode||':'||COALESCE(" + media + "," + creator + ") FROM feedback r LEFT JOIN media m ON m.id=r.media_id LEFT JOIN creators c ON c.id=r.creator_id WHERE r.id=?"; break;
                case "playlists": query = "SELECT (" + playlist + ")||char(10)||p.mode||char(10)||p.source FROM playlists p WHERE p.id=?"; break;
                case "playlist_entries":
                    query = "SELECT (CASE WHEN p.source='local' THEN e.id WHEN e.upstream_id IS NOT NULL THEN (" + playlist + ")||'/upstream:'||e.upstream_id WHEN e.media_id IS NOT NULL THEN (" + playlist + ")||'/media:'||" + media + "||'/occurrence:'||(SELECT count(*) FROM playlist_entries occurrence WHERE occurrence.playlist_id=e.playlist_id AND occurrence.media_id=e.media_id AND occurrence.ordinal<=e.ordinal) ELSE e.id END)||char(10)||(" + playlist + ") FROM playlist_entries e JOIN playlists p ON p.id=e.playlist_id LEFT JOIN media m ON m.id=e.media_id WHERE e.id=?"; break;
                case "recent_collections": query = "SELECT mode||':'||kind||':'||is_local||':'||identity FROM recent_collections WHERE id=?"; break;
                case "plays": query = "SELECT r.mode||':'||" + media + " FROM history r JOIN media m ON m.id=r.media_id WHERE r.id=?"; break;
                case "positions": query = "SELECT r.mode||':'||" + media + " FROM positions r JOIN media m ON m.id=r.media_id WHERE r.id=?"; break;
            }
            if (query == null) return null;
            var row = db.prepare (query, {id}); return db.next (row) ? row.column_text (0) : null;
        }

        private HashTable<string, string> known_aliases (Json.Array changes) throws Error {
            var result = new HashTable<string, string> (str_hash, str_equal);
            string?[] entities = {}; string?[] ids = {}; string entity_slots = "", id_slots = "";
            for (uint i = 0; i < changes.get_length (); i++) {
                var op = changes.get_object_element (i); var data = op.get_object_member ("data");
                if (!data.has_member ("id")) continue;
                entities += op.get_string_member ("entity"); ids += required_text (data, "id", 256);
                entity_slots += entity_slots == "" ? "?" : ",?"; id_slots += id_slots == "" ? "?" : ",?";
            }
            if (ids.length == 0) return result;
            string?[] values = {}; foreach (string? value in entities) values += value; foreach (string? value in ids) values += value;
            // One indexed entity scan for the whole batch, rather than a JSON
            // scan for every incoming record in a large retained library.
            var row = db.prepare ("SELECT entity,record_key,data FROM sync_state WHERE entity IN (" + entity_slots + ") AND json_extract(data,'$.id') IN (" + id_slots + ")", values);
            while (db.next (row)) {
                var data = parse_object (row.column_text (2)); string entity = row.column_text (0);
                string map_key = entity + "\n" + required_text (data, "id", 256);
                string signature = identity_signature (entity, row.column_text (1), data);
                string? previous = result.lookup (map_key);
                if (previous != null && previous != signature) throw new SyncError.INVALID ("A synchronized record ID belongs to multiple identities");
                result.insert (map_key, signature);
            }
            return result;
        }

        private void protect_identity (Json.Object operation, HashTable<string, string> batch_ids,
                                       HashTable<string, string> aliases, HashTable<string, Json.Object> batch_records) throws Error {
            string entity = operation.get_string_member ("entity"); string key = operation.get_string_member ("key");
            var data = operation.get_object_member ("data"); string signature = identity_signature (entity, key, data);
            string record = entity + "\n" + key; var batch_record = batch_records.lookup (record);
            if (batch_record != null && (identity_signature (entity, key, batch_record) != signature ||
                (entity in new string[] {"plays", "sessions", "history_clear", "resume_reset"} && !batch_record.equal (data))))
                throw new SyncError.INVALID ("An immutable sync identity was reassigned within the batch");
            batch_records.insert (record, data);
            var previous = db.prepare ("SELECT data FROM sync_state WHERE entity=? AND record_key=?", {entity, key});
            if (db.next (previous)) {
                var known = parse_object (previous.column_text (0));
                if (identity_signature (entity, key, known) != signature ||
                    (entity in new string[] {"plays", "sessions", "history_clear", "resume_reset"} && !known.equal (data)))
                    throw new SyncError.INVALID ("An immutable sync identity was reassigned");
            }
            if (!data.has_member ("id")) return;
            string id = required_text (data, "id", 256);
            string map_key = entity + "\n" + id;
            string? batch = batch_ids.lookup (map_key);
            if (batch != null && batch != signature) throw new SyncError.INVALID ("A record ID was reassigned within the sync batch");
            batch_ids.insert (map_key, signature);
            string? physical = physical_signature (entity, id);
            if (physical != null && physical != signature) throw new SyncError.INVALID ("A local record ID belongs to another identity");
            string? alias = aliases.lookup (map_key);
            if (alias != null && alias != signature) throw new SyncError.INVALID ("A synchronized record ID belongs to another identity");
        }

        private bool is_replay (Json.Object op) throws Error {
            var existing = db.prepare ("SELECT id,actor,counter,clock,entity,record_key,deleted,data,context FROM sync_ops WHERE id=? OR (actor=? AND counter=?)",
                {op.get_string_member ("id"), op.get_string_member ("actor"), op.get_int_member ("counter").to_string ()});
            if (!db.next (existing)) return false;
            if (existing.column_text (0) != op.get_string_member ("id") || existing.column_text (1) != op.get_string_member ("actor") ||
                existing.column_int64 (2) != op.get_int_member ("counter") || existing.column_int64 (3) != op.get_int_member ("clock") ||
                existing.column_text (4) != op.get_string_member ("entity") || existing.column_text (5) != op.get_string_member ("key") ||
                (existing.column_int (6) != 0) != option (op, "deleted") ||
                !parse_object (existing.column_text (7)).equal (op.get_object_member ("data")) ||
                !parse_object (existing.column_text (8)).equal (op.get_object_member ("context")))
                throw new SyncError.INVALID ("Sync operation identity was reused");
            return true;
        }

        private static bool hex_identity (string value) {
            if (value.length != 32) return false;
            foreach (char c in value.to_utf8 ()) {
                if (c == 0) break;
                if (!(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f')) return false;
            }
            return true;
        }

        public void accept (Json.Array changes, bool history = true, bool resume = true, string? actor = null) throws Error {
            if (changes.get_length () > BATCH_LIMIT) throw new SyncError.LIMIT ("Sync batch is too large");
            if (changes.get_length () == 0) return;
            db.bound_sync_work ();
            try {
            var pending = new Json.Array ();
            // Validate the full batch before changing any durable state.
            for (uint i = 0; i < changes.get_length (); i++) {
                var node = changes.get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT) throw new SyncError.INVALID ("Invalid sync operation");
                var op = node.get_object (); validate (op);
                if (actor != null && required_text (op, "actor", 128) != actor)
                    throw new SyncError.INVALID ("Sync operation belongs to another device");
                if (!is_replay (op)) pending.add_object_element (op);
            }
            if (pending.get_length () == 0) return;
            var aliases = known_aliases (pending);
            var batch_ids = new HashTable<string, string> (str_hash, str_equal);
            var batch_records = new HashTable<string, Json.Object> (str_hash, str_equal);
            for (uint i = 0; i < pending.get_length (); i++) protect_identity (pending.get_object_element (i), batch_ids, aliases, batch_records);
            bool applied = false;
            for (uint i = 0; i < pending.get_length (); i++) {
                var op = pending.get_object_element (i);
                string entity = op.get_string_member ("entity");
                if (!shared (entity, history, resume)) continue;
                string id = op.get_string_member ("id");
                string origin = op.get_string_member ("actor");
                int64 counter = op.get_int_member ("counter");
                if (is_replay (op)) continue;
                db.write ("INSERT INTO sync_ops(id,actor,counter,clock,entity,record_key,deleted,data,context,acked) VALUES(?,?,?,?,?,?,?,?,?,1)",
                    {id, origin, counter.to_string (), op.get_int_member ("clock").to_string (), entity,
                     op.get_string_member ("key"), option (op, "deleted") ? "1" : "0",
                     serialize (op.get_object_member ("data")), serialize (op.get_object_member ("context"))});
                applied = true;
            }
            if (applied) {
                db.recover_sync_counter ();
                db.exec (SharedSchema.MATERIALIZE);
            }
            } finally { db.finish_sync_work (); }
        }

        // Catalog rows also describe local queues, caches and private activity.
        // Authorize their payloads through portable references, never merely
        // because a provider result happened to enter the local catalog.
        internal void prepare_shared_metadata (bool history, bool resume) throws Error {
            db.exec ("""
                DROP TABLE IF EXISTS temp.shared_metadata;
                CREATE TEMP TABLE shared_metadata(entity TEXT NOT NULL,record_key TEXT NOT NULL,
                    promotion INTEGER NOT NULL,PRIMARY KEY(entity,record_key));
                """);
            string categories = "'likes','playlist_entries','feedback'" +
                (history ? ",'plays'" : "") + (resume ? ",'sessions','positions'" : "");
            // Track the earliest current authorization, so a later checkpoint
            // or another credited item does not republish already shared metadata.
            db.exec ("""
                INSERT INTO shared_metadata SELECT 'media',json_extract(s.data,'$.media_id'),MIN(o.seq)
                FROM sync_state s JOIN sync_ops o ON o.id=s.op_id
                WHERE s.entity IN (
                """ + categories + """
                ) AND json_type(s.data,'$.media_id')='text' GROUP BY json_extract(s.data,'$.media_id');
                INSERT INTO shared_metadata SELECT 'creators',json_extract(s.data,'$.creator_id'),MIN(o.seq)
                FROM sync_state s JOIN sync_ops o ON o.id=s.op_id
                WHERE s.entity IN ('follows','feedback') AND json_type(s.data,'$.creator_id')='text'
                GROUP BY json_extract(s.data,'$.creator_id');
                INSERT INTO shared_metadata
                SELECT 'media_creators',s.record_key,MAX(m.promotion,o.seq)
                FROM sync_state s JOIN sync_ops o ON o.id=s.op_id
                JOIN shared_metadata m ON m.entity='media' AND m.record_key=json_extract(s.data,'$.media_id')
                WHERE s.entity='media_creators';
                INSERT OR IGNORE INTO shared_metadata
                SELECT 'media_creators',a.record_key||'/youtube:'||c.kind||':'||c.service_id,a.promotion
                FROM shared_metadata a JOIN media m ON m.provider='youtube' AND m.service_id=substr(a.record_key,9)
                JOIN media_creators mc ON mc.media_id=m.id JOIN creators c ON c.id=mc.creator_id
                WHERE a.entity='media';
                INSERT INTO shared_metadata
                SELECT 'creators',substr(record_key,instr(record_key,'/')+1),MIN(promotion)
                FROM shared_metadata WHERE entity='media_creators' GROUP BY substr(record_key,instr(record_key,'/')+1)
                ON CONFLICT(entity,record_key) DO UPDATE SET promotion=MIN(promotion,excluded.promotion);
                """);
        }

        private void publish_browsing_catalog () throws Error {
            // Publish current catalog rows and credits only after a durable,
            // permitted library reference authorizes them. Protocol 1 peers
            // receive these as ordinary metadata operations.
            db.exec ("""
                INSERT INTO sync_local(entity,record_key,data)
                SELECT a.entity,a.record_key,json_object('id',m.id,'provider',m.provider,'service_id',m.service_id,
                    'kind',m.kind,'title',m.title,'duration',m.duration,'is_live',m.is_live,'created_at',m.created_at,
                    'modified_at',m.modified_at,'revision',m.revision,'artwork_uri',m.artwork_uri,
                    'view_count_text',m.view_count_text,'published_text',m.published_text,'published_at',m.published_at,
                    'music_byline',m.music_byline,'video_byline',m.video_byline)
                FROM shared_metadata a JOIN media m ON m.provider='youtube' AND m.service_id=substr(a.record_key,9)
                WHERE a.entity='media' AND NOT EXISTS(SELECT 1 FROM sync_state s WHERE s.entity=a.entity AND s.record_key=a.record_key);
                INSERT INTO sync_local(entity,record_key,data)
                SELECT a.entity,a.record_key,json_object('id',c.id,'provider',c.provider,'service_id',c.service_id,
                    'kind',c.kind,'name',c.name,'created_at',c.created_at,'modified_at',c.modified_at,
                    'revision',c.revision,'artwork_uri',c.artwork_uri)
                FROM creators c JOIN shared_metadata a ON a.entity='creators' AND a.record_key='youtube:'||c.kind||':'||c.service_id
                WHERE NOT EXISTS(SELECT 1 FROM sync_state s WHERE s.entity=a.entity AND s.record_key=a.record_key);
                INSERT INTO sync_local(entity,record_key,data)
                SELECT credit.entity,credit.record_key,json_object('id',mc.id,'media_id',a.record_key,
                    'creator_id','youtube:'||c.kind||':'||c.service_id,'created_at',mc.created_at,
                    'modified_at',mc.modified_at,'revision',mc.revision)
                FROM shared_metadata a JOIN media m ON m.provider='youtube' AND m.service_id=substr(a.record_key,9)
                JOIN media_creators mc ON mc.media_id=m.id JOIN creators c ON c.id=mc.creator_id
                JOIN shared_metadata credit ON credit.entity='media_creators' AND credit.record_key=a.record_key||'/youtube:'||c.kind||':'||c.service_id
                WHERE a.entity='media' AND NOT EXISTS(SELECT 1 FROM sync_state s WHERE s.entity=credit.entity AND s.record_key=credit.record_key);
                """);
        }

        internal int64 pending_browsing_catalog () throws Error {
            return db.scalar ("""
                SELECT count(*) FROM shared_metadata a
                WHERE NOT EXISTS(SELECT 1 FROM sync_state s WHERE s.entity=a.entity AND s.record_key=a.record_key)
                  AND CASE a.entity
                    WHEN 'media' THEN EXISTS(SELECT 1 FROM media WHERE provider='youtube' AND service_id=substr(a.record_key,9))
                    WHEN 'creators' THEN EXISTS(SELECT 1 FROM creators WHERE 'youtube:'||kind||':'||service_id=a.record_key)
                    ELSE 1 END
                """);
        }

        internal const string METADATA_FILTER = "(entity NOT IN ('media','creators','media_creators') OR " +
            "EXISTS(SELECT 1 FROM shared_metadata allowed WHERE allowed.entity=sync_ops.entity AND allowed.record_key=sync_ops.record_key))";

        internal const string TRANSFER_FILTER = "(entity NOT IN ('media','creators','media_creators','positions') OR " +
            "id IN (SELECT op_id FROM sync_transfer))";

        private static string transfer_filter (bool history, bool resume) {
            return (history ? "" : " AND entity NOT IN ('plays','history_clear','recent_collections')") +
                (resume ? "" : " AND entity NOT IN ('positions','sessions','resume_reset')") +
                " AND " + METADATA_FILTER + " AND " + TRANSFER_FILTER;
        }

        private static string metadata_field (string field, bool identity = false) {
            string value = "json_extract(fieldop.data,'$." + field + "')";
            string known = field == "published_at" ? value + ">0" : "NULLIF(" + value + ",'') IS NOT NULL";
            return "(SELECT " + (identity ? "fieldop.id" : value) + " FROM sync_ops fieldop WHERE fieldop.entity=s.entity " +
                "AND fieldop.record_key=s.record_key AND " + known + " ORDER BY fieldop.clock DESC,fieldop.actor DESC,fieldop.id DESC LIMIT 1)";
        }

        private static string promoted_metadata () {
            var media = new StringBuilder ("json_set(s.data");
            foreach (string field in new string[] {"music_byline", "video_byline", "artwork_uri", "view_count_text", "published_text", "published_at"})
                media.append (",'$." + field + "',COALESCE(" + metadata_field (field) + ",json_extract(s.data,'$." + field + "'))");
            media.append (")");
            return "CASE WHEN s.entity='media' THEN " + media.str + " WHEN s.entity='creators' THEN " +
                "json_set(s.data,'$.artwork_uri',COALESCE(" + metadata_field ("artwork_uri") + ",json_extract(s.data,'$.artwork_uri'))) ELSE s.data END";
        }

        // Registers transfer their current value, not every cached refresh or
        // checkpoint. Keep field contributors used by shared materialization,
        // so a sparse newer metadata record cannot erase known artwork/credits.
        internal void prepare_transfer () throws Error {
            db.exec ("""
                DROP TABLE IF EXISTS temp.sync_transfer;
                CREATE TEMP TABLE sync_transfer(op_id TEXT PRIMARY KEY NOT NULL);
                INSERT INTO sync_transfer SELECT s.op_id FROM sync_state s WHERE s.entity='positions'
                    OR EXISTS(SELECT 1 FROM shared_metadata allowed WHERE allowed.entity=s.entity AND allowed.record_key=s.record_key);
                """);
            foreach (string entity in new string[] {"media", "creators"}) {
                string[] fields = entity == "media" ?
                    new string[] {"music_byline", "video_byline", "artwork_uri", "view_count_text", "published_text", "published_at"} :
                    new string[] {"artwork_uri"};
                foreach (string field in fields)
                    db.exec ("INSERT OR IGNORE INTO sync_transfer SELECT " + metadata_field (field, true) +
                        " FROM sync_state s JOIN shared_metadata allowed ON allowed.entity=s.entity AND allowed.record_key=s.record_key WHERE s.entity='" + entity + "'");
            }
        }

        public Json.Array changes (int64 after = 0, bool history = true, bool resume = true, bool outgoing = false,
                                   out int64 cursor = null, out int64[] sequences = null) throws Error {
            prepare_shared_metadata (history, resume);
            publish_browsing_catalog ();
            if (after > 0) {
                // A peer may already have skipped a cached/private identity.
                // Promote its current metadata after a newly shared reference,
                // so ordinary bounded journal paging can deliver dependencies.
                // Fold known optional fields into that snapshot so a peer that
                // skipped older private records receives complete metadata.
                db.write ("""
                    INSERT INTO sync_local(entity,record_key,deleted,data)
                    SELECT s.entity,s.record_key,s.deleted,
                    """ + promoted_metadata () + """ FROM sync_state s
                    JOIN shared_metadata allowed ON allowed.entity=s.entity AND allowed.record_key=s.record_key
                    JOIN sync_ops o ON o.id=s.op_id WHERE o.seq<=? AND allowed.promotion>?
                    """, {after.to_string (), after.to_string ()});
            }
            prepare_transfer ();
            cursor = after;
            int64[] delivered = {};
            var result = new Json.Array ();
            int bytes = 2;
            bool byte_limit = false;
            var row = db.prepare ("SELECT seq,id,actor,counter,clock,entity,record_key,deleted,data,context FROM sync_ops WHERE seq>?" +
                (outgoing ? " AND acked=0" : "") +
                transfer_filter (history, resume) +
                (outgoing ? " ORDER BY CASE WHEN entity IN ('history_clear','resume_reset') OR (deleted=1 AND entity IN ('playlists','playlist_entries')) THEN 0 ELSE 1 END,seq LIMIT ?" : " ORDER BY seq LIMIT ?"),
                {after.to_string (), BATCH_LIMIT.to_string ()});
            while (db.next (row)) {
                int64 sequence = row.column_int64 (0);
                string entity = row.column_text (5);
                if (!shared (entity, history, resume)) { cursor = sequence; continue; }
                if (entity in new string[] {"media", "creators", "media_creators"} &&
                    db.scalar ("SELECT count(*) FROM shared_metadata WHERE entity=? AND record_key=?", {entity, row.column_text (6)}) == 0) {
                    cursor = sequence; continue;
                }
                var op = new Json.Object ();
                op.set_string_member ("id", row.column_text (1)); op.set_string_member ("actor", row.column_text (2));
                op.set_int_member ("counter", row.column_int64 (3)); op.set_int_member ("clock", row.column_int64 (4));
                op.set_string_member ("entity", entity); op.set_string_member ("key", row.column_text (6));
                op.set_boolean_member ("deleted", row.column_int (7) != 0);
                op.set_object_member ("data", parse_object (row.column_text (8)));
                op.set_object_member ("context", parse_object (row.column_text (9)));
                int size = serialize (op).length + 1;
                if (bytes + size > BATCH_BYTES) { byte_limit = true; break; }
                bytes += size;
                result.add_object_element (op);
                delivered += sequence;
                cursor = sequence;
            }
            // Filtered revisions can occupy arbitrarily long journal stretches.
            // Advance over that tail in one response, including an empty batch.
            if (!outgoing && !byte_limit && result.get_length () < BATCH_LIMIT)
                cursor = db.scalar ("SELECT COALESCE(MAX(seq),0) FROM sync_ops");
            sequences = (owned) delivered;
            return result;
        }

        public Json.Object exchange (Json.Object request, string? device_id = null, out int64[] sequences = null,
                                     out int64 acknowledged = null) throws Error {
            int64 version = 0, cursor = 0, ack = 0;
            if (!integer (request, "version", out version) || version != PROTOCOL)
                throw new SyncError.VERSION ("Sync protocol versions differ. Update Anthology on both devices.");
            if (serialize (request).length > PAYLOAD_LIMIT) throw new SyncError.LIMIT ("Sync request is too large");
            if (!integer (request, "cursor", out cursor, 0) || !integer (request, "ack", out ack, 0))
                throw new SyncError.INVALID ("Invalid sync cursor");
            var current = status ();
            if (!current.get_boolean_member ("enabled")) throw new SyncError.INVALID ("Sync is disabled");
            if (request.has_member ("group_id") && required_text (request, "group_id", 128) != current.get_string_member ("group_id"))
                throw new SyncError.GROUP ("This device belongs to another library sync group. Forget the pairing and pair again.");
            bool history = option (request, "share_history") && current.get_boolean_member ("share_history");
            bool resume = option (request, "share_resume") && current.get_boolean_member ("share_resume");
            bool upload_complete = option (request, "upload_complete");
            int64 journal_head = db.scalar ("SELECT COALESCE(MAX(seq),0) FROM sync_ops");
            bool reset = cursor > journal_head ||
                (request.has_member ("epoch") && required_text (request, "epoch", 128) != current.get_string_member ("epoch"));
            if (reset) cursor = 0;
            var input = request.get_member ("changes");
            if (input == null || input.get_node_type () != Json.NodeType.ARRAY) throw new SyncError.INVALID ("Sync changes must be an array");
            var incoming = input.get_array ();
            // A paired member may relay immutable operations from another member
            // after host restoration. Authentication belongs to the transport;
            // operation actors retain their original causal provenance.
            accept (incoming, history, resume);
            var accepted = new Json.Array ();
            for (uint i = 0; i < incoming.get_length (); i++) {
                var op = incoming.get_object_element (i);
                if (shared (op.get_string_member ("entity"), history, resume)) accepted.add_string_element (op.get_string_member ("id"));
            }
            int64 next;
            var output = changes (cursor, history, resume, false, out next, out sequences);
            var response = new Json.Object ();
            response.set_int_member ("version", PROTOCOL);
            response.set_string_member ("group_id", current.get_string_member ("group_id"));
            response.set_string_member ("epoch", current.get_string_member ("epoch"));
            response.set_int_member ("cursor", next);
            bool more = next < db.scalar ("SELECT COALESCE(MAX(seq),0) FROM sync_ops");
            bool complete = upload_complete && !reset && !more && cursor == next && ack == next &&
                incoming.get_length () == 0 && output.get_length () == 0;
            response.set_boolean_member ("more", more);
            response.set_boolean_member ("complete", complete);
            response.set_int_member ("remaining", more ? db.scalar (
                "SELECT count(*) FROM sync_ops WHERE seq>?" + transfer_filter (history, resume), {next.to_string ()}) : 0);
            response.set_boolean_member ("reset", reset);
            response.set_boolean_member ("share_history", history);
            response.set_boolean_member ("share_resume", resume);
            response.set_array_member ("ack", accepted); response.set_array_member ("changes", output);
            // An old epoch's acknowledgement cannot acknowledge this journal.
            // Clamp other acknowledgements to the head that existed on receipt.
            acknowledged = reset ? 0 : int64.min (ack, journal_head);
            if (device_id != null) {
                string now = get_real_time ().to_string ();
                db.write ("UPDATE sync_devices SET cursor=CASE WHEN ?='1' THEN 0 ELSE MIN(MAX(cursor,?),?) END," +
                    "last_sync=?,last_completed_sync=CASE WHEN ?='1' THEN ? ELSE last_completed_sync END WHERE device_id=? AND revoked=0",
                    {reset ? "1" : "0", acknowledged.to_string (), journal_head.to_string (), now, complete ? "1" : "0", now, device_id});
            }
            return response;
        }

        // Local checkpoint writes keep their original session through remote
        // resets. Automatic activity recording checks its privacy setting first.
        public void begin_session (string media_id, string mode) throws Error {
            Rules.mode (mode); db.require ("media", media_id);
            string session = Uuid.string_random ();
            db.write ("INSERT INTO sync_sessions(media_id,mode,session,sequence) VALUES(?,?,?,0) ON CONFLICT(media_id,mode) DO UPDATE SET session=excluded.session,sequence=0", {media_id, mode, session});
            db.write ("INSERT INTO sync_local(entity,record_key,data) SELECT 'sessions',?,json_object('media_id','youtube:'||service_id,'mode',?,'session',?) FROM media WHERE id=?", {session, mode, session, media_id});
        }

        public bool checkpoint (string media_id, string mode) throws Error {
            if (db.scalar ("SELECT count(*) FROM sync_sessions WHERE media_id=? AND mode=?", {media_id, mode}) == 0)
                begin_session (media_id, mode);
            if (db.scalar ("""
                SELECT count(*) FROM sync_sessions local JOIN sync_state session
                    ON session.entity='sessions' AND session.record_key=local.session
                WHERE local.media_id=? AND local.mode=? AND EXISTS(
                    SELECT 1 FROM sync_state reset WHERE reset.entity='resume_reset'
                    AND (json_extract(reset.data,'$.mode') IS NULL OR json_extract(reset.data,'$.mode')=local.mode)
                    AND (json_extract(reset.data,'$.media_id') IS NULL OR json_extract(reset.data,'$.media_id')=(SELECT 'youtube:'||service_id FROM media WHERE id=local.media_id))
                    AND COALESCE(json_extract(session.context,'$."'||reset.actor||'"'),0)<reset.counter)
                """, {media_id, mode}) != 0) return false;
            db.write ("UPDATE sync_sessions SET sequence=sequence+1 WHERE media_id=? AND mode=?", {media_id, mode});
            return true;
        }

        public void reset_resume (string media_id, string mode) throws Error {
            db.write ("INSERT INTO sync_local(entity,record_key,data) SELECT 'resume_reset',?,json_object('media_id','youtube:'||service_id,'mode',?) FROM media WHERE id=?", {Uuid.string_random (), mode, media_id});
            // Keep an active playback session's identity: later checkpoints from it
            // remain suppressed until a genuinely new selection begins a session.
        }

        public void clear_history (string? mode = null, string? media_id = null, bool resume = true) throws Error {
            if (mode != null) Rules.mode (mode);
            db.write ("INSERT INTO sync_local(entity,record_key,data) VALUES('history_clear',?,json_object('mode',?,'media_id',(SELECT 'youtube:'||service_id FROM media WHERE id=?),'resume',0))", {Uuid.string_random (), mode, media_id});
            if (resume)
                db.write ("INSERT INTO sync_local(entity,record_key,data) VALUES('resume_reset',?,json_object('mode',?,'media_id',(SELECT 'youtube:'||service_id FROM media WHERE id=?)))", {Uuid.string_random (), mode, media_id});
        }
    }
}
