namespace Anthology {
    public class DownloadRunner : Object {
        public signal void progress (Json.Object event);
        private string[] command;
        private bool managed_extractor;
        public DownloadRunner (string[]? command = null) {
            this.command = command ?? Config.music_command ();
            managed_extractor = command == null;
        }
        public virtual async string run (Storage.Job job, string identity, string directory, Cancellable cancel) throws Error {
            var helper = new HelperClient ();
            helper.progress.connect ((event) => { progress (event); });
            var options = new Json.Object ();
            options.set_string_member ("directory", directory);
            options.set_int_member ("height", job.variant == "audio" ? 1080 : job.quality);
            options = yield NetworkProxy.helper_options (options, "https://www.youtube.com/", cancel);
            if (managed_extractor) yield ExtractorUpdates.add_asset_proxy (options, cancel);
            try {
                var result = yield helper.call (command, job.variant == "audio" ? "download_music" : "download_video",
                    identity, 86400000, cancel, options);
                return result.get_string_member ("path");
            } finally {
                if (managed_extractor && !cancel.is_cancelled ()) ExtractorUpdates.check ();
            }
        }
    }

    public class DownloadRow : Object {
        public Storage.Job job;
        public string title;
        public bool individual;
        internal string? file_path;
        internal MediaItem? artwork_item;
        internal DownloadArtwork? artwork;

        public DownloadRow (Storage.DownloadListEntry entry) {
            job = entry.job;
            update (entry);
        }

        internal void update (Storage.DownloadListEntry entry) {
            title = entry.title; individual = entry.individual;
            if (entry.job.revision < job.revision) return;
            job = entry.job;
            file_path = entry.file_path;
            var source = entry.artwork;
            if (source == null) { artwork_item = null; artwork = null; return; }
            artwork_item = new MediaItem (source.service_id, source.variant == "audio" ? "song" : "video", title);
            artwork_item.artwork_uri = source.artwork_uri;
            artwork = new DownloadArtwork (source.id, source.path, source.fingerprint, source.variant);
        }
    }

    // One owned helper at a time. Filesystem work runs independently of the
    // database worker; only short catalog transactions hold SQLite.
    public class DownloadManager : Object {
        public signal void changed ();
        public signal void progress_changed (string id, Storage.Job snapshot);
        public signal void job_failed (string failure);
        public signal void message (string text);
        public signal void operation_progress (string operation, int completed, int total);
        public Storage.Library library { get; private set; }
        public DownloadRow[] rows { get; private set; default = {}; }
        public bool has_more { get; private set; }
        public bool loading_more { get; private set; }
        private const int PAGE_SIZE = 50;
        private const int RETRY_LIMIT = 2;
        private int row_limit = PAGE_SIZE;
        private HashTable<string, DownloadRow> rows_by_id = new HashTable<string, DownloadRow> (str_hash, str_equal);
        public bool working { get; private set; }
        private DownloadRunner runner;
        private Cancellable? active_cancel;
        private string? active_id;
        private bool closing;
        private bool started;
        private bool again;
        private bool dirty = true;
        private bool recovering;
        private bool relocating;
        private bool verifying;
        private Cancellable lifetime = new Cancellable ();
        private Cancellable bulk_cancel = new Cancellable ();
        private string music_directory = "";
        private string video_directory = "";
        private int operations;
        private uint timer;
        private Json.Object? pending_progress;
        private string pending_progress_id;
        private bool writing_progress;
        private bool tracking_artwork;
        private uint64 artwork_refresh;
        public string directory { get; private set; default = ""; }
        public int height { get; private set; default = 1080; }

        public DownloadManager (Storage.Library library, DownloadRunner? runner = null) {
            this.library = library; this.runner = runner ?? new DownloadRunner ();
            this.runner.progress.connect ((event) => {
                if (active_id == null || closing) return;
                pending_progress = event; pending_progress_id = active_id;
                if (!writing_progress) save_progress.begin ();
            });
        }

