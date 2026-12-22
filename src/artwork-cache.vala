namespace Anthology {
    public class ArtworkResponse : Object {
        public Bytes? bytes;
        public string? etag;
        public string? modified;
        public bool unchanged;
    }

    // Replaceable transport lets fixtures exercise HTTP behaviour without a network.
    public class ArtworkTransport : Object {
        private Soup.Session session = new Soup.Session.with_options ("timeout", 15, "max-conns", 4,
            "max-conns-per-host", 4, "user-agent", "Anthology", null);

        private int64 thumbnail_retry;

        public virtual async ArtworkResponse fetch (string uri, string? etag, string? modified, Cancellable cancel) throws Error {
            bool thumbnail = uri.has_prefix ("https://dearrow-thumb.ajay.app/");
            if (thumbnail && get_monotonic_time () < thumbnail_retry)
                throw new IOError.BUSY ("Community thumbnails rate limited");
            var transfer = new Cancellable ();
            ulong handler = cancel.connect (() => { transfer.cancel (); });
            uint deadline = Timeout.add_seconds (20, () => { transfer.cancel (); return Source.REMOVE; });
            try {
                NetworkProxy.configure_session (session);
                var message = new Soup.Message ("GET", uri);
                message.add_flags (Soup.MessageFlags.NO_REDIRECT);
                if (etag != null) message.request_headers.replace ("If-None-Match", etag);
                if (modified != null) message.request_headers.replace ("If-Modified-Since", modified);
                var stream = yield session.send_async (message, Priority.DEFAULT, transfer);
                try {
                    if (thumbnail && (message.status_code == 429 || message.status_code == 503)) {
                        int64 delay = CommunityService.retry_delay (message.response_headers.get_one ("Retry-After"));
                        thumbnail_retry = int64.max (thumbnail_retry, get_monotonic_time () + delay * TimeSpan.SECOND);
                    }
                    var result = new ArtworkResponse ();
                    result.etag = validator (message.response_headers.get_one ("ETag"));
                    result.modified = validator (message.response_headers.get_one ("Last-Modified"));
                    if (message.status_code == 304 && (etag != null || modified != null)) result.unchanged = true;
                    else {
                        string? type = message.response_headers.get_content_type (null);
                        if (message.status_code != 200 || type == null || !type.has_prefix ("image/") ||
                            message.response_headers.get_content_length () > ArtworkCache.MAX_IMAGE_BYTES)
                            throw new IOError.INVALID_DATA ("Artwork response is unavailable");
                        result.bytes = yield ArtworkCache.read_bounded (stream, ArtworkCache.MAX_IMAGE_BYTES, transfer);
                    }
                    return result;
                } finally { try { yield stream.close_async (Priority.DEFAULT, null); } catch (Error ignored) {} }
            } finally {
                var source = MainContext.default ().find_source_by_id (deadline);
                if (source != null) source.destroy ();
                if (handler != 0) cancel.disconnect (handler);
            }
        }

        internal static string? validator (string? value) {
            return value == null || value.length > 1024 || value.contains ("\r") || value.contains ("\n") ? null : value;
        }
    }

    public class ArtworkUsage : Object {
        public int images;
        public int64 bytes;
    }

    public class ArtworkEvents : Object {
        public signal void refreshed (string uri, Gdk.Texture texture);
        public signal void disk_availability_changed ();
    }

    private class ArtworkEntry : Object {
        public string uri;
        public Gdk.Texture texture;
        public int64 checked_at;
        public int64 touched_at;
        public int64 retry_after;
        public int64 bytes { get { return (int64) texture.get_width () * texture.get_height () * 4; } }
        public ArtworkEntry (string uri, Gdk.Texture texture, int64 checked_at) {
            this.uri = uri; this.texture = texture; this.checked_at = checked_at; touched_at = get_monotonic_time ();
        }
    }

    private class ArtworkDiskEntry : Object {
        public string name;
        public int64 bytes;
        public uint64 touched;
        public ArtworkDiskEntry (string name, int64 bytes, uint64 touched) {
            this.name = name; this.bytes = bytes; this.touched = touched;
        }
    }

    private class ArtworkRequest : ProviderCompletion {
        public Cancellable cancel = new Cancellable ();
        public Gdk.Texture? texture;
        public Error? error;
        public int waiters;
        public bool background;
        public uint64 generation;
    }

    // Only public artwork is persisted. Metadata contains validators and timestamps,
    // never URLs, cookies, headers for media streams, or provider response blobs.
    public class ArtworkCache : Object {
        public const int MAX_IMAGE_BYTES = 2 * 1024 * 1024;
        private const int MAX_DECODES = 4;
        public const int MAX_MEMORY_IMAGES = 64;
        public const int64 MAX_MEMORY_BYTES = 32 * 1024 * 1024;
        private const int64 MAX_DISK_BYTES = 2L * 1024 * 1024 * 1024;
        public const int64 MAX_AGE = 7 * 86400000000;
        public static bool network_enabled = true;
        public static ArtworkTransport? transport;
        public static int disk_limit_images { get; private set; default = 256; }
        private static HashTable<string, ArtworkEntry>? textures;
        private static HashTable<string, ArtworkRequest>? requests;
        private static Queue<ArtworkEntry>? memory_order;
        private static int64 memory_bytes;
        private static int active;
        private static int decoding;
        private static Queue<ProviderCompletion>? decode_waiters;
        private static int extracting_downloads;
        private static uint64 generation;
        private static bool disk_busy;
        private static Queue<Source>? disk_waiters;
        private static bool clearing;
        private static bool pruning;
        private static bool prune_pending;
        private static Queue<Source>? prune_waiters;
        private static uint prune_timer;
        private static HashTable<string, ArtworkDiskEntry>? disk_entries;
        private static Queue<ArtworkDiskEntry>? disk_order;
        private static int64 disk_bytes;
        private static HashTable<string, bool>? retained_images;
        private static HashTable<string, bool>? retained_download_images;
        private static HashTable<string, int64?>? missing_download_artwork;
        private static HashTable<string, string>? pending_covers;
        private static bool fetching_covers;
        private static ArtworkEvents? notifications;

        public static ArtworkEvents events () {
            if (notifications == null) notifications = new ArtworkEvents ();
            return notifications;
        }

        public static string directory () {
            return Path.build_filename (Environment.get_user_cache_dir (), "anthology", "artwork");
        }

        private static string image_name (string uri) {
            return Checksum.compute_for_string (ChecksumType.SHA256, uri) + ".image";
        }

        private static File image_file (string uri, bool metadata = false) {
            string name = image_name (uri);
            if (metadata) name = name.substring (0, 64) + ".meta";
            return Storage.FileSafety.local_file (Path.build_filename (directory (), name));
        }

        private static bool cache_name (string name, string suffix = ".image") {
            if (name.length != 64 + suffix.length || !name.has_suffix (suffix)) return false;
            for (int i = 0; i < 64; i++) if (!name[i].isxdigit ()) return false;
            return true;
        }

        internal static async Bytes read_bounded (InputStream stream, int limit, Cancellable? cancel) throws Error {
            var data = new ByteArray ();
            while (true) {
                var chunk = yield stream.read_bytes_async (16384, Priority.DEFAULT, cancel);
                if (chunk.get_size () == 0) break;
                if (data.len + chunk.get_size () > limit) throw new IOError.INVALID_DATA ("Artwork exceeds size limit");
                data.append (chunk.get_data ());
            }
            if (data.len == 0) throw new IOError.INVALID_DATA ("Artwork is empty");
            return ByteArray.free_to_bytes ((owned) data);
        }

        private static async Bytes read_file (File file, int limit, Cancellable cancel) throws Error {
            var info = yield file.query_info_async ("standard::type,standard::size", FileQueryInfoFlags.NOFOLLOW_SYMLINKS,
                Priority.DEFAULT, cancel);
            if (info.get_file_type () != FileType.REGULAR || info.get_size () > limit)
                throw new IOError.INVALID_DATA ("Invalid cached artwork");
            var stream = yield file.read_async (Priority.DEFAULT, cancel);
            try { return yield read_bounded (stream, limit, cancel); }
            finally { try { yield stream.close_async (Priority.DEFAULT, null); } catch (Error ignored) {} }
        }

        internal static async Gdk.Texture decode (Bytes bytes, Cancellable cancel, int size = 512) throws Error {
            cancel.set_error_if_cancelled ();
            // Artwork, desktop validation and preview sheets share the same worker limit.
            ProviderCompletion? waiter = null;
            try {
                if (decoding < MAX_DECODES) decoding++;
                else {
                    if (decode_waiters == null) decode_waiters = new Queue<ProviderCompletion> ();
                    waiter = new ProviderCompletion ();
                    decode_waiters.push_tail (waiter);
                    yield waiter.wait (cancel);
                }

                // Even the async Pixbuf loader can synchronously contact GVfs when
                // deleting its temporary file. Keep the entire loader on a worker.
                Gdk.Pixbuf? pixbuf = null;
                yield Storage.FileSafety.run (() => {
                    var stream = new MemoryInputStream.from_bytes (bytes);
                    pixbuf = new Gdk.Pixbuf.from_stream_at_scale (stream, size, size, true, cancel);
                }, cancel);
                cancel.set_error_if_cancelled ();
                return Gdk.Texture.for_pixbuf (pixbuf);
            } finally {
                // A wakeup transfers the slot, even if cancellation races with it.
                if (waiter != null && !waiter.done) decode_waiters.remove (waiter);
                else if (decode_waiters != null && !decode_waiters.is_empty ()) decode_waiters.pop_head ().mark_completed ();
                else decoding--;
            }
        }

        // Desktop metadata can only reuse an existing, decodable raster image.
        internal static async Bytes read_for_desktop (string identity, Cancellable cancel, out string extension) throws Error {
            if (disk_limit_images == 0 || clearing ||
                (!identity.has_prefix (DownloadArtwork.CACHE_PREFIX) && !MediaItem.valid_artwork_uri (identity)))
                throw new IOError.NOT_FOUND ("No cached artwork");
            uint64 version = generation;
            var bytes = yield read_file (image_file (identity), MAX_IMAGE_BYTES, cancel);
            bool uncertain;
            switch (ContentType.guess (null, bytes.get_data (), out uncertain)) {
                case "image/jpeg": extension = "jpg"; break;
                case "image/png": extension = "png"; break;
                case "image/webp": extension = "webp"; break;
                default: throw new IOError.INVALID_DATA ("Unsupported desktop artwork format");
            }
            yield decode (bytes, cancel);
            cancel.set_error_if_cancelled ();
            if (version != generation || clearing || disk_limit_images == 0)
                throw new IOError.CANCELLED ("Artwork cache changed");
            return bytes;
        }

        private static void initialize () {
            if (textures != null) return;
            textures = new HashTable<string, ArtworkEntry> (str_hash, str_equal);
            requests = new HashTable<string, ArtworkRequest> (str_hash, str_equal);
            memory_order = new Queue<ArtworkEntry> ();
            prune.begin ();
        }

        // Stale artwork may be revalidating after its last visible consumer
        // has gone away. A preference change must also revoke these requests.
        internal static void cancel_community () {
            if (requests == null) return;
            requests.foreach_remove ((uri, job) => {
                if (!uri.has_prefix ("https://dearrow-thumb.ajay.app/")) return false;
                job.cancel.cancel ();
                return true;
            });
        }

        public static void release_memory () {
            if (textures != null) textures.remove_all ();
            // Queue.clear only frees the links. Replacing the queue lets Vala
            // unref every entry, including its decoded texture.
            if (memory_order != null) memory_order = new Queue<ArtworkEntry> ();
            memory_bytes = 0;
        }

        private static void remember (string uri, Gdk.Texture texture, int64 checked_at) {
            var previous = textures[uri];
            if (previous != null) {
                memory_bytes -= previous.bytes;
                memory_order.remove (previous);
            }
            var entry = new ArtworkEntry (uri, texture, checked_at);
            textures[uri] = entry; memory_bytes += entry.bytes;
            memory_order.push_tail (entry);
            while (memory_order.length > MAX_MEMORY_IMAGES || memory_bytes > MAX_MEMORY_BYTES) {
                var oldest = memory_order.pop_head ();
                memory_bytes -= oldest.bytes;
                textures.remove (oldest.uri);
            }
        }

        private static ArtworkRequest request (string uri, bool background = false, DownloadArtwork? download = null) {
            var current = requests[uri];
            if (current != null) { current.background |= background; return current; }
            current = new ArtworkRequest (); current.generation = generation; current.background = background;
            requests[uri] = current;
            run.begin (uri, current, download);
            return current;
        }

        // Visible widgets can present a warm texture in the same frame as a
        // metadata update or reparent. Retention stays in the shared bounded LRU.
        public static Gdk.Texture? peek (string uri) {
            if (textures != null && textures.contains (uri)) {
                var entry = textures[uri];
                if (memory_order.peek_tail () != entry) {
                    memory_order.remove (entry);
                    memory_order.push_tail (entry);
                }
                if (disk_limit_images > 0 && get_monotonic_time () - entry.touched_at >= 1000000) {
                    entry.touched_at = get_monotonic_time (); touch_disk.begin (uri, generation);
                }
                int64 now = get_monotonic_time ();
                if (network_enabled && now >= entry.retry_after && !uri.has_prefix (DownloadArtwork.CACHE_PREFIX)) {
                    string name = image_name (uri);
                    bool missing_cover = disk_entries != null && is_retained (name) && !disk_entries.contains (name);
                    if (missing_cover || get_real_time () - entry.checked_at >= MAX_AGE) {
                        entry.retry_after = now + 60000000;
                        request (uri, true);
                    }
                }
                return entry.texture;
            }
            return null;
        }

        public static async Gdk.Texture load (string uri, Cancellable? cancel = null) throws Error {
            return yield load_uri (uri, cancel, true);
        }

        internal static async Gdk.Texture load_download (DownloadArtwork download, Cancellable? cancel = null) throws Error {
            return yield load_uri (download.identity, cancel, true, download);
        }

        internal static async void prefetch_download (DownloadArtwork download, MediaItem item, Cancellable cancel) throws Error {
            uint64 version = generation;
            try { yield load_download (download, cancel); }
            catch (Error e) {
                cancel.set_error_if_cancelled ();
                if (version != generation || item.kind != "song" || disk_limit_images == 0 || !network_enabled) return;
                string? primary = item.display_artwork_uri;
                if (primary == null) return;
                try { yield load_uri (primary, cancel, false); }
                catch (Error ignored) {
                    cancel.set_error_if_cancelled ();
                    string? fallback = item.canonical_thumbnail_uri;
                    if (version == generation && fallback != null && fallback != primary)
                        yield load_uri (fallback, cancel, false);
                }
            }
        }

        private static async Gdk.Texture load_uri (string uri, Cancellable? cancel, bool use_memory,
                                                   DownloadArtwork? download = null) throws Error {
            if (cancel != null) cancel.set_error_if_cancelled ();
            if (download == null && !MediaItem.valid_artwork_uri (uri) && !CommunityService.valid_thumbnail_uri (uri))
                throw new IOError.INVALID_ARGUMENT ("Invalid artwork URI");
            initialize ();
            var cached = use_memory ? peek (uri) : null;
            if (cached != null) return cached;
            var job = request (uri, false, download); job.waiters++;
            try {
                yield job.wait (cancel);
                if (job.error != null) throw job.error.copy ();
                return job.texture;
            } finally {
                job.waiters--;
                if (!job.done && !job.background && job.waiters == 0) {
                    job.cancel.cancel ();
                    if (requests[uri] == job) requests.remove (uri);
                }
            }
        }

        private static async void run (string uri, ArtworkRequest job, DownloadArtwork? download) {
            // Yield so the first caller can register before synchronous failures.
            Idle.add (() => { run.callback (); return Source.REMOVE; }); yield;
            try {
                while (active >= 4 || clearing || (download != null && extracting_downloads >= 2)) {
                    job.cancel.set_error_if_cancelled ();
                    Timeout.add (10, () => { run.callback (); return Source.REMOVE; }); yield;
                }
                job.cancel.set_error_if_cancelled (); active++;
                if (download != null) extracting_downloads++;
                try {
                    if (download == null) yield resolve (uri, job);
                    else yield resolve_download (download, job);
                } finally {
                    if (download != null) extracting_downloads--;
                    active--;
                }
            } catch (Error e) { job.error = e; }
            if (requests[uri] == job) requests.remove (uri);
            job.mark_completed ();
        }

        private static async void resolve_download (DownloadArtwork download, ArtworkRequest job) throws Error {
            string identity = download.identity;
            Gdk.Texture? texture = null;
            if (disk_limit_images > 0) {
                try {
                    var bytes = yield read_file (image_file (identity), MAX_IMAGE_BYTES, job.cancel);
                    texture = yield decode (bytes, job.cancel);
                } catch (Error ignored) { job.cancel.set_error_if_cancelled (); }
            }
            int64 now = get_real_time ();
            if (texture == null) {
                if (missing_download_artwork == null)
                    missing_download_artwork = new HashTable<string, int64?> (str_hash, str_equal);
                if ((missing_download_artwork[identity] ?? 0) > get_monotonic_time ())
                    throw new IOError.NOT_FOUND ("Downloaded media has no usable artwork");
                try {
                    var bytes = yield download.extract (job.cancel);
                    texture = yield decode (bytes, job.cancel);
                    yield save (identity, bytes, now, null, null, true, job);
                } catch (Error error) {
                    job.cancel.set_error_if_cancelled ();
                    if (missing_download_artwork.size () >= 256) missing_download_artwork.remove_all ();
                    missing_download_artwork[identity] = get_monotonic_time () + 60000000;
                    throw error;
                }
            }
            job.cancel.set_error_if_cancelled ();
            if (job.generation != generation) throw new IOError.CANCELLED ("Artwork cache cleared");
            remember (identity, texture, now);
            job.texture = texture;
            touch_disk.begin (identity, job.generation);
            events ().refreshed (identity, texture);
        }

        private static async void resolve (string uri, ArtworkRequest job) throws Error {
            Bytes? bytes = null;
            Gdk.Texture? texture = null;
            int64 checked_at = 0;
            string? etag = null, modified = null;
            if (disk_limit_images > 0) {
                try {
                    bytes = yield read_file (image_file (uri), MAX_IMAGE_BYTES, job.cancel);
                    texture = yield decode (bytes, job.cancel);
                    try {
                        var meta = yield read_file (image_file (uri, true), 4096, job.cancel);
                        var key = new KeyFile (); key.load_from_data ((string) meta.get_data (), meta.get_size (), KeyFileFlags.NONE);
                        string digest = Checksum.compute_for_bytes (ChecksumType.SHA256, bytes);
                        if (key.get_string ("image", "digest") == digest) {
                            int64 checked = key.get_int64 ("image", "checked_at");
                            checked_at = checked > 0 && checked <= get_real_time () ? checked : 0;
                            if (key.has_key ("image", "etag")) etag = ArtworkTransport.validator (key.get_string ("image", "etag"));
                            if (key.has_key ("image", "modified")) modified = ArtworkTransport.validator (key.get_string ("image", "modified"));
                        }
                    } catch (Error ignored) {}
                } catch (Error ignored) { job.cancel.set_error_if_cancelled (); bytes = null; texture = null; }
            }
            // Render stale disk images now; revalidation continues in this shared job.
            job.cancel.set_error_if_cancelled ();
            if (texture != null && job.generation == generation) {
                remember (uri, texture, checked_at);
                touch_disk.begin (uri, job.generation);
                if (get_real_time () - checked_at >= MAX_AGE && network_enabled) {
                    job.background = true;
                    job.texture = texture; job.mark_completed ();
                }
            }
            bool changed = false;
            if (texture == null || (network_enabled && get_real_time () - checked_at >= MAX_AGE)) {
                try {
                    if (!network_enabled) throw new IOError.NETWORK_UNREACHABLE ("Artwork network access is disabled");
                    if (transport == null) transport = new ArtworkTransport ();
                    var response = yield transport.fetch (uri, etag, modified, job.cancel);
                    if (!response.unchanged) {
                        if (response.bytes == null || response.bytes.get_size () > MAX_IMAGE_BYTES)
                            throw new IOError.INVALID_DATA ("Invalid artwork response");
                        bytes = response.bytes; texture = yield decode (bytes, job.cancel);
                        etag = response.etag; modified = response.modified; changed = true;
                    } else {
                        if (texture == null) throw new IOError.INVALID_DATA ("Artwork has no cached representation");
                        etag = response.etag ?? etag; modified = response.modified ?? modified;
                    }
                    checked_at = get_real_time ();
                    yield save (uri, bytes, checked_at, etag, modified, changed, job);
                } catch (Error e) {
                    job.cancel.set_error_if_cancelled ();
                    if (texture == null) throw e;
                }
            }
            job.cancel.set_error_if_cancelled ();
            if (job.generation != generation) throw new IOError.CANCELLED ("Artwork cache cleared");
            remember (uri, texture, checked_at);
            textures[uri].retry_after = get_monotonic_time () + 60000000;
            job.texture = texture;
            if (changed) events ().refreshed (uri, texture);
        }

        private static async void acquire_disk () {
            if (disk_order == null) disk_order = new Queue<ArtworkDiskEntry> ();
            if (!disk_busy) { disk_busy = true; return; }
            if (disk_waiters == null) disk_waiters = new Queue<Source> ();
            var ready = new IdleSource ();
            ready.set_callback (() => { acquire_disk.callback (); return Source.REMOVE; });
            disk_waiters.push_tail (ready);
            yield;
        }

        private static void release_disk () {
            // Keep the lock reserved for the next waiter until its callback runs.
            var ready = disk_waiters == null ? null : disk_waiters.pop_head ();
            if (ready == null) disk_busy = false;
            else ready.attach (null);
        }

        private static async void save (string uri, Bytes bytes, int64 checked_at, string? etag, string? modified,
                                        bool changed, ArtworkRequest job) {
            yield acquire_disk ();
            try {
                if (job.generation != generation || clearing || disk_limit_images == 0) return;
                DirUtils.create_with_parents (directory (), 0700);
                var folder = Storage.FileSafety.local_file (directory ());
                var info = yield folder.query_info_async ("standard::type", FileQueryInfoFlags.NOFOLLOW_SYMLINKS, Priority.LOW, job.cancel);
                if (info.get_file_type () != FileType.DIRECTORY) return;
                if (disk_entries == null) yield scan_disk ();
                string? tag;
                if (changed) yield image_file (uri).replace_contents_async (bytes.get_data (), null, false,
                    FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION, job.cancel, out tag);
                if (job.generation != generation || clearing) return;
                var key = new KeyFile ();
                key.set_int64 ("image", "checked_at", checked_at);
                key.set_string ("image", "digest", Checksum.compute_for_bytes (ChecksumType.SHA256, bytes));
                string? safe_etag = ArtworkTransport.validator (etag), safe_modified = ArtworkTransport.validator (modified);
                if (safe_etag != null) key.set_string ("image", "etag", safe_etag);
                if (safe_modified != null) key.set_string ("image", "modified", safe_modified);
                string contents = key.to_data ();
                yield image_file (uri, true).replace_contents_async (contents.data, null, false,
                    FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION, job.cancel, out tag);
                string name = image_file (uri).get_basename ();
                remember_disk (new ArtworkDiskEntry (name, (int64) bytes.get_size () + contents.length, (uint64) get_real_time ()));
                yield trim_disk ();
            } catch (Error ignored) {
                // A cancelled or failed rename may have written only one file.
                reset_disk_index ();
            } // Cache failures never interrupt playback.
            finally { release_disk (); }
            if (!clearing && job.generation == generation) schedule_prune ();
        }

        private static async void touch_disk (string uri, uint64 version) {
            yield acquire_disk ();
            try {
                if (version != generation || clearing || disk_limit_images == 0) return;
                var info = new FileInfo ();
                int64 now = get_real_time ();
                info.set_attribute_uint64 ("time::modified", (uint64) (now / 1000000));
                info.set_attribute_uint32 ("time::modified-usec", (uint32) (now % 1000000));
                FileInfo result;
                yield image_file (uri).set_attributes_async (info, FileQueryInfoFlags.NOFOLLOW_SYMLINKS, Priority.LOW, null, out result);
                if (disk_entries != null) {
                    var entry = disk_entries[image_file (uri).get_basename ()];
                    if (entry != null) { entry.touched = (uint64) now; disk_order.remove (entry); disk_order.push_tail (entry); }
                }
            } catch (Error ignored) {}
            finally { release_disk (); }
        }

        private static async GLib.List<FileInfo> entries () throws Error {
            var result = new GLib.List<FileInfo> ();
            FileEnumerator enumerator;
            try {
                enumerator = yield Storage.FileSafety.local_file (directory ()).enumerate_children_async (
                    "standard::name,standard::type,standard::size,time::modified,time::modified-usec",
                    FileQueryInfoFlags.NOFOLLOW_SYMLINKS, Priority.LOW, null);
            } catch (IOError.NOT_FOUND ignored) { return result; }
            try {
                while (true) {
                    var batch = yield enumerator.next_files_async (64, Priority.LOW, null);
                    if (batch == null) break;
                    foreach (var entry in batch) if (cache_name (entry.get_name ()) || cache_name (entry.get_name (), ".meta")) result.prepend (entry);
                }
            } finally { try { yield enumerator.close_async (Priority.LOW, null); } catch (Error ignored) {} }
            result.reverse ();
            return result;
        }

        public static async ArtworkUsage usage () throws Error {
            var result = new ArtworkUsage ();
            var files = yield entries ();
            foreach (var entry in files) if (entry.get_file_type () == FileType.REGULAR) {
                result.bytes += entry.get_size ();
                if (cache_name (entry.get_name ())) result.images++;
            }
            return result;
        }

        public static async void configure (int images) throws Error {
            if (images < 0 || images > 10000) throw new IOError.INVALID_ARGUMENT ("Invalid artwork cache size");
            bool availability_changed = (disk_limit_images == 0) != (images == 0);
            disk_limit_images = images;
            if (images == 0 && pending_covers != null) pending_covers.remove_all ();
            if (availability_changed) events ().disk_availability_changed ();
            yield prune ();
        }

        internal static async void retain_song_covers (MediaItem[] songs, bool fetch_new) {
            yield acquire_disk ();
            try {
                // The same image files serve browsing and offline songs. Rebuild
                // their protection from the local audio index at startup.
                var next = new HashTable<string, bool> (str_hash, str_equal);
                foreach (var song in songs) {
                    string? primary = song.display_artwork_uri;
                    string? fallback = song.canonical_thumbnail_uri;
                    if (primary == null || fallback == null) continue;
                    string name = image_name (primary);
                    string fallback_name = image_name (fallback);
                    next[name] = true;
                    next[fallback_name] = true;
                    if (fetch_new && retained_images != null &&
                        (!retained_images.contains (name) || !retained_images.contains (fallback_name)) &&
                        !clearing && disk_limit_images > 0 && network_enabled &&
                        (disk_entries == null || !disk_entries.contains (name))) {
                        if (pending_covers == null) pending_covers = new HashTable<string, string> (str_hash, str_equal);
                        pending_covers[fallback] = primary;
                    }
                }
                retained_images = next;
                if (disk_entries != null) yield trim_disk ();
            } catch (Error ignored) {
                reset_disk_index ();
            } finally { release_disk (); }
            if (!fetching_covers && pending_covers != null && pending_covers.size () > 0)
                fetch_song_covers.begin ();
        }

        private static async void fetch_song_covers () {
            fetching_covers = true;
            while (pending_covers.size () > 0) {
                var iter = HashTableIter<string, string> (pending_covers);
                string primary, fallback;
                if (!iter.next (out fallback, out primary)) break;
                iter.remove ();
                string name = image_name (primary);
                if (clearing || !network_enabled || !is_retained (name) || !is_retained (image_name (fallback)) ||
                    (disk_entries != null && disk_entries.contains (name))) continue;
                uint64 version = generation;
                try { yield load_uri (primary, null, false); }
                catch (Error ignored) {
                    if (version == generation && disk_limit_images > 0 && network_enabled &&
                        primary != fallback && is_retained (image_name (fallback))) {
                        try { yield load_uri (fallback, null, false); } catch (Error ignored) {}
                    }
                }
            }
            fetching_covers = false;
        }

        private static bool is_retained (string name) {
            return disk_limit_images > 0 && protected_image (name);
        }

        private static bool protected_image (string name) {
            return (retained_images != null && retained_images.contains (name)) ||
                (retained_download_images != null && retained_download_images.contains (name));
        }

        internal static async void retain_download_artwork (Storage.DownloadArtworkEntry[] entries) {
            yield acquire_disk ();
            try {
                var next = new HashTable<string, bool> (str_hash, str_equal);
                foreach (var entry in entries) {
                    next[image_name (DownloadArtwork.cache_identity (entry.id, entry.fingerprint))] = true;
                    if (entry.variant != "audio") continue;
                    var item = new MediaItem (entry.service_id, "song", "");
                    item.artwork_uri = entry.artwork_uri;
                    string? primary = item.display_artwork_uri, fallback = item.canonical_thumbnail_uri;
                    if (primary != null) next[image_name (primary)] = true;
                    if (fallback != null) next[image_name (fallback)] = true;
                }
                retained_download_images = next;
                if (disk_entries != null) yield trim_disk ();
            } catch (Error ignored) {
                reset_disk_index ();
            } finally { release_disk (); }
        }

        private static async void remove_file (string name) throws Error {
            try { yield Storage.FileSafety.local_file (Path.build_filename (directory (), name)).delete_async (Priority.LOW, null); }
            catch (IOError.NOT_FOUND ignored) {}
        }

        private static void reset_disk_index () {
            disk_entries = null;
            disk_order = new Queue<ArtworkDiskEntry> ();
            disk_bytes = 0;
        }

        private static void remember_disk (ArtworkDiskEntry entry) {
            var previous = disk_entries[entry.name];
            if (previous != null) { disk_bytes -= previous.bytes; disk_order.remove (previous); }
            disk_entries[entry.name] = entry; disk_order.push_tail (entry); disk_bytes += entry.bytes;
        }

        // Called with the disk lock held. Routine writes update this index;
        // explicit maintenance and one idle pass after a burst reconcile disk.
        private static async void scan_disk () throws Error {
            var files = yield entries ();
            reset_disk_index ();
            disk_entries = new HashTable<string, ArtworkDiskEntry> (str_hash, str_equal);
            var images = new GLib.List<ArtworkDiskEntry> ();
            foreach (var file in files) if (cache_name (file.get_name ()) && file.get_file_type () == FileType.REGULAR) {
                uint64 touched = file.get_attribute_uint64 ("time::modified") * 1000000 + file.get_attribute_uint32 ("time::modified-usec");
                var entry = new ArtworkDiskEntry (file.get_name (), file.get_size (), touched);
                disk_entries[entry.name] = entry; images.prepend (entry);
            }
            foreach (var file in files) if (cache_name (file.get_name (), ".meta")) {
                var entry = disk_entries[file.get_name ().substring (0, 64) + ".image"];
                if (entry == null || file.get_file_type () != FileType.REGULAR) yield remove_file (file.get_name ());
                else entry.bytes += file.get_size ();
            }
            images.sort ((a, b) => { return a.touched < b.touched ? -1 : a.touched > b.touched ? 1 : strcmp (a.name, b.name); });
            foreach (var entry in images) { disk_order.push_tail (entry); disk_bytes += entry.bytes; }
        }

        private static async void evict (ArtworkDiskEntry entry) throws Error {
            yield remove_file (entry.name);
            yield remove_file (entry.name.substring (0, 64) + ".meta");
            disk_order.remove (entry); disk_entries.remove (entry.name); disk_bytes -= entry.bytes;
        }

        private static async void trim_disk () throws Error {
            int limit = disk_limit_images;
            if (disk_order.length <= limit && disk_bytes <= MAX_DISK_BYTES) return;
            uint ordinary = 0;
            foreach (var entry in disk_entries.get_values ())
                if (limit == 0 || !protected_image (entry.name)) ordinary++;
            for (unowned var node = disk_order.head; node != null && (ordinary > limit || disk_bytes > MAX_DISK_BYTES);) {
                var entry = node.data;
                node = node.next;
                if (limit > 0 && protected_image (entry.name)) continue;
                yield evict (entry);
                ordinary--;
            }
            while (disk_bytes > MAX_DISK_BYTES) yield evict (disk_order.peek_head ());
        }

        private static void schedule_prune () {
            if (prune_timer != 0) Source.remove (prune_timer);
            prune_timer = Timeout.add (1000, () => { prune_timer = 0; prune.begin (); return Source.REMOVE; });
        }

        public static async void prune () {
            if (prune_timer != 0) { Source.remove (prune_timer); prune_timer = 0; }
            if (pruning) {
                prune_pending = true;
                if (prune_waiters == null) prune_waiters = new Queue<Source> ();
                var ready = new IdleSource ();
                ready.set_callback (() => { prune.callback (); return Source.REMOVE; });
                prune_waiters.push_tail (ready);
                yield;
                return;
            }
            pruning = true;
            do {
                prune_pending = false;
                yield acquire_disk ();
                try {
                    yield scan_disk ();
                    yield trim_disk ();
                } catch (Error ignored) { reset_disk_index (); }
                finally { release_disk (); }
            } while (prune_pending);
            pruning = false;
            while (prune_waiters != null && !prune_waiters.is_empty ()) prune_waiters.pop_head ().attach (null);
        }

        public static async void clear () throws Error {
            initialize ();
            if (prune_timer != 0) { Source.remove (prune_timer); prune_timer = 0; }
            generation++; clearing = true;
            if (missing_download_artwork != null) missing_download_artwork.remove_all ();
            if (pending_covers != null) pending_covers.remove_all ();
            events ().disk_availability_changed ();
            foreach (var job in requests.get_values ()) job.cancel.cancel ();
            requests.remove_all (); release_memory ();
            yield acquire_disk ();
            try {
                var files = yield entries ();
                foreach (var entry in files) yield remove_file (entry.get_name ());
            } finally { reset_disk_index (); clearing = false; release_disk (); }
        }
    }
}
