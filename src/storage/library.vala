namespace Anthology.Storage {
    public class Repositories : Object {
        public CatalogRepository catalog { get; private set; }
        public PlaylistRepository playlists { get; private set; }
        public ActivityRepository activity { get; private set; }
        public RecommendationRepository recommendations { get; private set; }
        public StateRepository state { get; private set; }
        public SearchRepository search { get; private set; }
        public DownloadRepository downloads { get; private set; }
        public BackupRepository backup { get; private set; }
        public SyncRepository sync { get; private set; }
        public SyncHostStorage host { get; private set; }
        public McpRepository mcp { get; private set; }
        internal Database database;

        internal Repositories (string path, bool read_only = false) throws Error {
            database = read_only ? new Database.read_only (path) : new Database (path);
            catalog = new CatalogRepository (database);
            playlists = new PlaylistRepository (database);
            activity = new ActivityRepository (database);
            state = new StateRepository (database);
            search = new SearchRepository (database);
            recommendations = new RecommendationRepository (database);
            downloads = new DownloadRepository (database);
            backup = new BackupRepository (database, catalog, state);
            sync = new SyncRepository (database);
            host = new SyncHostStorage (database);
            mcp = new McpRepository (database);
        }
    }

    public delegate void LibraryOperation (Repositories repositories) throws Error;

    internal class Work : Object {
        public Task task;
        public LibraryOperation? operation;
        public bool close;
        public string category;
        public int64 queued_at;
        public HashTable<string, bool>? availability;
        public Work (Task task, owned LibraryOperation? operation, bool close = false, string category = "other") {
            this.task = task;
            this.operation = (owned) operation;
            this.close = close;
            this.category = category;
            queued_at = get_monotonic_time ();
        }
    }

    // Call open/run/close from one main context. Callbacks run serially on the worker;
    // only detached result models may leave a callback. Do not retain repositories.
    public class Library : Object {
        // Main-context notification after a playback checkpoint commits.
        public signal void activity_changed (string service_id, string mode);
        public signal void history_changed ();
        public signal void availability_changed (HashTable<string, bool> items);
        public signal void search_changed ();
        private AsyncQueue<Work> pending = new AsyncQueue<Work> ();
        private AsyncQueue<Work> reads = new AsyncQueue<Work> ();
        private bool closing;
        private Thread<void*> worker;
        private Thread<void*>? reader;
        private string path;
        private uint maintenance_timer;
        private bool maintaining;
        private bool measure_work = Environment.get_variable ("ANTHOLOGY_LIBRARY_TIMINGS") == "1";

        private Library (string path, bool private_directory) throws Error {
            this.path = path;
            worker = new Thread<void*>.try ("anthology-library", () => {
                Repositories? repositories = null;
                Error? open_error = null;
                try {
                    if (private_directory) {
                        string parent = Path.get_dirname (path);
                        if (DirUtils.create_with_parents (parent, 0700) != 0 || FileUtils.chmod (parent, 0700) != 0)
                            throw new StorageError.DATABASE ("Cannot create private library directory");
                    }
                    repositories = new Repositories (path);
                    repositories.database.exec ("BEGIN IMMEDIATE");
                    try {
                        repositories.downloads.recover ();
                        repositories.state.prune_cache ();
                        repositories.mcp.prune_receipts ();
                        repositories.database.exec ("COMMIT");
                    } catch (Error e) {
                        repositories.database.rollback ();
                        throw e;
                    }
                } catch (Error e) { open_error = e; repositories = null; }
                while (true) {
                    var work = pending.pop ();
                    if (work.close) {
                        // Close SQLite on its owning thread before delivering completion.
                        repositories = null;
                        work.task.return_boolean (true);
                        break;
                    }
                    if (open_error != null) { work.task.return_error (open_error.copy ()); continue; }
                    execute (work, repositories, false);
                }
                return null;
            });
        }

        private void execute (Work work, Repositories repositories, bool read_only) {
            int64 started_at = measure_work ? get_monotonic_time () : 0;
            int64 cpu_start = measure_work ? thread_cpu_us () : 0;
            bool transaction = false;
            Error? failure = null;
            try {
                var cancellable = work.task.get_cancellable ();
                if (cancellable != null) cancellable.set_error_if_cancelled ();
                repositories.database.exec (read_only ? "BEGIN" : "BEGIN IMMEDIATE");
                transaction = true;
                if (read_only && cancellable != null) {
                    repositories.database.watch_read (cancellable);
                    try {
                        work.operation (repositories);
                    } catch (StorageError.DATABASE e) {
                        // SQLite reports a progress callback abort as SQLITE_INTERRUPT.
                        cancellable.set_error_if_cancelled ();
                        throw e;
                    } finally {
                        repositories.database.finish_read ();
                    }
                } else work.operation (repositories);
                if (!read_only) repositories.state.collect_pending ();
                if (cancellable != null) cancellable.set_error_if_cancelled ();
                repositories.database.exec ("COMMIT");
                transaction = false;
            } catch (Error e) {
                if (transaction) repositories.database.rollback ();
                failure = e;
            }
            // Publish only committed hints, on the requesting main context.
            if (!read_only) work.availability = (owned) repositories.downloads.availability;
            if (measure_work) report_work (work, started_at, cpu_start, read_only ? "reader" : "writer");
            if (failure == null) work.task.return_boolean (true);
            else work.task.return_error ((owned) failure);
        }

        public static async Library open (string? path = null, Cancellable? cancellable = null) throws Error {
            if (cancellable != null) cancellable.set_error_if_cancelled ();
            bool private_directory = path == null;
            string location = path ?? Path.build_filename (Environment.get_user_data_dir (), "anthology", "library.sqlite3");
            if (!Path.is_absolute (location) || location.contains ("://"))
                throw new StorageError.INVALID ("Library requires an absolute local database path");
            var library = new Library (location, private_directory);
            try { yield library.run ((repositories) => {}, cancellable); }
            catch (Error e) { yield library.close (); throw e; }
            library.maintenance_timer = Timeout.add_seconds (900, () => {
                if (!library.maintaining && !library.closing) library.maintain.begin ();
                return Source.CONTINUE;
            });
            return library;
        }

        private async void maintain () {
            maintaining = true;
            try { yield run ((r) => { r.state.prune_cache (); r.mcp.prune_receipts (); }); }
            catch (Error ignored) {} // A later maintenance pass can retry.
            finally { maintaining = false; }
        }

        private static int64 thread_cpu_us () {
            Posix.timespec time;
            if (Posix.clock_gettime (Posix.CLOCK_THREAD_CPUTIME_ID, out time) != 0) return -1;
            return (int64) time.tv_sec * 1000000 + time.tv_nsec / 1000;
        }

        private static void report_work (Work work, int64 started_at, int64 cpu_start, string worker_name) {
            int64 cpu_end = thread_cpu_us ();
            stderr.printf ("anthology-sqlite %s %s queue_us=%" + int64.FORMAT + " execution_us=%" + int64.FORMAT +
                " cpu_us=%" + int64.FORMAT + "\n", worker_name, work.category, started_at - work.queued_at,
                get_monotonic_time () - started_at, cpu_end < 0 || cpu_start < 0 ? -1 : cpu_end - cpu_start);
        }

        public async void run (owned LibraryOperation operation, Cancellable? cancellable = null) throws Error {
            yield run_timed ((owned) operation, cancellable, "other");
        }

        // Categories are fixed call-site labels. Timing output contains no query or record data.
        public async void run_timed (owned LibraryOperation operation, Cancellable? cancellable, string category) throws Error {
            if (closing) throw new StorageError.CLOSED ("Library is closed");
            var task = new Task (this, cancellable, (source, result) => { run_timed.callback (); });
            // Cancellation must not report failure after a transaction has already committed.
            task.set_check_cancellable (false);
            var work = new Work (task, (owned) operation, false, category);
            pending.push (work);
            yield;
            task.propagate_boolean ();
            if (!closing && work.availability != null) availability_changed (work.availability);
        }

        // Use only for snapshot reads that can proceed during an unrelated writer
        // transaction. Reads requested after an awaited write see that commit.
        public async void run_read (owned LibraryOperation operation, Cancellable? cancellable = null,
                                    string category = "other") throws Error {
            if (closing) throw new StorageError.CLOSED ("Library is closed");
            if (reader == null) {
                reader = new Thread<void*>.try ("anthology-library-read", () => {
                    Repositories? repositories = null;
                    Error? open_error = null;
                    try { repositories = new Repositories (path, true); }
                    catch (Error e) { open_error = e; }
                    while (true) {
                        var work = reads.pop ();
                        if (work.close) {
                            repositories = null;
                            work.task.return_boolean (true);
                            break;
                        }
                        if (open_error != null) work.task.return_error (open_error.copy ());
                        else execute (work, repositories, true);
                    }
                    return null;
                });
            }
            var task = new Task (this, cancellable, (source, result) => { run_read.callback (); });
            task.set_check_cancellable (false);
            reads.push (new Work (task, (owned) operation, false, category));
            yield;
            task.propagate_boolean ();
        }

        // Browsing cache fills can update local catalog rows without creating
        // journal identities. A later shareable reference publishes them.
        public async void run_browsing (owned LibraryOperation operation, Cancellable? cancellable = null) throws Error {
            yield run ((r) => {
                r.database.exec ("INSERT INTO temp.browsing_catalog_context VALUES (1)");
                // A failure rolls back the context row with the rest of the
                // transaction before the worker accepts another operation.
                operation (r);
                r.database.exec ("DELETE FROM temp.browsing_catalog_context");
            }, cancellable);
        }

        // Drain accepted work; shutdown is deliberately not cancellable.
        public async void close () throws Error {
            if (closing) throw new StorageError.CLOSED ("Library is already closing or closed");
            closing = true;
            if (maintenance_timer != 0) { Source.remove (maintenance_timer); maintenance_timer = 0; }
            var task = new Task (this, null, (source, result) => { close.callback (); });
            pending.push (new Work (task, null, true));
            yield;
            task.propagate_boolean ();
            worker.join ();
            if (reader != null) {
                var read_task = new Task (this, null, (source, result) => { close.callback (); });
                reads.push (new Work (read_task, null, true));
                yield;
                read_task.propagate_boolean ();
                reader.join ();
            }
        }
    }
}
