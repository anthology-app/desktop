namespace Anthology.Storage {
    public class MusicTaste : Object {
        public bool liked;
        public bool saved;
        public int plays;
        public bool recent;
        public bool followed;
        public int artist_plays;
        public int dismissed_by_artist;
        public bool blocked;

        public int score () {
            int repeat = plays > 1 ? int.min (plays, 5) * 5 : 0;
            int artist_repeat = artist_plays > 1 ? int.min (artist_plays, 10) * 2 : 0;
            return (liked ? 65 : 0) + (saved ? 40 : 0) + repeat + (followed ? 30 : 0) +
                artist_repeat - int.min (dismissed_by_artist, 5) * 12;
        }

        public string reason () {
            if (liked) return "liked_track";
            if (saved) return "saved_track";
            if (plays > 1) return "repeat_listen";
            if (followed) return "followed_artist";
            if (artist_plays > 1) return "frequently_played_artist";
            return "related";
        }
    }

    public class McpRepository : Object {
        private Database db;
        private const int64 RECEIPT_AGE = 24 * 60 * 60 * (int64) 1000000;
        internal McpRepository (Database db) { this.db = db; }

        public string? receipt (string id, string fingerprint) throws Error {
            var row = db.prepare ("SELECT fingerprint,receipt FROM mcp_mutations WHERE id=? AND created_at>=?",
                {id, (get_real_time () - RECEIPT_AGE).to_string ()});
            if (!db.next (row)) return null;
            if (row.column_text (0) != fingerprint)
                throw new StorageError.INVALID ("Request ID was already used for a different batch");
            return row.column_text (1);
        }

        public void save_receipt (string id, string fingerprint, string receipt) throws Error {
            int64 now = get_real_time ();
            prune_receipts ();
            db.write ("INSERT INTO mcp_mutations(id,fingerprint,receipt,created_at) VALUES(?,?,?,?)",
                {id, fingerprint, receipt, now.to_string ()});
            db.write ("""
                DELETE FROM mcp_mutations WHERE id IN
                (SELECT id FROM mcp_mutations ORDER BY created_at DESC,id LIMIT -1 OFFSET 2048)
                """);
        }

        internal void prune_receipts () throws Error {
            db.write ("DELETE FROM mcp_mutations WHERE created_at<?", {(get_real_time () - RECEIPT_AGE).to_string ()});
        }

        public Media[] music_seeds (string[] terms, bool use_history) throws Error {
            if (terms.length == 0 || terms.length > 8) return {};
            string[] placeholders = {};
            foreach (string term in terms) placeholders += "(?)";
            var row = db.prepare ("""
                WITH terms(query) AS (VALUES
                """ + string.joinv (",", placeholders) + """
                ), membership(id,weight) AS (
                    SELECT media_id,65 FROM likes WHERE mode='music'
                    UNION ALL SELECT e.media_id,40 FROM playlist_entries e JOIN playlists p ON p.id=e.playlist_id
                        WHERE p.mode='music' AND e.unavailable=0
                    UNION ALL SELECT media_id,MIN(plays,5)*5 FROM history WHERE mode='music' AND plays>1 AND ?
                ), familiar(id,weight) AS (SELECT id,MAX(weight) FROM membership GROUP BY id)
                SELECT m.id FROM familiar JOIN media m ON m.id=familiar.id
                WHERE m.is_live=0 AND EXISTS(SELECT 1 FROM terms WHERE
                    instr(anthology_fold(m.title),query)>0 OR instr(anthology_fold(m.music_byline),query)>0 OR
                    EXISTS(SELECT 1 FROM media_creators mc JOIN creators c ON c.id=mc.creator_id
                        WHERE mc.media_id=m.id AND c.kind='artist' AND instr(anthology_fold(c.name),query)>0) OR
                    EXISTS(SELECT 1 FROM playlist_entries e JOIN playlists p ON p.id=e.playlist_id
                        WHERE e.media_id=m.id AND e.unavailable=0 AND p.mode='music' AND instr(anthology_fold(p.title),query)>0))
                ORDER BY familiar.weight DESC,m.modified_at DESC,m.service_id LIMIT 100
                """, concat_terms (terms, use_history));
            Media[] result = {};
            var catalog = new CatalogRepository (db);
            while (db.next (row)) result += catalog.get_media (row.column_text (0));
            return result;
        }

        private static string[] concat_terms (string[] terms, bool use_history) {
            string[] values = {};
            foreach (string term in terms) values += term.casefold ();
            values += use_history ? "1" : "0";
            return values;
        }

        public MusicTaste music_taste (string id, string[] artist_ids, bool use_history) throws Error {
            string[] placeholders = {};
            string?[] args = {id};
            foreach (string artist in artist_ids) {
                placeholders += "?";
                args += artist;
            }
            string provider_credits = placeholders.length == 0 ? "" :
                " UNION SELECT id FROM creators WHERE provider='youtube' AND kind='artist' AND service_id IN (" +
                string.joinv (",", placeholders) + ")";
            string history = use_history ? "1" : "0";
            int64 now = get_real_time ();
            args += history;
            args += (now - 7 * 86400 * (int64) 1000000).to_string ();
            args += history;
            args += (now - 90 * 86400 * (int64) 1000000).to_string ();
            args += history;
            var row = db.prepare ("""
                WITH picked(id) AS (SELECT id FROM media WHERE provider='youtube' AND service_id=?),
                credits(id) AS (
                    SELECT c.id FROM media_creators mc JOIN creators c ON c.id=mc.creator_id
                    WHERE mc.media_id IN picked AND c.kind='artist'
                """ + provider_credits + """
                ), artist_tracks(id) AS (SELECT DISTINCT media_id FROM media_creators WHERE creator_id IN credits)
                SELECT EXISTS(SELECT 1 FROM likes WHERE media_id IN picked AND mode='music'),
                    EXISTS(SELECT 1 FROM playlist_entries e JOIN playlists p ON p.id=e.playlist_id
                        WHERE e.media_id IN picked AND e.unavailable=0 AND p.mode='music'),
                    COALESCE((SELECT plays FROM history WHERE media_id IN picked AND mode='music' AND ?),0),
                    EXISTS(SELECT 1 FROM history WHERE media_id IN picked AND mode='music' AND played_at>? AND ?),
                    EXISTS(SELECT 1 FROM follows WHERE creator_id IN credits),
                    COALESCE((SELECT SUM(MIN(plays,5)) FROM history
                        WHERE media_id IN artist_tracks AND mode='music' AND played_at>? AND ?),0),
                    (SELECT count(*) FROM feedback WHERE media_id IN artist_tracks AND mode='music'),
                    EXISTS(SELECT 1 FROM feedback WHERE mode='music' AND (media_id IN picked OR creator_id IN credits))
                """, args);
            db.next (row);
            var taste = new MusicTaste ();
            taste.liked = row.column_int (0) != 0;
            taste.saved = row.column_int (1) != 0;
            taste.plays = row.column_int (2);
            taste.recent = row.column_int (3) != 0;
            taste.followed = row.column_int (4) != 0;
            taste.artist_plays = row.column_int (5);
            taste.dismissed_by_artist = row.column_int (6);
            taste.blocked = row.column_int (7) != 0;
            return taste;
        }

    }
}
