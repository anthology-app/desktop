namespace Anthology {
    public class Storyboard : Object {
        public Gdk.Texture texture;
        public int columns;
        public int rows;
        public int frames;
        public int64 touched = get_monotonic_time ();
        public int64 bytes { get { return (int64) texture.get_width () * texture.get_height () * 4; } }
    }

    private class PreviewRequest : ProviderCompletion {
        public Cancellable cancel = new Cancellable ();
        public Storyboard? board;
        public Error? error;
        public int users;
    }

    // A single owner and a small memory cache keep previews independent of playback.
    public class HoverPreviews : Object {
        private static HoverPreviews? instance;
        public static HoverPreviews get_default () { if (instance == null) instance = new HoverPreviews (); return instance; }
        private bool online = true;
        public bool network_enabled {
            get { return online; }
            set { online = value; if (!value) cancel_pending (); }
        }
        private bool allowed = true;
        public bool enabled {
            get { return allowed; }
            set { allowed = value; if (!value) cancel_pending (); }
        }
        private weak HoverPreview? owner;
        private HashTable<string, Storyboard> cached = new HashTable<string, Storyboard> (str_hash, str_equal);
        private HashTable<string, int64?> failed = new HashTable<string, int64?> (str_hash, str_equal);
        private HashTable<string, PreviewRequest> pending = new HashTable<string, PreviewRequest> (str_hash, str_equal);
        private ArtworkTransport transport = new ArtworkTransport ();

        public virtual async Json.Object describe (string id, Cancellable cancel) throws Error {
            var options = yield NetworkProxy.helper_options (null, "https://www.youtube.com/", cancel);
            return yield new HelperClient ().call (Config.video_command (), "video_preview", id, 6000, cancel, options);
        }
        public virtual async Bytes image (string uri, Cancellable cancel) throws Error {
            var response = yield transport.fetch (uri, null, null, cancel);
            if (response.bytes == null) throw new IOError.INVALID_DATA ("Missing preview image");
            return response.bytes;
        }
        internal void claim (HoverPreview next) { if (owner != null && owner != next) owner.stop (); owner = next; }
        internal void release (HoverPreview previous) { if (owner == previous) owner = null; }
        private void cancel_pending () {
            if (owner != null) owner.stop ();
            foreach (var request in pending.get_values ()) request.cancel.cancel ();
        }

        internal Storyboard? peek (string id) {
            if (!enabled || !network_enabled) return null;
            var hit = cached[id];
            if (hit != null && get_monotonic_time () - hit.touched < 600000000) {
                hit.touched = get_monotonic_time (); return hit;
            }
            cached.remove (id); return null;
        }

        public async Storyboard load (string id, Cancellable cancel) throws Error {
            cancel.set_error_if_cancelled ();
            if (!enabled || !network_enabled) throw new IOError.CANCELLED ("Previews disabled");
            if (!Regex.match_simple ("^[A-Za-z0-9_-]{11}$", id)) throw new IOError.INVALID_ARGUMENT ("Invalid preview identity");
            var hit = peek (id); if (hit != null) return hit;
            if (failed[id] != null && failed[id] > get_monotonic_time ()) throw new IOError.NOT_FOUND ("Preview temporarily unavailable");
            var request = pending[id];
            bool start = request == null || request.cancel.is_cancelled ();
            if (start) {
                if (pending.size () >= 8) throw new IOError.NO_SPACE ("Too many pending previews");
                request = new PreviewRequest (); pending[id] = request;
            }
            request.users++;
            if (start) run.begin (id, request);
            try {
                yield request.wait (cancel);
                cancel.set_error_if_cancelled ();
                if (request.error != null) throw request.error.copy ();
                return request.board;
            } finally {
                request.users--;
                if (request.users == 0 && !request.done) request.cancel.cancel ();
            }
        }

        private async void run (string id, PreviewRequest request) {
            bool timed_out = false;
            uint deadline = 0;
            deadline = Timeout.add (8000, () => {
                deadline = 0; timed_out = true; request.cancel.cancel (); return Source.REMOVE;
            });
            try {
                var result = yield describe (id, request.cancel);
                ResultValidator.validate (result, "video_preview");
                if (result.get_string_member ("id") != id) throw new HelperError.PROTOCOL ("Preview identity mismatch");
                var bytes = yield image (result.get_string_member ("uri"), request.cancel);
                if (bytes.get_size () == 0 || bytes.get_size () > ArtworkCache.MAX_IMAGE_BYTES) throw new IOError.INVALID_DATA ("Invalid preview image");
                var pixbuf = yield new Gdk.Pixbuf.from_stream_at_scale_async (new MemoryInputStream.from_bytes (bytes), 1536, 1536, true, request.cancel);
                var board = new Storyboard ();
                board.texture = Gdk.Texture.for_pixbuf (pixbuf);
                board.columns = (int) result.get_int_member ("columns"); board.rows = (int) result.get_int_member ("rows");
                board.frames = (int) result.get_int_member ("frames");
                if (pixbuf.width < board.columns || pixbuf.height < board.rows) throw new IOError.INVALID_DATA ("Preview sheet too small");
                request.cancel.set_error_if_cancelled ();
                if (!enabled || !network_enabled) throw new IOError.CANCELLED ("Previews disabled");
                int64 total = board.bytes;
                foreach (var entry in cached.get_values ()) total += entry.bytes;
                while (total > 16 * 1024 * 1024 || cached.size () >= 8) {
                    string? oldest_id = null; int64 oldest = int64.MAX;
                    cached.foreach ((key, entry) => { if (entry.touched < oldest) { oldest = entry.touched; oldest_id = key; } });
                    if (oldest_id == null) break;
                    total -= cached[oldest_id].bytes; cached.remove (oldest_id);
                }
                cached[id] = board; failed.remove (id); request.board = board;
            } catch (Error e) {
                request.error = timed_out ? new IOError.TIMED_OUT ("Preview deadline exceeded") : e;
                if (!(request.error is IOError.CANCELLED) && pending[id] == request) {
                    if (failed.size () >= 32) failed.remove_all ();
                    failed[id] = get_monotonic_time () + 60000000;
                }
            } finally {
                if (deadline != 0) Source.remove (deadline);
                request.mark_completed ();
                if (pending[id] == request) pending.remove (id);
            }
        }
    }

    public class HoverPreview : Gtk.Widget {
        private HoverPreviews service;
        private string id;
        private Cancellable cancel = new Cancellable ();
        private uint delay;
        private uint animation;
        private uint64 generation;
        private Storyboard? board;
        private int step;
        private bool pointer;
        private bool focused;
        private bool loading;
        private Gtk.Settings settings;
        private ulong motion_handler;
        public bool playing { get { return board != null; } }

        public HoverPreview (string id, Gtk.Widget pointer_target, Gtk.Widget focus_target, HoverPreviews? service = null) {
            this.id = id; this.service = service ?? HoverPreviews.get_default ();
            settings = Gtk.Settings.get_default ();
            can_target = false; hexpand = vexpand = true;
            overflow = Gtk.Overflow.HIDDEN;
            var motion = new Gtk.EventControllerMotion ();
            motion.enter.connect (() => { pointer = true; schedule (); });
            motion.leave.connect (() => { pointer = false; if (!focused) stop (); }); pointer_target.add_controller (motion);
            var focus = new Gtk.EventControllerFocus ();
            focus.enter.connect (() => { focused = true; schedule (); });
            focus.leave.connect (() => { focused = false; if (!pointer) stop (); }); focus_target.add_controller (focus);
            map.connect (() => {
                motion_handler = settings.notify["gtk-enable-animations"].connect (() => {
                    if (!settings.gtk_enable_animations) stop ();
                });
            });
            unmap.connect (() => { disconnect_motion (); pointer = focused = false; stop (); });
        }
        internal void schedule () {
            if (!get_mapped () || !in_view () || !service.enabled || !service.network_enabled || !settings.gtk_enable_animations) return;
            // Pointer/focus transitions within a card must not restart its
            // dwell, cancel its request, or rewind an already playing sheet.
            if (delay != 0 || loading || board != null) return;
            service.claim (this);
            var warm = service.peek (id);
            if (warm != null) { show_board (warm); return; }
            delay = Timeout.add (200, () => { delay = 0; begin_preview.begin (); return Source.REMOVE; });
        }
        private async void begin_preview () {
            if (!get_mapped () || !in_view () || !service.enabled || !service.network_enabled || !settings.gtk_enable_animations) { stop (); return; }
            uint64 version = generation;
            var token = cancel; loading = true;
            try {
                var result = yield service.load (id, token);
                if (version != generation || !get_mapped () || !in_view () || !service.enabled || !service.network_enabled || !settings.gtk_enable_animations) return;
                show_board (result);
            } catch (Error ignored) { /* Unavailable previews leave the normal thumbnail visible. */ }
            finally { if (version == generation) loading = false; }
        }
        private void show_board (Storyboard result) {
            board = result; step = 0; queue_draw ();
            animation = Timeout.add (450, () => {
                if (++step >= 10 || !in_view () || !service.enabled || !service.network_enabled || !settings.gtk_enable_animations) {
                    animation = 0; stop (); return Source.REMOVE;
                }
                queue_draw (); return Source.CONTINUE;
            });
        }
        private bool in_view () {
            if (!get_mapped ()) return false;
            for (var parent = get_parent (); parent != null; parent = parent.get_parent ()) if (parent is Gtk.ScrolledWindow) {
                Graphene.Rect rect;
                return compute_bounds (parent, out rect) && rect.origin.y + rect.size.height > 0 && rect.origin.y < parent.get_height () &&
                    rect.origin.x + rect.size.width > 0 && rect.origin.x < parent.get_width ();
            }
            return true;
        }
        public void stop () {
            generation++; cancel.cancel (); cancel = new Cancellable ();
            if (delay != 0) { Source.remove (delay); delay = 0; }
            if (animation != 0) { Source.remove (animation); animation = 0; }
            board = null; loading = false; queue_draw (); service.release (this);
        }
        public override void snapshot (Gtk.Snapshot snapshot) {
            if (board == null) return;
            float width = get_width (), height = get_height ();
            int frame = int.min (board.frames - 1, step * board.frames / 10);
            Graphene.Rect clip = {}; clip.init (0, 0, width, height);
            Graphene.Rect sheet = {}; sheet.init (-(frame % board.columns) * width, -(frame / board.columns) * height,
                width * board.columns, height * board.rows);
            Gsk.RoundedRect rounded = {}; rounded.init_from_rect (clip, 10);
            snapshot.push_rounded_clip (rounded); snapshot.append_texture (board.texture, sheet); snapshot.pop ();
        }
        private void disconnect_motion () {
            if (motion_handler != 0) { settings.disconnect (motion_handler); motion_handler = 0; }
        }
        public override void dispose () { disconnect_motion (); stop (); base.dispose (); }
    }
}