        private async void save_progress () {
            writing_progress = true;
            operations++;
            while (pending_progress != null && !closing) {
                string id = pending_progress_id;
                var event = pending_progress; pending_progress = null;
                try {
                    int64 bytes = event.get_int_member ("downloaded_bytes");
                    int64 total = event.get_int_member ("total_bytes");
                    Storage.Job? snapshot = null;
                    yield library.run_timed ((r) => {
                        snapshot = r.downloads.progress_running (id, bytes, int64.max (bytes, total));
                    }, null, "downloads");
                    var record = rows_by_id[id];
                    // A final-state reload can overtake this continuation.
                    if (snapshot != null) {
                        if (record != null && record.job.state == "running" && snapshot.revision >= record.job.revision)
                            record.job = snapshot;
                        progress_changed (id, snapshot);
                    }
                } catch (Error e) { PlaybackCoordinator.diagnostic (e); }
            }
            pending_progress = null; writing_progress = false; operations--;
        }

        public async void start () throws Error {
            if (started || closing) return;
            started = true; recovering = true;
            yield library.run ((r) => {
                directory = Path.build_filename (Environment.get_user_data_dir (), "anthology", "downloads");
                music_directory = r.state.setting ("download_music_directory");
                video_directory = r.state.setting ("download_video_directory");
                height = int.parse (r.state.setting ("download_height"));
            });
            timer = Timeout.add_seconds (30, () => { refresh (); return Source.CONTINUE; });
            refresh ();
        }

        internal async void track_artwork () {
            tracking_artwork = true;
            yield refresh_artwork ();
        }

        private async void refresh_artwork () {
            if (!tracking_artwork || closing) return;
            uint64 serial = ++artwork_refresh;
            Storage.DownloadArtworkEntry[] entries = {};
            try {
                yield library.run_read ((r) => { entries = r.downloads.artwork_entries (); }, lifetime, "downloads-list");
                if (!closing && serial == artwork_refresh) yield ArtworkCache.retain_download_artwork (entries);
            } catch (Error ignored) {}
        }

        public void refresh () {
            if (!started || closing || relocating) return;
            dirty = true;
            if (working) { again = true; check_active.begin (); return; }
            work.begin ();
        }

        private async void check_active () {
            if (active_id == null) return;
            string id = active_id;
            operations++;
            try {
                bool wanted = true;
                yield library.run_timed ((r) => {
                    r.downloads.reconcile (r.playlists, r.catalog);
                    wanted = r.downloads.wanted (id);
                }, lifetime, "downloads");
                if (!wanted && active_id == id && active_cancel != null) active_cancel.cancel ();
            } catch (Error e) { PlaybackCoordinator.diagnostic (e); }
            finally { operations--; }
        }

        public void cancel_operations () { bulk_cancel.cancel (); }

        public async void verify_files (Cancellable? token = null) throws Error {
            if (closing || verifying || relocating) throw new IOError.BUSY ("Downloads are busy");
            if (token != null) token.set_error_if_cancelled ();
            verifying = true; bulk_cancel = new Cancellable (); operations++;
            ulong handler = token == null ? 0 : token.cancelled.connect (() => { bulk_cancel.cancel (); });
            try {
                Storage.StoredFile[] files = {};
                yield library.run ((r) => { files = r.downloads.files (); }, bulk_cancel);
                bool changed_files = false;
                operation_progress ("verify", 0, files.length);
                for (int i = 0; i < files.length; i++) {
                    if (!(yield verify_snapshot (library, files[i], bulk_cancel))) changed_files = true;
                    operation_progress ("verify", i + 1, files.length);
                }
                yield load_rows ();
                message (changed_files ? _("Some files were moved or changed. Retry their downloads to save new copies; existing files are kept.") : _("Downloaded files are unchanged"));
            } finally {
                if (handler != 0) token.disconnect (handler);
                verifying = false; operations--;
            }
        }

        private static async bool verify_snapshot (Storage.Library library, Storage.StoredFile file, Cancellable? token = null, bool playback = false) throws Error {
            bool intact = false;
            try { intact = file.fingerprint != null && (playback ?
                yield Storage.FileSafety.verify_playback_async (file.path, file.fingerprint, token) :
                (yield Storage.FileSafety.fingerprint_async (file.path, token)) == file.fingerprint); }
            catch (IOError.CANCELLED e) { throw e; }
            catch (Error e) {
                // Inaccessible/busy storage is not evidence of a changed file.
                // Keep ownership and the cleanup opportunity for a later pass.
                if (!(e is IOError.NOT_FOUND || e is IOError.INVALID_ARGUMENT ||
                        e is IOError.NOT_DIRECTORY || e is IOError.TOO_MANY_LINKS)) throw e;
            }
            bool current = false;
            yield library.run ((r) => {
                current = r.downloads.current_file (file);
                if (current && !intact) r.downloads.forget_current (file);
            }, token);
            return current && intact;
        }

