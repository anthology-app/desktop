namespace Anthology {
    public class HelperClient : Object {
        public signal void progress (Json.Object event);
        private static HashTable<int, Subprocess>? active;
        // Emergency shutdown deadline only. Normal cancellation also waits/reaps.
        public static void terminate_all () {
            if (active != null) foreach (int pid in active.get_keys ()) stop (active[pid], pid);
        }
        private static void stop (Subprocess process, int pid) {
            // Every helper is a session leader; extraction children inherit its group.
            Posix.kill (-pid, Posix.Signal.KILL);
            process.force_exit ();
        }

        public async Json.Object call (string[] argv, string operation, string value,
                                       uint timeout_ms = 45000, Cancellable? cancel_token = null,
                                       Json.Object? options = null) throws Error {
            if (cancel_token != null && cancel_token.is_cancelled ())
                throw new IOError.CANCELLED ("Request cancelled");
            var launcher = new SubprocessLauncher (SubprocessFlags.STDIN_PIPE |
                SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_SILENCE);
            if (options != null && options.has_member ("proxy")) foreach (string key in new string[] {
                "http_proxy", "https_proxy", "all_proxy", "no_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY"}) launcher.unsetenv (key);
            launcher.set_child_setup (() => { Posix.setsid (); });
            Subprocess process;
            try {
                process = launcher.spawnv (argv);
            } catch (SpawnError.NOENT e) {
                throw new HelperError.MISSING_DEPENDENCY ("Helper executable was not found");
            }
            int pid = int.parse (process.get_identifier ());
            if (active == null) active = new HashTable<int, Subprocess> (direct_hash, direct_equal);
            active[pid] = process;
            var io_cancel = new Cancellable ();
            bool timed_out = false;
            uint timer = 0;
            timer = Timeout.add (timeout_ms, () => {
                timer = 0;
                timed_out = true;
                stop (process, pid);
                io_cancel.cancel ();
                return Source.REMOVE;
            });
            ulong cancel_handler = 0;
            if (cancel_token != null) {
                cancel_handler = cancel_token.connect (() => {
                    stop (process, pid);
                    io_cancel.cancel ();
                });
            }
            string id = Uuid.string_random ();
            var output = new ByteArray ();
            size_t total = 0;
            Json.Object? result = null;
            try {
                string input = Protocol.request (id, operation, value, options);
                size_t written;
                yield process.get_stdin_pipe ().write_all_async (input.data, Priority.DEFAULT, io_cancel, out written);
                yield process.get_stdin_pipe ().close_async (Priority.DEFAULT, io_cancel);
                while (true) {
                    var bytes = yield process.get_stdout_pipe ().read_bytes_async (8192, Priority.DEFAULT, io_cancel);
                    if (bytes.get_size () == 0) break;
                    total += bytes.get_size ();
                    if (total > Protocol.MAX_BYTES)
                        throw new HelperError.OUTPUT_LIMIT ("Helper response exceeded limit");
                    foreach (uint8 byte in bytes.get_data ()) {
                        if (byte == 0) throw new HelperError.PROTOCOL ("Helper returned NUL data");
                        if (byte != '\n') {
                            output.append ({byte});
                            continue;
                        }
                        output.append ({0});
                        string line = (string) output.data;
                        if (!line.validate ()) throw new HelperError.PROTOCOL ("Helper returned invalid UTF-8");
                        if (result != null) throw new HelperError.PROTOCOL ("Data after terminal response");
                        if (operation.has_prefix ("download_") && is_progress (line, id)) {
                            // Validated events contain only numeric counters and a fixed stage.
                        } else {
                            result = Protocol.response (line, id);
                            ResultValidator.validate (result, operation);
                        }
                        output.set_size (0);
                    }
                }
                yield process.wait_async (io_cancel);
                if (timed_out) throw new HelperError.TIMEOUT ("Helper request timed out");
                if (cancel_token != null && cancel_token.is_cancelled ())
                    throw new IOError.CANCELLED ("Request cancelled");
                if (!process.get_successful ())
                    throw new HelperError.PROCESS ("Helper exited unsuccessfully");
                if (output.len != 0 || result == null)
                    throw new HelperError.PROTOCOL ("Missing terminal JSONL response");
                return result;
            } catch (Error e) {
                stop (process, pid);
                yield process.wait_async (null);
                if (timed_out) throw new HelperError.TIMEOUT ("Helper request timed out");
                if (cancel_token != null && cancel_token.is_cancelled ())
                    throw new IOError.CANCELLED ("Request cancelled");
                throw e;
            } finally {
                if (timer != 0) Source.remove (timer);
                if (cancel_token != null && cancel_handler != 0) cancel_token.disconnect (cancel_handler);
                active.remove (pid);
                // Also terminate descendants left behind after a successful helper exit.
                Posix.kill (-pid, Posix.Signal.KILL);
            }
        }

        private bool is_progress (string line, string id) throws Error {
            var parser = new Json.Parser ();
            try { parser.load_from_data (line); }
            catch (Error e) { throw new HelperError.PROTOCOL ("Invalid progress JSON"); }
            var root = parser.get_root ();
            if (root.get_node_type () != Json.NodeType.OBJECT) return false;
            var event = root.get_object ();
            if (!event.has_member ("event")) return false;
            if (!event.has_member ("version") || event.get_member ("version").get_value_type () != typeof (int64) ||
                event.get_int_member ("version") != 1 ||
                !event.has_member ("id") || event.get_member ("id").get_value_type () != typeof (string) ||
                event.get_string_member ("id") != id ||
                event.get_member ("event").get_value_type () != typeof (string) ||
                event.get_string_member ("event") != "progress" ||
                !event.has_member ("stage") || event.get_member ("stage").get_value_type () != typeof (string) ||
                !(event.get_string_member ("stage") in new string[] {"downloading", "processing"}))
                throw new HelperError.PROTOCOL ("Invalid progress envelope");
            foreach (string key in event.get_members ()) {
                if (!(key in new string[] {"version", "id", "event", "stage", "downloaded_bytes", "total_bytes"}))
                    throw new HelperError.PROTOCOL ("Unexpected progress field");
            }
            foreach (string key in new string[] {"downloaded_bytes", "total_bytes"}) {
                if (!event.has_member (key) || event.get_member (key).get_value_type () != typeof (int64) ||
                    event.get_int_member (key) < 0)
                    throw new HelperError.PROTOCOL ("Invalid progress counter");
            }
            progress (event);
            return true;
        }
    }
}
