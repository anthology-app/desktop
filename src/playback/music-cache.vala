namespace Anthology {
    internal delegate void CacheOperation () throws Error;
    internal class CacheWork : Object {
        public CacheOperation operation;
        public CacheWork (owned CacheOperation operation) { this.operation = (owned) operation; }
    }

    internal class MusicBlockVerification : Object {
        public Posix.Stat info;
        public string hash;
        public MusicBlockVerification (Posix.Stat info, string hash) { this.info = info; this.hash = hash; }

        public bool matches (Posix.Stat other, string expected) {
            return hash == expected && info.st_dev == other.st_dev && info.st_ino == other.st_ino &&
                info.st_size == other.st_size && info.st_mode == other.st_mode &&
                info.st_uid == other.st_uid && info.st_gid == other.st_gid && info.st_nlink == other.st_nlink &&
                info.st_mtim.tv_sec == other.st_mtim.tv_sec && info.st_mtim.tv_nsec == other.st_mtim.tv_nsec &&
                info.st_ctim.tv_sec == other.st_ctim.tv_sec && info.st_ctim.tv_nsec == other.st_ctim.tv_nsec;
        }
    }

    // Only detached display metadata and verified audio blocks reach disk. Stream
    // URLs, request headers and validators stay in memory for one resolution.
    internal class MusicCacheEntry : Object {
        public string key;
        public MediaItem item;
        public string format;
        public int64 total = -1;
        public int64 used;
        public int64 touched;
        public Mutex transfer_lock;
        public Cond transfer_ready;
        public bool transferring;
        public uint64 transfer_generation;
        public int pins;
        public bool discard;
        public HashTable<string, string> blocks = new HashTable<string, string> (str_hash, str_equal);
        public HashTable<string, MusicBlockVerification> verified = new HashTable<string, MusicBlockVerification> (str_hash, str_equal);
        public MusicCacheEntry (string key, MediaItem item, string format) {
            this.key = key; this.item = item; this.format = format;
            touched = get_real_time ();
        }
    }

    internal class MusicSource : Object {
        public MusicCacheEntry entry;
        public string? url;
        public Json.Object? headers;
        public string? validator;
        public bool checked;
        public bool failed;
        public Soup.Session? session;
        public MusicSource (MusicCacheEntry entry, string? url = null, Json.Object? headers = null) {
            this.entry = entry; this.url = url; this.headers = headers;
        }
    }

    public class MusicCacheUsage : Object {
        public int64 bytes;
        public int songs;
    }

    public class MusicCache : Object {
        public const int BLOCK_BYTES = 256 * 1024;
        public const int64 MAX_SONG_BYTES = 512 * 1024 * 1024;
        private const int64 MAX_CACHE_BYTES = 20L * 1024 * 1024 * 1024;
        public signal void changed ();
        public int limit_songs { get; private set; default = 250; }
        public bool enabled { get; private set; default = true; }
        public bool available { get; private set; }
        private string root;
        private Mutex mutex;
        private Mutex source_mutex;
        private HashTable<string, MusicCacheEntry> entries = new HashTable<string, MusicCacheEntry> (str_hash, str_equal);
        private HashTable<string, MusicSource> resolutions = new HashTable<string, MusicSource> (str_hash, str_equal);
        private HashTable<string, MusicSource> sources = new HashTable<string, MusicSource> (str_hash, str_equal);
        private int lock_fd = -1;
        [CCode (cname = "flock", cheader_filename = "sys/file.h")]
        private static extern int file_lock (int fd, int operation);
        private bool notifying;
        private Storage.Library? artwork_library;
        private uint64 artwork_update;

        public MusicCache (string? root = null) {
            this.root = root ?? Path.build_filename (Environment.get_user_cache_dir (), "anthology", "music");
        }
        ~MusicCache () { if (lock_fd >= 0) Posix.close (lock_fd); }

        internal static async void run (owned CacheOperation operation, Cancellable? cancel = null) throws Error {
            var work = new CacheWork ((owned) operation);
            var task = new Task (work, cancel, (s, r) => { run.callback (); });
            task.run_in_thread ((t, source, d, c) => {
                try { ((CacheWork) source).operation (); t.return_boolean (true); }
                catch (Error e) { t.return_error (e); }
            });
            yield; task.propagate_boolean ();
        }

        private void notify_changed () {
            // Called under mutex from workers. Coalesce UI notifications.
            if (notifying) return;
            notifying = true;
            Idle.add (() => {
                mutex.lock (); notifying = false; mutex.unlock ();
                if (artwork_library != null) refresh_artwork.begin (artwork_library);
                changed ();
                return Source.REMOVE;
            });
        }

        internal async void track_artwork (Storage.Library library) {
            yield refresh_artwork (library, false);
            artwork_library = library;
        }

        private async void refresh_artwork (Storage.Library library, bool fetch_new = true) {
            uint64 serial = ++artwork_update;
            var songs = new HashTable<string, MusicCacheEntry> (str_hash, str_equal);
            MediaItem[] items = {};
            try {
                yield run (() => {
                    mutex.lock ();
                    foreach (var entry in entries.get_values ()) {
                        if (!has_all_blocks (entry)) continue;
                        var previous = songs[entry.item.id];
                        if (previous == null || entry.touched > previous.touched)
                            songs[entry.item.id] = entry;
                    }
                    foreach (var entry in songs.get_values ()) items += entry.item;
                    mutex.unlock ();
                });
            } catch (Error ignored) { return; }
            // Cached Songs can fill in missing covers from its library entry.
            // Protect the same URI the row will load, along with its fallback.
            if (serial == artwork_update) {
                bool needs_library = false;
                foreach (var item in items) if (!MediaItem.valid_artwork_uri (item.artwork_uri)) {
                    needs_library = true;
                    break;
                }
                if (needs_library) {
                    try {
                        yield library.run ((r) => {
                            for (int i = 0; i < items.length; i++)
                                if (!MediaItem.valid_artwork_uri (items[i].artwork_uri))
                                    items[i] = LibraryService.restore_cached_artists (r, items[i]);
                        });
                    } catch (Error ignored) {}
                }
            }
            if (serial == artwork_update)
                yield ArtworkCache.retain_song_covers (items, fetch_new);
        }

        private static void ensure_directory (string path) throws Error {
            if (FileUtils.test (path, FileTest.IS_SYMLINK) || DirUtils.create_with_parents (path, 0700) != 0)
                throw new IOError.PERMISSION_DENIED ("Cannot create private music cache");
            Storage.FileSafety.directory_identity (path);
            if (FileUtils.chmod (path, 0700) != 0) throw new IOError.PERMISSION_DENIED ("Cannot protect music cache");
        }
        private string folder (MusicCacheEntry e) { return Path.build_filename (root, e.key); }
        private string block_path (MusicCacheEntry e, int64 block) { return Path.build_filename (folder (e), block.to_string () + ".audio"); }
        private static bool regular (string path) {
            Posix.Stat stat;
            return Posix.lstat (path, out stat) == 0 && Posix.S_ISREG (stat.st_mode) && stat.st_uid == Posix.geteuid () && stat.st_nlink == 1 && stat.st_size <= 2 * 1024 * 1024;
        }
        private static string digest (uint8[] data) { return Checksum.compute_for_data (ChecksumType.SHA256, data); }

        public async void prepare (bool enabled = true, int limit_songs = 250) throws Error {
            yield run (() => {
                mutex.lock ();
                try {
                    this.enabled = enabled; this.limit_songs = limit_songs.clamp (0, 10000);
                    if (!available) {
                        ensure_directory (root);
                        lock_fd = Posix.open (Path.build_filename (root, ".lock"), Posix.O_CREAT | Posix.O_RDWR | Posix.O_NOFOLLOW | Posix.O_CLOEXEC, 0600);
                        if (lock_fd < 0 || file_lock (lock_fd, 2 | 4) != 0) throw new IOError.BUSY ("Music cache is in use");
                        available = true;
                        var dir = Dir.open (root);
                        string? name;
                        while ((name = dir.read_name ()) != null) {
                            if (!Regex.match_simple ("^[a-f0-9]{64}$", name)) continue;
                            string directory = Path.build_filename (root, name);
                            if (FileUtils.test (directory, FileTest.IS_SYMLINK)) continue;
                            try { load_entry (name); } catch (Error ignored) { remove_directory (directory); }
                        }
                    }
                    prune ();
                } catch (Error ignored) { available = false; if (lock_fd >= 0) { Posix.close (lock_fd); lock_fd = -1; } }
                mutex.unlock ();
            });
        }

        private void load_entry (string key) throws Error {
            string path = Path.build_filename (root, key, "entry.ini");
            if (!regular (path)) throw new IOError.INVALID_DATA ("Invalid cache index");
            var file = new KeyFile (); file.load_from_file (path, KeyFileFlags.NONE);
            string id = file.get_string ("song", "id");
            string format = file.get_string ("song", "format");
            if (!Regex.match_simple ("^[A-Za-z0-9_-]{11}$", id) || format.length > 128 ||
                key != Checksum.compute_for_string (ChecksumType.SHA256, id + ":" + format))
                throw new IOError.INVALID_DATA ("Invalid cache identity");
            var item = new MediaItem (id, "song", file.get_string ("song", "title"));
            item.byline = file.get_string ("song", "byline");
            if (file.has_group ("artists")) {
                MediaItem[] artists = {};
                foreach (string artist_id in file.get_keys ("artists")) {
                    if (artists.length >= 64) break;
                    if (!Regex.match_simple ("^[A-Za-z0-9_-]{1,256}$", artist_id)) continue;
                    string artist_name = file.get_string ("artists", artist_id);
                    if (artist_name != "" && artist_name.length <= 4096)
                        artists += new MediaItem (artist_id, "artist", artist_name);
                }
                item.creators = artists;
            }
            string art = file.get_string ("song", "artwork");
            if (MediaItem.valid_artwork_uri (art)) item.artwork_uri = art;
            double duration = file.get_double ("song", "duration");
            if (duration.is_finite () && duration > 0) item.duration = duration;
            var e = new MusicCacheEntry (key, item, format);
            e.total = file.get_int64 ("song", "total"); e.touched = file.get_int64 ("song", "touched");
            if (e.total <= 0 || e.total > MAX_SONG_BYTES || item.title.length > 4096 || item.byline.length > 4096)
                throw new IOError.INVALID_DATA ("Invalid cache metadata");
            foreach (string number in file.get_keys ("blocks")) {
                int64 block;
                if (!int64.try_parse (number, out block) || block < 0 || block.to_string () != number || block * BLOCK_BYTES >= e.total) continue;
                string hash = file.get_string ("blocks", number);
                if (!Regex.match_simple ("^[a-f0-9]{64}$", hash)) continue;
                e.blocks[number] = hash;
            }
            // Inspect the index and file sizes at startup; hash audio only when
            // consumed. Partial entries remain session-local so a new resolution
            // never mixes bytes from a potentially changed representation.
            if (!complete (e, true)) throw new IOError.PARTIAL_INPUT ("Incomplete cache entry");
            entries[key] = e;
        }

        private void save (MusicCacheEntry e) throws Error {
            ensure_directory (folder (e));
            var file = new KeyFile ();
            file.set_string ("song", "id", e.item.id); file.set_string ("song", "format", e.format);
            file.set_string ("song", "title", e.item.title); file.set_string ("song", "byline", e.item.byline);
            for (int i = 0; i < int.min (e.item.creators.length, 64); i++) {
                var artist = e.item.creators[i];
                if (Regex.match_simple ("^[A-Za-z0-9_-]{1,256}$", artist.id) && artist.title != "" && artist.title.length <= 4096)
                    file.set_string ("artists", artist.id, artist.title);
            }
            file.set_string ("song", "artwork", MediaItem.valid_artwork_uri (e.item.artwork_uri) ? e.item.artwork_uri : "");
            file.set_double ("song", "duration", e.item.duration ?? 0);
            file.set_int64 ("song", "total", e.total); file.set_int64 ("song", "touched", e.touched);
            e.blocks.foreach ((number, hash) => { file.set_string ("blocks", number, hash); });
            FileUtils.set_contents (Path.build_filename (folder (e), "entry.ini"), file.to_data ());
            FileUtils.chmod (Path.build_filename (folder (e), "entry.ini"), 0600);
        }

        private Bytes? read_block (MusicCacheEntry e, int64 block) {
            string number = block.to_string ();
            string? hash = e.blocks[number];
            if (hash == null) return null;
            int fd = -1;
            try {
                string path = block_path (e, block);
                Posix.Stat before = Posix.Stat ();
                Posix.Stat after = Posix.Stat ();
                fd = Posix.open (path, Posix.O_RDONLY | Posix.O_NONBLOCK | Posix.O_NOFOLLOW | Posix.O_CLOEXEC);
                if (fd < 0 || Posix.fstat (fd, out before) != 0 || !valid_block_info (e, block, before))
                    throw new IOError.INVALID_DATA ("Missing audio block");
                uint8[] data = new uint8[(int) before.st_size];
                int offset = 0;
                while (offset < data.length) {
                    ssize_t count = Posix.read (fd, (uint8*) data + offset, data.length - offset);
                    if (count < 0 && Posix.errno == Posix.EINTR) continue;
                    if (count <= 0) throw new IOError.PARTIAL_INPUT ("Incomplete audio block");
                    offset += (int) count;
                }
                var verified = e.verified[number];
                if (verified == null || !verified.matches (before, hash)) {
                    if (digest (data) != hash) throw new IOError.INVALID_DATA ("Changed audio block");
                    verified = new MusicBlockVerification (before, hash);
                }
                if (Posix.fstat (fd, out after) != 0 || !valid_block_info (e, block, after) || !verified.matches (after, hash))
                    throw new IOError.INVALID_DATA ("Changed audio block");
                e.verified[number] = verified;
                return new Bytes.take ((owned) data);
            } catch (Error ignored) { forget_block (e, block); return null; }
            finally { if (fd >= 0) Posix.close (fd); }
        }

        private bool block_info (MusicCacheEntry e, int64 block, out Posix.Stat info) {
            return Posix.lstat (block_path (e, block), out info) == 0 && valid_block_info (e, block, info);
        }

        private bool valid_block_info (MusicCacheEntry e, int64 block, Posix.Stat info) {
            return Posix.S_ISREG (info.st_mode) &&
                info.st_uid == Posix.geteuid () && info.st_nlink == 1 &&
                info.st_size == int64.min (BLOCK_BYTES, e.total - block * BLOCK_BYTES);
        }

        private void forget_block (MusicCacheEntry e, int64 block) {
            string number = block.to_string ();
            e.blocks.remove (number); e.verified.remove (number);
            FileUtils.unlink (block_path (e, block)); notify_changed ();
        }

        private static bool has_all_blocks (MusicCacheEntry e) {
            return !e.discard && e.total > 0 && e.blocks.size () == (e.total + BLOCK_BYTES - 1) / BLOCK_BYTES;
        }

        private bool complete (MusicCacheEntry e, bool inspect_files = false) {
            if (!has_all_blocks (e)) return false;
            e.used = 0;
            for (int64 block = 0; block * BLOCK_BYTES < e.total; block++) {
                string number = block.to_string ();
                if (!e.blocks.contains (number)) return false;
                if (inspect_files) {
                    Posix.Stat info;
                    if (!block_info (e, block, out info)) { forget_block (e, block); return false; }
                    // A previously verified block which changed must be checked
                    // again. Unread blocks are verified before returning bytes.
                    var verified = e.verified[number];
                    if (verified != null && !verified.matches (info, e.blocks[number]) && read_block (e, block) == null) return false;
                }
                e.used += int64.min (BLOCK_BYTES, e.total - block * BLOCK_BYTES);
            }
            return true;
        }

        private void remove_directory (string directory) {
            try {
                if (FileUtils.test (directory, FileTest.IS_SYMLINK)) return;
                var dir = Dir.open (directory); string? name;
                while ((name = dir.read_name ()) != null)
                    if (name == "entry.ini" || Regex.match_simple ("^[0-9]+\\.audio$", name)) FileUtils.unlink (Path.build_filename (directory, name));
                DirUtils.remove (directory);
            } catch (Error ignored) {}
        }

        private int64 disk_bytes () {
            int64 bytes = 0;
            foreach (var e in entries.get_values ()) {
                if (e.blocks.size () == 0) continue;
                foreach (string number in e.blocks.get_keys ()) bytes += int64.min (BLOCK_BYTES, e.total - int64.parse (number) * BLOCK_BYTES);
                bytes += 16384 + e.blocks.size () * 100; // Index allowance, included in the budget.
            }
            return bytes;
        }

        private uint song_count () {
            var ids = new HashTable<string, bool> (str_hash, str_equal);
            foreach (var e in entries.get_values ()) if (e.blocks.size () > 0) ids[e.item.id] = true;
            return ids.size ();
        }

        private void prune (int64 reserve = 0) {
            // Resolving a stream reserves no disk space or song slot. A failed
            // first range must not displace playable audio from a full cache.
            entries.foreach_remove ((key, entry) => {
                if (entry.blocks.size () != 0 || AtomicInt.get (ref entry.pins) != 0) return false;
                resolutions.remove (key);
                if (entry.total > 0) remove_directory (folder (entry));
                return true;
            });
            while (song_count () > limit_songs || entries.size () > 10000 || disk_bytes () + reserve > MAX_CACHE_BYTES ||
                   entries.find ((k, e) => { return e.discard && AtomicInt.get (ref e.pins) == 0; }) != null) {
                MusicCacheEntry? victim = null;
                foreach (var e in entries.get_values ()) if (AtomicInt.get (ref e.pins) == 0 && (victim == null || (e.discard && !victim.discard) || (e.discard == victim.discard && e.touched < victim.touched))) victim = e;
                if (victim == null) break;
                remove_directory (folder (victim)); resolutions.remove (victim.key); entries.remove (victim.key); notify_changed ();
            }
        }

        public async void close () throws Error {
            artwork_library = null;
            artwork_update++;
            yield run (() => {
                mutex.lock ();
                source_mutex.lock ();
                foreach (var source in sources.get_values ()) AtomicInt.dec_and_test (ref source.entry.pins);
                sources.remove_all (); source_mutex.unlock (); prune ();
                if (lock_fd >= 0) { Posix.close (lock_fd); lock_fd = -1; }
                available = false; resolutions.remove_all (); entries.remove_all ();
                mutex.unlock ();
            });
        }

        public async void configure (bool enabled, int limit_songs, bool clear = false) throws Error {
            yield run (() => {
                mutex.lock ();
                this.enabled = enabled; this.limit_songs = limit_songs.clamp (0, 10000);
                if (clear) foreach (var e in entries.get_values ()) e.discard = true;
                prune (); notify_changed (); mutex.unlock ();
            });
        }

        // The block map is populated from verified manifests at startup and
        // updated under mutex on transfer, eviction and corruption. A listing
        // can use it immediately. Playback still validates the files.
        public async MediaItem[] songs (bool inspect_files = true) throws Error {
            MediaItem[] result = {};
            yield run (() => {
                mutex.lock ();
                var sorted = entries.get_values ();
                sorted.sort ((a, b) => { return a.touched > b.touched ? -1 : 1; });
                var seen = new HashTable<string, bool> (str_hash, str_equal);
                foreach (var e in sorted) if (!seen.contains (e.item.id) && (inspect_files ? complete (e, true) : has_all_blocks (e))) { result += e.item; seen[e.item.id] = true; }
                mutex.unlock ();
            }); return result;
        }

        public async MusicCacheUsage usage () throws Error {
            var result = new MusicCacheUsage ();
            yield run (() => {
                mutex.lock (); result.bytes = disk_bytes ();
                var ids = new HashTable<string, bool> (str_hash, str_equal);
                foreach (var e in entries.get_values ()) if (complete (e)) ids[e.item.id] = true;
                result.songs = (int) ids.size ();
                mutex.unlock ();
            }); return result;
        }

        // Creates a memory-only capability; mpv cannot request arbitrary URLs or paths.
        public async string? local_uri (string id) throws Error {
            string? result = null;
            yield run (() => {
                mutex.lock ();
                foreach (var e in entries.get_values ()) if (e.item.id == id && complete (e, true)) {
                    result = register_source (new MusicSource (e)); break;
                }
                mutex.unlock ();
            }); return result;
        }

        public async string? stream_uri (MediaItem item, Json.Object resolution) throws Error {
            string? result = null;
            if (!available || !enabled || limit_songs == 0 || item.live || item.kind != "song" || item.title.length > 4096 || item.byline.length > 4096 ||
                !Regex.match_simple ("^[A-Za-z0-9_-]{11}$", item.id)) return null;
            var streams = resolution.get_array_member ("streams");
            if (streams.get_length () != 1) return null;
            var stream = streams.get_object_element (0);
            if (stream.get_string_member ("video_codec") != "none" || !stream.has_member ("format_id") || stream.get_null_member ("format_id") || stream.get_member ("format_id").get_value_type () != typeof (string)) return null;
            string format = stream.get_string_member ("format_id") + ":" + stream.get_string_member ("audio_codec");
            if (format.length > 128) return null;
            yield run (() => {
                mutex.lock ();
                string key = Checksum.compute_for_string (ChecksumType.SHA256, item.id + ":" + format);
                var e = entries[key];
                if (e == null || e.discard) {
                    // A cleared active entry remains pinned until mpv closes it.
                    if (e == null) { e = new MusicCacheEntry (key, item, format); entries[key] = e; }
                }
                if (!e.discard) {
                    var existing = resolutions[e.key];
                    if (existing != null && !existing.failed) result = register_source (existing);
                    else if (AtomicInt.get (ref e.pins) == 0) {
                        if (!complete (e)) { remove_directory (folder (e)); e.blocks.remove_all (); e.verified.remove_all (); e.total = -1; }
                        var source = new MusicSource (e, stream.get_string_member ("url"), stream.get_object_member ("headers"));
                        resolutions[e.key] = source; result = register_source (source);
                    }
                }
                mutex.unlock ();
            }); return result;
        }

        private string register_source (MusicSource source) {
            string token = "anthology://" + Uuid.string_random ();
            source_mutex.lock ();
            AtomicInt.inc (ref source.entry.pins); source.entry.touched = get_real_time (); sources[token] = source;
            source_mutex.unlock ();
            try { if (source.entry.total > 0) save (source.entry); } catch (Error ignored) {}
            return token;
        }
        public void release_uri (string uri) {
            source_mutex.lock (); var source = sources[uri];
            if (source != null) { AtomicInt.dec_and_test (ref source.entry.pins); sources.remove (uri); }
            source_mutex.unlock ();
            cleanup.begin ();
        }
        private async void cleanup () {
            try { yield run (() => {
                mutex.lock ();
                foreach (var source in resolutions.get_values ()) if (AtomicInt.get (ref source.entry.pins) == 0) source.session = null;
                prune (); mutex.unlock ();
            }); } catch (Error ignored) {}
        }
        // Called from mpv's demux thread. No GTK or libmpv calls are permitted here.
        public InputStream? open_stream (string uri) {
            source_mutex.lock (); var source = sources[uri];
            if (source != null) AtomicInt.inc (ref source.entry.pins);
            source_mutex.unlock ();
            return source == null ? null : new MusicInput (this, source);
        }
        internal void unpin (MusicSource source) {
            mutex.lock (); AtomicInt.dec_and_test (ref source.entry.pins); prune (); mutex.unlock ();
        }

        internal int64 length (MusicSource source, Cancellable? cancel) throws Error {
            if (source.entry.total < 0) block (source, 0, cancel);
            return source.entry.total;
        }

        private Bytes? cached_or_begin_transfer (MusicCacheEntry entry, int64 number, Cancellable? cancel) throws Error {
            // Keep cancellation's lock separate from disk I/O and network work
            // so a main-thread cancellation never waits for either operation.
            ulong handler = 0;
            if (cancel != null) handler = cancel.connect (() => {
                entry.transfer_lock.lock (); entry.transfer_ready.broadcast (); entry.transfer_lock.unlock ();
            });
            try {
                while (true) {
                    if (cancel != null) cancel.set_error_if_cancelled ();
                    entry.transfer_lock.lock ();
                    uint64 generation = entry.transfer_generation;
                    entry.transfer_lock.unlock ();
                    // Cached bytes stay readable during another transfer.
                    mutex.lock ();
                    Bytes? cached = read_block (entry, number);
                    mutex.unlock ();
                    if (cached != null) return cached;
                    entry.transfer_lock.lock ();
                    try {
                        if (cancel != null) cancel.set_error_if_cancelled ();
                        if (!entry.transferring) { entry.transferring = true; return null; }
                        // Recheck disk if a transfer completed between the
                        // cache lookup and acquiring the condition's lock.
                        if (generation == entry.transfer_generation) entry.transfer_ready.wait (entry.transfer_lock);
                    } finally { entry.transfer_lock.unlock (); }
                }
            } finally {
                // Disconnect can wait for the cancellation callback, which also
                // takes transfer_lock, so release that lock before disconnecting.
                if (handler != 0) cancel.disconnect (handler);
            }
        }

        internal Bytes block (MusicSource source, int64 number, Cancellable? cancel) throws Error {
            Bytes? cached = cached_or_begin_transfer (source.entry, number, cancel);
            if (cached != null) return cached;
            try {
                if (cancel != null) cancel.set_error_if_cancelled ();
                var e = source.entry;
                // Another reader may have populated this block before we
                // claimed the transfer slot. Preserve shared range requests.
                mutex.lock (); cached = read_block (e, number); mutex.unlock ();
                if (cached != null) return cached;
                if (source.failed) throw new IOError.FAILED ("Audio source needs refresh");
                if (source.url == null) throw new IOError.NOT_FOUND ("Cached audio is missing");
                int64 start = number * BLOCK_BYTES;
                int64 end = e.total > 0 ? int64.min (start + BLOCK_BYTES, e.total) - 1 : start + BLOCK_BYTES - 1;
                if (source.session == null) source.session = new Soup.Session.with_options ("timeout", 15, "user-agent", "Anthology", null);
                var session = source.session;
                NetworkProxy.configure_session (session);
                var message = new Soup.Message ("GET", source.url);
                message.add_flags (Soup.MessageFlags.NO_REDIRECT);
                foreach (string name in source.headers.get_members ()) message.request_headers.replace (name, source.headers.get_string_member (name));
                message.request_headers.replace ("Accept-Encoding", "identity");
                message.request_headers.replace ("Range", "bytes=" + start.to_string () + "-" + end.to_string ());
                if (source.validator != null) message.request_headers.replace ("If-Range", source.validator);
                var input = session.send (message, cancel);
                try {
                    int64 first = -1, last = -1, total = -1;
                    string type = message.response_headers.get_content_type (null) ?? "";
                    if (message.status_code != 206 || !message.response_headers.get_content_range (out first, out last, out total) ||
                        first != start || last != int64.min (end, total - 1) || total <= 0 || total > MAX_SONG_BYTES ||
                        (e.total > 0 && total != e.total) || (message.response_headers.get_one ("Content-Encoding") != null && message.response_headers.get_one ("Content-Encoding") != "identity") ||
                        !(type.has_prefix ("audio/") || type.has_prefix ("video/") || type == "application/octet-stream"))
                        throw new IOError.INVALID_DATA ("Audio range unavailable");
                    string? validator = message.response_headers.get_one ("ETag") ?? message.response_headers.get_one ("Last-Modified");
                    if (source.checked && source.validator != validator) throw new IOError.INVALID_DATA ("Audio representation changed");
                    source.checked = true; source.validator = validator;
                    uint8[] data = new uint8[(int) (last - first + 1)];
                    size_t count;
                    input.read_all (data, out count, cancel);
                    if (count != data.length) throw new IOError.PARTIAL_INPUT ("Incomplete audio range");
                    uint8[] extra = new uint8[1];
                    if (input.read (extra, cancel) != 0) throw new IOError.INVALID_DATA ("Oversized audio range");
                    mutex.lock ();
                    try {
                        e.total = total;
                        if (enabled && limit_songs > 0 && !e.discard) {
                            ensure_directory (folder (e));
                            prune (data.length + 200);
                            if (disk_bytes () + data.length + 200 > MAX_CACHE_BYTES)
                                return new Bytes.take ((owned) data);
                            FileUtils.set_data (block_path (e, number), data); FileUtils.chmod (block_path (e, number), 0600);
                            e.blocks[number.to_string ()] = digest (data); e.touched = get_real_time ();
                            save (e); prune (); if (complete (e)) notify_changed ();
                        }
                    } catch (Error ignored) { /* Cache failures must not interrupt bytes already fetched for playback. */ }
                    finally { mutex.unlock (); }
                    return new Bytes.take ((owned) data);
                } finally { try { input.close (null); } catch (Error ignored) {} }
            } catch (Error e) {
                if (!(e is IOError.CANCELLED)) source.failed = true;
                throw e;
            } finally {
                source.entry.transfer_lock.lock ();
                source.entry.transferring = false; source.entry.transfer_generation++;
                source.entry.transfer_ready.broadcast (); source.entry.transfer_lock.unlock ();
            }
        }
    }

    internal class MusicInput : InputStream, Seekable {
        private MusicCache cache;
        private MusicSource source;
        private int64 offset;
        private Bytes? current;
        private int64 current_block = -1;
        private bool released;
        public MusicInput (MusicCache cache, MusicSource source) { this.cache = cache; this.source = source; }
        public override ssize_t read (uint8[] buffer, Cancellable? cancellable = null) throws IOError {
            try {
                if (cancellable != null) cancellable.set_error_if_cancelled ();
                if (buffer.length == 0) return 0;
                if (source.entry.total > 0 && offset >= source.entry.total) return 0;
                int64 number = offset / MusicCache.BLOCK_BYTES;
                if (current == null || number != current_block) { current = cache.block (source, number, cancellable); current_block = number; }
                unowned uint8[] data = current.get_data ();
                int within = (int) (offset % MusicCache.BLOCK_BYTES);
                int count = int.min (buffer.length, data.length - within);
                Memory.copy (buffer, (void*) ((uint8*) data + within), count); offset += count;
                return count;
            } catch (Error e) {
                if (e is IOError.CANCELLED) throw new IOError.CANCELLED ("Music read cancelled");
                throw new IOError.FAILED ("Music stream unavailable (%d)", e.code);
            }
        }
        public override bool close (Cancellable? cancellable = null) throws IOError {
            if (!released) { released = true; cache.unpin (source); }
            current = null; return true;
        }
        ~MusicInput () { if (!released) cache.unpin (source); }
        public bool can_seek () { return true; }
        public bool can_truncate () { return false; }
        public int64 tell () { return offset; }
        public bool seek (int64 value, SeekType type, Cancellable? cancellable = null) throws Error {
            int64 size = cache.length (source, cancellable);
            int64 target = type == SeekType.SET ? value : type == SeekType.CUR ? offset + value : size + value;
            if (target < 0 || target > size) throw new IOError.INVALID_ARGUMENT ("Invalid audio offset");
            offset = target; return true;
        }
        public bool truncate (int64 size, Cancellable? cancellable = null) throws Error { throw new IOError.NOT_SUPPORTED ("Read-only audio"); }
    }
}