        public static async Storage.StoredFile? local_download (Storage.Library library, string service_id, string variant,
                                                                 int max_height = 0, Cancellable? token = null,
                                                                 HashTable<string, bool>? rejected_fingerprints = null) throws Error {
            // A changed or missing candidate is forgotten only when its catalog snapshot still
            // matches. Concurrent relocation cannot invalidate a newly committed path.
            int? below_quality = null;
            for (int attempts = 0; attempts < 32; attempts++) {
                Storage.StoredFile? candidate = null;
                yield library.run ((r) => {
                    var media = r.catalog.find_media (service_id);
                    if (media != null) candidate = r.downloads.suitable_file (media.id, variant, max_height, below_quality);
                }, token);
                if (candidate == null) return null;
                if (candidate.fingerprint != null && rejected_fingerprints != null &&
                    rejected_fingerprints.contains (candidate.fingerprint)) {
                    below_quality = candidate.quality;
                    continue;
                }
                try {
                    if (yield verify_snapshot (library, candidate, token, true)) return candidate;
                } catch (IOError.CANCELLED e) { throw e; }
                catch (IOError e) {
                    // Leave inaccessible files registered and try the next
                    // quality before falling back to the audio cache or network.
                    below_quality = candidate.quality;
                }
            }
            return null;
        }

        internal static async Storage.StoredFile selected_download (Storage.Library library, string job_id,
                                                                     string service_id, string variant,
                                                                     Cancellable token) throws Error {
            Storage.StoredFile? candidate = null;
            yield library.run_read ((r) => {
                var job = r.downloads.job (job_id);
                var media = r.catalog.find_media (service_id);
                if (media != null && job.media_id == media.id && job.variant == variant &&
                    job.state == "completed" && job.file_id != null)
                    candidate = r.downloads.file (job.file_id);
            }, token, "playback");
            if (candidate == null || !(yield verify_snapshot (library, candidate, token, true)))
                throw new IOError.NOT_FOUND ("Completed download is unavailable");
            return candidate;
        }

        public async void preferences (int max_height) throws Error {
            operations++;
            try {
                yield library.run ((r) => {
                    r.state.set_setting ("download_height", max_height.to_string ());
                });
                height = max_height; changed ();
            } finally { operations--; }
        }

        public string destination_for (string variant) {
            return variant == "audio" ? music_directory : video_directory;
        }

        public async void change_destination (string variant, string folder, Cancellable? token = null) throws Error {
            if (closing || relocating || verifying) throw new IOError.BUSY ("Downloads are busy");
            if (!(variant in new string[] {"audio", "video"}) || !Path.is_absolute (folder) || folder.contains ("://"))
                throw new IOError.INVALID_ARGUMENT ("Choose a local folder");
            if (token != null) token.set_error_if_cancelled ();
            string destination = Filename.canonicalize (folder);
            string previous = destination_for (variant);
            if (destination == previous) return;
            relocating = true; operations++; bulk_cancel = new Cancellable ();
            ulong handler = token == null ? 0 : token.cancelled.connect (() => { bulk_cancel.cancel (); });
            string? interrupted = active_id;
            if (active_cancel != null) active_cancel.cancel ();
            try {
                while (working) {
                    bulk_cancel.set_error_if_cancelled ();
                    Timeout.add (10, () => { change_destination.callback (); return Source.REMOVE; }); yield;
                }
                deletion_attempts.remove_all ();
                Storage.StoredFile[] files = {};
                yield Storage.FileSafety.run (() => { Storage.FileSafety.directory_identity (destination); }, bulk_cancel);
                yield library.run_read ((r) => { files = r.downloads.relocation_files (variant, previous); }, bulk_cancel);
                operation_progress ("move", 0, files.length);
                for (int i = 0; i < files.length; i++) {
                    bulk_cancel.set_error_if_cancelled ();
                    var file = files[i];
                    if (Path.get_dirname (file.path) != destination) {
                        if (yield verify_snapshot (library, file, bulk_cancel)) {
                            // Published names already contain a unique job ID. Keep the
                            // basename stable across moves and never overwrite a collision.
                            string name = Path.get_basename (file.path);
                            string target = Path.build_filename (destination, name);
                            string fingerprint;
                            try { fingerprint = yield Storage.FileSafety.copy_async (file.path, target, file.fingerprint, bulk_cancel); }
                            catch (IOError.EXISTS e) {
                                int dot = name.last_index_of_char ('.');
                                string suffix = dot >= 0 && name.length - dot <= 16 ? name.substring (dot) : "";
                                target = Path.build_filename (destination, Uuid.string_random () + suffix);
                                fingerprint = yield Storage.FileSafety.copy_async (file.path, target, file.fingerprint, bulk_cancel);
                            }
                            bool relocated = false;
                            // A completed copy is committed even if cancellation arrives
                            // now; otherwise it would be an untracked, safe extra copy.
                            yield library.run ((r) => {
                                if (r.downloads.current_file (file)) {
                                    r.downloads.relocate_file (file.id, target, fingerprint);
                                    r.downloads.queue_deletion (file.path, file.fingerprint);
                                    relocated = true;
                                } else r.downloads.queue_deletion (target, fingerprint);
                            });
                            if (!relocated) preserved = true;
                            yield delete_pending_files (bulk_cancel);
                        } else preserved = true;
                    }
                    operation_progress ("move", i + 1, files.length);
                }
                bulk_cancel.set_error_if_cancelled ();
                yield library.run ((r) => {
                    r.downloads.relocate_destination (variant, previous, destination);
                    r.state.set_setting (variant == "audio" ? "download_music_directory" : "download_video_directory", destination);
                }, bulk_cancel);
                if (variant == "audio") music_directory = destination; else video_directory = destination;
            } finally {
                if (handler != 0) token.disconnect (handler);
                if (interrupted != null) {
                    try { yield library.run ((r) => {
                        if (r.downloads.job (interrupted).state == "cancelled" && r.downloads.wanted (interrupted))
                            r.downloads.transition (interrupted, "pending");
                    }); } catch (Error ignored) {}
                }
                relocating = false; operations--; refresh ();
            }
        }

