namespace Anthology.Storage {
    public class LibrarySearchHit : Object {
        public string id;
        public string sources;
        internal LibrarySearchHit (Sqlite.Statement row) {
            id = row.column_text (0);
            sources = row.column_text (1);
        }
    }

    public class SearchSuggestion : Object {
        public string text;
        public string source;
        public SearchSuggestion (string text, string source) { this.text = text; this.source = source; }
    }

    private class LocalSearchMatch : Object {
        public SearchSuggestion suggestion;
        public int match;
        public double score;
        public int64 searched_at;

        public LocalSearchMatch (string text, string source, string query, int64 now, int uses = 0, int64 searched_at = 0) {
            suggestion = new SearchSuggestion (text, source);
            string folded = SearchRepository.fold (text);
            match = folded == query ? 0 : folded.has_prefix (query) ? 1 : 2;
            this.searched_at = searched_at;
            double days = double.max (0, (now - searched_at) / 86400000000.0);
            score = int.min (uses, 20) * 2 + double.max (0, 30 - days);
        }
    }

    // Search history is deliberately device-local, bounded and independently
    // removable. Neither partial input nor pasted URLs are recorded.
    public class SearchRepository : Object {
        public const int HISTORY_LIMIT = 50;
        public const int SUGGESTION_LIMIT = 8;
        private Database db;
        internal SearchRepository (Database db) { this.db = db; }

        public LibrarySearchHit[] library_items (string mode, string category, string query, int limit, int offset,
                                                 bool include_history = true, bool include_downloads = true) throws Error {
            Rules.mode (mode);
            if (!(category in new string[] {"all", "likes", "history", "playlists", "downloads"}) ||
                limit < 1 || limit > 51 || offset < 0 || !query.validate ())
                throw new StorageError.INVALID ("Invalid library search filter");
            string byline = mode == "music" ? "m.music_byline" : "m.video_byline";
            var row = db.prepare ("""
                WITH membership(id,source) AS (
                    SELECT media_id,'likes' FROM likes WHERE mode=:mode AND :category IN ('all','likes')
                    UNION SELECT media_id,'history' FROM history WHERE mode=:mode AND :history='1' AND :category IN ('all','history')
                    UNION SELECT e.media_id,'playlist_tracks' FROM playlist_entries e JOIN playlists p ON p.id=e.playlist_id
                        WHERE p.mode=:mode AND e.unavailable=0 AND :category IN ('all','playlists')
                    UNION SELECT j.media_id,'downloads' FROM download_jobs j
                        WHERE :jobs='1' AND :category IN ('all','downloads') AND
                """ + DownloadRepository.VISIBLE_JOB + """
                        AND (
                            EXISTS(SELECT 1 FROM media_contexts mc WHERE mc.media_id=j.media_id AND mc.mode=:mode)
                            OR (j.variant=:variant AND NOT EXISTS(SELECT 1 FROM media_contexts mc WHERE mc.media_id=j.media_id)))
                ), hits AS (
                    SELECT m.id,group_concat(membership.source) AS sources,anthology_search_fold(m.title) AS folded_title
                    FROM membership JOIN media m ON m.id=membership.id
                    WHERE instr(anthology_search_fold(m.title),:query)>0 OR instr(anthology_search_fold(
                """ + byline + """),:query)>0 OR EXISTS(
                        SELECT 1 FROM media_creators mc JOIN creators c ON c.id=mc.creator_id
                        WHERE mc.media_id=m.id AND c.kind=:creator_kind AND instr(anthology_search_fold(c.name),:query)>0)
                    GROUP BY m.id
                    UNION ALL SELECT p.id,'playlists',anthology_search_fold(p.title) FROM playlists p
                    WHERE p.mode=:mode AND :category IN ('all','playlists') AND instr(anthology_search_fold(p.title),:query)>0
                )
                SELECT id,sources FROM hits
                ORDER BY CASE WHEN folded_title=:query THEN 0
                              WHEN instr(folded_title,:query)=1 THEN 1 ELSE 2 END,folded_title,id
                LIMIT :limit OFFSET :offset
                """, {mode, category, include_history ? "1" : "0", include_downloads ? "1" : "0",
                    mode == "music" ? "audio" : "video", fold (query),
                    mode == "music" ? "artist" : "channel", limit.to_string (), offset.to_string ()});
            LibrarySearchHit[] result = {};
            while (db.next (row)) result += new LibrarySearchHit (row);
            return result;
        }

        public bool history_paused () throws Error {
            return new StateRepository (db).setting ("search_history_paused") == "true";
        }

        public static string fold (string text) {
            // ASCII already has canonical form. Avoid two full normalization
            // passes for each title and credit visited by local substring search.
            if (text.is_ascii ()) return text.ascii_down ();
            return text.normalize (-1, NormalizeMode.NFC).casefold ().normalize (-1, NormalizeMode.NFC);
        }

