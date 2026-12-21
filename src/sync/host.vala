namespace Anthology.SyncCrypto {
    [CCode (cname = "anthology_sync_new_identity", cheader_filename = "sync/crypto.h")]
    public extern string new_identity () throws Error;
    [CCode (cname = "anthology_sync_fingerprint", cheader_filename = "sync/crypto.h")]
    public extern string fingerprint (string pem) throws Error;
    [CCode (cname = "anthology_sync_random_secret", cheader_filename = "sync/crypto.h")]
    public extern string random_secret () throws Error;
    [CCode (cname = "anthology_sync_equal_secret", cheader_filename = "sync/crypto.h")]
    public extern bool equal_secret (string a, string b);
}

namespace Anthology {
    [CCode (cname = "anthology_sync_interface_addresses", cheader_filename = "sync/network.h", array_length = false, array_null_terminated = true)]
    private extern string[] sync_interface_addresses ();

    internal class SyncRequest : Object {
        public string? device;
        public uint deadline;
        public bool expired;
        public bool authenticated;
        public Cancellable cancel = new Cancellable ();
    }

    private class SyncSequenceRange : Object {
        public int64 first;
        public int64 last;
        public SyncSequenceRange (int64 sequence) { first = last = sequence; }
    }

    internal class SyncTransferProgress : Object {
        public int64 sent { get; private set; }
        public int64 confirmed { get; private set; }
        public int64 remaining { get; private set; }
        public int64 updated { get; private set; }
        private int64 read_cursor;
        private int64 acknowledged_cursor;
        private Queue<SyncSequenceRange> outstanding = new Queue<SyncSequenceRange> ();

        public void update (int64 ack, int64 next, int64[] sequences, int64 remaining) {
            acknowledged_cursor = int64.max (acknowledged_cursor, ack);
            while (!outstanding.is_empty ()) {
                var range = outstanding.peek_head ();
                if (range.first > acknowledged_cursor) break;
                int64 end = int64.min (range.last, acknowledged_cursor);
                int64 count = end - range.first + 1;
                sent -= count; confirmed += count;
                if (end == range.last) outstanding.pop_head ();
                else range.first = end + 1;
            }
            // Retransmissions may overlap earlier pages. Filtered journal gaps
            // advance the read cursor without contributing to the update count.
            if (next < read_cursor) return;
            int64 seen = int64.max (read_cursor, acknowledged_cursor);
            foreach (int64 sequence in sequences) {
                if (sequence <= seen) continue;
                var range = outstanding.peek_tail ();
                if (range != null && range.last + 1 == sequence) range.last = sequence;
                else outstanding.push_tail (new SyncSequenceRange (sequence));
                sent++;
            }
            read_cursor = next;
            this.remaining = remaining;
            if (sequences.length > 0 || remaining > 0) updated = get_monotonic_time ();
        }
    }

    // HTTPS lives on the application context; every database operation
    // goes through Library.run. The protocol engine has no dependency on this host.
    public class SyncHost : Object {
        public const uint PORT = 47831;
        public const int MAX_BODY = 1024 * 1024;
        public const int MAX_CONNECTIONS = 8;
        public bool enabled { get; private set; }
        public bool available { get; private set; }
        public bool share_history { get; private set; }
        public bool share_resume { get; private set; }
        public bool busy { get; private set; }
        public bool pairing_active { get { return pairing_secret != null && get_monotonic_time () <= pairing_deadline; } }
        public string error { get; private set; default = ""; }
        public string fingerprint { get; private set; default = ""; }
        public uint port { get; private set; default = PORT; }
        public Json.Object status { get; private set; default = new Json.Object (); }
        public Json.Array devices { get; private set; default = new Json.Array (); }
        public signal void changed ();
        public signal void incoming_committed ();
        private Storage.Library library;
        private Soup.Server? server;
        private Cancellable lifetime = new Cancellable ();
        private HashTable<Soup.ServerMessage, SyncRequest> requests = new HashTable<Soup.ServerMessage, SyncRequest> (direct_hash, direct_equal);
        private HashTable<string, SyncTransferProgress> transfers = new HashTable<string, SyncTransferProgress> (str_hash, str_equal);
        private string? pairing_secret;
        private int64 pairing_deadline;
        private uint pairing_timer;
        private uint status_timer;
        private int pairing_attempts;
        private int64 attempts_window;
        private bool closing;
        private int active_work;
        private File? checkpoint_file;
        private bool saving_checkpoint;
        private uint preferred_port = PORT;
        private bool restored_port;