        public async void add (MediaItem item, string mode, string variant, int quality, string destination, Cancellable? token = null) throws Error {
            if (relocating) throw new IOError.BUSY ("Download folders are changing");
            if (closing || !item.playable || item.live) throw new IOError.INVALID_ARGUMENT ("Choose a finished media item");
            operations++;
            try {
                // Validate before attaching a new owner; changed files remain untouched.
                yield local_download (library, item.id, variant, variant == "audio" ? 0 : quality, token ?? lifetime);
                yield library.run ((r) => {
                    var media = LibraryService.save_item (r, item, mode);
                    r.downloads.request (media.id, variant, quality, destination == directory ? destination_for (variant) : destination, null, true);
                }, token);
                refresh ();
            } finally { operations--; }
        }

        public async void playlist (string id, string variant, int quality, string destination, Cancellable? token = null) throws Error {
            if (relocating) throw new IOError.BUSY ("Download folders are changing");
            operations++;
            try {
                var plan = new Storage.DownloadPlan (id, variant, quality, destination == directory ? destination_for (variant) : destination);
                var cancel = token ?? lifetime;
                Storage.StoredFile[] files = {};
                yield library.run_read ((r) => { files = r.downloads.plan_files (plan); }, cancel, "downloads-list");
                foreach (var file in files) {
                    lifetime.set_error_if_cancelled ();
                    yield verify_snapshot (library, file, cancel, true);
                }
                if (relocating || closing) throw new IOError.BUSY ("Downloads are busy");
                if (destination == directory) plan.destination = destination_for (variant);
                yield library.run ((r) => { r.downloads.save_plan (plan); }, cancel);
                refresh ();
            } finally { operations--; }
        }

        public async void remove_playlist_downloads (string id, Cancellable? token = null) throws Error {
            operations++;
            try { yield library.run ((r) => { r.downloads.release_playlist_downloads (id); }, token); refresh (); }
            finally { operations--; }
        }

        public async void delete_playlist (string id, bool keep_downloads = true, Cancellable? token = null) throws Error {
            if (closing) throw new IOError.CLOSED ("Downloads are closing");
            operations++;
            try {
                yield library.run ((r) => {
                    if (keep_downloads) r.downloads.retain_playlist_downloads (id);
                    r.downloads.release_playlist_downloads (id);
                    r.playlists.delete_playlist (id);
                }, token ?? lifetime);
                refresh ();
            } finally { operations--; }
        }

