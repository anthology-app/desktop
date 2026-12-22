namespace Anthology.Storage {
    public errordomain StorageError {
        DATABASE,
        SCHEMA,
        INVALID,
        NOT_FOUND,
        READ_ONLY,
        CLOSED
    }

    // Internal connection. Only the library worker may use it; values are always bound.
    internal class Database : Object {
        public const int VERSION = 22;
        internal bool media_contexts { get; private set; }
        internal bool queue_autoplay { get; private set; }
        internal bool browse_snapshots { get; private set; }
        internal bool queue_downloads { get; private set; }
        private Sqlite.Database handle;
        private int64 sync_deadline;
        private Cancellable? read_token;

        public Database (string path, int target_version = VERSION) throws Error {
            if (Sqlite.Database.open_v2 (path, out handle,
                    Sqlite.OPEN_READWRITE | Sqlite.OPEN_CREATE | Sqlite.OPEN_NOMUTEX) != Sqlite.OK)
                throw new StorageError.DATABASE ("Cannot open local library");
            if (FileUtils.chmod (path, 0600) != 0)
                throw new StorageError.DATABASE ("Cannot protect local library file");
            handle.busy_timeout (3000);
            register_functions ();
            exec ("PRAGMA foreign_keys=ON; PRAGMA secure_delete=ON;");
            int version = (int) scalar ("PRAGMA user_version");
            if (version > VERSION || version > target_version || target_version > VERSION)
                throw new StorageError.SCHEMA ("Library schema is newer than supported");
            exec ("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;");
            // Re-read after obtaining the writer lock: another opener may have migrated.
            exec ("BEGIN IMMEDIATE");
            try {
                version = (int) scalar ("PRAGMA user_version");
                if (version > target_version)
                    throw new StorageError.SCHEMA ("Library schema is newer than supported");
                if (version == 0 && target_version >= 8) {
                    exec (SharedSchema.BASE);
                    exec ("PRAGMA user_version=8");
                    version = 8;
                }
                if (version < 1) {
                    migrate_catalog ();
                    exec ("PRAGMA user_version=1");
                }
                if (version < 2 && target_version >= 2) {
                    migrate_state ();
                    exec ("PRAGMA user_version=2");
                }
                if (version < 3 && target_version >= 3) {
                    migrate_downloads ();
                    exec ("PRAGMA user_version=3");
                }
                if (version < 4 && target_version >= 4) {
                    exec ("ALTER TABLE media ADD COLUMN artwork_uri TEXT; ALTER TABLE creators ADD COLUMN artwork_uri TEXT;");
                    exec ("PRAGMA user_version=4");
                }
                if (version < 5 && target_version >= 5) {
                    exec ("ALTER TABLE media ADD COLUMN view_count_text TEXT; ALTER TABLE media ADD COLUMN published_text TEXT;");
                    exec ("PRAGMA user_version=5");
                }
                if (version < 6 && target_version >= 6) {
                    exec ("ALTER TABLE media ADD COLUMN published_at INTEGER NOT NULL DEFAULT 0;");
                    exec ("PRAGMA user_version=6");
                }
                if (version < 7 && target_version >= 7) {
                    exec ("ALTER TABLE media ADD COLUMN music_byline TEXT; ALTER TABLE media ADD COLUMN video_byline TEXT;");
                    exec ("PRAGMA user_version=7");
                }
                if (version < 8 && target_version >= 8) {
                    exec ("""
                        CREATE TABLE recent_collections(id TEXT PRIMARY KEY, identity TEXT NOT NULL,
                            kind TEXT NOT NULL CHECK(kind IN ('album','playlist')),
                            mode TEXT NOT NULL CHECK(mode IN ('video','music')),
                            is_local INTEGER NOT NULL CHECK(is_local IN (0,1)), title TEXT NOT NULL,
                            byline TEXT NOT NULL, artwork_uri TEXT, played_at INTEGER NOT NULL,
                            created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                            UNIQUE(identity,kind,mode,is_local));
                        CREATE INDEX recent_collection_played ON recent_collections(mode,played_at DESC);
                        """);
                    track ("recent_collections");
                    exec ("PRAGMA user_version=8");
                }
                if (version < 9 && target_version >= 9) {
                    exec (SharedSchema.SYNC);
                    exec ("PRAGMA user_version=9");
                }
                if (version < 10 && target_version >= 10) {
                    // Native schema 10 extends shared schema 9. Device-local
                    // filesystem intentions never enter sync or portable backups.
                    exec ("""
                        CREATE TABLE pending_download_deletions(id TEXT PRIMARY KEY, path TEXT NOT NULL UNIQUE,
                            fingerprint TEXT NOT NULL, quarantine TEXT NOT NULL UNIQUE);
                        CREATE TRIGGER reserve_download_file_insert BEFORE INSERT ON download_files
                        WHEN EXISTS(SELECT 1 FROM pending_download_deletions WHERE anthology_path(NEW.path) IN (path,quarantine) OR fingerprint=NEW.fingerprint)
                        BEGIN SELECT RAISE(ABORT,'Download path is pending deletion'); END;
                        CREATE TRIGGER reserve_download_file_update BEFORE UPDATE OF path,fingerprint ON download_files
                        WHEN EXISTS(SELECT 1 FROM pending_download_deletions WHERE anthology_path(NEW.path) IN (path,quarantine) OR fingerprint=NEW.fingerprint)
                        BEGIN SELECT RAISE(ABORT,'Download path is pending deletion'); END;
                        CREATE TRIGGER reserve_download_job_insert BEFORE INSERT ON download_jobs
                        WHEN NEW.final_path IS NOT NULL AND EXISTS(SELECT 1 FROM pending_download_deletions WHERE anthology_path(NEW.final_path) IN (path,quarantine) OR fingerprint=NEW.fingerprint)
                        BEGIN SELECT RAISE(ABORT,'Download path is pending deletion'); END;
                        CREATE TRIGGER reserve_download_job_update BEFORE UPDATE OF final_path,fingerprint ON download_jobs
                        WHEN NEW.final_path IS NOT NULL AND EXISTS(SELECT 1 FROM pending_download_deletions WHERE anthology_path(NEW.final_path) IN (path,quarantine) OR fingerprint=NEW.fingerprint)
                        BEGIN SELECT RAISE(ABORT,'Download path is pending deletion'); END;
                        PRAGMA user_version=10;
                        """);
                }
                if (version < 11 && target_version >= 11) {
                    // Refresh pacing is device-local cache state, never synced.
                    exec ("""
                        CREATE TABLE refresh_checks(id TEXT PRIMARY KEY, checked_at INTEGER NOT NULL DEFAULT 0,
                            next_attempt INTEGER NOT NULL DEFAULT 0, failures INTEGER NOT NULL DEFAULT 0,
                            fallback_until INTEGER NOT NULL DEFAULT 0, retry_until INTEGER NOT NULL DEFAULT 0,
                            etag TEXT, last_modified TEXT);
                        CREATE TRIGGER discard_unfollowed_cache AFTER DELETE ON follows BEGIN
                            DELETE FROM cache_entries WHERE id LIKE 'feed.'||OLD.creator_id||'.%';
                            DELETE FROM refresh_checks WHERE id=OLD.creator_id;
                        END;
                        PRAGMA user_version=11;
                        """);
                }
                if (version < 12 && target_version >= 12) {
                    // Public pagination checkpoints are removable, device-local
                    // cache state. Keep each checkpoint with its complete prefix.
                    exec ("""
                        CREATE TABLE subscription_cursors(creator_id TEXT PRIMARY KEY REFERENCES creators(id) ON DELETE CASCADE,
                            follow_id TEXT NOT NULL, continuation TEXT, exhausted INTEGER NOT NULL CHECK(exhausted IN (0,1)),
                            oldest_at INTEGER NOT NULL, checked_at INTEGER NOT NULL, used_at INTEGER NOT NULL,
                            entry_count INTEGER NOT NULL CHECK(entry_count>=0));
                        DROP TRIGGER discard_unfollowed_cache;
                        CREATE TRIGGER discard_unfollowed_cache AFTER DELETE ON follows BEGIN
                            DELETE FROM cache_entries WHERE id GLOB 'feed.'||OLD.creator_id||'.*' OR id GLOB 'older.'||OLD.creator_id||'.*';
                            DELETE FROM refresh_checks WHERE id=OLD.creator_id;
                            DELETE FROM subscription_cursors WHERE creator_id=OLD.creator_id;
                        END;
                        PRAGMA user_version=12;
                        """);
                }
                if (version < 13 && target_version >= 13) {
                    // RSS uploads had no Shorts classification. Rebuild video
                    // discovery from filtered provider pages before displaying it.
                    // Saved library records and Music caches keep their references.
                    exec ("""
                        DELETE FROM cache_entries WHERE id GLOB 'home.video.*' OR id GLOB 'older.*' OR EXISTS(
                            SELECT 1 FROM creators c WHERE c.kind='channel' AND cache_entries.id GLOB 'feed.'||c.id||'.*');
                        DELETE FROM subscription_cursors;
                        DELETE FROM refresh_checks WHERE id='home.video' OR id IN (SELECT id FROM creators WHERE kind='channel');
                        PRAGMA user_version=13;
                        """);
                }
                if (version < 14 && target_version >= 14) {
                    // Playback interpretation belongs to the section which
                    // supplied it. The canonical protocol-1 catalog stays shared.
                    exec ("""
                        CREATE TABLE media_contexts(media_id TEXT NOT NULL REFERENCES media(id) ON DELETE CASCADE,
                            mode TEXT NOT NULL CHECK(mode IN ('video','music')),
                            kind TEXT NOT NULL CHECK(kind IN ('video','song','live')),PRIMARY KEY(media_id,mode));
                        INSERT INTO media_contexts SELECT id,'video',CASE WHEN kind='song' THEN 'video' ELSE kind END FROM media;
                        INSERT INTO media_contexts SELECT m.id,'music',CASE WHEN m.is_live=1 THEN 'live' WHEN m.kind='song' OR EXISTS(
                            SELECT 1 FROM sync_ops o WHERE o.entity='media' AND o.record_key='youtube:'||m.service_id
                            AND json_extract(o.data,'$.kind')='song') THEN 'song' ELSE m.kind END FROM media m
                            WHERE m.kind='song' OR m.music_byline IS NOT NULL OR m.id IN (
                                SELECT media_id FROM likes WHERE mode='music' UNION SELECT media_id FROM history WHERE mode='music'
                                UNION SELECT media_id FROM queue_entries WHERE mode='music' UNION
                                SELECT e.media_id FROM playlist_entries e JOIN playlists p ON p.id=e.playlist_id WHERE p.mode='music');
                        CREATE TRIGGER remember_imported_song_insert AFTER INSERT ON media WHEN NEW.kind='song' BEGIN
                            INSERT INTO media_contexts VALUES(NEW.id,'music','song') ON CONFLICT DO NOTHING;
                        END;
                        CREATE TRIGGER remember_imported_song_update AFTER UPDATE ON media WHEN NEW.kind='song' BEGIN
                            INSERT INTO media_contexts VALUES(NEW.id,'music','song') ON CONFLICT DO NOTHING;
                        END;
                        PRAGMA user_version=14;
                        """);
                }
                if (version < 15 && target_version >= 15) {
                    // Search queries stay on this device and never enter the
                    // sync journal or portable backup format.
                    exec ("""
                        CREATE TABLE search_queries(mode TEXT NOT NULL CHECK(mode IN ('video','music')),
                            key TEXT NOT NULL,query TEXT NOT NULL,searched_at INTEGER NOT NULL,
                            use_count INTEGER NOT NULL DEFAULT 1 CHECK(use_count BETWEEN 1 AND 10000),
                            PRIMARY KEY(mode,key));
                        CREATE INDEX search_queries_recent ON search_queries(mode,searched_at DESC);
                        PRAGMA user_version=15;
                        """);
                }
                media_contexts = target_version >= 14;
                if (target_version >= 9) recover_sync_counter ();
                if (version < 16 && target_version >= 16)
                    exec ("PRAGMA user_version=16");
                if (version < 17 && target_version >= 17)
                    exec ("""
                        CREATE TABLE mcp_mutations(id TEXT PRIMARY KEY,fingerprint TEXT NOT NULL,
                            receipt TEXT NOT NULL,created_at INTEGER NOT NULL);
                        CREATE INDEX mcp_mutations_recent ON mcp_mutations(created_at DESC,id);
                        PRAGMA user_version=17;
                        """);
                if (version < 18 && target_version >= 18)
                    exec ("""
                        ALTER TABLE download_jobs ADD COLUMN failure TEXT;
                        CREATE INDEX download_job_page ON download_jobs(created_at,id) WHERE destination<>'';
                        CREATE INDEX download_job_pending ON download_jobs(created_at,id) WHERE state='pending';
                        CREATE INDEX download_request_job ON download_requests(job_id);
                        CREATE INDEX download_request_playlist ON download_requests(playlist_id) WHERE playlist_id IS NOT NULL;
                        PRAGMA user_version=18;
                        """);
                if (version < 19 && target_version >= 19)
                    exec ("""
                        ALTER TABLE queue_entries ADD COLUMN autoplay_origin TEXT;
                        ALTER TABLE queue_entries ADD COLUMN autoplay_replay INTEGER NOT NULL DEFAULT 0 CHECK(autoplay_replay IN (0,1));
                        PRAGMA user_version=19;
                        """);
                queue_autoplay = target_version >= 19;
                if (version < 20 && target_version >= 20)
                    exec ("""
                        CREATE TABLE sidebar_pins(
                            id INTEGER PRIMARY KEY,
                            playlist_id TEXT UNIQUE REFERENCES playlists(id) ON DELETE CASCADE,
                            follow_id TEXT UNIQUE REFERENCES follows(id) ON DELETE CASCADE,
                            CHECK((playlist_id IS NULL) <> (follow_id IS NULL)));
                        PRAGMA user_version=20;
                        """);
                if (version < 21 && target_version >= 21)
                    exec ("""
                        ALTER TABLE sync_devices ADD COLUMN last_completed_sync INTEGER NOT NULL DEFAULT 0;
                        PRAGMA user_version=21;
                        """);
                if (version < 22 && target_version >= 22)
                    exec ("""
                        ALTER TABLE queue_entries ADD COLUMN download_job TEXT;
                        PRAGMA user_version=22;
                        """);
                // Also install on existing databases without changing the shared data format.
                browse_snapshots = target_version >= 22;
                if (browse_snapshots) {
                    exec ("CREATE INDEX IF NOT EXISTS cache_media ON cache_entries(media_id)");
                    exec ("CREATE INDEX IF NOT EXISTS likes_page ON likes(mode,created_at DESC,media_id)");
                    exec ("CREATE INDEX IF NOT EXISTS history_page ON history(mode,played_at DESC,media_id)");
                    // Disposable, device-local metadata. Never part of backup or sync.
                    exec ("""
                        CREATE TABLE IF NOT EXISTS browse_snapshots(
                            id TEXT PRIMARY KEY, scope TEXT NOT NULL,
                            expires_at INTEGER NOT NULL, payload TEXT NOT NULL)
                        """);
                }
                queue_downloads = target_version >= 22;
                if (target_version >= 16) {
                    // Cache transactions keep new catalog rows local. A temp
                    // trigger leaves the shared schema and other connections
                    // unchanged. Existing journal identities retain their updates.
                    exec ("""
                        CREATE TEMP TABLE browsing_catalog_context(active INTEGER PRIMARY KEY);
                        CREATE TEMP TRIGGER defer_browsing_catalog BEFORE INSERT ON main.sync_local
                        WHEN NEW.entity IN ('media','creators','media_creators')
                          AND EXISTS(SELECT 1 FROM temp.browsing_catalog_context)
                          AND NOT EXISTS(SELECT 1 FROM sync_state WHERE entity=NEW.entity AND record_key=NEW.record_key)
                        BEGIN SELECT RAISE(IGNORE); END;
                        """);
                }
                exec ("COMMIT");
            } catch (Error e) {
                rollback ();
                throw e;
            }
        }

        public Database.read_only (string path) throws Error {
            check (Sqlite.Database.open_v2 (path, out handle, Sqlite.OPEN_READONLY | Sqlite.OPEN_NOMUTEX));
            handle.busy_timeout (3000);
            register_functions ();
            exec ("PRAGMA query_only=ON; PRAGMA foreign_keys=ON;");
            int version = (int) scalar ("PRAGMA user_version");
            if (version != VERSION)
                throw new StorageError.SCHEMA ("Local library schema changed before opening its reader");
            media_contexts = true;
            queue_autoplay = true;
            queue_downloads = true;
            browse_snapshots = true;
        }

        private void register_functions () throws StorageError {
            check (handle.create_function ("anthology_fold", 1, Sqlite.UTF8, null,
                (context, values) => { context.result_text ((values[0].to_text () ?? "").casefold ()); }, null, null));
            check (handle.create_function ("anthology_search_fold", 1, Sqlite.UTF8, null,
                (context, values) => { context.result_text (SearchRepository.fold (values[0].to_text () ?? "")); }, null, null));
            check (handle.create_function ("anthology_valid_query", 1, Sqlite.UTF8, null,
                (context, values) => { context.result_int (SearchRepository.valid_query (values[0].to_text () ?? "") ? 1 : 0); }, null, null));
            check (handle.create_function ("anthology_path", 1, Sqlite.UTF8, null,
                (context, values) => { context.result_text (Filename.canonicalize (values[0].to_text () ?? "/")); }, null, null));
        }

        public void check (int code) throws StorageError {
            if (code != Sqlite.OK && code != Sqlite.DONE && code != Sqlite.ROW)
                throw new StorageError.DATABASE ("Local library operation failed (SQLite %d)", code);
        }

        public void exec (string sql) throws StorageError { check (handle.exec (sql)); }
        public void rollback () { handle.exec ("ROLLBACK"); }

        internal void recover_sync_counter () throws StorageError {
            // A restored replica can learn its lost counters directly or through
            // a peer's causal context. Neither may be reused by a new local edit.
            exec ("UPDATE sync_meta SET counter=MAX(counter,COALESCE((SELECT counter FROM sync_seen WHERE actor=sync_meta.actor),0)) WHERE singleton=1");
        }

        // Only the dedicated snapshot reader uses this hook. Keep the callback
        // target alive until it is removed, before rollback or the next read.
        internal void watch_read (Cancellable token) {
            read_token = token;
            handle.progress_handler (10000, () => { return read_token.is_cancelled () ? 1 : 0; });
        }

        internal void finish_read () {
            handle.progress_handler (0, null);
            read_token = null;
        }

        internal void bound_sync_work () {
            sync_deadline = get_monotonic_time () + 5 * 1000000;
            handle.progress_handler (10000, () => { return get_monotonic_time () >= sync_deadline ? 1 : 0; });
        }

        internal void finish_sync_work () {
            handle.progress_handler (0, null);
            sync_deadline = 0;
        }

        public Sqlite.Statement prepare (string sql, string?[] values = {}) throws StorageError {
            Sqlite.Statement statement;
            check (handle.prepare_v2 (sql, -1, out statement));
            for (int i = 0; i < values.length; i++) {
                if (values[i] == null) check (statement.bind_null (i + 1));
                else check (statement.bind_text (i + 1, values[i]));
            }
            return (owned) statement;
        }

        public void write (string sql, string?[] values = {}) throws StorageError {
            var statement = prepare (sql, values);
            check (statement.step ());
        }

        public int64 scalar (string sql, string?[] values = {}) throws StorageError {
            var statement = prepare (sql, values);
            if (!next (statement)) return 0;
            return statement.column_int64 (0);
        }

        public bool next (Sqlite.Statement statement) throws StorageError {
            int code = statement.step ();
            check (code);
            return code == Sqlite.ROW;
        }

        public void require (string table, string id) throws Error {
            // Table is an internal constant, never a caller-supplied identifier.
            if (scalar ("SELECT count(*) FROM " + table + " WHERE id=?", {id}) != 1)
                throw new StorageError.NOT_FOUND ("Local record does not exist");
        }

        private void track (string table) throws Error {
            // IDs in this log survive deletion; no history payload or provider object is logged.
            foreach (string operation in new string[] {"INSERT", "UPDATE", "DELETE"}) {
                string row = operation == "DELETE" ? "OLD" : "NEW";
                string revision = row + ".revision" + (operation == "DELETE" ? "+1" : "");
                exec ("CREATE TRIGGER track_" + table + "_" + operation + " AFTER " + operation +
                    " ON " + table + (operation == "UPDATE" ? " WHEN NEW.revision>OLD.revision" : "") +
                    " BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('" +
                    table + "'," + row + ".id," + revision + "," +
                    (operation == "DELETE" ? "MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER))" : "NEW.modified_at") + "," +
                    (operation == "DELETE" ? "1" : "0") + "); END;");
            }
        }

        private void migrate_catalog () throws Error {
            exec ("""
                CREATE TABLE changes(seq INTEGER PRIMARY KEY AUTOINCREMENT, entity TEXT NOT NULL,
                    record_id TEXT NOT NULL, revision INTEGER NOT NULL, modified_at INTEGER NOT NULL,
                    deleted INTEGER NOT NULL CHECK(deleted IN (0,1)));
                CREATE TABLE media(id TEXT PRIMARY KEY, provider TEXT NOT NULL CHECK(provider='youtube'),
                    service_id TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('video','song','live')),
                    title TEXT NOT NULL, duration REAL CHECK(duration>=0), is_live INTEGER NOT NULL CHECK(is_live IN (0,1)),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    UNIQUE(provider,service_id));
                CREATE TABLE creators(id TEXT PRIMARY KEY, provider TEXT NOT NULL CHECK(provider='youtube'),
                    service_id TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('channel','artist')), name TEXT NOT NULL,
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    UNIQUE(provider,service_id,kind));
                CREATE TABLE media_creators(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    creator_id TEXT NOT NULL REFERENCES creators(id), created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL,
                    revision INTEGER NOT NULL DEFAULT 1, UNIQUE(media_id,creator_id));
                CREATE TABLE follows(id TEXT PRIMARY KEY, creator_id TEXT NOT NULL UNIQUE REFERENCES creators(id),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1);
                CREATE TABLE playlists(id TEXT PRIMARY KEY, title TEXT NOT NULL,
                    mode TEXT NOT NULL CHECK(mode IN ('video','music')),
                    source TEXT NOT NULL CHECK(source IN ('local','mirror')), service_id TEXT,
                    snapshot_at INTEGER, refresh_state TEXT NOT NULL DEFAULT 'never'
                        CHECK(refresh_state IN ('never','ok','failed','incomplete','unavailable')),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    CHECK((source='local' AND service_id IS NULL) OR (source='mirror' AND service_id IS NOT NULL)),
                    UNIQUE(mode,service_id));
                CREATE TABLE playlist_entries(id TEXT PRIMARY KEY, playlist_id TEXT NOT NULL REFERENCES playlists(id),
                    media_id TEXT REFERENCES media(id), upstream_id TEXT, title TEXT NOT NULL DEFAULT '',
                    unavailable INTEGER NOT NULL DEFAULT 0 CHECK(unavailable IN (0,1)), ordinal INTEGER NOT NULL CHECK(ordinal>=0),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    CHECK(media_id IS NOT NULL OR unavailable=1), UNIQUE(playlist_id,ordinal));
                CREATE TABLE likes(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    mode TEXT NOT NULL CHECK(mode IN ('video','music')), created_at INTEGER NOT NULL,
                    modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1, UNIQUE(media_id,mode));
                CREATE TABLE history(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    mode TEXT NOT NULL CHECK(mode IN ('video','music')), played_at INTEGER NOT NULL, plays INTEGER NOT NULL DEFAULT 1,
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    UNIQUE(media_id,mode));
                CREATE TABLE positions(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    mode TEXT NOT NULL CHECK(mode IN ('video','music')), seconds REAL NOT NULL CHECK(seconds>=0),
                    completed INTEGER NOT NULL CHECK(completed IN (0,1)), created_at INTEGER NOT NULL,
                    modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1, UNIQUE(media_id,mode));
                CREATE TABLE feedback(id TEXT PRIMARY KEY, media_id TEXT REFERENCES media(id), creator_id TEXT REFERENCES creators(id),
                    mode TEXT NOT NULL CHECK(mode IN ('video','music')),
                    action TEXT NOT NULL CHECK(action IN ('not_interested','hide_creator')),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    CHECK((action='not_interested' AND media_id IS NOT NULL AND creator_id IS NULL) OR
                          (action='hide_creator' AND creator_id IS NOT NULL AND media_id IS NULL)),
                    UNIQUE(media_id,mode), UNIQUE(creator_id,mode));
                CREATE INDEX history_recent ON history(played_at DESC);
                CREATE INDEX playlist_media ON playlist_entries(media_id);
                """);
            foreach (string table in new string[] {"media", "creators", "media_creators", "follows", "playlists",
                    "playlist_entries", "likes", "history", "positions", "feedback"}) track (table);
        }

        private void migrate_downloads () throws Error {
            exec ("""
                ALTER TABLE download_jobs ADD COLUMN staging_identity TEXT;
                ALTER TABLE download_jobs ADD COLUMN destination TEXT NOT NULL DEFAULT '';
                ALTER TABLE download_jobs ADD COLUMN final_path TEXT;
                ALTER TABLE download_jobs ADD COLUMN fingerprint TEXT;
                ALTER TABLE download_files ADD COLUMN fingerprint TEXT;
                CREATE INDEX download_job_variant ON download_jobs(media_id,variant,quality);
                CREATE TABLE playlist_downloads(playlist_id TEXT PRIMARY KEY REFERENCES playlists(id) ON DELETE CASCADE,
                    variant TEXT NOT NULL CHECK(variant IN ('audio','video')), quality INTEGER NOT NULL,
                    destination TEXT NOT NULL);
                CREATE TABLE download_requests(id TEXT PRIMARY KEY, job_id TEXT NOT NULL REFERENCES download_jobs(id),
                    playlist_id TEXT REFERENCES playlists(id) ON DELETE CASCADE);
                CREATE UNIQUE INDEX individual_request ON download_requests(job_id) WHERE playlist_id IS NULL;
                CREATE UNIQUE INDEX playlist_request ON download_requests(job_id,playlist_id) WHERE playlist_id IS NOT NULL;
                """);
        }

        private void migrate_state () throws Error {
            exec ("""
                CREATE TABLE settings(id TEXT PRIMARY KEY, value TEXT NOT NULL, created_at INTEGER NOT NULL,
                    modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1);
                CREATE TABLE queue_entries(id TEXT PRIMARY KEY, mode TEXT NOT NULL CHECK(mode IN ('video','music')),
                    media_id TEXT NOT NULL REFERENCES media(id), ordinal INTEGER NOT NULL CHECK(ordinal>=0),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    UNIQUE(mode,ordinal));
                CREATE TABLE queue_state(id TEXT PRIMARY KEY CHECK(id IN ('video','music')),
                    current_entry TEXT REFERENCES queue_entries(id) DEFERRABLE INITIALLY DEFERRED,
                    seconds REAL NOT NULL DEFAULT 0 CHECK(seconds>=0), shuffle INTEGER NOT NULL DEFAULT 0 CHECK(shuffle IN (0,1)),
                    repeat_mode TEXT NOT NULL DEFAULT 'off' CHECK(repeat_mode IN ('off','all','one')),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1);
                CREATE TABLE cache_entries(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    expires_at INTEGER NOT NULL, created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL,
                    revision INTEGER NOT NULL DEFAULT 1);
                CREATE INDEX cache_expiry ON cache_entries(expires_at);
                CREATE TABLE download_jobs(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    variant TEXT NOT NULL CHECK(variant IN ('audio','video')), quality INTEGER NOT NULL CHECK(quality BETWEEN 0 AND 4320),
                    state TEXT NOT NULL CHECK(state IN ('pending','running','interrupted','completed','failed','cancelled')),
                    downloaded_bytes INTEGER NOT NULL DEFAULT 0 CHECK(downloaded_bytes>=0),
                    total_bytes INTEGER NOT NULL DEFAULT 0 CHECK(total_bytes>=0),
                    file_id TEXT REFERENCES download_files(id),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    CHECK((state='completed')=(file_id IS NOT NULL)));
                CREATE TABLE download_files(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    variant TEXT NOT NULL CHECK(variant IN ('audio','video')), quality INTEGER NOT NULL CHECK(quality BETWEEN 0 AND 4320),
                    path TEXT NOT NULL UNIQUE, bytes INTEGER NOT NULL CHECK(bytes>=0), anthology_owned INTEGER NOT NULL CHECK(anthology_owned IN (0,1)),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    UNIQUE(media_id,variant,quality));
                CREATE TABLE download_owners(id TEXT PRIMARY KEY, file_id TEXT NOT NULL REFERENCES download_files(id),
                    kind TEXT NOT NULL CHECK(kind IN ('individual','playlist')), playlist_id TEXT REFERENCES playlists(id),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    CHECK((kind='individual' AND playlist_id IS NULL) OR (kind='playlist' AND playlist_id IS NOT NULL)));
                CREATE UNIQUE INDEX individual_owner ON download_owners(file_id) WHERE kind='individual';
                CREATE UNIQUE INDEX playlist_owner ON download_owners(file_id,playlist_id) WHERE kind='playlist';
                """);
            foreach (string table in new string[] {"settings", "queue_entries", "queue_state", "download_jobs",
                    "download_files", "download_owners"}) track (table);
        }
    }
}
