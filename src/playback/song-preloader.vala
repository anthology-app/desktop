namespace Anthology {
    public class PreloadDirectory : Object {
        public string path;
        private int lock_fd = -1;
        private string root;

        public static async PreloadDirectory open (string? root = null) throws Error {
            var directory = new PreloadDirectory ();
            directory.root = root ?? Path.build_filename (Environment.get_user_cache_dir (), "anthology", "preloads");
            var task = new Task (directory, null, (source, result) => { open.callback (); });
            task.run_in_thread ((work, source, data, cancel) => {
                var folder = (PreloadDirectory) source;
                try {
                    folder.lock_fd = Storage.FileSafety.preload_open (folder.root, out folder.path);
                    work.return_boolean (true);
                } catch (Error e) { work.return_error (e); }
            });
            yield;
            task.propagate_boolean ();
            return directory;
        }

        ~PreloadDirectory () {
            if (lock_fd >= 0) Storage.FileSafety.preload_close (path, lock_fd);
        }
    }

    // Resolutions stay in memory; temporary audio is never added to the library
    // or Downloads. Holding a song keeps its file alive while mpv opens it.
    public class PreloadedSong : Object {
        public Json.Object resolution;
        public string path;
        private PreloadDirectory? directory;
        private MusicCache? cache;
        public PreloadedSong (Json.Object resolution, string path, PreloadDirectory? directory = null) {
            this.resolution = resolution; this.path = path;
            this.directory = directory;
        }
        public PreloadedSong.cached (Json.Object resolution, string uri, MusicCache cache) {
            this.resolution = resolution; this.path = uri; this.cache = cache;
        }
        ~PreloadedSong () { if (cache != null) cache.release_uri (path); else if (path != "") FileUtils.unlink (path); }
    }

    public class SongPreloader : Object {
        public signal void prepared ();
        public MusicCache? music_cache { get; set; }
        public const int MAX_SONG_BYTES = 20 * 1024 * 1024;
        private Provider provider;
        private Soup.Session session = new Soup.Session.with_options (
            "timeout", 15, "max-conns", 1, "user-agent", "Anthology", null);
        private HashTable<string, PreloadedSong> ready = new HashTable<string, PreloadedSong> (str_hash, str_equal);
        private MediaItem[] wanted = {};
        private string? signature;
        private Cancellable cancel = new Cancellable ();
        private uint64 generation;
        private bool closing;
        private string? fetching_id;
        private string? handoff_id;
        private PreloadedSong? opening;
        private PreloadDirectory? directory;
        public bool working { get; private set; }

        public SongPreloader (Provider provider) { this.provider = provider; }

        public async void prepare () {
            try { if (directory == null) directory = yield PreloadDirectory.open (); }
            catch (Error ignored) {} // Unavailable temporary storage must not prevent streaming.
        }

        public PreloadedSong? lookup (string id) { return ready[id]; }
        public void forget (string id) { ready.remove (id); }

        // A playable stream becomes available before its optional background
        // download completes. Publishing it lets selection reuse that work.
        protected void publish_opening (string id, PreloadedSong song) {
            if (fetching_id == id && !cancel.is_cancelled ()) opening = song;
        }

        public void suspend (string? keep = null) {
            if (keep != null && fetching_id == keep && !cancel.is_cancelled ()) {
                handoff_id = keep; signature = null; wanted = {}; return;
            }
            handoff_id = null;
            generation++; cancel.cancel (); signature = null; wanted = {};
        }

        public async PreloadedSong? take (string id, Cancellable cancel) throws Error {
            var song = lookup (id);
            if (song != null) return song;
            while (working && fetching_id == id && opening == null) {
                cancel.set_error_if_cancelled ();
                Timeout.add (10, () => { take.callback (); return Source.REMOVE; }); yield;
            }
            cancel.set_error_if_cancelled ();
            song = lookup (id) ?? (fetching_id == id ? opening : null);
            // Direct URLs can stream immediately; temporary-file copying is
            // optional and need not delay or duplicate foreground extraction.
            if (song != null && song.path == "") suspend ();
            return song;
        }

        public void update (MediaItem[] items, bool fetch_missing = true) {
            if (closing) return;
            var key = new StringBuilder (fetch_missing ? "fetch:" : "retain:");
            foreach (var item in items) key.append (item.id + ":");
            if (signature == key.str) return;
            suspend ();
            signature = key.str;
            if (fetch_missing) wanted = items;
            foreach (string id in ready.get_keys ()) {
                bool keep = false;
                foreach (var item in items) if (item.id == id) keep = true;
                if (!keep) ready.remove (id);
            }
            if (!working) run.begin ();
        }

        private async void run () {
            working = true;
            uint64 serial = 0;
            do {
                serial = generation;
                cancel = new Cancellable ();
                var token = cancel;
                MediaItem[] targets = wanted;
                foreach (var item in targets) {
                    if (closing || serial != generation) break;
                    if (ready.contains (item.id)) continue;
                    fetching_id = item.id; opening = null;
                    try {
                        var song = yield fetch (item, token);
                        if (!closing && serial == generation) { ready[item.id] = song; prepared (); }
                    } catch (Error ignored) {
                        // Preloading is optional. A failed or oversized song still
                        // streams normally when selected; never log stream URLs.
                    }
                    fetching_id = null; opening = null;
                    if (handoff_id != null) { handoff_id = null; break; }
                }
            } while (!closing && serial != generation);
            working = false;
        }

        internal static async void copy_audio (InputStream input, OutputStream output, Cancellable cancel, int64 expected_bytes = -1) throws Error {
            size_t total = 0;
            while (true) {
                var bytes = yield input.read_bytes_async (65536, Priority.LOW, cancel);
                if (bytes.get_size () == 0) break;
                total += bytes.get_size ();
                if (total > MAX_SONG_BYTES) throw new IOError.NO_SPACE ("Song exceeds preload limit");
                size_t written;
                yield output.write_all_async (bytes.get_data (), Priority.LOW, cancel, out written);
            }
            if (total == 0) throw new IOError.INVALID_DATA ("Empty audio response");
            if (expected_bytes >= 0 && total != expected_bytes)
                throw new IOError.PARTIAL_INPUT ("Incomplete audio response");
        }

        public virtual async PreloadedSong fetch (MediaItem item, Cancellable cancel) throws Error {
            if (music_cache != null && music_cache.available && music_cache.enabled && music_cache.limit_songs > 0) {
                string? local = yield music_cache.local_uri (item.id);
                if (local != null) {
                    var result = new Json.Object (); result.set_array_member ("streams", new Json.Array ());
                    result.set_array_member ("subtitles", new Json.Array ());
                    return new PreloadedSong.cached (result, local, music_cache);
                }
                var params = new Json.Object (); params.set_boolean_member ("direct_audio", true);
                var resolved = yield provider.request_page ("music", "resolve_music", item.id, params, cancel);
                ResultValidator.validate (resolved, "resolve_music");
                if (resolved.get_string_member ("id") != item.id) throw new HelperError.PROTOCOL ("Invalid song identity");
                string? uri = yield music_cache.stream_uri (item, resolved);
                if (uri == null) throw new IOError.NOT_SUPPORTED ("Song cannot be cached");
                var prepared = new PreloadedSong.cached (resolved, uri, music_cache);
                publish_opening (item.id, prepared);
                yield MusicCache.run (() => {
                        var input = music_cache.open_stream (uri);
                        try {
                            var seekable = (Seekable) input;
                            seekable.seek (0, SeekType.END, cancel);
                            if (seekable.tell () > MAX_SONG_BYTES) throw new IOError.NO_SPACE ("Song exceeds preload limit");
                            seekable.seek (0, SeekType.SET, cancel);
                            uint8[] buffer = new uint8[65536]; int64 bytes = 0;
                            ssize_t count;
                            while ((count = input.read (buffer, cancel)) > 0) {
                                bytes += count;
                                if (bytes > MAX_SONG_BYTES) throw new IOError.NO_SPACE ("Song exceeds preload limit");
                            }
                        } finally { try { input.close (null); } catch (Error ignored) {} }
                }, cancel);
                return prepared;
            }
            // Foreground playback can open an HLS playlist immediately. A
            // preloaded file needs the complete checked direct audio stream.
            var options = new Json.Object (); options.set_boolean_member ("direct_audio", true);
            var resolution = yield provider.request_page ("music", "resolve_music", item.id, options, cancel);
            ResultValidator.validate (resolution, "resolve_music");
            if (resolution.get_string_member ("id") != item.id)
                throw new HelperError.PROTOCOL ("Resolved song identity does not match request");
            var streams = resolution.get_array_member ("streams");
            if (resolution.get_boolean_member ("is_live") || streams.get_length () != 1)
                throw new IOError.NOT_SUPPORTED ("Preload requires a single audio stream");
            var stream = streams.get_object_element (0);
            if (stream.get_string_member ("video_codec") != "none")
                throw new IOError.NOT_SUPPORTED ("Preload requires direct audio");
            publish_opening (item.id, new PreloadedSong (resolution, ""));
            var transfer = new Cancellable ();
            ulong handler = cancel.connect (() => { transfer.cancel (); });
            uint deadline = Timeout.add_seconds (60, () => { transfer.cancel (); return Source.REMOVE; });
            File? file = null;
            PreloadDirectory? target_directory = null;
            try {
                NetworkProxy.configure_session (session);
                var message = new Soup.Message ("GET", stream.get_string_member ("url"));
                message.add_flags (Soup.MessageFlags.NO_REDIRECT);
                var headers = stream.get_object_member ("headers");
                foreach (string name in headers.get_members ())
                    message.request_headers.replace (name, headers.get_string_member (name));
                var input = yield session.send_async (message, Priority.LOW, transfer);
                try {
                    string type = message.response_headers.get_content_type (null) ?? "";
                    if (message.status_code != 200 || message.response_headers.get_content_length () > MAX_SONG_BYTES ||
                        !(type.has_prefix ("audio/") || type.has_prefix ("video/") || type == "application/octet-stream"))
                        throw new IOError.INVALID_DATA ("Audio response unavailable");
                    FileIOStream output;
                    if (directory == null) directory = yield PreloadDirectory.open ();
                    target_directory = directory;
                    transfer.set_error_if_cancelled ();
                    file = Storage.FileSafety.local_file (Path.build_filename (target_directory.path, Uuid.string_random () + ".audio"));
                    output = yield file.create_readwrite_async (FileCreateFlags.PRIVATE, Priority.LOW, transfer);
                    bool output_closed = false;
                    try {
                        int64 expected = message.response_headers.get_one ("Content-Length") == null ? -1 : message.response_headers.get_content_length ();
                        yield copy_audio (input, output.output_stream, transfer, expected);
                        yield output.output_stream.flush_async (Priority.LOW, transfer);
                        yield output.close_async (Priority.LOW, transfer);
                        output_closed = true;
                    }
                    finally {
                        if (!output_closed) { try { yield output.close_async (Priority.LOW, null); } catch (Error ignored) {} }
                    }
                } finally { try { yield input.close_async (Priority.LOW, null); } catch (Error ignored) {} }
                transfer.set_error_if_cancelled ();
                var song = new PreloadedSong (resolution, file.get_path (), target_directory);
                file = null;
                return song;
            } finally {
                var source = MainContext.default ().find_source_by_id (deadline);
                if (source != null) source.destroy ();
                if (handler != 0) cancel.disconnect (handler);
                if (file != null) { try { yield file.delete_async (Priority.LOW, null); } catch (Error ignored) {} }
            }
        }

        public async void close () {
            closing = true; suspend ();
            while (working) {
                Timeout.add (10, () => { close.callback (); return Source.REMOVE; }); yield;
            }
            ready.remove_all (); session.abort ();
            directory = null;
        }
    }
}