        public async void retry (string id, Cancellable? token = null) throws Error {
            operations++;
            try {
                Storage.Job? current = null;
                yield library.run ((r) => {
                    var job = r.downloads.job (id);
                    if (job.state in new string[] {"cancelled", "failed", "interrupted"}) {
                        if (!r.downloads.wanted (id)) throw new IOError.INVALID_ARGUMENT ("Download has no remaining owners");
                        r.downloads.transition (id, "pending"); current = r.downloads.job (id);
                    }
                }, token ?? lifetime);
                if (current != null) yield recover_published (current, lifetime);
                refresh ();
            } finally { operations--; }
        }

        public async void cancel_job (string id, Cancellable? token = null) throws Error {
            operations++;
            try {
                if (active_id == id && active_cancel != null) active_cancel.cancel ();
                yield library.run ((r) => { if (r.downloads.job (id).state == "pending") r.downloads.transition (id, "cancelled"); }, token);
                refresh ();
            } finally { operations--; }
        }

        public async void release (string id, Cancellable? token = null) throws Error {
            operations++;
            try { yield library.run ((r) => { r.downloads.release_individual (id); }, token); refresh (); }
            finally { operations--; }
        }

        private async void collect_files () throws Error {
            Storage.StoredFile[] files = {};
            yield library.run ((r) => { files = r.downloads.unowned_files (); }, lifetime);
            foreach (var file in files) {
                lifetime.set_error_if_cancelled ();
                if (!file.anthology_owned || file.fingerprint == null) continue;
                yield library.run ((r) => { r.downloads.retire_file (file); }, lifetime);
            }
            yield delete_pending_files (lifetime);
        }

        private async void delete_pending_files (Cancellable token) throws Error {
            Storage.PendingDeletion[] deletions = {};
            yield library.run ((r) => { deletions = r.downloads.pending_deletions (); }, token);
            foreach (var deletion in deletions) {
                token.set_error_if_cancelled ();
                if (deletion_attempts.contains (deletion.id)) continue;
                deletion_attempts[deletion.id] = true;
                try {
                    if (!(yield Storage.FileSafety.remove_pending_async (deletion, token))) preserved = true;
                    // A completed unlink/safety refusal must be acknowledged even if
                    // shutdown arrives now. Failure to commit leaves an idempotent retry.
                    yield library.run ((r) => { r.downloads.complete_deletion (deletion.id); });
                } catch (IOError.CANCELLED e) { throw e; }
                catch (Error ignored) { cleanup_failed = true; }
            }
        }

        private bool preserved;
        private bool cleanup_failed;
        private HashTable<string, bool> deletion_attempts = new HashTable<string, bool> (str_hash, str_equal);
        private uint row_load;

        public DownloadRow? row (string id) { return rows_by_id[id]; }

        public async void load_more () throws Error {
            if (closing || loading_more || !has_more) return;
            loading_more = true; operations++;
            int previous_limit = row_limit;
            row_limit += PAGE_SIZE;
            try { yield load_rows (true); }
            catch (Error e) { row_limit = previous_limit; throw e; }
            finally { loading_more = false; operations--; changed (); }
        }

        private async void load_rows (bool append = false) throws Error {
            uint request = ++row_load;
            DownloadRow[] prefix = append ? rows : new DownloadRow[0];
            Storage.Job? after = prefix.length == 0 ? null : prefix[prefix.length - 1].job;
            int limit = row_limit - prefix.length;
            Storage.DownloadListEntry[] page = {};
            yield library.run_read ((r) => { page = r.downloads.page (limit + 1, after); }, lifetime, "downloads-list");
            if (request != row_load || closing) return;
            int count = int.min (page.length, limit);
            DownloadRow[] found = new DownloadRow[prefix.length + count];
            var by_id = new HashTable<string, DownloadRow> (str_hash, str_equal);
            for (int i = 0; i < prefix.length; i++) {
                found[i] = prefix[i];
                by_id[prefix[i].job.id] = prefix[i];
            }
            for (int i = 0; i < count; i++) {
                var entry = page[i];
                var record = rows_by_id[entry.job.id];
                if (record == null) record = new DownloadRow (entry);
                else record.update (entry);
                found[prefix.length + i] = record;
                by_id[record.job.id] = record;
            }
            has_more = page.length > limit;
            rows_by_id = by_id;
            rows = found;
            changed ();
            if (!append) yield refresh_artwork ();
        }

