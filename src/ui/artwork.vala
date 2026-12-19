namespace Anthology {
    // Tiles reuse normal artwork loading, cancellation, and viewport checks.
    // Only the outer cover has a border and rounded corners.
    private class ArtworkMosaic : Gtk.Widget {
        private Artwork[] tiles = {};
        public signal void content_changed ();
        public bool loaded {
            get {
                foreach (var tile in tiles) if (tile.loaded) return true;
                return false;
            }
        }

        public ArtworkMosaic (string[] uris) {
            foreach (string uri in uris) {
                var tile = new Artwork (uri, true, 1);
                tile.remove_css_class ("artwork");
                tile.hexpand = tile.vexpand = true;
                tile.halign = tile.valign = Gtk.Align.FILL;
                tile.set_parent (this);
                tile.notify["loaded"].connect (() => { content_changed (); });
                tiles += tile;
            }
        }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            minimum = natural = 0; minimum_baseline = natural_baseline = -1;
        }

        private void place (int index, int x, int y, int width, int height) {
            var point = Graphene.Point (); point.init (x, y);
            tiles[index].allocate (width, height, -1, new Gsk.Transform ().translate (point));
        }

        public override void size_allocate (int width, int height, int baseline) {
            int left = width / 2, top = height / 2;
            if (tiles.length == 2) {
                place (0, 0, 0, left, height);
                place (1, left, 0, width - left, height);
            } else if (tiles.length == 3) {
                place (0, 0, 0, left, height);
                place (1, left, 0, width - left, top);
                place (2, left, top, width - left, height - top);
            } else for (int i = 0; i < tiles.length; i++) {
                int x = i % 2 == 0 ? 0 : left, y = i < 2 ? 0 : top;
                place (i, x, y, x == 0 ? left : width - left, y == 0 ? top : height - top);
            }
        }

        public override void snapshot (Gtk.Snapshot snapshot) {
            foreach (var tile in tiles) snapshot_child (tile, snapshot);
        }

        public override void dispose () {
            foreach (var tile in tiles) tile.unparent ();
            tiles = {};
            base.dispose ();
        }
    }

    public class Artwork : Gtk.Widget {
        private Gtk.Widget content;
        private Gtk.Overlay overlay;
        private ArtworkMosaic? mosaic;
        private string mosaic_key = "";
        private ulong mosaic_handler;
        private int preferred_size;
        public int display_size {
            get { return preferred_size; }
            set { preferred_size = value; width_request = value; queue_resize (); }
        }
        private float ratio;
        private Gtk.Picture picture;
        private Gtk.Image placeholder;
        private Gtk.Spinner spinner;
        private string? uri;
        private string? fallback_uri;
        private DownloadArtwork? download;
        private Cancellable? cancel;
        private uint64 version;
        private bool failed;
        private weak Gtk.ScrolledWindow? viewport;
        private Gtk.Adjustment? horizontal;
        private Gtk.Adjustment? vertical;
        private ulong horizontal_value_handler;
        private ulong horizontal_bounds_handler;
        private ulong vertical_value_handler;
        private ulong vertical_bounds_handler;
        private uint visibility_idle;
        private uint map_tick;
        private ulong cache_handler;
        public bool loaded { get; private set; }
        public Gdk.Texture? texture { get { return picture.paintable as Gdk.Texture; } }
        public bool viewport_visible { get; private set; }
        public signal void viewport_changed (bool visible);
        private string? alternative_uri;

        public void set_alternative_uri (string? value) {
            string? next = CommunityService.valid_thumbnail_uri (value) ? value : null;
            if (alternative_uri == next) return;
            alternative_uri = next;
            if (download != null) return;
            release_texture (); failed = false;
            queue_visibility_check ();
        }

        public Artwork (string? uri = null, bool square = false, int size = 160) {
            Object ();
            preferred_size = size;
            ratio = square ? 1.0f : 16.0f / 9.0f;
            add_css_class ("artwork");
            overflow = Gtk.Overflow.HIDDEN;
            hexpand = false;
            vexpand = false;
            halign = valign = Gtk.Align.START;
            width_request = size;
            overlay = new Gtk.Overlay ();
            overlay.overflow = Gtk.Overflow.HIDDEN;
            placeholder = new Gtk.Image.from_icon_name (square ? "audio-x-generic-symbolic" : "video-x-generic-symbolic");
            placeholder.pixel_size = size < 80 ? 24 : 48;
            placeholder.add_css_class ("dim-label");
            overlay.child = placeholder;
            picture = new Gtk.Picture ();
            picture.notify["paintable"].connect (() => { notify_property ("texture"); });
            picture.can_shrink = true;
            picture.content_fit = Gtk.ContentFit.COVER;
            picture.hexpand = picture.vexpand = true;
            overlay.add_overlay (picture);
            spinner = new Gtk.Spinner ();
            spinner.halign = spinner.valign = Gtk.Align.CENTER;
            overlay.add_overlay (spinner);
            content = overlay;
            content.set_parent (this);
            set_uri (uri);
        }

        public override Gtk.SizeRequestMode get_request_mode () { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            minimum_baseline = natural_baseline = -1;
            if (orientation == Gtk.Orientation.HORIZONTAL) minimum = natural = preferred_size;
            else {
                // Fixed avatars/covers retain their requested dimensions even
                // when a vertical parent measures them at its full width.
                int width = hexpand && for_size >= 0 ? for_size : preferred_size;
                minimum = natural = (int) (width / ratio);
            }
        }

        public override void size_allocate (int width, int height, int baseline) {
            content.allocate (width, height, baseline, null);
            // Initial mapping and resize adjustment signals can precede this
            // allocation; always check the final geometry without frame polls.
            queue_visibility_check ();
        }
        public override void snapshot (Gtk.Snapshot snapshot) { snapshot_child (content, snapshot); }

        public override void dispose () {
            if (visibility_idle != 0) { Source.remove (visibility_idle); visibility_idle = 0; }
            if (map_tick != 0) { remove_tick_callback (map_tick); map_tick = 0; }
            disconnect_viewport ();
            disconnect_cache ();
            clear_mosaic ();
            release_texture ();
            if (content != null) { content.unparent (); content = null; }
            base.dispose ();
        }

        public void set_item (MediaItem? item) {
            set_download_item (item, null);
        }

        internal void set_download_item (MediaItem? item, DownloadArtwork? source_file) {
            placeholder.icon_name = item != null && (item.kind == "artist" || item.kind == "channel") ? "avatar-default-symbolic" :
                item != null && item.local_playlist ? "view-list-symbolic" :
                item != null && (item.kind == "song" || item.kind == "album") ? "audio-x-generic-symbolic" : "video-x-generic-symbolic";
            if (item != null && item.local_playlist && item.artwork_uris.length > 0) {
                set_uris (item.artwork_uris);
                return;
            }
            string? source = item?.display_artwork_uri;
            string? fallback = item?.canonical_thumbnail_uri;
            set_source (source, source == fallback ? null : fallback, source_file);
        }

        public void set_uris (string[] values) {
            string[] uris = {};
            foreach (string value in values) {
                if (!MediaItem.valid_artwork_uri (value) || value in uris) continue;
                uris += value; if (uris.length == 4) break;
            }
            if (uris.length <= 1) { set_uri (uris.length == 0 ? null : uris[0]); return; }
            string key = string.joinv ("\n", uris);
            if (mosaic != null && mosaic_key == key) return;
            set_uri (null);
            mosaic = new ArtworkMosaic (uris); mosaic_key = key;
            mosaic.halign = mosaic.valign = Gtk.Align.FILL;
            mosaic_handler = mosaic.content_changed.connect (() => {
                loaded = mosaic != null && mosaic.loaded && in_viewport ();
            });
            overlay.add_overlay (mosaic);
            placeholder.visible = false;
        }

        private void clear_mosaic () {
            if (mosaic == null) return;
            mosaic.disconnect (mosaic_handler); mosaic_handler = 0;
            overlay.remove_overlay (mosaic); mosaic = null; mosaic_key = "";
            loaded = false; placeholder.visible = true;
        }

        public void set_uri (string? value) {
            set_source (value, null);
        }

        private void set_source (string? value, string? fallback, DownloadArtwork? source_file = null) {
            clear_mosaic ();
            bool same = uri == value && fallback_uri == fallback && download?.identity == source_file?.identity;
            download = source_file;
            if (same && (loaded || cancel != null)) return;
            version++;
            if (cancel != null) cancel.cancel ();
            cancel = null;
            uri = MediaItem.valid_artwork_uri (value) ? value : null;
            fallback_uri = fallback;
            picture.paintable = null;
            loaded = false; failed = false;
            placeholder.visible = true;
            spinner.spinning = false;
            show_cached ();
            if (get_mapped ()) queue_visibility_check ();
        }

        protected override void map () {
            base.map ();
            cache_handler = ArtworkCache.events ().refreshed.connect ((identity, texture) => {
                if (!in_viewport ()) return;
                if (download != null) {
                    if (identity != download.identity) return;
                } else {
                    bool matches_fallback = identity == fallback_uri && alternative_uri == null && !loaded;
                    if (identity != (alternative_uri ?? uri) && !matches_fallback) return;
                }
                picture.paintable = texture;
                loaded = true; failed = false;
                placeholder.visible = false; spinner.spinning = false;
            });
            failed = false;
            connect_viewport ();
            show_cached ();
            queue_visibility_check ();
            // Mapping can precede the first allocation. Check once after that
            // frame; scrolling is driven by adjustment signals thereafter.
            map_tick = add_tick_callback ((widget, clock) => {
                map_tick = 0;
                queue_visibility_check ();
                return Source.REMOVE;
            });
        }

        protected override void unmap () {
            viewport_visible = false; viewport_changed (false);
            if (visibility_idle != 0) { Source.remove (visibility_idle); visibility_idle = 0; }
            if (map_tick != 0) { remove_tick_callback (map_tick); map_tick = 0; }
            disconnect_viewport ();
            disconnect_cache ();
            release_texture ();
            base.unmap ();
        }

        private void disconnect_cache () {
            if (cache_handler != 0) { ArtworkCache.events ().disconnect (cache_handler); cache_handler = 0; }
        }

        private void connect_viewport () {
            disconnect_viewport ();
            for (var parent = get_parent (); parent != null; parent = parent.get_parent ()) {
                if (!(parent is Gtk.ScrolledWindow)) continue;
                viewport = parent as Gtk.ScrolledWindow;
                horizontal = viewport.hadjustment;
                vertical = viewport.vadjustment;
                horizontal_value_handler = horizontal.value_changed.connect (queue_visibility_check);
                horizontal_bounds_handler = horizontal.changed.connect (queue_visibility_check);
                vertical_value_handler = vertical.value_changed.connect (queue_visibility_check);
                vertical_bounds_handler = vertical.changed.connect (queue_visibility_check);
                break;
            }
        }

        private void disconnect_viewport () {
            if (horizontal != null) {
                if (horizontal_value_handler != 0) horizontal.disconnect (horizontal_value_handler);
                if (horizontal_bounds_handler != 0) horizontal.disconnect (horizontal_bounds_handler);
            }
            if (vertical != null) {
                if (vertical_value_handler != 0) vertical.disconnect (vertical_value_handler);
                if (vertical_bounds_handler != 0) vertical.disconnect (vertical_bounds_handler);
            }
            horizontal_value_handler = horizontal_bounds_handler = vertical_value_handler = vertical_bounds_handler = 0;
            horizontal = vertical = null;
            viewport = null;
        }

        private bool in_viewport () {
            if (!get_mapped () || get_width () <= 0 || get_height () <= 0) return false;
            if (viewport == null) return true;
            Gtk.Widget? content = viewport.child;
            if (content is Gtk.Viewport) content = ((Gtk.Viewport) content).child;
            if (content == null) return false;
            Graphene.Rect bounds;
            if (!compute_bounds (content, out bounds)) return false;
            // GtkViewport scrolls its child in content coordinates. Native
            // scrollables (ListView/GridView) already offset their rows within
            // the widget, so applying the adjustments again hides visible art.
            double left = (content is Gtk.Scrollable) ? 0 : horizontal.value;
            double top = (content is Gtk.Scrollable) ? 0 : vertical.value;
            const float PREFETCH_MARGIN = 128;
            return bounds.origin.x + bounds.size.width > left - PREFETCH_MARGIN &&
                bounds.origin.y + bounds.size.height > top - PREFETCH_MARGIN &&
                bounds.origin.x < left + horizontal.page_size + PREFETCH_MARGIN &&
                bounds.origin.y < top + vertical.page_size + PREFETCH_MARGIN;
        }

        private void queue_visibility_check () {
            if (!get_mapped () || visibility_idle != 0) return;
            visibility_idle = Idle.add (() => {
                visibility_idle = 0;
                bool visible = in_viewport ();
                if (visible != viewport_visible) { viewport_visible = visible; viewport_changed (visible); }
                if (visible) {
                    if (mosaic != null) loaded = mosaic.loaded;
                    else if (!loaded && !show_cached ()) refresh.begin ();
                }
                else release_texture ();
                return Source.REMOVE;
            });
        }

        private bool show_cached () {
            if ((uri == null && download == null) || !in_viewport ()) return false;
            var cached = ArtworkCache.peek (download?.identity ?? alternative_uri ?? uri);
            if (cached == null && download == null && alternative_uri == null && fallback_uri != null)
                cached = ArtworkCache.peek (fallback_uri);
            if (cached == null) return false;
            picture.paintable = cached;
            loaded = true; failed = false;
            placeholder.visible = false; spinner.spinning = false;
            return true;
        }

        private void release_texture () {
            version++;
            if (cancel != null) cancel.cancel ();
            cancel = null;
            // The shared cache retains a bounded working set. Offscreen rows
            // must not hold their own references to every decoded texture.
            picture.paintable = null;
            loaded = false;
            placeholder.visible = true;
            spinner.spinning = false;
        }

        private async void refresh () {
            if ((uri == null && download == null) || cancel != null || loaded || failed || !in_viewport ()) return;
            var token = new Cancellable ();
            cancel = token;
            uint64 serial = version;
            spinner.spinning = true;
            try {
                Gdk.Texture? texture = null;
                if (download != null) {
                    try { texture = yield ArtworkCache.load_download (download, token); }
                    catch (IOError.CANCELLED error) { throw error; }
                    catch (Error ignored) { token.set_error_if_cancelled (); }
                } else if (alternative_uri != null) {
                    try { texture = yield ArtworkCache.load (alternative_uri, token); }
                    catch (Error ignored) { token.set_error_if_cancelled (); }
                }
                if (texture == null) {
                    if (uri == null) return;
                    try { texture = yield ArtworkCache.load (uri, token); }
                    catch (Error e) {
                        token.set_error_if_cancelled ();
                        if (fallback_uri == null) throw e;
                        texture = yield ArtworkCache.load (fallback_uri, token);
                    }
                }
                if (serial != version || token.is_cancelled () || !in_viewport ()) return;
                picture.paintable = texture;
                placeholder.visible = false;
                loaded = true;
            } catch (Error ignored) {
                // Do not retry a failed download on every scroll event. Mapping
                // again or changing the URI gives transient failures another try.
                if (serial == version && !token.is_cancelled ()) failed = true;
            } finally {
                if (serial == version) { cancel = null; spinner.spinning = false; }
            }
        }
    }
}
