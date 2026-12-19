namespace Anthology.Storage {
    // Authentication metadata is device-local and never enters the portable change log.
    public class SyncHostStorage : Object {
        private Database db;
        internal SyncHostStorage (Database db) { this.db = db; }

        public void register_device (string id, string name, string token_hash) throws Error {
            if (id.length != 32 || !Regex.match_simple ("^[0-9a-f]{32}$", id) || name.strip ().length == 0 || name.length > 128 ||
                !name.validate () || token_hash.length != 64)
                throw new StorageError.INVALID ("Invalid device identity");
            // A fresh invitation deliberately rotates an existing device's token.
            // This also recovers a pairing whose committed response was lost.
            if (db.scalar ("SELECT count(*) FROM sync_devices WHERE revoked=0") >= 32 &&
                db.scalar ("SELECT count(*) FROM sync_devices WHERE device_id=? AND revoked=0", {id}) == 0)
                throw new StorageError.INVALID ("Disconnect a device before pairing another");
            db.write ("INSERT INTO sync_devices(device_id,name,token_hash) VALUES(?,?,?) " +
                "ON CONFLICT(device_id) DO UPDATE SET name=excluded.name,token_hash=excluded.token_hash,revoked=0", {id, name, token_hash});
        }

        public string? authenticate (string token_hash) throws Error {
            var row = db.prepare ("SELECT device_id FROM sync_devices WHERE token_hash=? AND revoked=0", {token_hash});
            return db.next (row) ? row.column_text (0) : null;
        }

        public void revoke_device (string id) throws Error {
            db.write ("UPDATE sync_devices SET revoked=1,token_hash=? WHERE device_id=?", {Uuid.string_random (), id});
        }

        public Json.Array devices () throws Error {
            var result = new Json.Array ();
            var row = db.prepare ("SELECT device_id,name,revoked,last_sync,cursor,last_completed_sync FROM sync_devices ORDER BY revoked,name,device_id");
            while (db.next (row)) {
                var device = new Json.Object ();
                device.set_string_member ("device_id", row.column_text (0));
                device.set_string_member ("name", row.column_text (1));
                device.set_boolean_member ("revoked", row.column_int (2) != 0);
                device.set_int_member ("last_connected", row.column_int64 (3));
                device.set_int_member ("cursor", row.column_int64 (4));
                device.set_int_member ("last_completed_sync", row.column_int64 (5));
                result.add_object_element (device);
            }
            return result;
        }

        public int64 pending () throws Error {
            if (db.scalar ("SELECT count(*) FROM sync_devices WHERE revoked=0") == 0) return 0;
            var sync = new SyncRepository (db);
            sync.prepare_shared_metadata (
                db.scalar ("SELECT share_history FROM sync_meta") != 0,
                db.scalar ("SELECT share_resume FROM sync_meta") != 0);
            sync.prepare_transfer ();
            return db.scalar ("SELECT count(*) FROM sync_ops WHERE seq>(SELECT min(cursor) FROM sync_devices WHERE revoked=0) " +
                "AND (entity NOT IN ('plays','history_clear','recent_collections') OR (SELECT share_history FROM sync_meta)=1) " +
                "AND (entity NOT IN ('sessions','positions','resume_reset') OR (SELECT share_resume FROM sync_meta)=1) AND " +
                SyncRepository.METADATA_FILTER + " AND " + SyncRepository.TRANSFER_FILTER) + sync.pending_browsing_catalog ();
        }

        public Json.Object head () throws Error {
            var result = new Json.Object ();
            var meta = db.prepare ("SELECT group_id,epoch FROM sync_meta WHERE singleton=1"); db.next (meta);
            result.set_string_member ("group_id", meta.column_text (0)); result.set_string_member ("epoch", meta.column_text (1));
            var row = db.prepare ("SELECT seq,id FROM sync_ops ORDER BY seq DESC LIMIT 1");
            bool found = db.next (row);
            result.set_int_member ("sequence", found ? row.column_int64 (0) : 0);
            result.set_string_member ("operation", found ? row.column_text (1) : "");
            return result;
        }

        public void verify_checkpoint (Json.Object? previous) throws Error {
            var current = head ();
            bool restored = previous == null;
            if (previous != null) {
                if (!previous.has_member ("group_id") || !previous.has_member ("sequence") || !previous.has_member ("operation") ||
                    previous.get_member ("group_id").get_value_type () != typeof (string) ||
                    previous.get_member ("operation").get_value_type () != typeof (string) ||
                    previous.get_member ("sequence").get_value_type () != typeof (int64) ||
                    previous.get_int_member ("sequence") < 0 || previous.get_int_member ("sequence") > 9007199254740991L) restored = true;
                else if (previous.get_string_member ("group_id") == current.get_string_member ("group_id")) {
                    string id = previous.get_string_member ("operation");
                    restored = previous.get_int_member ("sequence") > current.get_int_member ("sequence") ||
                        (id != "" && db.scalar ("SELECT count(*) FROM sync_ops WHERE id=?", {id}) == 0);
                }
            }
            if (restored) db.exec ("UPDATE sync_meta SET epoch=lower(hex(randomblob(16))) WHERE singleton=1; " +
                "UPDATE sync_devices SET cursor=0 WHERE revoked=0;");
        }
    }
}