        private async void recover_published (Storage.Job job, Cancellable? token) throws Error {
            if (job.final_path == null || job.fingerprint == null) return;
            bool intact = false;
            int64 bytes = 0;
            try {
                intact = (yield Storage.FileSafety.fingerprint_async (job.final_path, token)) == job.fingerprint;
                if (intact) {
                    var info = yield Storage.FileSafety.local_file (job.final_path).query_info_async (FileAttribute.STANDARD_SIZE,
                        FileQueryInfoFlags.NOFOLLOW_SYMLINKS, Priority.DEFAULT, token);
                    bytes = info.get_size ();
                }
            } catch (IOError.CANCELLED e) { throw e; }
            catch (Error ignored) {}
            if (!intact) return;
            yield library.run ((r) => {
                var current = r.downloads.job (job.id);
                if (current.final_path != job.final_path || current.fingerprint != job.fingerprint ||
                    !(current.state in new string[] {"interrupted", "failed", "cancelled", "pending"})) return;
                if (current.state != "pending") r.downloads.transition (job.id, "pending");
                r.downloads.transition (job.id, "running");
                finish (r, r.downloads.job (job.id), bytes);
            }, token);
        }

        private async void recover () throws Error {
            // Retire unowned files durably before verification can forget invalid
            // catalog hints. Filesystem failures must retain their cleanup intent.
            yield collect_files ();
            Storage.Job[] jobs = {};
            Storage.StoredFile[] files = {};
            yield library.run_read ((r) => { jobs = r.downloads.recovery_jobs (); files = r.downloads.files (); }, lifetime, "downloads-recovery");
            operation_progress ("recover", 0, files.length + jobs.length);
            int completed = 0;
            foreach (var file in files) {
                try { yield verify_snapshot (library, file, lifetime); }
                catch (IOError.CANCELLED e) { throw e; }
                catch (Error ignored) { cleanup_failed = true; }
                operation_progress ("recover", ++completed, files.length + jobs.length);
            }
            foreach (var job in jobs) {
                lifetime.set_error_if_cancelled ();
                try { yield clear_owned_staging (job, job.staging_identity, lifetime); }
                catch (IOError.CANCELLED e) { throw e; }
                catch (Error e) {
                    preserved = true;
                    if (job.state == "interrupted") {
                        string failure = failure_code (e);
                        yield library.run_timed ((r) => { r.downloads.transition (job.id, "failed", failure); }, lifetime, "downloads");
                    }
                    continue;
                }
                if (job.state != "completed") {
                    yield recover_published (job, lifetime);
                    yield library.run ((r) => {
                        if (r.downloads.job (job.id).state == "interrupted") r.downloads.transition (job.id, "pending");
                    }, lifetime);
                }
                operation_progress ("recover", ++completed, files.length + jobs.length);
            }
        }

        private async void work () {
            working = true;
            deletion_attempts.remove_all ();
            try {
                if (recovering) { yield load_rows (); yield recover (); recovering = false; }
                do {
                    again = false;
                    Storage.Job? next = null;
                    bool reconcile_now = dirty; dirty = false;
                    yield library.run_timed ((r) => { if (reconcile_now) r.downloads.reconcile (r.playlists, r.catalog); }, lifetime, "downloads-reconcile");
                    yield collect_files ();
                    yield library.run_timed ((r) => { next = r.downloads.next_pending (); }, lifetime, "downloads");
                    if (preserved) { preserved = false; message (_("A downloaded file was moved or changed; it was kept")); }
                    if (cleanup_failed) { cleanup_failed = false; message (_("Could not update downloads. Check the folder and try again.")); }
                    yield load_rows ();
                    if (next != null && !closing && !relocating) { yield run_job (next); again = true; }
                } while (again && !closing && !relocating);
            } catch (Error e) {
                if (!(e is IOError.CANCELLED) && !closing) {
                    PlaybackCoordinator.diagnostic (e);
                    message (_("Could not update downloads. Check the folder and try again."));
                }
            } finally { working = false; changed (); }
        }

        private string staging_path (Storage.Job job) { return Path.build_filename (job.destination, ".anthology-" + job.id); }

        private async void clear_staging (Storage.Job job, Cancellable? token = null) throws Error {
            string? identity = null;
            yield library.run_read ((r) => { identity = r.downloads.job (job.id).staging_identity; }, token, "downloads");
            yield clear_owned_staging (job, identity, token);
        }

        private async void clear_owned_staging (Storage.Job job, string? identity, Cancellable? token) throws Error {
            try { yield Storage.FileSafety.clear_staging_async (staging_path (job), identity, token); }
            catch (IOError.NOT_FOUND e) {}
            if (identity != null)
                yield library.run_timed ((r) => { r.downloads.clear_staging_identity (job.id, identity); }, token, "downloads");
        }