        public SyncHost (Storage.Library library) { this.library = library; }

        internal SyncTransferProgress? transfer_progress (string device) {
            return transfers.lookup (device);
        }

        private void update_transfer (string device, Json.Object response, int64[] sequences, int64 ack) {
            bool reset = response.get_boolean_member ("reset");
            var progress = reset ? null : transfers.lookup (device);
            if (progress == null) progress = new SyncTransferProgress ();
            progress.update (ack, response.get_int_member ("cursor"), sequences, response.get_int_member ("remaining"));
            if (progress.sent == 0 && progress.remaining == 0 && !response.get_boolean_member ("more"))
                transfers.remove (device);
            else transfers.insert (device, progress);
            changed ();
        }

        public async void restore () {
            busy = true; active_work++; changed ();
            try {
                yield refresh ();
                if (enabled) yield start ();
            } catch (Error e) { error = _("Could not read sync settings. Restart Anthology and try again."); changed (); }
            finally { busy = false; active_work--; changed (); }
        }

        public async void refresh () throws Error {
            Json.Object? state = null; Json.Array? paired = null;
            yield library.run ((r) => { state = r.sync.status (); state.set_int_member ("pending", r.host.pending ()); paired = r.host.devices (); }, lifetime);
            status = state; devices = paired;
            enabled = state.get_boolean_member ("enabled");
            share_history = state.get_boolean_member ("share_history");
            share_resume = state.get_boolean_member ("share_resume");
            changed ();
        }

        public async void configure (bool enabled, bool history, bool resume) throws Error {
            if (busy || closing) throw new IOError.BUSY ("Sync settings are busy");
            busy = true; changed ();
            try {
                // Stop accepting requests before committing disabled state.
                if (!enabled) stop_listening ();
                else if (history != share_history || resume != share_resume) transfers.remove_all ();
                yield library.run ((r) => { r.sync.set_enabled (enabled, history, resume); }, lifetime);
                yield refresh ();
                if (enabled && !available) yield start ();
            } finally { busy = false; changed (); }
        }

        private async string create_identity () throws Error {
            string? pem = null;
            var task = new Task (this, lifetime, (source, result) => { create_identity.callback (); });
            var thread = new Thread<void*>.try ("sync-identity", () => {
                try { pem = SyncCrypto.new_identity (); task.return_boolean (true); }
                catch (Error e) { task.return_error (e); }
                return null;
            });
            yield; thread.join (); task.propagate_boolean ();
            return pem;
        }

        private async string load_identity () throws Error {
            var schema = new Secret.Schema ("com.vysp3r.Anthology.Sync", Secret.SchemaFlags.NONE,
                "host", Secret.SchemaAttributeType.STRING, null);
            string? pem = yield Secret.password_lookup (schema, lifetime, "host", "desktop", null);
            if (pem == null) {
                pem = yield create_identity ();
                if (!(yield Secret.password_store (schema, Secret.COLLECTION_DEFAULT, _("Anthology sync host identity"),
                        pem, lifetime, "host", "desktop", null)))
                    throw new IOError.FAILED ("The desktop keyring could not protect the host identity");
            }
            return pem;
        }

        private async void start () {
            try {
                string pem = yield load_identity ();
                if (!enabled || closing) return;
                yield prepare_checkpoint ();
                start_with_identity (pem, preferred_port, false, true);
                yield save_checkpoint ();
            } catch (Error e) {
                stop_listening ();
                error = _("Could not start sync. Unlock the desktop keyring and allow local network access.");
                changed ();
            }
        }

