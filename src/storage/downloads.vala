namespace Anthology.Storage {
    public enum DownloadFilter { ALL, ACTIVE, ATTENTION, READY }

    public class DownloadRepository : Object {
        private Database db;
        internal HashTable<string, bool>? availability;

        private void note_availability (string media_id, string variant) throws Error {
            var row = db.prepare ("SELECT service_id FROM media WHERE id=?", {media_id});
            if (!db.next (row)) return;
            if (availability == null) availability = new HashTable<string, bool> (str_hash, str_equal);
            availability[(variant == "audio" ? "music:" : "video:") + row.column_text (0)] = true;
        }
        private const string JOB_COLUMNS = "j.id,j.created_at,j.modified_at,j.revision,j.media_id,j.variant,j.quality,j.state," +
            "j.downloaded_bytes,j.total_bytes,j.file_id,j.destination,j.final_path,j.fingerprint,j.staging_identity,j.failure";
        private const string FILE_COLUMNS = "id,created_at,modified_at,revision,media_id,variant,quality,path,bytes,anthology_owned,fingerprint";
        private const string ARTWORK_COLUMNS = "f.id,f.path,f.fingerprint,m.service_id,f.variant,m.artwork_uri";
        internal const string VISIBLE_JOB = "j.destination<>'' AND " +
            "(j.state='running' OR EXISTS(SELECT 1 FROM download_requests q WHERE q.job_id=j.id))";
        internal DownloadRepository (Database db) { this.db = db; }

        private void validate_variant (string variant, int quality) throws Error {
            if (!(variant in new string[] {"audio", "video"}) || quality < 0 || quality > 4320 ||
                    (variant == "audio" && quality != 0))
                throw new StorageError.INVALID ("Invalid download variant");
        }

        public Job create_job (string media_id, string variant, int quality = 0) throws Error {
            validate_variant (variant, quality);
            string id = Uuid.string_random ();
            string now = Rules.now ();
            db.write ("""
                INSERT INTO download_jobs(id,media_id,variant,quality,state,created_at,modified_at) VALUES(?,?,?,?,'pending',?,?)
                """, {id, media_id, variant, quality.to_string (), now, now});
            return job (id);
        }

        public Job job (string id) throws Error {
            var row = db.prepare ("SELECT " + JOB_COLUMNS + " FROM download_jobs j WHERE id=?", {id});
            if (!db.next (row)) throw new StorageError.NOT_FOUND ("Download job does not exist");
            return new Job (row);
        }

        public Job[] jobs () throws Error {
            var row = db.prepare ("SELECT " + JOB_COLUMNS + " FROM download_jobs j ORDER BY created_at,id");
            Job[] result = {};
            while (db.next (row)) result += new Job (row);
            return result;
        }

        public Job[] recovery_jobs () throws Error {
            var row = db.prepare ("SELECT " + JOB_COLUMNS + " FROM download_jobs j WHERE j.destination<>'' " +
                "AND (j.state='interrupted' OR j.staging_identity IS NOT NULL OR j.final_path IS NOT NULL) ORDER BY j.created_at,j.id");
            Job[] result = {};
            while (db.next (row)) result += new Job (row);
            return result;
        }

        public DownloadListEntry[] page (int limit, Job? after = null, DownloadFilter filter = DownloadFilter.ALL, int offset = 0) throws Error {
            string state = "";
            switch (filter) {
                case DownloadFilter.ALL: break;
                case DownloadFilter.ACTIVE: state = "AND j.state IN ('pending','running') "; break;
                case DownloadFilter.ATTENTION: state = "AND j.state IN ('cancelled','failed','interrupted') "; break;
                case DownloadFilter.READY: state = "AND j.state='completed' "; break;
            }
            string cursor = after == null ? "" : "AND (j.created_at,j.id)>(CAST(? AS INTEGER),?) ";
            string?[] args = after == null ? new string?[] {limit.to_string ()} :
                new string?[] {after.created_at.to_string (), after.id, limit.to_string ()};
            args += offset.to_string ();
            var rows = db.prepare ("SELECT " + JOB_COLUMNS + ",m.title,EXISTS(" +
                "SELECT 1 FROM download_requests individual WHERE individual.job_id=j.id AND individual.playlist_id IS NULL)," +
                ARTWORK_COLUMNS + " FROM download_jobs j JOIN media m ON m.id=j.media_id " +
                "LEFT JOIN download_files f ON f.id=j.file_id AND j.state='completed' " +
                "WHERE " + VISIBLE_JOB + " " + state + cursor +
                "ORDER BY j.created_at,j.id LIMIT ? OFFSET ?", args);
            DownloadListEntry[] result = {};
            while (db.next (rows)) result += new DownloadListEntry (rows);
            return result;
        }

        internal DownloadArtworkEntry[] artwork_entries () throws Error {
            var rows = db.prepare ("SELECT " + ARTWORK_COLUMNS +
                " FROM download_files f JOIN media m ON m.id=f.media_id WHERE f.fingerprint IS NOT NULL " +
                "AND EXISTS(SELECT 1 FROM download_owners o WHERE o.file_id=f.id)");
            DownloadArtworkEntry[] result = {};
            while (db.next (rows)) result += new DownloadArtworkEntry (rows);
            return result;
        }

        public string? library_job_id (string media_id, string preferred_variant) throws Error {
            var row = db.prepare ("""
                SELECT j.id FROM download_jobs j
                WHERE j.media_id=? AND
                """ + VISIBLE_JOB + """
                ORDER BY (j.state='completed') DESC, (j.variant=?) DESC, j.created_at,j.id LIMIT 1
                """, {media_id, preferred_variant});
            return db.next (row) ? row.column_text (0) : null;
        }

        public Job? next_pending () throws Error {
            db.write ("""
                UPDATE download_jobs SET state='cancelled',modified_at=MAX(modified_at+1,?),revision=revision+1
                WHERE state='pending' AND NOT EXISTS(SELECT 1 FROM download_requests WHERE job_id=download_jobs.id)
                """, {Rules.now ()});
            var row = db.prepare ("SELECT " + JOB_COLUMNS + " FROM download_jobs j WHERE j.state='pending' AND j.destination<>'' " +
                "ORDER BY j.created_at,j.id LIMIT 1");
            return db.next (row) ? new Job (row) : null;
        }

        public void transition (string id, string state, string? failure = null) throws Error {
            var current = job (id);
            bool allowed = (current.state == "pending" && (state == "running" || state == "cancelled")) ||
                (current.state == "running" && (state in new string[] {"interrupted", "failed", "cancelled"})) ||
                ((current.state in new string[] {"interrupted", "failed", "cancelled"}) && state == "pending");
            if (!allowed) throw new StorageError.INVALID ("Invalid download state transition");
            db.write ("UPDATE download_jobs SET state=?,failure=?,modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE id=?",
                {state, failure, Rules.now (), id});
        }

        public void progress (string id, int64 downloaded_bytes, int64 total_bytes) throws Error {
            if (progress_running (id, downloaded_bytes, total_bytes) == null) {
                job (id); // Preserve the missing-job error for direct callers.
                throw new StorageError.INVALID ("Download is not running");
            }
        }

        public Job? progress_running (string id, int64 downloaded_bytes, int64 total_bytes) throws Error {
            if (downloaded_bytes < 0 || total_bytes < 0 || (total_bytes > 0 && downloaded_bytes > total_bytes))
                throw new StorageError.INVALID ("Invalid download counters");
            var row = db.prepare ("""
                UPDATE download_jobs SET downloaded_bytes=?,total_bytes=?,modified_at=MAX(modified_at+1,?),revision=revision+1
                WHERE id=? AND state='running' RETURNING
                """ + JOB_COLUMNS.replace ("j.", ""), {downloaded_bytes.to_string (), total_bytes.to_string (), Rules.now (), id});
            if (!db.next (row)) return null;
            var snapshot = new Job (row);
            db.next (row);
            return snapshot;
        }

        internal void recover () throws Error {
            db.write ("UPDATE download_jobs SET state='interrupted',modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE state='running'",
                {Rules.now ()});
        }

        public StoredFile register_file (string media_id, string variant, int quality, string path,
                                         int64 bytes, bool anthology_owned) throws Error {
            validate_variant (variant, quality);
            if (!Path.is_absolute (path) || path.contains ("://") || !path.validate () || path.length > 4096 || bytes < 0)
                throw new StorageError.INVALID ("Invalid local download file");
            string now = Rules.now ();
            string id = Uuid.string_random ();
            db.write ("""
                INSERT INTO download_files(id,media_id,variant,quality,path,bytes,anthology_owned,created_at,modified_at)
                VALUES(?,?,?,?,?,?,?,?,?)
                """, {id, media_id, variant, quality.to_string (), path, bytes.to_string (), anthology_owned ? "1" : "0", now, now});
            note_availability (media_id, variant);
            return file (id);
        }

        public StoredFile file (string id) throws Error {
            var row = db.prepare ("SELECT " + FILE_COLUMNS + " FROM download_files WHERE id=?", {id});
            if (!db.next (row)) throw new StorageError.NOT_FOUND ("Download file does not exist");
            return new StoredFile (row);
        }

        public StoredFile? find_file (string media_id, string variant, int quality) throws Error {
            validate_variant (variant, quality);
            var row = db.prepare ("SELECT " + FILE_COLUMNS + " FROM download_files WHERE media_id=? AND variant=? AND quality=?",
                {media_id, variant, quality.to_string ()});
            return db.next (row) ? new StoredFile (row) : null;
        }

        // Availability is a cheap catalog hint; playback verifies the detached file
        // on a task worker before loading it.
        public HashTable<string, bool> available_media (string[] ids, string variant, int max_height, bool service_ids = false) throws Error {
            var result = new HashTable<string, bool> (str_hash, str_equal);
            validate_variant (variant, max_height);
            if (ids.length == 0) return result;
            string[] marks = {};
            string[] args = {variant, max_height.to_string (), max_height.to_string ()};
            foreach (string id in ids) { marks += "?"; args += id; }
            string column = service_ids ? "m.service_id" : "media_id";
            string join = service_ids ? " JOIN media m ON m.id=media_id AND m.provider='youtube'" : "";
            var row = db.prepare ("SELECT DISTINCT " + column + " FROM download_files" + join + " WHERE variant=? AND " +
                "(CAST(? AS INTEGER)=0 OR quality<=?) AND " + column + " IN (" + string.joinv (",", marks) + ")", args);
            while (db.next (row)) result[row.column_text (0)] = true;
            return result;
        }

        public StoredFile? suitable_file (string media_id, string variant, int max_height = 0,
                                          int? below_quality = null) throws Error {
            validate_variant (variant, max_height);
            string? ceiling = below_quality == null ? null : below_quality.to_string ();
            var row = db.prepare ("SELECT " + FILE_COLUMNS + " FROM download_files WHERE media_id=? AND variant=? " +
                "AND (CAST(? AS INTEGER)=0 OR quality<=?) AND (? IS NULL OR quality<?) ORDER BY quality DESC LIMIT 1",
                {media_id, variant, max_height.to_string (), max_height.to_string (), ceiling, ceiling});
            return db.next (row) ? new StoredFile (row) : null;
        }

        public bool current_file (StoredFile snapshot) throws Error {
            var row = db.prepare ("SELECT path,fingerprint,revision FROM download_files WHERE id=?", {snapshot.id});
            return db.next (row) && row.column_text (0) == snapshot.path &&
                row.column_text (1) == snapshot.fingerprint && row.column_int64 (2) == snapshot.revision;
        }

        public bool forget_current (StoredFile snapshot, bool only_unowned = false) throws Error {
            if (!current_file (snapshot) || (only_unowned && owner_count (snapshot.id) > 0)) return false;
            forget_file (snapshot.id);
            return true;
        }

        // The caller's library transaction retires the catalog snapshot and reserves
        // both names before any filesystem work. Requests then create a fresh file.
        public bool retire_file (StoredFile snapshot) throws Error {
            if (!snapshot.anthology_owned || snapshot.fingerprint == null ||
                    !current_file (snapshot) || owner_count (snapshot.id) > 0) return false;
            forget_file (snapshot.id);
            queue_deletion (snapshot.path, snapshot.fingerprint);
            return true;
        }

        public PendingDeletion? queue_deletion (owned string path, string fingerprint) throws Error {
            if (!Path.is_absolute (path) || path.contains ("://") || fingerprint == "")
                throw new StorageError.INVALID ("Invalid download deletion");
            path = Filename.canonicalize (path);
            // Another catalog entry or a publication intention always wins. Include
            // aliases such as /folder/./file without consulting the filesystem.
            if (db.scalar ("SELECT EXISTS(SELECT 1 FROM download_files WHERE anthology_path(path)=? OR fingerprint=?) OR " +
                    "EXISTS(SELECT 1 FROM download_jobs WHERE final_path IS NOT NULL AND (anthology_path(final_path)=? OR fingerprint=?))",
                    {path, fingerprint, path, fingerprint}) != 0)
                return null;
            string id = Uuid.string_random ();
            string quarantine = Path.build_filename (Path.get_dirname (path), ".anthology-retired-" + id);
            db.write ("INSERT INTO pending_download_deletions(id,path,fingerprint,quarantine) VALUES(?,?,?,?) ON CONFLICT(path) DO NOTHING",
                {id, path, fingerprint, quarantine});
            var row = db.prepare ("SELECT id,path,fingerprint,quarantine FROM pending_download_deletions WHERE path=?", {path});
            return db.next (row) ? new PendingDeletion (row) : null;
        }

        public PendingDeletion[] pending_deletions () throws Error {
            var row = db.prepare ("SELECT id,path,fingerprint,quarantine FROM pending_download_deletions ORDER BY id");
            PendingDeletion[] result = {};
            while (db.next (row)) result += new PendingDeletion (row);
            return result;
        }

        public void complete_deletion (string id) throws Error {
            db.write ("DELETE FROM pending_download_deletions WHERE id=?", {id});
        }

        public int playlist_file_count (string playlist_id) throws Error {
            return (int) db.scalar ("SELECT count(DISTINCT file_id) FROM download_owners WHERE playlist_id=?", {playlist_id});
        }

        // Retaining a playlist's completed downloads makes their independent intent
        // durable, including when another playlist currently shares the same file.
        public void retain_playlist_downloads (string playlist_id) throws Error {
            var rows = db.prepare ("SELECT j.id,j.file_id FROM download_jobs j JOIN download_requests q ON q.job_id=j.id " +
                "WHERE q.playlist_id=? AND j.state='completed' AND j.file_id IS NOT NULL", {playlist_id});
            string[] jobs = {};
            while (db.next (rows)) jobs += rows.column_text (0);
            foreach (string id in jobs) {
                var current = job (id);
                db.write ("INSERT INTO download_requests(id,job_id,playlist_id) VALUES(?,?,NULL) ON CONFLICT DO NOTHING", {Uuid.string_random (), id});
                add_owner (current.file_id);
            }
        }

        public void finish_job (string id, string file_id) throws Error {
            var current = job (id);
            var stored = file (file_id);
            if (current.state != "running" || current.media_id != stored.media_id || current.variant != stored.variant || current.quality != stored.quality)
                throw new StorageError.INVALID ("Download file does not match running job");
            db.write ("""
                UPDATE download_jobs SET state='completed',file_id=?,downloaded_bytes=?,total_bytes=?,final_path=NULL,fingerprint=NULL,failure=NULL,
                modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE id=?
                """, {file_id, stored.bytes.to_string (), stored.bytes.to_string (), Rules.now (), id});
        }

        public void set_destination (string id, string destination) throws Error {
            if (!Path.is_absolute (destination) || destination.contains ("://") || destination.length > 4096)
                throw new StorageError.INVALID ("Choose a local download directory");
            db.write ("UPDATE download_jobs SET destination=? WHERE id=?", {destination, id});
        }

        public void set_staging_identity (string id, string identity) throws Error {
            db.write ("UPDATE download_jobs SET staging_identity=? WHERE id=?", {identity, id});
        }

        public void clear_staging_identity (string id, string identity) throws Error {
            db.write ("UPDATE download_jobs SET staging_identity=NULL WHERE id=? AND staging_identity=?", {id, identity});
        }

        public void plan_file (string id, string path, string fingerprint) throws Error {
            if (job (id).state != "running" || !Path.is_absolute (path))
                throw new StorageError.INVALID ("Download is not ready to finalize");
            db.write ("UPDATE download_jobs SET final_path=?,fingerprint=? WHERE id=?", {path, fingerprint, id});
        }

        public void relocate_file (string id, string path, string fingerprint) throws Error {
            db.require ("download_files", id);
            if (!Path.is_absolute (path)) throw new StorageError.INVALID ("Choose a local file");
            db.write ("UPDATE download_files SET path=?,fingerprint=?,modified_at=MAX(modified_at+1,?),revision=revision+1 WHERE id=?",
                {path, fingerprint, Rules.now (), id});
        }

        // A cancelled move may already have committed some file paths while
        // the jobs still point to the last successfully configured folder.
        public StoredFile[] relocation_files (string variant, string previous) throws Error {
            var rows = db.prepare ("SELECT " + FILE_COLUMNS + ",id IN (SELECT file_id FROM download_jobs " +
                "WHERE destination=? AND file_id IS NOT NULL) FROM download_files WHERE variant=? AND anthology_owned=1 " +
                "AND fingerprint IS NOT NULL", {previous, variant});
            StoredFile[] result = {};
            while (db.next (rows)) {
                var file = new StoredFile (rows);
                if (rows.column_int (11) != 0 || Path.get_dirname (file.path) == previous) result += file;
            }
            return result;
        }

        public void relocate_destination (string variant, string previous, string destination) throws Error {
            validate_variant (variant, 0);
            db.write ("UPDATE download_jobs SET destination=? WHERE variant=? AND destination=?", {destination, variant, previous});
            db.write ("UPDATE playlist_downloads SET destination=? WHERE variant=? AND destination=?", {destination, variant, previous});
        }

        public void set_fingerprint (string id, string fingerprint) throws Error {
            db.write ("UPDATE download_files SET fingerprint=? WHERE id=?", {fingerprint, id});
        }

        public StoredFile[] files () throws Error {
            var row = db.prepare ("SELECT " + FILE_COLUMNS + " FROM download_files");
            StoredFile[] result = {};
            while (db.next (row)) result += new StoredFile (row);
            return result;
        }

        // Keep the job and its requests available for an explicit retry. Never infer
        // ownership of a replacement at the old pathname.
        public void forget_file (string id) throws Error {
            var removed = db.prepare ("SELECT media_id,variant FROM download_files WHERE id=?", {id});
            if (db.next (removed)) note_availability (removed.column_text (0), removed.column_text (1));
            db.write ("DELETE FROM download_owners WHERE file_id=?", {id});
            db.write ("UPDATE download_jobs SET file_id=NULL,state='failed',failure='changed',final_path=NULL,fingerprint=NULL,modified_at=?,revision=revision+1 WHERE file_id=?",
                {Rules.now (), id});
            db.write ("DELETE FROM download_files WHERE id=?", {id});
        }

        public Job request (string media_id, string variant, int quality, string destination, string? playlist_id = null, bool explicit_retry = false) throws Error {
            validate_variant (variant, quality);
            if (!Path.is_absolute (destination) || destination.contains ("://") || destination.length > 4096 || !destination.validate ())
                throw new StorageError.INVALID ("Choose a local download directory");
            var candidate = db.prepare ("SELECT " + JOB_COLUMNS + " FROM download_jobs j WHERE media_id=? AND variant=? AND quality=? AND destination<>'' ORDER BY created_at,id LIMIT 1",
                {media_id, variant, quality.to_string ()});
            Job? found = db.next (candidate) ? new Job (candidate) : null;
            if (found == null) {
                found = create_job (media_id, variant, quality);
                set_destination (found.id, destination);
                found = job (found.id);
            }
            bool was_wanted = wanted (found.id);
            if (found.file_id == null && found.state != "running" && (explicit_retry || !was_wanted)) set_destination (found.id, destination);
            if ((explicit_retry || !was_wanted) && (found.state in new string[] {"failed", "interrupted", "cancelled"})) {
                transition (found.id, "pending"); found = job (found.id);
            }
            // File verification belongs to the caller's asynchronous file phase.
            // Reconciliation and ownership updates must never hash while holding SQLite.
            db.write ("INSERT INTO download_requests(id,job_id,playlist_id) VALUES(?,?,?) ON CONFLICT DO NOTHING",
                {Uuid.string_random (), found.id, playlist_id});
            if (found.file_id != null) add_owner (found.file_id, playlist_id);
            return found;
        }

        public bool wanted (string id) throws Error {
            return db.scalar ("SELECT count(*) FROM download_requests WHERE job_id=?", {id}) > 0;
        }

        public bool individually_requested (string id) throws Error {
            return db.scalar ("SELECT count(*) FROM download_requests WHERE job_id=? AND playlist_id IS NULL", {id}) > 0;
        }

        public void attach_owners (string id, string file_id) throws Error {
            var rows = db.prepare ("SELECT playlist_id FROM download_requests WHERE job_id=?", {id});
            while (db.next (rows)) add_owner (file_id, rows.column_text (0));

            // Transfer only this item's playlist ownership on successful
            // publication. Do not rescan every plan after each replacement.
            var old = db.prepare ("""
                SELECT prior.id,prior.file_id,q.playlist_id FROM download_jobs current
                JOIN download_requests q ON q.job_id=current.id
                JOIN playlist_downloads plan ON plan.playlist_id=q.playlist_id
                    AND plan.variant=current.variant AND plan.quality=current.quality
                JOIN playlists p ON p.id=q.playlist_id
                JOIN download_jobs prior ON prior.media_id=current.media_id AND prior.file_id<>current.file_id
                JOIN download_requests previous ON previous.job_id=prior.id AND previous.playlist_id=p.id
                WHERE current.id=? AND current.file_id=? AND (p.source='local' OR p.refresh_state='ok')
                    AND NOT EXISTS(SELECT 1 FROM playlist_entries WHERE playlist_id=p.id
                        AND (media_id IS NULL OR (media_id=current.media_id AND unavailable=1)))
                """, {id, file_id});
            string[] jobs = {}, files = {}, playlists = {};
            while (db.next (old)) {
                jobs += old.column_text (0); files += old.column_text (1); playlists += old.column_text (2);
            }
            for (int i = 0; i < jobs.length; i++) {
                db.write ("DELETE FROM download_requests WHERE job_id=? AND playlist_id=?", {jobs[i], playlists[i]});
                db.write ("DELETE FROM download_owners WHERE file_id=? AND kind='playlist' AND playlist_id=?", {files[i], playlists[i]});
            }
        }

        public void release_individual (string id) throws Error {
            var current = job (id);
            db.write ("DELETE FROM download_requests WHERE job_id=? AND playlist_id IS NULL", {id});
            if (current.file_id != null)
                db.write ("DELETE FROM download_owners WHERE file_id=? AND kind='individual'", {current.file_id});
        }

        public DownloadPlan[] plans () throws Error {
            var rows = db.prepare ("SELECT playlist_id,variant,quality,destination FROM playlist_downloads");
            DownloadPlan[] result = {};
            while (db.next (rows)) result += new DownloadPlan (rows.column_text (0), rows.column_text (1), rows.column_int (2), rows.column_text (3));
            return result;
        }

        public void save_plan (DownloadPlan plan) throws Error {
            validate_variant (plan.variant, plan.quality);
            var playlist = new PlaylistRepository (db).get_playlist (plan.playlist_id);
            if (!Path.is_absolute (plan.destination)) throw new StorageError.INVALID ("Choose a local download directory");
            db.write ("""
                INSERT INTO playlist_downloads(playlist_id,variant,quality,destination) VALUES(?,?,?,?)
                ON CONFLICT(playlist_id) DO UPDATE SET variant=excluded.variant,quality=excluded.quality,destination=excluded.destination
                """,
                {plan.playlist_id, plan.variant, plan.quality.to_string (), plan.destination});
            if (playlist.is_mirror && playlist.refresh_state != "ok") return;
            reconcile_plan (plan, playlist, true);
        }

        // Only inspect completed copies that this explicit request could reuse.
        public StoredFile[] plan_files (DownloadPlan plan) throws Error {
            var rows = db.prepare ("SELECT " + FILE_COLUMNS + " FROM download_files WHERE variant=? AND quality=? " +
                "AND media_id IN (SELECT media_id FROM playlist_entries WHERE playlist_id=? AND unavailable=0)",
                {plan.variant, plan.quality.to_string (), plan.playlist_id});
            StoredFile[] result = {};
            while (db.next (rows)) result += new StoredFile (rows);
            return result;
        }

        public bool has_playlist_downloads (string playlist_id) throws Error {
            return db.scalar ("SELECT EXISTS(SELECT 1 FROM playlist_downloads WHERE playlist_id=?) OR " +
                "EXISTS(SELECT 1 FROM download_requests WHERE playlist_id=?) OR " +
                "EXISTS(SELECT 1 FROM download_owners WHERE playlist_id=?)", {playlist_id, playlist_id, playlist_id}) != 0;
        }

        public void release_playlist_downloads (string playlist_id) throws Error {
            db.write ("DELETE FROM download_requests WHERE playlist_id=?", {playlist_id});
            db.write ("DELETE FROM download_owners WHERE playlist_id=?", {playlist_id});
            db.write ("DELETE FROM playlist_downloads WHERE playlist_id=?", {playlist_id});
        }

        public void reconcile (PlaylistRepository playlists, CatalogRepository catalog) throws Error {
            foreach (var plan in plans ()) {
                var playlist = playlists.get_playlist (plan.playlist_id);
                // A failed or incomplete refresh can never release ownership.
                if (playlist.is_mirror && playlist.refresh_state != "ok") continue;
                reconcile_plan (plan, playlist);
            }
        }

        private void reconcile_plan (DownloadPlan plan, Playlist playlist, bool explicit_retry = false) throws Error {
            // Find only new intents or missing file owners. Existing requests
            // retain cancelled/failed state until an explicit playlist request.
            // A shared request may still have other owners when retried.
            var additions = db.prepare ("""
                SELECT e.media_id FROM playlist_entries e JOIN media m ON m.id=e.media_id
                LEFT JOIN download_jobs j ON j.id=(
                    SELECT candidate.id FROM download_jobs candidate
                    WHERE candidate.media_id=e.media_id AND candidate.variant=? AND candidate.quality=?
                    AND candidate.destination<>'' ORDER BY candidate.created_at,candidate.id LIMIT 1)
                WHERE e.playlist_id=? AND e.unavailable=0 AND m.is_live=0 AND (
                    (CAST(? AS INTEGER)=1 AND j.state IN ('failed','interrupted','cancelled'))
                    OR NOT EXISTS(SELECT 1 FROM download_requests q WHERE q.job_id=j.id AND q.playlist_id=e.playlist_id)
                    OR (j.file_id IS NOT NULL AND NOT EXISTS(
                        SELECT 1 FROM download_owners o WHERE o.file_id=j.file_id AND o.playlist_id=e.playlist_id AND o.kind='playlist')))
                GROUP BY e.media_id ORDER BY MIN(e.ordinal)
                """, {plan.variant, plan.quality.to_string (), playlist.id, explicit_retry ? "1" : "0"});
            string[] missing = {};
            while (db.next (additions)) missing += additions.column_text (0);
            foreach (string media_id in missing) request (media_id, plan.variant, plan.quality, plan.destination, playlist.id, explicit_retry);
            // Without an occurrence identity an unavailable row could be any old
            // item. Download additions, but conservatively retain existing files.
            if (db.scalar ("SELECT EXISTS(SELECT 1 FROM playlist_entries WHERE playlist_id=? AND media_id IS NULL)", {playlist.id}) != 0)
                return;
            // A replacement must be published before we release the last good
            // copy. Keep it across failure, cancellation and process restarts.
            // Identified unavailable occurrences also retain their requests.
            db.write ("""
                DELETE FROM download_requests WHERE playlist_id=? AND NOT EXISTS(
                    SELECT 1 FROM download_jobs j JOIN playlist_entries e ON e.media_id=j.media_id
                    WHERE j.id=download_requests.job_id AND e.playlist_id=download_requests.playlist_id
                        AND (e.unavailable=1 OR (j.variant=? AND j.quality=?) OR
                            (j.file_id IS NOT NULL AND EXISTS(
                                SELECT 1 FROM download_jobs replacement JOIN download_requests q ON q.job_id=replacement.id
                                WHERE q.playlist_id=e.playlist_id AND replacement.media_id=e.media_id
                                    AND replacement.variant=? AND replacement.quality=? AND replacement.file_id IS NULL))))
                """, {playlist.id, plan.variant, plan.quality.to_string (), plan.variant, plan.quality.to_string ()});
            // Release files only when the corresponding desired request has gone.
            db.write ("""
                DELETE FROM download_owners WHERE playlist_id=? AND file_id NOT IN
                (SELECT j.file_id FROM download_jobs j JOIN download_requests q ON q.job_id=j.id
                    WHERE q.playlist_id=? AND j.file_id IS NOT NULL)
                """, {playlist.id, playlist.id});
        }

        // A playlist owns one file per media variant regardless of repeated entry occurrences.
        public string add_owner (string file_id, string? playlist_id = null) throws Error {
            db.require ("download_files", file_id);
            if (playlist_id != null) db.require ("playlists", playlist_id);
            string now = Rules.now ();
            db.write ("""
                INSERT INTO download_owners(id,file_id,kind,playlist_id,created_at,modified_at) VALUES(?,?,?,?,?,?)
                ON CONFLICT DO NOTHING
                """, {Uuid.string_random (), file_id, playlist_id == null ? "individual" : "playlist", playlist_id, now, now});
            var row = db.prepare ("SELECT id FROM download_owners WHERE file_id=? AND playlist_id IS ?", {file_id, playlist_id});
            db.next (row);
            return row.column_text (0);
        }

        public int owner_count (string file_id) throws Error {
            return (int) db.scalar ("SELECT count(*) FROM download_owners WHERE file_id=?", {file_id});
        }

        public void release_owner (string owner_id) throws Error {
            db.require ("download_owners", owner_id);
            db.write ("DELETE FROM download_owners WHERE id=?", {owner_id});
        }

        public StoredFile[] unowned_files () throws Error {
            var row = db.prepare ("SELECT " + FILE_COLUMNS + " FROM download_files WHERE id NOT IN (SELECT file_id FROM download_owners)");
            StoredFile[] result = {};
            while (db.next (row)) result += new StoredFile (row);
            return result;
        }
    }
}