        private static string failure_code (Error error) {
            if (error is HelperError.NETWORK || error is HelperError.TIMEOUT) return "network";
            if (error is HelperError.PERMISSION || error is IOError.PERMISSION_DENIED || error is IOError.READ_ONLY)
                return "permission";
            if (error is HelperError.STORAGE || error is IOError.NO_SPACE || error is IOError.NOT_FOUND ||
                error is IOError.NOT_DIRECTORY || error is IOError.BUSY || error is IOError.INVALID_DATA)
                return "storage";
            if (error is HelperError.MISSING_DEPENDENCY) return "dependency";
            return "provider";
        }

        private async void retry_delay (int attempt, Cancellable cancel) throws Error {
            var timer = new TimeoutSource ((uint) (250 * attempt));
            var cancelled = new CancellableSource (cancel);
            timer.set_callback (() => { retry_delay.callback (); return Source.REMOVE; });
            cancelled.set_callback (() => { retry_delay.callback (); return Source.REMOVE; });
            var context = MainContext.ref_thread_default ();
            timer.attach (context);
            cancelled.attach (context);
            yield;
            timer.destroy ();
            cancelled.destroy ();
            cancel.set_error_if_cancelled ();
        }

        private async string run_attempts (Storage.Job job, string service_id, Cancellable cancel) throws Error {
            string path = staging_path (job);
            for (int attempt = 0; ; attempt++) {
                yield clear_staging (job, cancel);
                string staging_identity = "";
                // Persist the identity before honoring cancellation. Cleanup must
                // have a durable record of any directory we created.
                yield Storage.FileSafety.run (() => {
                    if (DirUtils.create (path, 0700) != 0)
                        throw IOError.from_errno (Posix.errno);
                    staging_identity = Storage.FileSafety.directory_identity (path);
                }, cancel);
                yield library.run_timed ((r) => { r.downloads.set_staging_identity (job.id, staging_identity); }, null, "downloads");
                cancel.set_error_if_cancelled ();
                try { return yield runner.run (job, service_id, path, cancel); }
                catch (Error error) {
                    if (attempt == RETRY_LIMIT || !(error is HelperError.NETWORK || error is HelperError.TIMEOUT)) throw error;
                    yield retry_delay (attempt + 1, cancel);
                }
            }
        }

        public static string filename (string title, string service_id, string variant, int quality, string job_id, string extension) {
            var name = new StringBuilder ();
            // A conservative portable basename, bounded in bytes; IDs prevent title collisions.
            int index = 0;
            unichar c = 0;
            while (name.len < 90 && title.get_next_char (ref index, out c)) {
                name.append_unichar (c.isalnum () || c == '-' || c == '_' || c == ' ' ? c : '_');
            }
            return "%s [%s] %s-%d %s.%s".printf (name.len > 0 ? name.str : "Media", service_id, variant, quality, job_id, extension);
        }

        private Storage.StoredFile finish (Storage.Repositories r, Storage.Job job, int64 bytes) throws Error {
            if (job.final_path == null || job.fingerprint == null) throw new IOError.INVALID_DATA ("Missing publication record");
            var file = r.downloads.register_file (job.media_id, job.variant, job.quality, job.final_path, bytes, true);
            r.downloads.set_fingerprint (file.id, job.fingerprint);
            r.downloads.finish_job (job.id, file.id);
            r.downloads.attach_owners (job.id, file.id);
            return r.downloads.file (file.id);
        }

