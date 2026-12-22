namespace Anthology.Storage {
    public class CatalogRepository : Object {
        private Database db;
        // Queue restoration performs these three lookups for every occurrence.
        // Reuse only the statements on this repository's SQLite worker.
        private Sqlite.Statement? media_by_id;
        private Sqlite.Statement? contexts_by_media;
        private Sqlite.Statement? creators_by_media;
        internal const string MEDIA_COLUMNS = "id,created_at,modified_at,revision,service_id,kind,title,duration,is_live,artwork_uri,view_count_text,published_text,published_at,music_byline,video_byline";
        private const string CREATOR_COLUMNS = "id,created_at,modified_at,revision,service_id,kind,name,artwork_uri";
        internal CatalogRepository (Database db) { this.db = db; }

        ~CatalogRepository () {
            // Finalize statements before releasing the connection.
            media_by_id = null;
            contexts_by_media = null;
            creators_by_media = null;
        }

        private Media read_media (Sqlite.Statement row) throws Error {
            var media = new Media (row);
            if (db.media_contexts) {
                if (contexts_by_media == null)
                    contexts_by_media = db.prepare ("SELECT mode,kind FROM media_contexts WHERE media_id=?");
                unowned var contexts = contexts_by_media;
                try {
                    db.check (contexts.bind_text (1, media.id));
                    while (db.next (contexts)) {
                        if (contexts.column_text (0) == "music") media.music_kind = contexts.column_text (1);
                        else media.video_kind = contexts.column_text (1);
                    }
                } finally { contexts.reset (); contexts.clear_bindings (); }
            }
            return media;
        }

        public Media save_media (string service_id, string kind, string title,
                                 double? duration = null, bool is_live = false, string? artwork_uri = null,
                                 string? view_count_text = null, string? published_text = null, int64 published_at = 0,
                                 string? byline = null, string? byline_mode = null) throws Error {
            Rules.token (service_id);
            if (service_id.length != 11 || service_id.contains (".") || service_id.contains ("@") ||
                    !(kind in new string[] {"video", "song", "live"}) || (kind == "live" && !is_live))
                throw new StorageError.INVALID ("Invalid normalized media");
            Rules.text (title);
            if (byline != null) Rules.text (byline);
            string mode = byline_mode ?? (kind == "song" ? "music" : "video");
            Rules.mode (mode);
            Rules.artwork (artwork_uri);
            foreach (string? value in new string?[] {view_count_text, published_text}) {
                if (value == null) continue;
                Rules.text (value);
                if (value.length > 256) throw new StorageError.INVALID ("Display metadata exceeds bounds");
            }
            if (published_at < 0) throw new StorageError.INVALID ("Invalid publication time");
            if (duration != null) Rules.seconds (duration);
            string now = Rules.now ();
            // Keep an upload's estimate anchored while its relative date label
            // is unchanged. Fetching "2 days ago" again is not a new upload time.
            string publication = """
                CASE WHEN media.published_at>0 AND media.published_text IS excluded.published_text
                    AND excluded.published_text LIKE '% ago' THEN media.published_at
                WHEN excluded.published_at>0 THEN excluded.published_at ELSE media.published_at END
                """;
            db.write ("""
                INSERT INTO media(id,provider,service_id,kind,title,duration,is_live,created_at,modified_at,artwork_uri,view_count_text,published_text,published_at,music_byline,video_byline)
                VALUES(?,'youtube',?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(provider,service_id) DO UPDATE SET
                kind=excluded.kind,title=excluded.title,duration=excluded.duration,is_live=excluded.is_live,
                artwork_uri=COALESCE(excluded.artwork_uri,media.artwork_uri),
                view_count_text=COALESCE(excluded.view_count_text,media.view_count_text),
                published_text=COALESCE(excluded.published_text,media.published_text),
                published_at=
                """ + publication + """,
                music_byline=COALESCE(NULLIF(excluded.music_byline,''),media.music_byline),
                video_byline=COALESCE(NULLIF(excluded.video_byline,''),media.video_byline),
                modified_at=MAX(media.modified_at+1,excluded.modified_at),revision=media.revision+1
                WHERE media.kind IS NOT excluded.kind OR media.title IS NOT excluded.title
                    OR media.duration IS NOT excluded.duration OR media.is_live IS NOT excluded.is_live
                    OR media.artwork_uri IS NOT COALESCE(excluded.artwork_uri,media.artwork_uri)
                    OR media.view_count_text IS NOT COALESCE(excluded.view_count_text,media.view_count_text)
                    OR media.published_text IS NOT COALESCE(excluded.published_text,media.published_text)
                    OR media.published_at IS NOT (
                """ + publication + """)
                    OR media.music_byline IS NOT COALESCE(NULLIF(excluded.music_byline,''),media.music_byline)
                    OR media.video_byline IS NOT COALESCE(NULLIF(excluded.video_byline,''),media.video_byline)
                """, {Uuid.string_random (), service_id, kind, title, duration == null ? null : duration.to_string (),
                       is_live ? "1" : "0", now, now, artwork_uri, view_count_text, published_text, published_at.to_string (),
                       mode == "music" ? byline : null, mode == "video" ? byline : null});
            var row = db.prepare ("SELECT " + MEDIA_COLUMNS + " FROM media WHERE provider='youtube' AND service_id=?", {service_id});
            db.next (row);
            if (db.media_contexts) db.write ("INSERT INTO media_contexts(media_id,mode,kind) VALUES(?,?,?) " +
                "ON CONFLICT(media_id,mode) DO UPDATE SET kind=excluded.kind", {row.column_text (0), mode, kind});
            return read_media (row);
        }

        public Media? find_media (string service_id) throws Error {
            var row = db.prepare ("SELECT " + MEDIA_COLUMNS + " FROM media WHERE provider='youtube' AND service_id=?", {service_id});
            return db.next (row) ? read_media (row) : null;
        }

        public Media get_media (string id) throws Error {
            if (media_by_id == null)
                media_by_id = db.prepare ("SELECT " + MEDIA_COLUMNS + " FROM media WHERE id=?");
            try {
                db.check (media_by_id.bind_text (1, id));
                if (!db.next (media_by_id)) throw new StorageError.NOT_FOUND ("Media does not exist");
                return read_media (media_by_id);
            } finally { media_by_id.reset (); media_by_id.clear_bindings (); }
        }

        public Creator save_creator (string service_id, string kind, string name, string? artwork_uri = null) throws Error {
            Rules.token (service_id);
            Rules.text (name);
            Rules.artwork (artwork_uri);
            if (!(kind in new string[] {"channel", "artist"}))
                throw new StorageError.INVALID ("Invalid normalized creator");
            string now = Rules.now ();
            db.write ("""
                INSERT INTO creators(id,provider,service_id,kind,name,created_at,modified_at,artwork_uri) VALUES(?,'youtube',?,?,?,?,?,?)
                ON CONFLICT(provider,service_id,kind) DO UPDATE SET name=excluded.name,
                artwork_uri=COALESCE(excluded.artwork_uri,creators.artwork_uri),
                modified_at=MAX(creators.modified_at+1,excluded.modified_at),revision=creators.revision+1
                WHERE creators.name IS NOT excluded.name
                    OR creators.artwork_uri IS NOT COALESCE(excluded.artwork_uri,creators.artwork_uri)
                """, {Uuid.string_random (), service_id, kind, name, now, now, artwork_uri});
            var row = db.prepare ("SELECT " + CREATOR_COLUMNS + " FROM creators WHERE provider='youtube' AND service_id=? AND kind=?", {service_id, kind});
            db.next (row);
            return new Creator (row);
        }

        public Creator? creator_by_service (string service_id, string kind) throws Error {
            var row = db.prepare ("SELECT " + CREATOR_COLUMNS + " FROM creators WHERE provider='youtube' AND service_id=? AND kind=?", {service_id, kind});
            return db.next (row) ? new Creator (row) : null;
        }

        public Creator get_creator (string id) throws Error {
            var row = db.prepare ("SELECT " + CREATOR_COLUMNS + " FROM creators WHERE id=?", {id});
            if (!db.next (row)) throw new StorageError.NOT_FOUND ("Creator does not exist");
            return new Creator (row);
        }

        public void link_creator (string media_id, string creator_id) throws Error {
            string now = Rules.now ();
            db.write ("""
                INSERT INTO media_creators(id,media_id,creator_id,created_at,modified_at) VALUES(?,?,?,?,?)
                ON CONFLICT(media_id,creator_id) DO NOTHING
                """, {Uuid.string_random (), media_id, creator_id, now, now});
        }

        public HashTable<string, GenericArray<Creator>> page_creators (string[] ids) throws Error {
            var result = new HashTable<string, GenericArray<Creator>> (str_hash, str_equal);
            if (ids.length == 0) return result;
            string[] marks = {};
            foreach (string id in ids) marks += "?";
            var row = db.prepare ("SELECT c." + CREATOR_COLUMNS.replace (",", ",c.") +
                ",mc.media_id FROM media_creators mc JOIN creators c ON c.id=mc.creator_id " +
                "WHERE mc.media_id IN (" + string.joinv (",", marks) + ") ORDER BY mc.media_id,c.name,c.id", ids);
            while (db.next (row)) {
                string id = row.column_text (8);
                if (!result.contains (id)) result[id] = new GenericArray<Creator> ();
                result[id].add (new Creator (row));
            }
            return result;
        }

        public Creator[] creators_for_media (string media_id) throws Error {
            if (creators_by_media == null)
                creators_by_media = db.prepare ("SELECT " + CREATOR_COLUMNS + " FROM creators WHERE id IN " +
                    "(SELECT creator_id FROM media_creators WHERE media_id=?) ORDER BY name,id");
            Creator[] result = {};
            try {
                db.check (creators_by_media.bind_text (1, media_id));
                while (db.next (creators_by_media)) result += new Creator (creators_by_media);
            } finally { creators_by_media.reset (); creators_by_media.clear_bindings (); }
            return result;
        }

        public void follow (string creator_id, bool enabled = true) throws Error {
            db.require ("creators", creator_id);
            if (!enabled) { db.write ("DELETE FROM follows WHERE creator_id=?", {creator_id}); return; }
            string now = Rules.now ();
            db.write ("INSERT INTO follows(id,creator_id,created_at,modified_at) VALUES(?,?,?,?) ON CONFLICT(creator_id) DO NOTHING",
                {Uuid.string_random (), creator_id, now, now});
        }

        public bool is_followed (string service_id, string kind) throws Error {
            Rules.token (service_id);
            if (!(kind in new string[] {"channel", "artist"})) throw new StorageError.INVALID ("Invalid creator kind");
            return db.scalar ("SELECT EXISTS(SELECT 1 FROM follows f JOIN creators c ON c.id=f.creator_id WHERE c.provider='youtube' AND c.service_id=? AND c.kind=?)", {service_id, kind}) != 0;
        }

        // The occurrence changes across unsubscribe/re-subscribe, even when
        // the creator survives because a liked video still references it.
        public string? follow_identity (string creator_id) throws Error {
            var row = db.prepare ("SELECT id FROM follows WHERE creator_id=?", {creator_id});
            return db.next (row) ? row.column_text (0) : null;
        }

        public Creator[] follows (string kind, int limit = -1, int offset = 0) throws Error {
            if (!(kind in new string[] {"channel", "artist"})) throw new StorageError.INVALID ("Invalid creator kind");
            var row = db.prepare ("SELECT " + CREATOR_COLUMNS + " FROM creators WHERE kind=? AND id IN " +
                "(SELECT creator_id FROM follows) ORDER BY name,id LIMIT ? OFFSET ?", {kind, limit.to_string (), offset.to_string ()});
            Creator[] result = {};
            while (db.next (row)) result += new Creator (row);
            return result;
        }

        public HashTable<string, string> channel_memberships () throws Error {
            var result = new HashTable<string, string> (str_hash, str_equal);
            var row = db.prepare ("SELECT f.creator_id,f.id FROM follows f JOIN creators c ON c.id=f.creator_id WHERE c.kind='channel'");
            while (db.next (row)) result[row.column_text (0)] = row.column_text (1);
            return result;
        }

        public HashTable<string, GenericArray<string>> upload_owners () throws Error {
            var result = new HashTable<string, GenericArray<string>> (str_hash, str_equal);
            var row = db.prepare ("SELECT DISTINCT ce.media_id,f.creator_id " + FOLLOWED_CACHE +
                " AND ce.expires_at>? AND c.kind='channel'", {Rules.now ()});
            while (db.next (row)) {
                string id = row.column_text (0);
                if (!result.contains (id)) result[id] = new GenericArray<string> ();
                result[id].add (row.column_text (1));
            }
            return result;
        }

        public bool has_relative_uploads () throws Error {
            return db.scalar ("SELECT EXISTS(SELECT 1 FROM cache_entries ce JOIN media m ON m.id=ce.media_id " +
                "WHERE (ce.id GLOB 'feed.*' OR ce.id GLOB 'older.*') AND m.published_at<=0 AND m.published_text IS NOT NULL)") != 0;
        }

        // SQLite cannot turn a dynamic GLOB into a prefix index scan. In
        // binary order '/' immediately follows '.', so these two ranges match
        // the complete feed.<creator>. and older.<creator>. prefixes exactly.
        private const string FOLLOWED_CACHE = """
            FROM follows f JOIN creators c ON c.id=f.creator_id
            CROSS JOIN cache_entries ce
            WHERE ((ce.id >= 'feed.'||f.creator_id||'.' AND ce.id < 'feed.'||f.creator_id||'/')
                OR (ce.id >= 'older.'||f.creator_id||'.' AND ce.id < 'older.'||f.creator_id||'/'))
            """;

        // Cache ownership, rather than a collaboration credit, determines which
        // current subscription can keep a detached older row visible.
        public Creator[] subscription_sources (string media_id) throws Error {
            Rules.token (media_id);
            var row = db.prepare ("SELECT DISTINCT c." + CREATOR_COLUMNS.replace (",", ",c.") + """
                FROM creators c JOIN follows f ON f.creator_id=c.id JOIN cache_entries ce ON ce.media_id=? AND
                    (ce.id GLOB 'feed.'||c.id||'.*' OR ce.id GLOB 'older.'||c.id||'.*')
                WHERE c.kind='channel' AND ce.expires_at>? ORDER BY anthology_fold(c.name),c.service_id
                """, {media_id, Rules.now ()});
            Creator[] result = {};
            while (db.next (row)) result += new Creator (row);
            return result;
        }

        public void like (string media_id, string mode, bool enabled = true) throws Error {
            if (enabled) { insert_like (media_id, mode); return; }
            Rules.mode (mode);
            db.require ("media", media_id);
            db.write ("DELETE FROM likes WHERE media_id=? AND mode=?", {media_id, mode});
        }

        internal void insert_like (string media_id, string mode, int64? created_at = null) throws Error {
            Rules.mode (mode);
            db.require ("media", media_id);
            string now = Rules.now ();
            db.write ("INSERT INTO likes(id,media_id,mode,created_at,modified_at) VALUES(?,?,?,?,?) ON CONFLICT(media_id,mode) DO NOTHING",
                {Uuid.string_random (), media_id, mode, created_at == null ? now : created_at.to_string (), now});
        }

        public bool is_liked (string media_id, string mode) throws Error {
            Rules.mode (mode);
            return db.scalar ("SELECT count(*) FROM likes WHERE media_id=? AND mode=?", {media_id, mode}) != 0;
        }

        public Media[] likes (string mode, int limit = -1) throws Error {
            Rules.mode (mode);
            if (limit != -1 && (limit < 1 || limit > 10000)) throw new StorageError.INVALID ("Invalid likes limit");
            var row = db.prepare ("SELECT " + MEDIA_COLUMNS + " FROM media WHERE id IN " +
                "(SELECT media_id FROM likes WHERE mode=?) ORDER BY title,id LIMIT ?", {mode, limit.to_string ()});
            Media[] result = {};
            while (db.next (row)) result += read_media (row);
            return result;
        }

        public Media[] library_page (string mode, string category, string query = "", string sort = "recent",
                                     int limit = 100, int offset = 0) throws Error {
            Rules.mode (mode); Rules.text (query);
            if (limit < 1 || limit > 500 || offset < 0 || !(sort in new string[] {"recent", "title", "creator"}))
                throw new StorageError.INVALID ("Invalid library page");
            if (query == "" && sort == "recent" && (category == "likes" || category == "history")) {
                string date = category == "likes" ? "created_at" : "played_at";
                var recent_rows = db.prepare ("SELECT m." + MEDIA_COLUMNS.replace (",", ",m.") +
                    " FROM " + category + " a JOIN media m ON m.id=a.media_id WHERE a.mode=? ORDER BY a." +
                    date + " DESC,a.media_id LIMIT ? OFFSET ?", {mode, limit.to_string (), offset.to_string ()});
                Media[] page = {};
                while (db.next (recent_rows)) page += read_media (recent_rows);
                return page;
            }
            string membership;
            string recent;
            string?[] args;
            string creator_kind = mode == "music" ? "artist" : "channel";
            string byline = mode == "music" ? "m.music_byline" : "m.video_byline";
            if (category == "likes" || category == "history") {
                membership = "m.id IN (SELECT media_id FROM " + category + " WHERE mode=?)";
                recent = "(SELECT " + (category == "likes" ? "created_at" : "played_at") + " FROM " + category + " WHERE media_id=m.id AND mode=?) DESC";
                args = {mode};
            } else if (category == "following") {
                membership = "m.id IN (SELECT ce.media_id " + FOLLOWED_CACHE + " AND ce.expires_at>? AND c.kind=?)";
                recent = "m.published_at DESC";
                args = {Rules.now (), creator_kind};
            } else throw new StorageError.INVALID ("Invalid library category");
            const string linked_creators = " FROM media_creators mc JOIN creators c ON c.id=mc.creator_id WHERE mc.media_id=m.id AND c.kind=?";
            string search = "(instr(anthology_search_fold(m.title),?)>0 OR instr(anthology_search_fold(COALESCE(" +
                byline + ",'')),?)>0 OR EXISTS(SELECT 1" + linked_creators + " AND instr(anthology_search_fold(c.name),?)>0))";
            string folded = SearchRepository.fold (query);
            if (folded == "") search = "1";
            else { args += folded; args += folded; args += creator_kind; args += folded; }
            string ordering = sort == "title" ? "anthology_search_fold(m.title)" : sort == "creator" ?
                "anthology_search_fold(COALESCE(NULLIF(" + byline + ",''),(SELECT MIN(c.name)" + linked_creators +
                "),'')),anthology_search_fold(m.title)" : recent;
            if (sort == "recent" && category != "following") args += mode;
            if (sort == "creator") args += creator_kind;
            args += limit.to_string (); args += offset.to_string ();
            var row = db.prepare ("SELECT m." + MEDIA_COLUMNS.replace (",", ",m.") + " FROM media m WHERE " + membership +
                " AND " + search + " ORDER BY " + ordering + (category == "following" ? ",m.service_id" : ",m.id") + " LIMIT ? OFFSET ?", args);
            Media[] result = {};
            while (db.next (row)) result += read_media (row);
            return result;
        }
    }
}
