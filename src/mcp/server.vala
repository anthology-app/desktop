namespace Anthology {
    public class McpServer : Object {
        private Storage.Library library;
        private PlaybackCoordinator coordinator;
        private DownloadManager downloads;
        private McpTools tools;
        private LibraryService saved;
        private ulong library_handler;
        private ulong playlist_handler;
        private ulong seek_handler;
        private ulong frame_handler;
        private ulong transport_handler;
        public const int PLAYBACK = 1;
        public const int LIBRARY = 2;
        public const int DOWNLOADS = 4;
        public const int HISTORY = 8;
        public const int FULL = PLAYBACK | LIBRARY | DOWNLOADS | HISTORY;
        public int permissions { get { return tools.permissions; } }
        private SocketService? listener;
        private GenericSet<McpSession> sessions = new GenericSet<McpSession> (direct_hash, direct_equal);
        private bool closing;
        private signal void shutdown_progress ();
        private ulong playback_handler;
        private ulong downloads_handler;
        private ulong progress_handler;
        private uint resource_timer;
        private GenericSet<string> changed_resources = new GenericSet<string> (str_hash, str_equal);
        public bool enabled { get; private set; }
        public bool changing { get; private set; }
        private const string SETTING = "mcp_enabled";

        public McpServer (PlaybackCoordinator coordinator, Provider provider, LibraryService saved, DownloadManager downloads) {
            library = coordinator.library;
            this.coordinator = coordinator;
            this.downloads = downloads;
            this.saved = saved;
            tools = new McpTools (coordinator, provider, saved, downloads);
        }

        internal static UnixSocketAddress address () {
            string runtime = Checksum.compute_for_string (ChecksumType.SHA256, Environment.get_user_runtime_dir ());
            string name = "com.vysp3r.Anthology.MCP." + ((uint) Posix.geteuid ()).to_string () + "." + runtime.substring (0, 16);
            return new UnixSocketAddress.with_type (name, name.length, UnixSocketAddressType.ABSTRACT);
        }

        internal static bool same_user (SocketConnection connection) throws Error {
            return connection.socket.get_credentials ().get_unix_user () == Posix.geteuid ();
        }

        public async void restore (Cancellable? cancel = null) throws Error {
            if (closing || changing || enabled) return;
            changing = true;
            try {
                bool restore_enabled = false;
                int mask = 0;
                yield library.run ((r) => {
                    restore_enabled = r.state.setting (SETTING) == "true";
                    string stored = r.state.setting ("mcp_permissions");
                    if (!int.try_parse (stored, out mask) || mask < 0 || mask > FULL || mask.to_string () != stored)
                        mask = 0;
                }, cancel);
                tools.permissions = mask;
                notify_property ("permissions");
                if (restore_enabled && !closing) {
                    start_listener ();
                    enabled = true;
                }
            } finally { changing = false; shutdown_progress (); }
        }

        public async void set_permissions (int mask) throws Error {
            if (mask < 0 || mask > FULL) throw new IOError.INVALID_ARGUMENT ("Invalid MCP permissions");
            if (changing || closing) throw new IOError.BUSY ("MCP configuration in progress");
            if (mask == permissions) return;
            changing = true;
            // Revoke open sessions before saving, including pending reads and subscriptions.
            foreach (var session in sessions.get_values ()) session.stop ();
            tools.clear ();
            try {
                yield library.run ((r) => { r.state.set_setting ("mcp_permissions", mask.to_string ()); });
                tools.permissions = mask;
                notify_property ("permissions");
            } finally { changing = false; shutdown_progress (); }
        }

        public async void configure (bool value) throws Error {
            if (closing || changing || enabled == value) return;
            changing = true;
            try {
                if (value) {
                    start_listener ();
                    try { yield save (true); }
                    catch (Error e) { stop_listener (); throw e; }
                    if (!closing) enabled = true;
                } else {
                    stop_listener ();
                    enabled = false;
                    yield save (false);
                }
            } finally { changing = false; shutdown_progress (); }
        }

        private async void save (bool value) throws Error {
            yield library.run ((r) => { r.state.set_setting (SETTING, value ? "true" : "false"); });
        }

        private void start_listener () throws Error {
            var service = new SocketService ();
            service.add_address (address (), SocketType.STREAM, SocketProtocol.DEFAULT, null, null);
            service.incoming.connect ((connection) => {
                try {
                    if (enabled && !closing && !changing && sessions.length < 16 && same_user (connection)) {
                        var session = new McpSession (connection, tools);
                        sessions.add (session);
                        session.run.begin ((obj, result) => {
                            session.run.end (result);
                            sessions.remove (session);
                            shutdown_progress ();
                        });
                    }
                } catch (Error e) { /* Reject peers without verifiable credentials. */ }
                return true;
            });
            listener = service;
            playback_handler = coordinator.changed.connect (() => {
                mark_resource_changed (McpTools.PLAYBACK_URI);
                mark_resource_changed (McpTools.MUSIC_QUEUE_URI);
                mark_resource_changed (McpTools.VIDEO_QUEUE_URI);
            });
            seek_handler = coordinator.seeked.connect (() => { playback_changed (); });
            frame_handler = coordinator.backend.first_video_frame.connect (playback_changed);
            transport_handler = coordinator.backend.transport_changed.connect (playback_changed);
            library_handler = saved.changed.connect (() => { library_changed (); });
            playlist_handler = saved.playlist_changed.connect ((mode, id) => { library_changed (mode, id); });
            downloads_handler = downloads.changed.connect (download_changed);
            progress_handler = downloads.progress_changed.connect (() => { download_changed (); });
        }

        private void playback_changed () {
            tools.playback_events++;
            mark_resource_changed (McpTools.PLAYBACK_URI);
        }

        private void library_changed (string? mode = null, string? id = null) {
            tools.library_revision++;
            if (mode != "video") mark_resource_changed (McpTools.MUSIC_LIBRARY_URI);
            if (mode != "music") mark_resource_changed (McpTools.VIDEO_LIBRARY_URI);
            if (id != null) mark_resource_changed (McpTools.PLAYLIST_PREFIX + id);
            else sessions.foreach ((session) => { session.mark_playlists (schedule_notification); });
        }

        private void download_changed () {
            tools.downloads_revision++;
            mark_resource_changed (McpTools.DOWNLOADS_URI);
        }

        private void mark_resource_changed (string uri) {
            bool subscribed = false;
            sessions.foreach ((session) => { if (session.subscribed (uri)) subscribed = true; });
            if (subscribed) schedule_notification (uri);
        }

        private void schedule_notification (string uri) {
            changed_resources.add (uri);
            if (resource_timer != 0) return;
            resource_timer = Timeout.add (250, () => {
                resource_timer = 0;
                changed_resources.foreach ((changed) => {
                    string version = tools.resource_version (changed);
                    sessions.foreach ((session) => { session.resource_changed (changed, version); });
                });
                changed_resources.remove_all ();
                return Source.REMOVE;
            });
        }

        private void stop_listener () {
            if (listener != null) {
                listener.stop ();
                listener.close ();
                listener = null;
                coordinator.disconnect (playback_handler);
                coordinator.disconnect (seek_handler);
                coordinator.backend.disconnect (frame_handler);
                coordinator.backend.disconnect (transport_handler);
                saved.disconnect (library_handler);
                saved.disconnect (playlist_handler);
                downloads.disconnect (downloads_handler);
                downloads.disconnect (progress_handler);
            }
            if (resource_timer != 0) { Source.remove (resource_timer); resource_timer = 0; }
            changed_resources.remove_all ();
            foreach (var session in sessions.get_values ()) session.stop ();
            tools.clear ();
        }

        public async void close () {
            closing = true;
            stop_listener ();
            while (changing || sessions.length > 0) {
                ulong handler = shutdown_progress.connect (() => { close.callback (); });
                yield;
                disconnect (handler);
            }
        }
    }

    // OpenCode launches a new stdio process. The running desktop app owns its
    // settings, requests and playback, with a same-user local socket between them.
    public class McpStdio : Object {
        private Cancellable cancel = new Cancellable ();

        private static void broken_pipe (int signum) {}

        public static int run () {
            Posix.sigaction_t ignore = {};
            ignore.sa_handler = broken_pipe;
            Posix.sigemptyset (out ignore.sa_mask);
            Posix.sigaction (Posix.Signal.PIPE, ignore, null);
            var bridge = new McpStdio ();
            var loop = new MainLoop ();
            int status = 0;
            bridge.connect_streams.begin ((obj, result) => {
                try { bridge.connect_streams.end (result); }
                catch (Error e) {
                    stderr.printf ("Anthology MCP is unavailable. Open Anthology and enable its MCP server in Preferences.\n");
                    status = 1;
                }
                loop.quit ();
            });
            loop.run ();
            return status;
        }

        private async void connect_streams () throws Error {
            var client = new SocketClient ();
            client.enable_proxy = false;
            var connection = yield client.connect_async (McpServer.address (), cancel);
            if (!McpServer.same_user (connection)) throw new IOError.PERMISSION_DENIED ("Unexpected local peer");
            copy_input.begin (connection);
            try {
                var output = new UnixOutputStream (Posix.STDOUT_FILENO, false);
                yield output.splice_async (connection.input_stream, OutputStreamSpliceFlags.NONE, Priority.DEFAULT, cancel);
            } catch (IOError e) {
                if (!(e is IOError.CANCELLED || e is IOError.BROKEN_PIPE)) throw e;
            } finally {
                cancel.cancel ();
                try { connection.socket.close (); } catch (Error e) {}
            }
        }

        private async void copy_input (SocketConnection connection) {
            try {
                var input = new UnixInputStream (Posix.STDIN_FILENO, false);
                yield connection.output_stream.splice_async (input, OutputStreamSpliceFlags.NONE, Priority.DEFAULT, cancel);
                connection.socket.shutdown (false, true);
            } catch (Error e) { cancel.cancel (); }
        }
    }
}