        private async void run_job (Storage.Job job) {
            active_id = job.id; active_cancel = new Cancellable ();
            bool published = false;
            try {
                Storage.Media? media = null;
                bool reused = false;
                bool started = false;
                Storage.StoredFile? candidate = null;
                yield library.run ((r) => { candidate = r.downloads.find_file (job.media_id, job.variant, job.quality); }, active_cancel);
                if (candidate != null && !(yield verify_snapshot (library, candidate, active_cancel))) candidate = null;
                yield library.run_timed ((r) => {
                    if (r.downloads.job (job.id).state != "pending" || !r.downloads.wanted (job.id)) return;
                    media = r.catalog.get_media (job.media_id);
                    r.downloads.transition (job.id, "running");
                    started = true;
                    if (candidate != null && r.downloads.current_file (candidate)) {
                        r.downloads.finish_job (job.id, candidate.id); r.downloads.attach_owners (job.id, candidate.id);
                        reused = true;
                    }
                }, active_cancel, "downloads");
                if (!started || reused) return;
                if (media.is_live) throw new IOError.INVALID_ARGUMENT ("Live downloads are unavailable");
                if (job.destination == destination_for (job.variant)) {
                    yield Storage.FileSafety.run (() => {
                        if (DirUtils.create_with_parents (job.destination, 0700) != 0)
                            throw IOError.from_errno (Posix.errno);
                    }, active_cancel);
                }
                var staging = Storage.FileSafety.local_file (staging_path (job));
                yield load_rows ();
                string source = yield run_attempts (job, media.service_id, active_cancel);
                active_cancel.set_error_if_cancelled ();
                var path = Storage.FileSafety.local_file (source);
                if (path.get_parent () == null || !path.get_parent ().equal (staging)) throw new HelperError.PROTOCOL ("Download escaped staging");
                string basename = path.get_basename ();
                int dot = basename.last_index_of_char ('.');
                string extension = dot < 0 ? "" : basename.substring (dot + 1);
                if (!(extension in new string[] {"mp4", "mkv", "webm", "m4a", "opus", "ogg", "mp3", "flac", "wav", "aac"}))
                    throw new HelperError.PROTOCOL ("Unsupported completed download");
                string target = Path.build_filename (job.destination, filename (media.title, media.service_id, job.variant, job.quality, job.id + "-" + Uuid.string_random ().substring (0, 8), extension));
                string fingerprint = yield Storage.FileSafety.fingerprint_async (source, active_cancel);
                var info = yield path.query_info_async (FileAttribute.STANDARD_SIZE, FileQueryInfoFlags.NOFOLLOW_SYMLINKS, Priority.DEFAULT, active_cancel);
                yield library.run ((r) => { r.downloads.plan_file (job.id, target, fingerprint); }, active_cancel);
                active_cancel.set_error_if_cancelled ();
                // The publication intent is durable before the atomic, exclusive rename.
                // If killed between publication and commit, recover() verifies this file.
                yield Storage.FileSafety.run (() => { Storage.FileSafety.publish (source, target); published = true; }, active_cancel);
                if ((yield Storage.FileSafety.fingerprint_async (target, active_cancel)) != fingerprint)
                    throw new IOError.INVALID_DATA ("Published file changed");
                Storage.StoredFile? saved = null;
                yield library.run ((r) => {
                    saved = finish (r, r.downloads.job (job.id), info.get_size ());
                });
                if (tracking_artwork && !closing && ArtworkCache.disk_limit_images > 0 && saved != null) {
                    var item = new MediaItem.from_media (media, job.variant == "audio" ? "music" : "video");
                    item.kind = job.variant == "audio" ? "song" : "video";
                    prefetch_artwork.begin (saved, item);
                }
            } catch (Error e) {
                bool cancelled = e is IOError.CANCELLED;
                string failure_state = (published || closing) ? "interrupted" : (cancelled ? "cancelled" : "failed");
                string? failure = null;
                if (!closing && !cancelled) {
                    failure = failure_code (e);
                    PlaybackCoordinator.diagnostic (e);
                }
                try {
                    yield library.run_timed ((r) => {
                        if (r.downloads.job (job.id).state == "running")
                            r.downloads.transition (job.id, failure_state, failure);
                    }, null, "downloads");
                    if (failure != null && !closing) job_failed (failure);
                } catch (Error ignored) {}
            } finally {
                try { yield clear_staging (job, lifetime); } catch (Error e) { if (!closing) PlaybackCoordinator.diagnostic (e); }
                active_id = null; active_cancel = null;
            }
        }

        private async void prefetch_artwork (Storage.StoredFile file, MediaItem item) {
            operations++;
            var source = new DownloadArtwork (file.id, file.path, file.fingerprint, file.variant);
            try { yield ArtworkCache.prefetch_download (source, item, lifetime); }
            catch (Error ignored) {}
            finally { operations--; }
        }

        public async void close () {
            closing = true; lifetime.cancel (); cancel_operations ();
            if (timer != 0) { Source.remove (timer); timer = 0; }
            if (active_cancel != null) active_cancel.cancel ();
            while (working || operations > 0) {
                Timeout.add (10, () => { close.callback (); return Source.REMOVE; });
                yield;
            }
        }
    }
}
