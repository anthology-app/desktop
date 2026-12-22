namespace Anthology.Storage {
    // A single Undo action owns detached metadata. Cache collection may run
    // between removal and Undo, and sync permanently retires the old UUID.
    public class PlaylistRemoval : Object {
        public string playlist_id { get; private set; }
        public string title { get { return media == null ? entry.title : media.title; } }
        internal string replacement_id = Uuid.string_random ();
        internal Entry entry;
        internal Media? media;
        internal Creator[] creators = {};

        internal PlaylistRemoval (string playlist_id, Entry entry, CatalogRepository catalog) throws Error {
            this.playlist_id = playlist_id;
            this.entry = entry;
            if (entry.media_id != null) {
                media = catalog.get_media (entry.media_id);
                creators = catalog.creators_for_media (entry.media_id);
            }
        }

        internal Entry replacement (CatalogRepository catalog, string mode) throws Error {
            string? media_id = null;
            if (media != null) {
                var current = catalog.find_media (media.service_id);
                if (current == null) {
                    bool music = mode == "music";
                    current = catalog.save_media (media.service_id, (music ? media.music_kind : media.video_kind) ?? media.kind,
                        media.title, media.duration, media.is_live, media.artwork_uri, media.view_count_text,
                        media.published_text, media.published_at, music ? media.music_byline : media.video_byline, mode);
                    foreach (var creator in creators) {
                        var saved = catalog.creator_by_service (creator.service_id, creator.kind) ??
                            catalog.save_creator (creator.service_id, creator.kind, creator.name, creator.artwork_uri);
                        catalog.link_creator (current.id, saved.id);
                    }
                }
                media_id = current.id;
            }
            var result = new Entry (media_id, entry.upstream_id, entry.unavailable, entry.title);
            result.id = replacement_id;
            return result;
        }
    }

    public class PlaylistRepository : Object {
        private Database db;
        private const string COLUMNS = "id,created_at,modified_at,revision,title,mode,source,service_id,snapshot_at,refresh_state";
        internal PlaylistRepository (Database db) { this.db = db; }

        public Playlist create (string title, string mode, string? service_id = null) throws Error {
            Rules.text (title);
            Rules.mode (mode);
            if (service_id != null) Rules.token (service_id);
            string id = Uuid.string_random ();
            string now = Rules.now ();
            db.write ("""
                INSERT INTO playlists(id,title,mode,source,service_id,created_at,modified_at) VALUES(?,?,?,?,?,?,?)
                ON CONFLICT(mode,service_id) DO NOTHING
                """, {id, title, mode, service_id == null ? "local" : "mirror", service_id, now, now});
            if (service_id == null) return get_playlist (id);
            return find_mirror (mode, service_id);
        }

        public Playlist? find_mirror (string mode, string service_id) throws Error {
            var row = db.prepare ("SELECT " + COLUMNS + " FROM playlists WHERE mode=? AND service_id=?", {mode, service_id});
            return db.next (row) ? new Playlist (row) : null;
        }

        public Playlist get_playlist (string id) throws Error {
            var row = db.prepare ("SELECT " + COLUMNS + " FROM playlists WHERE id=?", {id});
            if (!db.next (row)) throw new StorageError.NOT_FOUND ("Playlist does not exist");
            return new Playlist (row);
        }

        public Playlist[] list (string mode) throws Error {
            Rules.mode (mode);
            var row = db.prepare ("SELECT " + COLUMNS + " FROM playlists WHERE mode=? ORDER BY title,id", {mode});
            Playlist[] result = {};
            while (db.next (row)) result += new Playlist (row);
            return result;
        }

        public Playlist[] page (string mode, string query = "", string sort = "recent", int limit = 100, int offset = 0) throws Error {
            Rules.mode (mode); Rules.text (query);
            if (limit < 1 || limit > 500 || offset < 0 || !(sort in new string[] {"recent", "title", "creator"}))
                throw new StorageError.INVALID ("Invalid playlist page");
            var row = db.prepare ("SELECT " + COLUMNS + " FROM playlists WHERE mode=? AND instr(anthology_search_fold(title),?)>0 ORDER BY " +
                (sort == "recent" ? "created_at DESC" : "anthology_search_fold(title)") + ",id LIMIT ? OFFSET ?",
                {mode, SearchRepository.fold (query), limit.to_string (), offset.to_string ()});
            Playlist[] result = {};
            while (db.next (row)) result += new Playlist (row);
            return result;
        }

        public string? artwork (string id) throws Error {
            var covers = artwork_uris (id);
            return covers.length > 0 ? covers[0] : null;
        }

        public string[] artwork_uris (string id) throws Error {
            var playlist = get_playlist (id);
            // Listening and watch counts are separate. Equal and unplayed
            // items retain playlist order; duplicate songs/covers appear once.
            var row = db.prepare ("""
                SELECT m.service_id,m.artwork_uri FROM playlist_entries e
                JOIN media m ON m.id=e.media_id
                LEFT JOIN history h ON h.media_id=m.id AND h.mode=?
                WHERE e.playlist_id=? AND e.unavailable=0
                """ + (playlist.is_mirror ? "" : " AND m.is_live=0") + " ORDER BY " +
                (playlist.is_mirror ? "e.ordinal" : "COALESCE(h.plays,0) DESC,e.ordinal"), {playlist.mode, id});
            var seen = new HashTable<string, bool> (str_hash, str_equal);
            string[] covers = {};
            while (covers.length < (playlist.is_mirror ? 1 : 4) && db.next (row)) {
                string? uri = row.column_text (1);
                try { Rules.artwork (uri); }
                catch (StorageError.INVALID e) { uri = null; }
                if (uri == null) {
                    if (playlist.is_mirror) continue;
                    uri = "https://i.ytimg.com/vi/" + row.column_text (0) + "/hqdefault.jpg";
                }
                if (seen.contains (uri)) continue;
                seen[uri] = true; covers += uri;
            }
            return covers;
        }

        private void require_local (string id) throws Error {
            if (get_playlist (id).is_mirror) throw new StorageError.READ_ONLY ("Service playlists are read-only");
        }

        public void rename (string id, string title) throws Error {
            require_local (id);
            Rules.text (title);
            db.write ("UPDATE playlists SET title=?,modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE id=?",
                {title, Rules.now (), id});
        }

        public Entry[] entries (string id) throws Error {
            db.require ("playlists", id);
            var row = db.prepare ("""
                SELECT id,created_at,modified_at,revision,media_id,upstream_id,title,unavailable,ordinal
                FROM playlist_entries WHERE playlist_id=? ORDER BY ordinal
                """, {id});
            Entry[] result = {};
            while (db.next (row)) result += new Entry.from_row (row);
            return result;
        }

        public int entry_count (string id, bool playable_only) throws Error {
            return (int) db.scalar ("SELECT COUNT(*) FROM playlist_entries WHERE playlist_id=?" +
                (playable_only ? " AND unavailable=0 AND media_id IS NOT NULL" : ""), {id});
        }

        public Entry[] entry_page (string id, int limit, int offset, int? from_ordinal = null) throws Error {
            if (limit < 1 || limit > 500 || offset < 0 || (from_ordinal != null && from_ordinal < 0))
                throw new StorageError.INVALID ("Invalid playlist entry page");
            var row = db.prepare ("""
                SELECT id,created_at,modified_at,revision,media_id,upstream_id,title,unavailable,ordinal
                FROM playlist_entries WHERE playlist_id=? AND ordinal>=? ORDER BY ordinal LIMIT ? OFFSET ?
                """, {id, (from_ordinal ?? 0).to_string (), limit.to_string (), offset.to_string ()});
            Entry[] result = {};
            while (db.next (row)) result += new Entry.from_row (row);
            return result;
        }

        public string[] append_many (string id, string[] media_ids) throws Error {
            require_local (id);
            int64 first = db.scalar ("SELECT COALESCE(MAX(ordinal)+1,0) FROM playlist_entries WHERE playlist_id=?", {id});
            if (first + media_ids.length > QueueSnapshot.MAX_ENTRIES)
                throw new StorageError.INVALID ("Playlist exceeds local entry limit");
            string[] ids = new string[media_ids.length];
            string now = Rules.now ();
            for (int i = 0; i < media_ids.length; i++) {
                db.require ("media", media_ids[i]);
                ids[i] = Uuid.string_random ();
                db.write ("""
                    INSERT INTO playlist_entries(id,playlist_id,media_id,ordinal,created_at,modified_at)
                    VALUES(?,?,?,?,?,?)
                    """, {ids[i], id, media_ids[i], (first + i).to_string (), now, now});
            }
            db.write ("UPDATE playlists SET modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE id=?", {now, id});
            return ids;
        }

        public string append (string id, string media_id) throws Error {
            return append_many (id, {media_id})[0];
        }

        public Entry remove_entry (string id, string entry_id) throws Error {
            require_local (id);
            Entry[] desired = {};
            Entry? removed = null;
            foreach (var entry in entries (id)) {
                if (entry.id == entry_id) removed = entry;
                else desired += entry;
            }
            if (removed == null) throw new StorageError.NOT_FOUND ("Playlist entry does not exist");
            replace (id, desired);
            return removed;
        }

        public PlaylistRemoval remove_for_undo (string id, string entry_id) throws Error {
            return new PlaylistRemoval (id, remove_entry (id, entry_id), new CatalogRepository (db));
        }

        public void restore_entry (PlaylistRemoval removal) throws Error {
            string id = removal.playlist_id;
            require_local (id);
            var current = entries (id);
            foreach (var entry in current) if (entry.id == removal.replacement_id) return;
            var removed = removal.replacement (new CatalogRepository (db), get_playlist (id).mode);
            int target = removal.entry.ordinal.clamp (0, current.length);
            Entry[] desired = {};
            for (int i = 0; i <= current.length; i++) {
                if (i == target) desired += removed;
                if (i < current.length) desired += current[i];
            }
            replace (id, desired);
        }

        // The enclosing library write transaction hides the temporary ordinal
        // and rolls back all three writes if either occurrence cannot move.
        public void move_adjacent (string id, string entry_id, int direction) throws Error {
            require_local (id);
            if (direction != -1 && direction != 1) throw new StorageError.INVALID ("Invalid playlist direction");
            var pair = db.prepare ("""
                SELECT a.ordinal,b.ordinal,b.id FROM playlist_entries a
                JOIN playlist_entries b ON b.playlist_id=a.playlist_id AND b.ordinal=a.ordinal+?
                WHERE a.playlist_id=? AND a.id=?
                """, {direction.to_string (), id, entry_id});
            if (!db.next (pair)) throw new StorageError.INVALID ("The playlist entry cannot move in that direction.");
            string first = pair.column_text (0), second = pair.column_text (1), neighbor = pair.column_text (2);
            db.write ("""
                UPDATE playlist_entries SET ordinal=(SELECT MAX(ordinal)+1 FROM playlist_entries WHERE playlist_id=?)
                WHERE id=?
                """, {id, entry_id});
            string now = Rules.now ();
            const string UPDATE_ENTRY = "UPDATE playlist_entries SET ordinal=?,modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE id=?";
            db.write (UPDATE_ENTRY, {first, now, neighbor});
            db.write (UPDATE_ENTRY, {second, now, entry_id});
            db.write ("UPDATE playlists SET modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE id=?", {now, id});
        }

        public void reorder (string id, string[] entry_ids) throws Error {
            require_local (id);
            var current = entries (id);
            if (current.length != entry_ids.length) throw new StorageError.INVALID ("Reorder must include every entry");
            var by_id = new HashTable<string, Entry> (str_hash, str_equal);
            foreach (var entry in current) by_id.insert (entry.id, entry);
            Entry[] desired = {};
            foreach (string entry_id in entry_ids) {
                var entry = by_id.lookup (entry_id);
                if (entry == null) throw new StorageError.INVALID ("Invalid or repeated playlist entry");
                desired += entry;
                by_id.remove (entry_id);
            }
            replace (id, desired);
        }

        // Failure and incomplete pagination update status, never the last good contents/title/time.
        public void refresh_failed (string id, string state = "failed") throws Error {
            if (!get_playlist (id).is_mirror) throw new StorageError.INVALID ("Playlist is not a mirror");
            if (!(state in new string[] {"failed", "incomplete", "unavailable"}))
                throw new StorageError.INVALID ("Invalid refresh status");
            db.write ("UPDATE playlists SET refresh_state=?,modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE id=?",
                {state, Rules.now (), id});
        }

        public bool apply_snapshot (string id, MirrorSnapshot snapshot) throws Error {
            if (!get_playlist (id).is_mirror) throw new StorageError.INVALID ("Playlist is not a mirror");
            if (!snapshot.available || !snapshot.complete || snapshot.continuation != null) {
                refresh_failed (id, snapshot.available ? "incomplete" : "unavailable");
                return false;
            }
            Rules.text (snapshot.title);
            var previous_entries = new HashTable<string, Queue<Entry>> (str_hash, str_equal);
            foreach (var previous in entries (id)) {
                string? key = match_key (previous);
                if (key == null) continue;
                unowned Queue<Entry>? occurrences = previous_entries.lookup (key);
                if (occurrences == null) {
                    previous_entries.insert (key, new Queue<Entry> ());
                    occurrences = previous_entries.lookup (key);
                }
                occurrences.push_tail (previous);
            }
            var upstream = new HashTable<string, bool> (str_hash, str_equal);
            Entry[] desired = {};
            foreach (var incoming in snapshot.entries) {
                var entry = new Entry (incoming.media_id, incoming.upstream_id, incoming.unavailable, incoming.title);
                if (entry.upstream_id != null) {
                    Rules.token (entry.upstream_id);
                    if (upstream.contains (entry.upstream_id))
                        throw new StorageError.INVALID ("Repeated upstream entry identity");
                    upstream.insert (entry.upstream_id, true);
                }
                // Providers without entry IDs can preserve identity only by occurrence order.
                // Unidentified unavailable placeholders are intentionally assigned fresh IDs.
                string? key = match_key (entry);
                unowned Queue<Entry>? matches = key == null ? null : previous_entries.lookup (key);
                if (matches != null && !matches.is_empty ()) {
                    var previous = matches.pop_head ();
                    entry.id = previous.id;
                    // Keep a known identity while its upstream occurrence is unavailable.
                    // Download maintenance must not mistake this placeholder for removal.
                    if (entry.unavailable && entry.media_id == null) entry.media_id = previous.media_id;
                }
                if (entry.id == "") entry.id = Uuid.string_random ();
                desired += entry;
            }
            replace (id, desired);
            string now = Rules.now ();
            db.write ("""
                UPDATE playlists SET title=?,snapshot_at=?,refresh_state='ok',
                modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE id=?
                """, {snapshot.title, now, now, id});
            return true;
        }

        private string? match_key (Entry entry) {
            if (entry.upstream_id != null) return "upstream:" + entry.upstream_id;
            return entry.media_id == null ? null : "media:" + entry.media_id;
        }

        private void replace (string id, Entry[] desired) throws Error {
            if (desired.length > QueueSnapshot.MAX_ENTRIES) throw new StorageError.INVALID ("Playlist exceeds local entry limit");
            foreach (var entry in desired) {
                Rules.text (entry.title);
                if (entry.media_id == null && !entry.unavailable)
                    throw new StorageError.INVALID ("Playlist entry has no media identity");
                if (entry.media_id != null) db.require ("media", entry.media_id);
            }
            // Move existing ordinals out of the destination range to satisfy uniqueness during reorder.
            int64 offset = db.scalar ("SELECT COALESCE(MAX(ordinal),0)+?+1 FROM playlist_entries WHERE playlist_id=?",
                {desired.length.to_string (), id});
            db.write ("UPDATE playlist_entries SET ordinal=ordinal+? WHERE playlist_id=?", {offset.to_string (), id});
            string now = Rules.now ();
            for (int i = 0; i < desired.length; i++) {
                var entry = desired[i];
                db.write ("""
                    INSERT INTO playlist_entries(id,playlist_id,media_id,upstream_id,title,unavailable,ordinal,created_at,modified_at)
                    VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET media_id=excluded.media_id,
                    upstream_id=excluded.upstream_id,title=excluded.title,unavailable=excluded.unavailable,ordinal=excluded.ordinal,
                    modified_at=MAX(playlist_entries.modified_at+1,excluded.modified_at),revision=playlist_entries.revision+1
                    """, {entry.id, id, entry.media_id, entry.upstream_id, entry.title, entry.unavailable ? "1" : "0",
                        i.to_string (), now, now});
            }
            db.write ("DELETE FROM playlist_entries WHERE playlist_id=? AND ordinal>=?", {id, offset.to_string ()});
            db.write ("UPDATE playlists SET modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE id=?", {now, id});
        }

        public void delete_playlist (string id) throws Error {
            db.require ("playlists", id);
            db.write ("DELETE FROM download_owners WHERE playlist_id=?", {id});
            db.write ("DELETE FROM playlist_entries WHERE playlist_id=?", {id});
            db.write ("DELETE FROM playlists WHERE id=?", {id});
        }
    }
}