        private async void prepare_checkpoint (string? test_path = null) throws Error {
            string directory = test_path == null ? Path.build_filename (Environment.get_user_state_dir (), "anthology") : Path.get_dirname (test_path);
            if (DirUtils.create_with_parents (directory, 0700) != 0 || FileUtils.chmod (directory, 0700) != 0)
                throw new IOError.FAILED ("Cannot protect sync recovery state");
            checkpoint_file = Storage.FileSafety.local_file (test_path ?? Path.build_filename (directory, "sync-host-head.json"));
            Json.Object? previous = null;
            try {
                uint8[] bytes; string? etag;
                yield checkpoint_file.load_contents_async (lifetime, out bytes, out etag);
                if (bytes.length > 4096) throw new IOError.INVALID_DATA ("Invalid sync recovery state");
                var parser = new Json.Parser (); parser.load_from_data ((string) bytes, bytes.length);
                if (parser.get_root ().get_node_type () == Json.NodeType.OBJECT) previous = parser.get_root ().get_object ();
            } catch (IOError.NOT_FOUND e) {} catch (Json.ParserError e) {}
            if (previous != null && previous.has_member ("port") && previous.get_member ("port").get_value_type () == typeof (int64)) {
                int64 saved_port = previous.get_int_member ("port");
                if (saved_port >= 1024 && saved_port <= 65535) { preferred_port = (uint) saved_port; restored_port = true; }
            }
            yield library.run ((r) => { r.host.verify_checkpoint (previous); }, lifetime);
            yield save_checkpoint ();
        }

        private async void save_checkpoint () throws Error {
            if (checkpoint_file == null) return;
            while (saving_checkpoint) { Timeout.add (10, () => { save_checkpoint.callback (); return Source.REMOVE; }); yield; }
            saving_checkpoint = true;
            try {
            Json.Object? head = null;
            yield library.run ((r) => { head = r.host.head (); }, lifetime);
            head.set_int_member ("port", preferred_port);
            var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (head);
            string contents = Json.to_string (node, false);
            yield write_checkpoint (checkpoint_file.get_path (), contents);
            } finally { saving_checkpoint = false; }
        }

        private async void write_checkpoint (string path, string contents) throws Error {
            var task = new Task (this, lifetime, (source, response) => { write_checkpoint.callback (); });
            var thread = new Thread<void*>.try ("sync-recovery", () => {
                try {
                    FileUtils.set_contents_full (path, contents, -1,
                        FileSetContentsFlags.CONSISTENT | FileSetContentsFlags.DURABLE, 0600);
                    task.return_boolean (true);
                } catch (Error e) { task.return_error (e); }
                return null;
            });
            yield; thread.join (); task.propagate_boolean ();
        }

        // An ephemeral, loopback-only host for synthetic transport tests. It never
        // reads or replaces the user's keyring identity.
        public void start_test_host (string pem, uint requested_port = 0, bool allow_fallback = false) throws Error {
            if (!enabled) throw new IOError.PERMISSION_DENIED ("Sync is disabled");
            start_with_identity (pem, requested_port, true, allow_fallback);
        }

        public async void start_test_host_with_checkpoint (string pem, string path) throws Error {
            if (!enabled || !Path.is_absolute (path)) throw new IOError.PERMISSION_DENIED ("Enable sync and use a private fixture path");
            yield prepare_checkpoint (path);
            start_with_identity (pem, restored_port ? preferred_port : 0, true, true);
            yield save_checkpoint ();
        }