        public static bool valid_query (string query) {
            if (!query.validate () || query.strip () == "" || query.length > 1024 || query.char_count () > 256) return false;
            string lower = query.strip ().ascii_down ();
            if (lower.has_prefix ("//")) return false;
            if (Regex.match_simple ("^[a-z][a-z0-9+.-]*:", lower)) return false;
            foreach (string host in new string[] {"youtube.com", "www.youtube.com", "music.youtube.com", "m.youtube.com", "youtu.be", "www.youtu.be"})
                if (lower == host || lower.has_prefix (host + "/")) return false;
            int index = 0; unichar character;
            while (query.get_next_char (ref index, out character)) if (character.iscntrl ()) return false;
            return true;
        }

        public bool remember (string mode, string input) throws Error {
            Rules.mode (mode);
            string query = input.strip ();
            if (!valid_query (query) || history_paused ()) return false;
            string key = fold (query);
            // Merge any case-folded keys written before canonical normalization.
            db.write ("""
                INSERT INTO search_queries(mode,key,query,searched_at,use_count)
                SELECT :mode,:key,:query,MAX(CAST(:now AS INTEGER),COALESCE(MAX(searched_at)+1,0)),
                    MIN(10000,COALESCE(SUM(use_count),0)+1)
                FROM search_queries WHERE mode=:mode AND anthology_search_fold(key)=:key
                ON CONFLICT(mode,key) DO UPDATE SET query=excluded.query,searched_at=excluded.searched_at,use_count=excluded.use_count
                """, {mode, key, query, Rules.now ()});
            db.write ("DELETE FROM search_queries WHERE mode=:mode AND key<>:key AND anthology_search_fold(key)=:key", {mode, key});
            db.write ("DELETE FROM search_queries WHERE mode=? AND key IN (SELECT key FROM search_queries WHERE mode=? ORDER BY searched_at DESC,key LIMIT -1 OFFSET ?)",
                {mode, mode, HISTORY_LIMIT.to_string ()});
            return true;
        }

        public SearchSuggestion[] suggestions (string mode, string input) throws Error {
            Rules.mode (mode);
            string query = input.strip ();
            if (query != "" && !valid_query (query)) return {};
            string folded = fold (query);
            int64 now = get_real_time ();
            SearchSuggestion[] result = {};
            var seen = new HashTable<string, bool> (str_hash, str_equal);
            var matches = new GLib.List<LocalSearchMatch> ();
            var history = db.prepare ("""
                WITH ranked AS (
                    SELECT query,searched_at,key,
                        SUM(use_count) OVER (PARTITION BY anthology_search_fold(key)) AS uses,
                        ROW_NUMBER() OVER (PARTITION BY anthology_search_fold(key) ORDER BY searched_at DESC,key) AS rank
                    FROM search_queries WHERE mode=? AND instr(anthology_search_fold(key),?)>0 AND anthology_valid_query(query)
                )
                SELECT query,uses,searched_at FROM ranked WHERE rank=1 ORDER BY searched_at DESC,key LIMIT ?
                """,
                {mode, folded, (query == "" ? SUGGESTION_LIMIT : HISTORY_LIMIT).to_string ()});
            while (db.next (history)) {
                string text = history.column_text (0);
                if (query == "") result += new SearchSuggestion (text, "history");
                else matches.append (new LocalSearchMatch (text, "history", folded, now, history.column_int (1), history.column_int64 (2)));
                seen[fold (text)] = true;
            }
            if (query == "") return result;
            var titles = db.prepare ("""
                SELECT MIN(m.title) FROM media m WHERE
                    (m.id IN (SELECT media_id FROM likes WHERE mode=?) OR m.id IN (
                        SELECT e.media_id FROM playlist_entries e JOIN playlists p ON p.id=e.playlist_id WHERE p.mode=? AND e.unavailable=0))
                    AND instr(anthology_search_fold(m.title),?)>0 AND anthology_valid_query(m.title)
                    AND anthology_search_fold(m.title) NOT IN (SELECT anthology_search_fold(key) FROM search_queries WHERE mode=?)
                GROUP BY anthology_search_fold(m.title)
                ORDER BY CASE WHEN anthology_search_fold(m.title)=? THEN 0 WHEN instr(anthology_search_fold(m.title),?)=1 THEN 1 ELSE 2 END,
                    anthology_search_fold(m.title) LIMIT 16
                """, {mode, mode, folded, mode, folded, folded});
            while (db.next (titles)) {
                string text = titles.column_text (0);
                string key = fold (text);
                if (seen.contains (key)) continue;
                matches.append (new LocalSearchMatch (text, "library", folded, now)); seen[key] = true;
            }
            matches.sort ((first, second) => {
                if (first.match != second.match) return first.match < second.match ? -1 : 1;
                if (first.score != second.score) return first.score > second.score ? -1 : 1;
                if (first.searched_at != second.searched_at) return first.searched_at > second.searched_at ? -1 : 1;
                return strcmp (fold (first.suggestion.text), fold (second.suggestion.text));
            });
            foreach (var item in matches) {
                if (result.length == SUGGESTION_LIMIT) break;
                result += item.suggestion;
            }
            return result;
        }

        public void remove (string mode, string query) throws Error {
            Rules.mode (mode);
            db.write ("DELETE FROM search_queries WHERE mode=? AND anthology_search_fold(key)=?", {mode, fold (query.strip ())});
        }

        public void clear () throws Error { db.exec ("DELETE FROM search_queries"); }
    }
}
