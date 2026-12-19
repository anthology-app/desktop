namespace Anthology.Storage {
    public class Suggestion : Object {
        public Media media;
        public double score;
        public string reason;
        public bool discovery;
        public string[] creators = {};
        public Suggestion (Media media, double score, string reason) {
            this.media = media; this.score = score; this.reason = reason;
        }
    }

    // All personalization stays on the library worker. Providers receive a single
    // public seed ID, never this activity, feedback, scores, or creator affinity.
    public class RecommendationRepository : Object {
        private Database db;
        internal RecommendationRepository (Database db) { this.db = db; }

        public Suggestion[] rank (string mode, string[] excluded = {}, int limit = 30, bool unwatched_home = false) throws Error {
            Rules.mode (mode);
            if (limit < 1 || limit > 50) throw new StorageError.INVALID ("Invalid recommendation limit");
            string kind = mode == "music" ? "artist" : "channel";
            int64 now = get_real_time ();
            string contexts = db.media_contexts ?
                "(SELECT kind FROM media_contexts WHERE media_id=m.id AND mode='music')," +
                "(SELECT kind FROM media_contexts WHERE media_id=m.id AND mode='video')," : "NULL,NULL,";
            // Hydrate metadata and per-item signals in one statement. Keep the
            // candidate limit before exclusions, as in the original ranking.
            var rows = db.prepare ("SELECT m." + CatalogRepository.MEDIA_COLUMNS.replace (",", ",m.") + "," + contexts + """
                    EXISTS(SELECT 1 FROM likes WHERE media_id=m.id AND mode=?),
                    EXISTS(SELECT 1 FROM playlist_entries e JOIN playlists p ON p.id=e.playlist_id
                        WHERE e.media_id=m.id AND e.unavailable=0 AND p.mode=?),
                    COALESCE((SELECT plays FROM history WHERE media_id=m.id AND mode=?),0),
                    COALESCE((SELECT MAX(created_at) FROM cache_entries WHERE media_id=m.id),m.created_at),
                    COALESCE((SELECT played_at FROM history WHERE media_id=m.id AND mode=?),0),
                    EXISTS(SELECT 1 FROM positions WHERE media_id=m.id AND mode=? AND completed=1),
                    EXISTS(SELECT 1 FROM history WHERE media_id=m.id AND mode=?) OR
                        EXISTS(SELECT 1 FROM positions WHERE media_id=m.id AND mode=? AND (seconds>0 OR completed=1)),
                    EXISTS(SELECT 1 FROM feedback WHERE media_id=m.id AND mode=?)
                FROM media m WHERE m.id IN (
                    SELECT media_id FROM likes WHERE mode=? UNION
                    SELECT media_id FROM history WHERE mode=? UNION
                    SELECT e.media_id FROM playlist_entries e JOIN playlists p ON p.id=e.playlist_id WHERE p.mode=? AND e.unavailable=0 UNION
                    SELECT media_id FROM cache_entries WHERE expires_at>? AND
                        (id LIKE ? OR id IN (SELECT ce.id FROM cache_entries ce JOIN creators c
                            ON ce.id LIKE 'feed.'||c.id||'.%' JOIN follows f ON f.creator_id=c.id WHERE c.kind=?))
                ) ORDER BY m.created_at DESC,m.service_id LIMIT 512
                """, {mode, mode, mode, mode, mode, mode, mode, mode, mode, mode, mode,
                    now.to_string (), "home." + mode + ".%", kind});
            Suggestion[] pool = {};
            var candidates = new HashTable<string, Suggestion> (str_hash, str_equal);
            var watched = new HashTable<string, bool> (str_hash, str_equal);
            string[] placeholders = {};
            string?[] args = {};
            while (db.next (rows)) {
                var media = new Media (rows);
                media.music_kind = rows.column_text (15); media.video_kind = rows.column_text (16);
                if (media.service_id in excluded || rows.column_int (24) != 0) continue;
                bool liked = rows.column_int (17) != 0;
                bool saved = rows.column_int (18) != 0;
                int64 plays = rows.column_int64 (19);
                bool completed = rows.column_int (22) != 0;
                double score = 10 + (liked ? 40 : 0) + (saved ? 20 : 0);
                score += double.min (28, double.max (0, plays - 1) * 7) + (completed ? 18 : 0);
                if (plays > 0) {
                    double since_play = double.max (0, (now - rows.column_int64 (21)) / 86400000000.0);
                    score -= since_play < 1 ? 30 : since_play < 7 ? 12 : 0;
                }
                double days = double.max (0, (now - rows.column_int64 (20)) / 86400000000.0);
                var candidate = new Suggestion (media, score + double.max (0, 15 - days), liked ? "liked" : saved ? "saved" : "related");
                candidate.discovery = !liked && !saved && plays == 0 && !completed;
                pool += candidate; candidates[media.id] = candidate;
                if (rows.column_int (23) != 0) watched[media.id] = true;
                placeholders += "(?)"; args += media.id;
            }
            var hidden = new HashTable<string, bool> (str_hash, str_equal);
            if (pool.length > 0) {
                // Compute affinity once per distinct creator, then join those
                // signals to every candidate credit in one bounded query.
                args += mode; args += (now - 30 * (int64) 86400000000).to_string (); args += mode; args += kind;
                var credits = db.prepare ("WITH candidates(id) AS (VALUES " + string.joinv (",", placeholders) + """
                    ), candidate_creators AS (
                        SELECT DISTINCT mc.creator_id FROM media_creators mc JOIN candidates p ON p.id=mc.media_id
                    ), affinity AS (
                        SELECT mc.creator_id,SUM(MIN(h.plays,5))*4 AS score FROM candidate_creators c
                        JOIN media_creators mc ON mc.creator_id=c.creator_id JOIN history h ON h.media_id=mc.media_id
                        WHERE h.mode=? AND h.played_at>? GROUP BY mc.creator_id
                    )
                    SELECT mc.media_id,c.id,f.creator_id IS NOT NULL,COALESCE(a.score,0),
                        EXISTS(SELECT 1 FROM feedback WHERE creator_id=c.id AND mode=?)
                    FROM candidates p JOIN media_creators mc ON mc.media_id=p.id JOIN creators c ON c.id=mc.creator_id
                    LEFT JOIN follows f ON f.creator_id=c.id LEFT JOIN affinity a ON a.creator_id=c.id
                    WHERE c.kind=? ORDER BY mc.media_id,c.name,c.id
                    """, args);
                while (db.next (credits)) {
                    string id = credits.column_text (0);
                    var candidate = candidates[id];
                    string[] creators = candidate.creators;
                    creators += credits.column_text (1); candidate.creators = creators;
                    if (credits.column_int (2) != 0) { candidate.score += 50; candidate.reason = "followed"; }
                    candidate.score += double.min (20, credits.column_double (3));
                    if (credits.column_int (4) != 0) hidden[id] = true;
                }
            }
            Suggestion[] eligible = {};
            foreach (var candidate in pool) {
                if (hidden.contains (candidate.media.id)) continue;
                if (unwatched_home && mode == "video" && candidate.reason in new string[] {"related", "followed"} &&
                    watched.contains (candidate.media.id)) continue;
                eligible += candidate;
            }
            pool = eligible;
            Suggestion[] result = {};
            var selected = new HashTable<string, bool> (str_hash, str_equal);
            var counts = new HashTable<string, int> (str_hash, str_equal);
            while (result.length < limit) {
                // Reserve every third slot for discovery when eligible public
                // candidates exist. All other slots still use the full ranking.
                bool discovery_slot = false;
                if (result.length % 3 == 2) foreach (var candidate in pool)
                    if (candidate.discovery && !selected.contains (candidate.media.id)) { discovery_slot = true; break; }
                bool diverse = false;
                if (result.length > 0) foreach (var candidate in pool) {
                    if (selected.contains (candidate.media.id) || (discovery_slot && !candidate.discovery)) continue;
                    if (!shared_creator (result[result.length - 1], candidate)) { diverse = true; break; }
                }
                Suggestion? best = null;
                double best_score = -double.MAX;
                foreach (var candidate in pool) {
                    if (selected.contains (candidate.media.id)) continue;
                    if (discovery_slot && !candidate.discovery) continue;
                    if (diverse && shared_creator (result[result.length - 1], candidate)) continue;
                    double adjusted = candidate.score;
                    foreach (string creator in candidate.creators) adjusted -= 45 * counts[creator];
                    if (best == null || adjusted > best_score ||
                        (adjusted == best_score && strcmp (candidate.media.service_id, best.media.service_id) < 0)) {
                        best = candidate; best_score = adjusted;
                    }
                }
                if (best == null) break;
                result += best; selected[best.media.id] = true;
                foreach (string creator in best.creators) counts[creator] = counts[creator] + 1;
            }
            return result;
        }

        public Media[] watch_again (int limit = 12) throws Error {
            return video_history (true, limit);
        }

        public Media[] continue_watching (int limit = 12) throws Error {
            return video_history (false, limit);
        }

        private Media[] video_history (bool completed, int limit) throws Error {
            if (limit < 1 || limit > 50) throw new StorageError.INVALID ("Invalid video history limit");
            var catalog = new CatalogRepository (db);
            var activity = new ActivityRepository (db);
            var rows = db.prepare ("""
                SELECT p.media_id FROM positions p
                LEFT JOIN history h ON h.media_id=p.media_id AND h.mode=p.mode
                WHERE p.mode='video' AND p.completed=? AND (p.completed=1 OR p.seconds>0)
                ORDER BY MAX(p.modified_at,COALESCE(h.played_at,0)) DESC,p.media_id
                """, {completed ? "1" : "0"});
            Media[] result = {};
            while (result.length < limit && db.next (rows)) {
                string id = rows.column_text (0);
                var media = catalog.get_media (id);
                if (media.is_live || activity.is_dismissed (id, "video")) continue;
                bool hidden = false;
                foreach (var creator in catalog.creators_for_media (id))
                    if (creator.kind == "channel" && activity.is_hidden (creator.id, "video")) hidden = true;
                if (!hidden) result += media;
            }
            return result;
        }

        private static bool shared_creator (Suggestion first, Suggestion second) {
            foreach (string creator in first.creators) if (creator in second.creators) return true;
            return false;
        }
    }
}