        private void start_with_identity (string pem, uint requested_port, bool loopback, bool allow_fallback = false) throws Error {
            stop_listening ();
            fingerprint = SyncCrypto.fingerprint (pem);
            var cert = new TlsCertificate.from_pem (pem, -1);
            server = new Soup.Server ("server-header", "Anthology Sync", "tls-certificate", cert, null);
            server.request_started.connect (request_started);
            server.request_finished.connect (request_finished);
            server.request_aborted.connect (request_finished);
            server.add_early_handler (null, early_request);
            server.add_handler (null, complete_request);
            try {
                if (loopback) server.listen_local (requested_port, Soup.ServerListenOptions.HTTPS);
                else server.listen_all (requested_port, Soup.ServerListenOptions.HTTPS);
            } catch (IOError.ADDRESS_IN_USE e) {
                if (!allow_fallback) throw e;
                // Binding port zero lets the OS select and reserve a free port
                // atomically, without a separate check that could race.
                server.disconnect ();
                if (loopback) server.listen_local (0, Soup.ServerListenOptions.HTTPS);
                else server.listen_all (0, Soup.ServerListenOptions.HTTPS);
            }
            var uris = server.get_uris ();
            port = (uint) uris.data.get_port ();
            preferred_port = port;
            available = true; error = "";
            status_timer = Timeout.add_seconds (15, () => { refresh_quietly.begin (); return Source.CONTINUE; });
            changed ();
        }

        private async void refresh_quietly () {
            if (closing || !enabled) return;
            try { yield refresh (); } catch (Error ignored) {}
        }

