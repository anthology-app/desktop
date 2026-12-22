namespace Anthology {
    internal errordomain McpError { INVALID, UNKNOWN_TOOL, FAILED }

    internal delegate void McpNotifyResource (string uri);

    internal class McpSession : Object {
        private const int MAX_REQUEST_BYTES = 32768;
        private const int MAX_PAGE_REQUEST_BYTES = MAX_REQUEST_BYTES + McpTools.MAX_MUSIC_PAGE_CURSOR;
        private const int MAX_PENDING = 8;
        private const int MAX_SUBSCRIPTIONS = 12;
        private SocketConnection connection;
        private BufferedInputStream input;
        private McpTools tools;
        private Cancellable cancel = new Cancellable ();
        private HashTable<string, Cancellable> requests = new HashTable<string, Cancellable> (str_hash, str_equal);
        private Queue<string> output = new Queue<string> ();
        private HashTable<string, string> subscriptions = new HashTable<string, string> (str_hash, str_equal);
        private bool writing;
        private bool initialized;
        private bool ready;
        private signal void drained ();

        public McpSession (SocketConnection connection, McpTools tools) {
            this.connection = connection;
            input = new BufferedInputStream.sized (connection.input_stream, 8192);
            this.tools = tools;
        }

        public void stop () {
            if (cancel.is_cancelled ()) return;
            cancel.cancel ();
            // Cancelling a shared lookup may complete it synchronously.
            var pending = new GenericArray<Cancellable> ();
            foreach (var request in requests.get_values ()) pending.add (request);
            for (int i = 0; i < pending.length; i++) pending[i].cancel ();
            subscriptions.remove_all ();
            output.clear_full (GLib.free);
            try { connection.socket.close (); } catch (Error e) {}
        }

        internal void mark_playlists (McpNotifyResource mark) {
            foreach (string uri in subscriptions.get_keys ())
                if (uri.has_prefix (McpTools.PLAYLIST_PREFIX)) mark (uri);
        }

        internal bool subscribed (string uri) { return subscriptions.contains (uri); }

        internal void resource_changed (string uri, string version) {
            string? previous = subscriptions.lookup (uri);
            if (cancel.is_cancelled () || previous == null || previous == version) return;
            subscriptions[uri] = version;
            var parameters = new Json.Object ();
            parameters.set_string_member ("uri", uri);
            var message = new Json.Object ();
            message.set_string_member ("jsonrpc", "2.0");
            message.set_string_member ("method", "notifications/resources/updated");
            message.set_object_member ("params", parameters);
            queue_message (message);
        }

        public async void run () {
            try {
                while (!cancel.is_cancelled ()) {
                    string? line = yield read_line ();
                    if (line == null || cancel.is_cancelled ()) break;
                    receive (line);
                }
                // Stdio can half-close after its last request and still expect
                // a reply. A vanished bridge cannot consume any more output.
                if (!cancel.is_cancelled () && (connection.socket.condition_check (IOCondition.HUP) & IOCondition.HUP) == 0)
                    yield drain ();
            } catch (Error e) { /* Closed or invalid transport. */ }
            stop ();
            yield drain ();
        }

        private async void drain () {
            if (requests.size () == 0 && !writing) return;
            ulong handler = drained.connect (() => { drain.callback (); });
            yield;
            disconnect (handler);
        }

        private void notify_drained () {
            if (requests.size () == 0 && !writing) drained ();
        }

        private async string? read_line () throws Error {
            var line = new StringBuilder ();
            while (true) {
                if (input.get_available () == 0 && (yield input.fill_async (-1, Priority.DEFAULT, cancel)) == 0) return null;
                unowned uint8[] bytes = input.peek_buffer ();
                int count = 0;
                while (count < bytes.length && bytes[count] != '\n') {
                    if (bytes[count] == 0) throw new IOError.INVALID_DATA ("NUL in MCP request");
                    count++;
                }
                if (line.len + count > MAX_PAGE_REQUEST_BYTES) throw new IOError.MESSAGE_TOO_LARGE ("MCP request too large");
                bool complete = count < bytes.length;
                line.append_len ((string) bytes, count);
                input.skip (count + (complete ? 1 : 0), cancel);
                if (complete) return line.str;
            }
        }

        internal static string? string_member (Json.Object? object, string name) {
            var member = object == null ? null : object.get_member (name);
            return member != null && member.get_node_type () == Json.NodeType.VALUE &&
                member.get_value_type () == typeof (string) ? member.get_string () : null;
        }

        private static bool music_page_request (string? method, Json.Object? parameters, size_t size) {
            if (method != "tools/call" || parameters == null) return false;
            var node = parameters.get_member ("arguments");
            if (node == null || node.get_node_type () != Json.NodeType.OBJECT) return false;
            var args = node.get_object ();
            string? name = string_member (parameters, "name");
            if (string_member (args, "mode") != "music" ||
                !(name == "search" || (name == "browse" && string_member (args, "kind") == "playlist"))) return false;
            string? cursor = string_member (args, "cursor");
            if (cursor != null)
                return cursor.length <= McpTools.MAX_MUSIC_PAGE_CURSOR && size - cursor.length <= MAX_REQUEST_BYTES;
            string? continuation = string_member (args, "continuation");
            return continuation != null && continuation.length <= Protocol.MAX_MUSIC_CURSOR &&
                size - continuation.length <= MAX_REQUEST_BYTES;
        }

        private void receive (string line) {
            Json.Node root;
            try { root = Json.from_string (line); }
            catch (Error e) { reply_error (null, -32700, "Parse error"); return; }
            if (root == null || root.get_node_type () != Json.NodeType.OBJECT) {
                reply_error (null, -32600, "Invalid request"); return;
            }
            var message = root.get_object ();
            var id = message.get_member ("id");
            string? method = string_member (message, "method");
            if (string_member (message, "jsonrpc") != "2.0" || method == null ||
                (id != null && !valid_id (id))) {
                reply_error (null, -32600, "Invalid request"); return;
            }
            var params = message.get_member ("params");
            Json.Object? arguments = params != null && params.get_node_type () == Json.NodeType.OBJECT ? params.get_object () : null;
            if (line.length > MAX_REQUEST_BYTES && !music_page_request (method, arguments, line.length)) {
                reply_error (id, -32600, "MCP request too large"); return;
            }
            if (id == null) {
                if (method == "notifications/initialized" && initialized) ready = true;
                if (method == "notifications/cancelled" && arguments != null) {
                    var request_id = arguments.get_member ("requestId");
                    if (request_id != null && valid_id (request_id)) {
                        var request = requests.lookup (Json.to_string (request_id, false));
                        if (request != null) request.cancel ();
                    }
                }
                return;
            }
            if (params != null && arguments == null) { reply_error (id, -32602, "Expected object parameters"); return; }
            string key = Json.to_string (id, false);
            if (requests.contains (key)) { reply_error (id, -32000, "Duplicate outstanding request ID"); return; }
            if (method == "ping") { reply (id, new Json.Object ()); return; }
            if (method == "initialize") {
                string? version = string_member (arguments, "protocolVersion");
                if (initialized || version == null) { reply_error (id, -32602, "Invalid initialization"); return; }
                reply (id, initialize (version));
                initialized = true;
                return;
            }
            if (!ready) { reply_error (id, -32002, "Server is not initialized"); return; }
            if (method == "tools/list") { reply (id, tools.list ()); return; }
            if (method == "resources/list") { reply (id, tools.list_resources ()); return; }
            if (method == "resources/templates/list") { reply (id, McpTools.resource_templates ()); return; }
            if (method in new string[] {"resources/read", "resources/subscribe", "resources/unsubscribe"}) {
                string? uri = string_member (arguments, "uri");
                if (!tools.valid_resource (uri)) {
                    reply_error (id, -32602, "Unknown or restricted resource. Check resources/list and MCP permissions.");
                    return;
                }
                if (method == "resources/read") {
                    var token = begin_request (id, key);
                    if (token != null) read_resource.begin (id, key, uri, token);
                } else {
                    if (method == "resources/unsubscribe") subscriptions.remove (uri);
                    else if (!subscribed (uri)) {
                        if (subscriptions.size () >= MAX_SUBSCRIPTIONS) {
                            reply_error (id, -32000, "Unsubscribe from another resource first.");
                            return;
                        }
                        // A repeated subscribe must not acknowledge changes
                        // still waiting for the coalescing timer.
                        subscriptions[uri] = tools.resource_version (uri);
                    }
                    reply (id, new Json.Object ());
                }
                return;
            }
            if (method != "tools/call") { reply_error (id, -32601, "Method not found"); return; }

            string? name = string_member (arguments, "name");
            var tool_params = arguments == null ? null : arguments.get_member ("arguments");
            if (name == null || (tool_params != null && tool_params.get_node_type () != Json.NodeType.OBJECT)) {
                reply_error (id, -32602, "Expected a tool name and object arguments"); return;
            }
            var request_cancel = begin_request (id, key);
            if (request_cancel != null)
                call.begin (id, key, name, tool_params == null ? new Json.Object () : tool_params.get_object (), request_cancel);
        }

        private Cancellable? begin_request (Json.Node id, string key) {
            if (requests.size () >= MAX_PENDING) {
                reply_error (id, -32000, "Too many outstanding requests. Wait for a response and retry.");
                return null;
            }
            var token = new Cancellable ();
            requests.insert (key, token);
            return token;
        }

        private async void read_resource (Json.Node id, string key, string uri, Cancellable token) {
            try {
                var payload = yield tools.read_resource (uri, token);
                if (!token.is_cancelled ()) reply (id, payload);
            } catch (Error e) {
                if (!token.is_cancelled ()) reply_error (id, -32002, "Resource unavailable. Refresh the library listing.");
            } finally {
                requests.remove (key);
                notify_drained ();
            }
        }

        private async void call (Json.Node id, string key, string name, Json.Object args, Cancellable request_cancel) {
            try {
                var result = yield tools.call (name, args, request_cancel);
                if (!request_cancel.is_cancelled ()) reply (id, tool_result (encode (result), false, result));
            } catch (Error e) {
                if (request_cancel.is_cancelled ()) return;
                if (e is McpError.UNKNOWN_TOOL) reply_error (id, -32602, e.message);
                else if (e is McpError.INVALID || e is McpError.FAILED) reply (id, tool_result (e.message, true));
                else if (e is Storage.StorageError.NOT_FOUND) reply (id, tool_result ("The requested item was not found.", true));
                else if (e is Storage.StorageError.READ_ONLY) reply (id, tool_result ("This playlist is read-only.", true));
                else if (e is Storage.StorageError.INVALID) reply (id, tool_result (e.message, true));
                else if (e is IOError.BUSY) reply (id, tool_result ("The player is busy. Retry with the same request ID.", true));
                else if (e is HelperError) reply (id, tool_result (PlaybackCoordinator.error_message (e), true));
                else reply (id, tool_result ("Anthology could not complete the operation.", true));
            } finally {
                requests.remove (key);
                notify_drained ();
            }
        }

        private static bool valid_id (Json.Node id) {
            return id.get_node_type () == Json.NodeType.VALUE &&
                (id.get_value_type () == typeof (int64) || id.get_value_type () == typeof (string));
        }

        private Json.Object initialize (string version) {
            var result = new Json.Object ();
            result.set_string_member ("protocolVersion", version in new string[] {"2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"} ?
                version : "2025-11-25");
            var capabilities = new Json.Object ();
            capabilities.set_object_member ("tools", new Json.Object ());
            var resources = new Json.Object ();
            resources.set_boolean_member ("subscribe", true);
            capabilities.set_object_member ("resources", resources);
            result.set_object_member ("capabilities", capabilities);
            result.set_string_member ("instructions", "Check tools/list for allowed actions. Use search_library for saved media and search for public results. " +
                ((tools.permissions & (McpServer.PLAYBACK | McpServer.HISTORY)) == (McpServer.PLAYBACK | McpServer.HISTORY) ?
                "For a genre or mood, use play_personalized. If it returns needs_seed, ask for a favorite track or artist." : ""));
            var server = new Json.Object ();
            server.set_string_member ("name", "anthology");
            server.set_string_member ("version", Config.VERSION);
            result.set_object_member ("serverInfo", server);
            return result;
        }

        private static Json.Object tool_result (string value, bool failure, Json.Object? structured = null) {
            var content = new Json.Array ();
            var text = new Json.Object ();
            text.set_string_member ("type", "text");
            text.set_string_member ("text", value);
            content.add_object_element (text);
            var result = new Json.Object ();
            result.set_array_member ("content", content);
            if (failure) result.set_boolean_member ("isError", true);
            if (structured != null) result.set_object_member ("structuredContent", structured);
            return result;
        }

        internal static string encode (Json.Object object) {
            var root = new Json.Node (Json.NodeType.OBJECT);
            root.set_object (object);
            return Json.to_string (root, false);
        }

        private void reply_error (Json.Node? id, int code, string reason) {
            var error = new Json.Object ();
            error.set_int_member ("code", code);
            error.set_string_member ("message", reason);
            reply (id, error, "error");
        }

        private void reply (Json.Node? id, Json.Object payload, string member = "result") {
            if (cancel.is_cancelled ()) return;
            var message = new Json.Object ();
            message.set_string_member ("jsonrpc", "2.0");
            if (id == null) message.set_null_member ("id");
            else message.set_member ("id", id.copy ());
            message.set_object_member (member, payload);
            queue_message (message);
        }

        private void queue_message (Json.Object message) {
            if (output.length >= MAX_PENDING * 2) { stop (); return; }
            output.push_tail (encode (message) + "\n");
            if (!writing) flush.begin ();
        }

        private async void flush () {
            writing = true;
            try {
                while (!cancel.is_cancelled () && !output.is_empty ()) {
                    string message = output.pop_head ();
                    yield connection.output_stream.write_all_async (message.data, Priority.DEFAULT, cancel, null);
                }
            } catch (Error e) { stop (); }
            finally {
                writing = false;
                notify_drained ();
            }
        }
    }
}
