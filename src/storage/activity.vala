namespace Anthology.Storage {
    public class WatchState : Object {
        public bool watched;
        public bool completed;
        public double seconds;
        public double duration;
    }

    public class ActivityRepository : Object {
        public const int64 POSITION_INTERVAL = 10 * 1000000;
        internal const int RECENT_COLLECTION_LIMIT = 24;
        private Database db;
        internal ActivityRepository (Database db) { this.db = db; }

        public bool history_paused () throws Error {
            return new StateRepository (db).setting ("playback_history_paused") == "true";
        }

        // Each new playback increments the count while retaining one latest-play
        // row per item/section. The coordinator filters transport reloads.
        public bool record_play (string media_id, string mode) throws Error {
            Rules.mode (mode);
            db.require ("media", media_id);
            if (history_paused ()) return false;
            new SyncRepository (db).begin_session (media_id, mode);
            int64 now = get_real_time ();
            db.write ("""
                INSERT INTO history(id,media_id,mode,played_at,created_at,modified_at) VALUES(?,?,?,?,?,?)
                ON CONFLICT(media_id,mode) DO UPDATE SET played_at=MAX(history.played_at+1,excluded.played_at),plays=history.plays+1,
                modified_at=MAX(history.modified_at+1,excluded.modified_at),revision=history.revision+1
                """, {Uuid.string_random (), media_id, mode, now.to_string (), now.to_string (), now.to_string ()});
            return true;
        }

        public HistoryItem[] history (string mode, int limit = 100, int offset = 0) throws Error {
            Rules.mode (mode);
            if (limit < 1 || limit > 500 || offset < 0) throw new StorageError.INVALID ("Invalid history page");
            var row = db.prepare ("""
                SELECT id,created_at,modified_at,revision,media_id,mode,played_at,plays FROM history
                WHERE mode=? ORDER BY played_at DESC,id LIMIT ? OFFSET ?
                """, {mode, limit.to_string (), offset.to_string ()});
            HistoryItem[] result = {};
            while (db.next (row)) result += new HistoryItem (row);
            return result;
        }

        public void record_collection (string identity, string kind, string title, string mode,
                                       string byline = "", string? artwork_uri = null, bool is_local = false) throws Error {
            Rules.mode (mode); Rules.token (identity); Rules.text (title); Rules.text (byline);
            if (artwork_uri != null) Rules.text (artwork_uri);
            if (!(kind in new string[] {"album", "playlist"}) || (is_local && (kind != "playlist" || !Uuid.string_is_valid (identity))))
                throw new StorageError.INVALID ("Invalid collection identity");
            if (is_local) {
                try {
                    if (new PlaylistRepository (db).get_playlist (identity).mode != mode)
                        throw new StorageError.INVALID ("Collection belongs to another section");
                } catch (StorageError.NOT_FOUND e) {
                    // A playlist can be deleted while its first song resolves.
                    // Keep normal track history without reviving that playlist.
                    return;
                }
            }
            if (history_paused ()) return;
            string now = Rules.now ();
            db.write ("""
                INSERT INTO recent_collections(id,identity,kind,mode,is_local,title,byline,artwork_uri,played_at,created_at,modified_at)
                VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(identity,kind,mode,is_local) DO UPDATE SET
                title=excluded.title,byline=excluded.byline,artwork_uri=COALESCE(excluded.artwork_uri,recent_collections.artwork_uri),
                played_at=MAX(recent_collections.played_at+1,excluded.played_at),
                modified_at=MAX(recent_collections.modified_at+1,excluded.modified_at),revision=recent_collections.revision+1
                """, {Uuid.string_random (), identity, kind, mode, is_local ? "1" : "0", title, byline, artwork_uri, now, now, now});
            trim_recent_collections (mode);
        }

        internal void trim_recent_collections (string mode) throws Error {
            db.write ("""
                DELETE FROM recent_collections WHERE mode=? AND id NOT IN (
                    SELECT id FROM recent_collections WHERE mode=? ORDER BY played_at DESC,id LIMIT ?)
                """, {mode, mode, RECENT_COLLECTION_LIMIT.to_string ()});
        }

        public RecentCollection[] recent_collections (string mode, int limit = 8) throws Error {
            Rules.mode (mode);
            if (limit < 1 || limit > RECENT_COLLECTION_LIMIT) throw new StorageError.INVALID ("Invalid recent collection limit");
            var row = db.prepare ("""
                SELECT c.id,c.created_at,c.modified_at,c.revision,c.identity,c.kind,c.is_local,
                    CASE WHEN c.is_local=1 THEN p.title ELSE c.title END,c.byline,c.artwork_uri,c.played_at
                FROM recent_collections c LEFT JOIN playlists p ON c.is_local=1 AND p.id=c.identity AND p.mode=c.mode
                WHERE c.mode=? AND (c.is_local=0 OR p.id IS NOT NULL) ORDER BY c.played_at DESC,c.id LIMIT ?
                """, {mode, limit.to_string ()});
            RecentCollection[] result = {};
            while (db.next (row)) result += new RecentCollection (row);
            return result;
        }

        public bool save_position (string media_id, string mode, double seconds,
                                   bool completed = false, bool flush = false) throws Error {
            Rules.mode (mode);
            Rules.seconds (seconds);
            if (history_paused ()) return false;
            return write_position (media_id, mode, seconds, completed, flush);
        }

        // Explicit watch-state edits still apply while automatic recording is paused.
        private bool write_position (string media_id, string mode, double seconds, bool completed, bool flush) throws Error {
            var media = new CatalogRepository (db).get_media (media_id);
            if (media.is_live) return false;
            if (media.duration != null) seconds = double.min (seconds, media.duration);
            var previous = position (media_id, mode);
            int64 now = get_real_time ();
            if (previous != null && previous.completed == completed) {
                if (previous.seconds == seconds) return false;
                if (!flush && !completed && now - previous.modified_at < POSITION_INTERVAL) return false;
            }
            if (!new SyncRepository (db).checkpoint (media_id, mode)) return false;
            db.write ("""
                INSERT INTO positions(id,media_id,mode,seconds,completed,created_at,modified_at) VALUES(?,?,?,?,?,?,?)
                ON CONFLICT(media_id,mode) DO UPDATE SET seconds=excluded.seconds,completed=excluded.completed,
                modified_at=MAX(positions.modified_at+1,excluded.modified_at),revision=positions.revision+1
                """, {Uuid.string_random (), media_id, mode, seconds.to_string (), completed ? "1" : "0",
                    now.to_string (), now.to_string ()});
            return true;
        }

        public PlaybackPosition? position (string media_id, string mode) throws Error {
            Rules.mode (mode);
            var row = db.prepare ("SELECT id,created_at,modified_at,revision,seconds,completed FROM positions WHERE media_id=? AND mode=?",
                {media_id, mode});
            return db.next (row) ? new PlaybackPosition (row) : null;
        }

        public WatchState watch_state (string service_id, string mode) throws Error {
            Rules.mode (mode);
            var result = new WatchState ();
            var row = db.prepare ("""
                SELECT EXISTS(SELECT 1 FROM history h WHERE h.media_id=m.id AND h.mode=?),
                    p.seconds,p.completed,m.duration FROM media m
                LEFT JOIN positions p ON p.media_id=m.id AND p.mode=? WHERE m.provider='youtube' AND m.service_id=?
                """, {mode, mode, service_id});
            if (db.next (row)) {
                result.seconds = row.column_double (1);
                result.completed = row.column_int (2) != 0;
                result.watched = row.column_int (0) != 0 || result.seconds > 0 || result.completed;
                result.duration = row.column_double (3);
            }
            return result;
        }

        public double resume_at (string media_id, string mode) throws Error {
            var media = new CatalogRepository (db).get_media (media_id);
            var saved = position (media_id, mode);
            if (media.is_live || saved == null || saved.completed) return 0;
            return saved.seconds;
        }

        public void edit_watch_state (string media_id, string mode, string action) throws Error {
            Rules.mode (mode);
            var media = new CatalogRepository (db).get_media (media_id);
            if (media.is_live || !(action in new string[] {"watched", "unwatched", "reset"}))
                throw new StorageError.INVALID ("Invalid watch state action");
            if (action == "watched") {
                new SyncRepository (db).reset_resume (media_id, mode);
                new SyncRepository (db).begin_session (media_id, mode);
                write_position (media_id, mode, media.duration ?? 0, true, true);
            } else {
                new SyncRepository (db).reset_resume (media_id, mode);
                if (action == "unwatched") new SyncRepository (db).clear_history (mode, media_id, false);
                db.exec ("UPDATE sync_meta SET importing=1 WHERE singleton=1");
                db.write ("DELETE FROM positions WHERE media_id=? AND mode=?", {media_id, mode});
                if (action == "unwatched") db.write ("DELETE FROM history WHERE media_id=? AND mode=?", {media_id, mode});
                db.exec ("UPDATE sync_meta SET importing=0 WHERE singleton=1");
            }
            db.write ("""
                UPDATE queue_state SET seconds=0,modified_at=MAX(modified_at+1,?),revision=revision+1
                WHERE id=? AND current_entry IN (SELECT id FROM queue_entries WHERE media_id=?)
                """, {Rules.now (), mode, media_id});
        }

        public void clear_history () throws Error {
            new SyncRepository (db).clear_history ();
            db.exec ("UPDATE sync_meta SET importing=1 WHERE singleton=1; DELETE FROM history; DELETE FROM positions; DELETE FROM recent_collections; UPDATE sync_meta SET importing=0 WHERE singleton=1;");
            db.write ("UPDATE queue_state SET seconds=0,modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE seconds<>0", {Rules.now ()});
        }

        public void dismiss_media (string media_id, string mode, bool enabled = true) throws Error {
            feedback (media_id, null, mode, enabled);
        }

        public void hide_creator (string creator_id, string mode, bool enabled = true) throws Error {
            feedback (null, creator_id, mode, enabled);
        }

        private void feedback (string? media_id, string? creator_id, string mode, bool enabled) throws Error {
            Rules.mode (mode);
            string column = media_id == null ? "creator_id" : "media_id";
            string target = media_id == null ? creator_id : media_id;
            db.require (media_id == null ? "creators" : "media", target);
            if (!enabled) { db.write ("DELETE FROM feedback WHERE " + column + "=? AND mode=?", {target, mode}); return; }
            string now = Rules.now ();
            db.write ("""
                INSERT INTO feedback(id,media_id,creator_id,mode,action,created_at,modified_at) VALUES(?,?,?,?,?,?,?)
                ON CONFLICT DO NOTHING
                """, {Uuid.string_random (), media_id, creator_id, mode,
                    media_id == null ? "hide_creator" : "not_interested", now, now});
        }

        public bool is_dismissed (string media_id, string mode) throws Error {
            Rules.mode (mode);
            return db.scalar ("SELECT count(*) FROM feedback WHERE media_id=? AND mode=?", {media_id, mode}) != 0;
        }

        public bool is_hidden (string creator_id, string mode) throws Error {
            Rules.mode (mode);
            return db.scalar ("SELECT count(*) FROM feedback WHERE creator_id=? AND mode=?", {creator_id, mode}) != 0;
        }

        public void reset_feedback () throws Error { db.exec ("DELETE FROM feedback"); }
    }
}