        public static bool local_address (InetAddress address) {
            if (address.get_is_loopback () || address.get_is_link_local ()) return true;
            unowned uint8[] bytes = address.to_bytes ();
            if (address.family == SocketFamily.IPV4)
                return bytes[0] == 10 || (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
                    (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127);
            return address.family == SocketFamily.IPV6 && (bytes[0] & 0xfe) == 0xfc;
        }

        public string[] pairing_addresses () {
            string[] addresses = {};
            foreach (string value in sync_interface_addresses ()) {
                var address = new InetAddress.from_string (value);
                // Loopback points at Android itself, and link-local IPv6 needs the
                // peer's interface scope. Neither belongs in an automatic code.
                if (address == null || !local_address (address) || address.get_is_loopback () ||
                    (address.family == SocketFamily.IPV6 && address.get_is_link_local ())) continue;
                string url = "https://" + (address.family == SocketFamily.IPV6 ? "[" + value + "]" : value) + ":" + port.to_string ();
                if (!(url in addresses)) addresses += url;
            }
            return addresses;
        }

        private void request_started (Soup.ServerMessage message) {
            var request = new SyncRequest ();
            requests.insert (message, request);
            var remote = message.get_remote_address () as InetSocketAddress;
            if (requests.size () > MAX_CONNECTIONS || active_work >= MAX_CONNECTIONS || remote == null || !local_address (remote.address)) {
                close_socket (message); return;
            }
            request.deadline = Timeout.add_seconds (20, () => {
                request.deadline = 0; request.expired = true; request.cancel.cancel (); close_socket (message); return Source.REMOVE;
            });
        }

        private void request_finished (Soup.ServerMessage message) {
            var request = requests.lookup (message);
            if (request != null && request.deadline != 0) { Source.remove (request.deadline); request.deadline = 0; }
            if (request != null) { request.expired = true; request.cancel.cancel (); }
            requests.remove (message);
        }

        private void close_socket (Soup.ServerMessage message) {
            var socket = message.get_socket ();
            if (socket != null) { try { socket.close (); } catch (Error ignored) {} }
            request_finished (message);
        }

        private static void reply_error (Soup.ServerMessage message, uint code, string reason) {
            var object = new Json.Object (); object.set_int_member ("version", 1); object.set_string_member ("error", reason);
            string kind = "request_failed";
            if (reason.contains ("version")) kind = "version_mismatch";
            else if (reason.contains ("another library")) kind = "group_mismatch";
            else if (code == 403) kind = "pairing_invalid";
            else if (code == 401) kind = "unauthorized";
            else if (code == 413) kind = "payload_too_large";
            else if (code == 429) kind = "rate_limited";
            else if (code == 400) kind = "invalid_batch";
            else if (code == 503) kind = "host_unavailable";
            object.set_string_member ("code", kind);
            reply (message, code, object);
        }

        private static void reply (Soup.ServerMessage message, uint code, Json.Object object) {
            var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (object);
            string body = Json.to_string (node, false);
            message.get_response_headers ().replace ("Cache-Control", "no-store");
            message.get_response_headers ().replace ("Connection", "close");
            message.set_status (code, null);
            message.set_response ("application/json", Soup.MemoryUse.COPY, body.data);
        }

        private void early_request (Soup.Server ignored, Soup.ServerMessage message, string path, HashTable<string,string>? query) {
            var request = requests.lookup (message);
            if (request == null || request.expired || !enabled || !available) { reply_error (message, 503, "Host unavailable"); return; }
            if (message.get_method () != "POST") { reply_error (message, 405, "Use POST"); return; }
            if (!(path in new string[] {"/sync/v1/pair", "/sync/v1/exchange", "/sync/v1/disconnect"})) {
                reply_error (message, 404, "Unsupported protocol endpoint"); return;
            }
            var headers = message.get_request_headers ();
            // Refuse streaming/chunked uploads: size is bounded before body allocation.
            int64 length = headers.get_content_length ();
            if (headers.get_encoding () != Soup.Encoding.CONTENT_LENGTH || length <= 0 || length > MAX_BODY) {
                reply_error (message, 413, "Request must have a bounded Content-Length (at most 1 MiB)"); return;
            }
            if (headers.get_one ("Content-Encoding") != null || headers.get_one ("Content-Type") != "application/json") {
                reply_error (message, 415, "Use uncompressed application/json"); return;
            }
            if (path == "/sync/v1/pair") {
                int64 now = get_monotonic_time ();
                if (pairing_secret == null || now > pairing_deadline) { reply_error (message, 403, "Pairing expired; create a new code on the desktop"); return; }
                if (now - attempts_window > 60 * 1000000) { pairing_attempts = 0; attempts_window = now; }
                if (++pairing_attempts > 8) { reply_error (message, 429, "Too many pairing attempts; wait one minute"); return; }
                request.authenticated = true;
            } else {
                string? authorization = headers.get_one ("Authorization");
                if (authorization == null || !authorization.has_prefix ("Bearer ") || authorization.length != 71) {
                    reply_error (message, 401, "Pair this device again or check whether it was disconnected"); return;
                }
                server.pause_message (message);
                authenticate.begin (message, request, authorization.substring (7));
            }
        }

        private async void authenticate (Soup.ServerMessage message, SyncRequest request, string credential) {
            active_work++;
            try {
                string hash = Checksum.compute_for_string (ChecksumType.SHA256, credential);
                string? device = null;
                yield library.run ((r) => { device = r.host.authenticate (hash); }, request.cancel);
                if (request.expired || closing || !enabled) return;
                if (device == null) reply_error (message, 401, "Device credential revoked or unknown; pair again");
                else { request.device = device; request.authenticated = true; }
            } catch (Error e) { if (!request.expired) reply_error (message, 503, "Library unavailable; retry later"); }
            finally { if (!request.expired) server.unpause_message (message); active_work--; }
        }

        private void complete_request (Soup.Server ignored, Soup.ServerMessage message, string path, HashTable<string,string>? query) {
            var request = requests.lookup (message);
            if (request == null || !request.authenticated || request.expired || !enabled) {
                reply_error (message, 401, "Authentication required"); return;
            }
            server.pause_message (message);
            process_request.begin (message, request, path);
        }

        private async void process_request (Soup.ServerMessage message, SyncRequest request, string path) {
            active_work++;
            bool committed = false;
            try {
                var body = message.get_request_body ();
                if (body.length <= 0 || body.length > MAX_BODY) throw new IOError.INVALID_DATA ("Invalid request size");
                var object = yield parse_request (body.flatten (), request.cancel);
                request.cancel.set_error_if_cancelled ();
                if (!object.has_member ("version") || object.get_member ("version").get_value_type () != typeof (int64) || object.get_int_member ("version") != 1) {
                    reply_error (message, 409, "Sync protocol version mismatch; update both apps"); return;
                }
                Json.Object? response = null;
                int64[] sequences = {};
                int64 acknowledged = 0;
                string credential_hash = request.device == null ? "" : Checksum.compute_for_string (ChecksumType.SHA256,
                    message.get_request_headers ().get_one ("Authorization").substring (7));
                if (path == "/sync/v1/pair") {
                    if (!object.has_member ("secret") || object.get_member ("secret").get_value_type () != typeof (string) ||
                        pairing_secret == null || get_monotonic_time () > pairing_deadline ||
                        !SyncCrypto.equal_secret (pairing_secret, object.get_string_member ("secret"))) {
                        reply_error (message, 403, "Pairing code expired or invalid; create a new code on the desktop"); return;
                    }
                    string id = required_string (object, "device_id", 64);
                    string name = required_string (object, "device_name", 128);
                    // Reserve the one-use secret before yielding to the database.
                    pairing_secret = null;
                    string credential = SyncCrypto.random_secret ();
                    string hash = Checksum.compute_for_string (ChecksumType.SHA256, credential);
                    yield library.run ((r) => {
                        r.host.register_device (id, name, hash);
                        response = r.sync.status ();
                    }, request.cancel);
                    response.set_string_member ("device_id", id); response.set_string_member ("token", credential);
                    response.set_int_member ("version", 1);
                } else if (path == "/sync/v1/disconnect") {
                    yield library.run ((r) => {
                        if (r.host.authenticate (credential_hash) != request.device)
                            throw new IOError.PERMISSION_DENIED ("Device revoked");
                        r.host.revoke_device (request.device);
                    }, request.cancel);
                    transfers.remove (request.device);
                    response = new Json.Object (); response.set_int_member ("version", 1); response.set_boolean_member ("ok", true);
                } else {
                    yield library.run_timed ((r) => {
                        // A device may have been revoked after headers were authenticated.
                        if (r.host.authenticate (credential_hash) != request.device)
                            throw new IOError.PERMISSION_DENIED ("Device revoked");
                        response = r.sync.exchange (object, request.device, out sequences, out acknowledged);
                    }, request.cancel, "sync");
                    if (!closing) { library.history_changed (); library.activity_changed ("*", "video"); library.activity_changed ("*", "music"); incoming_committed (); }
                }
                committed = true;
                yield save_checkpoint ();
                if (!request.expired) {
                    if (path == "/sync/v1/exchange") update_transfer (request.device, response, sequences, acknowledged);
                    reply (message, 200, response);
                }
                if (!closing) refresh_quietly.begin ();
            } catch (Error e) {
                if (!request.expired) {
                    if (committed) reply_error (message, 503, "Changes were saved, but the acknowledgement could not be recorded. Retry safely; if pairing was interrupted, create a new code.");
                    else if (e is IOError.PERMISSION_DENIED) reply_error (message, 401, "Device disconnected; pair again");
                    else if (e is Storage.SyncError.VERSION) reply_error (message, 409, "Sync protocol version mismatch; update both apps");
                    else if (e is Storage.SyncError.GROUP) reply_error (message, 409, "This pairing belongs to another library group. Forget it and pair with this desktop again.");
                    else if (e is Storage.SyncError.LIMIT) reply_error (message, 413, "Sync batch exceeds the protocol limits; reduce its size");
                    else reply_error (message, 400, "Sync batch rejected; no changes were applied. Check protocol and pairing, then retry.");
                }
            } finally { if (!request.expired) server.unpause_message (message); active_work--; }
        }

        private async Json.Object parse_request (Bytes bytes, Cancellable cancel) throws Error {
            Json.Object? result = null;
            var task = new Task (this, cancel, (source, response) => { parse_request.callback (); });
            var thread = new Thread<void*>.try ("sync-json", () => {
                try {
                    // Check nesting before the JSON parser can recurse into input.
                    bool quoted = false, escaped = false; int depth = 0;
                    foreach (uint8 ch in bytes.get_data ()) {
                        if (quoted) {
                            if (escaped) escaped = false;
                            else if (ch == '\\') escaped = true;
                            else if (ch == '"') quoted = false;
                        } else if (ch == '"') quoted = true;
                        else if (ch == '{' || ch == '[') {
                            if (++depth > 48) throw new IOError.INVALID_DATA ("JSON nesting exceeds protocol limit");
                        } else if (ch == '}' || ch == ']') depth--;
                    }
                    cancel.set_error_if_cancelled ();
                    var parser = new Json.Parser ();
                    parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
                    if (parser.get_root () == null || parser.get_root ().get_node_type () != Json.NodeType.OBJECT)
                        throw new IOError.INVALID_DATA ("Expected a JSON object");
                    result = parser.get_root ().get_object ();
                    task.return_boolean (true);
                } catch (Error e) { task.return_error (e); }
                return null;
            });
            yield; thread.join (); task.propagate_boolean (); return result;
        }

        private static string required_string (Json.Object object, string key, int maximum) throws Error {
            if (!object.has_member (key) || object.get_member (key).get_value_type () != typeof (string))
                throw new IOError.INVALID_DATA ("Missing identity");
            string value = object.get_string_member (key);
            if (value.strip ().length == 0 || value.length > maximum) throw new IOError.INVALID_DATA ("Invalid identity");
            return value;
        }

        public string create_pairing (string address, int valid_seconds = 300) throws Error {
            if (valid_seconds < 1 || valid_seconds > 300) throw new IOError.INVALID_ARGUMENT ("Invalid pairing lifetime");
            if (!enabled || !available) throw new IOError.NOT_CONNECTED ("Enable the sync host first");
            var uri = Uri.parse (address, UriFlags.NONE);
            string? hostname = uri.get_host ();
            var literal = hostname != null ? new InetAddress.from_string (hostname) : null;
            if (address.length > 256 || uri.get_scheme () != "https" || hostname == null || hostname == "" || uri.get_userinfo () != null ||
                uri.get_port () == 0 ||
                (literal != null && (literal.get_is_any () || literal.get_is_multicast () || !local_address (literal))) ||
                uri.get_query () != null || uri.get_fragment () != null || !(uri.get_path () in new string[] {"", "/"}))
                throw new IOError.INVALID_ARGUMENT ("Enter an HTTPS computer address, for example https://192.168.1.10:47831");
            pairing_secret = SyncCrypto.random_secret ();
            pairing_deadline = get_monotonic_time () + valid_seconds * 1000000;
            if (pairing_timer != 0) Source.remove (pairing_timer);
            pairing_timer = Timeout.add_seconds (valid_seconds, () => { pairing_timer = 0; pairing_secret = null; changed (); return Source.REMOVE; });
            return "anthology-sync://pair?address=" + Uri.escape_string (address, null, false) +
                "&fingerprint=" + fingerprint + "&secret=" + pairing_secret;
        }

        public async void revoke (string id) throws Error {
            yield library.run ((r) => { r.host.revoke_device (id); }, lifetime);
            transfers.remove (id);
            yield refresh ();
        }

        private void stop_listening () {
            pairing_secret = null;
            if (pairing_timer != 0) { Source.remove (pairing_timer); pairing_timer = 0; }
            if (status_timer != 0) { Source.remove (status_timer); status_timer = 0; }
            foreach (var message in requests.get_keys ()) {
                var request = requests.lookup (message); request.expired = true; request.cancel.cancel ();
                if (request.deadline != 0) { Source.remove (request.deadline); request.deadline = 0; }
            }
            if (server != null) { server.disconnect (); server = null; }
            requests.remove_all ();
            transfers.remove_all ();
            available = false;
        }

        public async void close () {
            closing = true; stop_listening (); lifetime.cancel ();
            while (active_work > 0) { Timeout.add (10, () => { close.callback (); return Source.REMOVE; }); yield; }
        }
    }
}
