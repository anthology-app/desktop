namespace Anthology {
    public errordomain HelperError {
        MISSING_DEPENDENCY, INVALID_REQUEST, PROTOCOL, PROVIDER, UNAVAILABLE,
        NETWORK, TIMEOUT, PROCESS, OUTPUT_LIMIT, AGE_RESTRICTED, STORAGE, PERMISSION, RATE_LIMITED
    }

    public class Protocol : Object {
        public const size_t MAX_BYTES = 4 * 1024 * 1024;
        public const int MAX_MUSIC_CURSOR = 700000;

        public static bool uses_music_cursor (string operation) {
            return operation == "music_playlist" || operation == "music_search";
        }

        public static string request (string id, string operation, string value, Json.Object? options = null) throws HelperError {
            if (operation.length == 0 || operation.length > 64 || value.length > 1024)
                throw new HelperError.INVALID_REQUEST ("Helper request parameters exceed bounds");
            var parameters = new Json.Object ();
            parameters.set_string_member ("value", value);
            int64 limit = 20;
            if (options != null && options.has_member ("limit")) {
                var requested = options.get_member ("limit");
                if (requested.get_value_type () != typeof (int64) || requested.get_int () < 1 || requested.get_int () > 50)
                    throw new HelperError.INVALID_REQUEST ("Helper page limit must be an integer between 1 and 50");
                limit = requested.get_int ();
            }
            parameters.set_int_member ("limit", limit);
            if (options != null) {
                foreach (string key in options.get_members ()) {
                    if (key == "value" || key == "limit") continue;
                    parameters.set_member (key, options.get_member (key).copy ());
                }
            }
            var envelope = new Json.Object ();
            envelope.set_int_member ("version", 1);
            envelope.set_string_member ("id", id);
            envelope.set_string_member ("operation", operation);
            envelope.set_object_member ("params", parameters);
            var node = new Json.Node (Json.NodeType.OBJECT);
            node.set_object (envelope);
            return Json.to_string (node, false) + "\n";
        }

        private static bool is_type (Json.Object obj, string name, Type type) {
            return obj.has_member (name) && obj.get_member (name).get_value_type () == type;
        }

        public static Json.Object response (string text, string id) throws Error {
            var parser = new Json.Parser ();
            try {
                parser.load_from_data (text.strip ());
            } catch (Error e) {
                throw new HelperError.PROTOCOL ("Helper returned invalid JSON");
            }
            var root = parser.get_root ();
            if (root == null || root.get_node_type () != Json.NodeType.OBJECT)
                throw new HelperError.PROTOCOL ("Expected response object");
            var obj = root.get_object ();
            if (!is_type (obj, "version", typeof (int64)) || obj.get_int_member ("version") != 1 ||
                !is_type (obj, "id", typeof (string)) || obj.get_string_member ("id") != id ||
                !is_type (obj, "ok", typeof (bool)))
                throw new HelperError.PROTOCOL ("Invalid response envelope");
            if (!obj.get_boolean_member ("ok")) {
                if (!obj.has_member ("error") || obj.get_member ("error").get_node_type () != Json.NodeType.OBJECT)
                    throw new HelperError.PROTOCOL ("Missing structured error");
                var error = obj.get_object_member ("error");
                if (!is_type (error, "code", typeof (string)))
                    throw new HelperError.PROTOCOL ("Missing error code");
                // Never echo provider text, which may contain URLs or credentials.
                switch (error.get_string_member ("code")) {
                    case "missing_dependency": throw new HelperError.MISSING_DEPENDENCY ("Helper dependency is missing or incompatible");
                    case "invalid_request": throw new HelperError.INVALID_REQUEST ("Invalid helper request");
                    case "unavailable": throw new HelperError.UNAVAILABLE ("Public content is unavailable");
                    case "age_restricted": throw new HelperError.AGE_RESTRICTED ("YouTube requires age confirmation");
                    case "network": throw new HelperError.NETWORK ("Provider network request failed");
                    case "timeout": throw new HelperError.TIMEOUT ("Provider request timed out");
                    case "rate_limited":
                        int64 seconds = is_type (error, "retry_after_seconds", typeof (int64)) ?
                            error.get_int_member ("retry_after_seconds") : 30;
                        throw new HelperError.RATE_LIMITED (seconds.clamp (1, 604800).to_string ());
                    case "storage": throw new HelperError.STORAGE ("Local download storage is unavailable");
                    case "permission": throw new HelperError.PERMISSION ("Cannot write to local download storage");
                    case "provider": throw new HelperError.PROVIDER ("Provider request failed");
                    default: throw new HelperError.PROTOCOL ("Unknown helper error code");
                }
            }
            if (!obj.has_member ("result") || obj.get_member ("result").get_node_type () != Json.NodeType.OBJECT)
                throw new HelperError.PROTOCOL ("Missing normalized result");
            return obj.get_object_member ("result");
        }
    }
}
