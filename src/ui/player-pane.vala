namespace Anthology {
    // Replace this box on track changes to release the old saved-state reads.
    internal class PlayerItemMenu : Gtk.Box {
        private MediaItem item;
        private string mode;
        private PlaybackCoordinator coordinator;
        private LibraryService? service;
        private MediaLikeButton? like;
        private Gtk.Button share;
        private Gtk.Box? transport_options;
        private Gtk.ToggleButton? shuffle_option;
        private Gtk.Button? repeat_option;
        private Gtk.Scale? volume_option;
        private bool updating_options;
        private bool stopped;
        public bool working { get { return like != null && like.working; } }
        public signal void save_requested (MediaItem item);
        public signal void browse_requested (string mode, MediaItem item);

        public PlayerItemMenu (PlaybackCoordinator coordinator, LibraryService? service, MediaItem item, string mode, bool navigation = false) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 4);
            this.coordinator = coordinator; this.service = service; this.item = item; this.mode = mode;
            add_css_class ("player-item-menu");
            if (!navigation) append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            share = new Gtk.Button.with_label (_("Share…")); share.add_css_class ("flat");
            share.sensitive = !item.unavailable && !item.local_playlist;
            share.clicked.connect (() => {
                if (stopped) return;
                close_menu ();
                try { ShareDialog.create (this.item, this.coordinator.backend.position, this.mode).present (this); }
                catch (LinkError e) { this.coordinator.message (_("Could not share this item")); }
            }); append (share);
            if (service != null && item.playable) {
                like = new MediaLikeButton (service, item, mode, false); like.add_css_class ("flat");
                like.message.connect ((text) => { this.coordinator.message (text); }); append (like);
                var save = new Gtk.Button.with_label (_("Add to Playlist…")); save.add_css_class ("flat");
                save.clicked.connect (() => { if (!stopped) { close_menu (); save_requested (this.item); } }); append (save);
                if (service.downloads != null && !item.live) {
                    var download = new Gtk.Button.with_label (_("Download…")); download.add_css_class ("flat");
                    download.clicked.connect (() => {
                        if (stopped) return;
                        close_menu ();
                        new DownloadDialog (get_root () as Gtk.Window, this.service.downloads, this.item, this.mode).present ();
                    }); append (download);
                }
            }
            if (navigation) {
                append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
                if (mode == "music" && item.kind == "song" && item.playable && !item.live) {
                    var radio = action (_("Start Radio"), "radio");
                    coordinator.bind_property ("busy", radio, "sensitive", BindingFlags.SYNC_CREATE | BindingFlags.INVERT_BOOLEAN);
                }
                if (!item.unavailable) action (mode == "music" ? _("Song Details") : _("Video Details"), "details");
            }
            if (!item.unavailable) {
                var seen = new HashTable<string, bool> (str_hash, str_equal);
                foreach (var creator in item.creators) {
                    if (creator.id == "" || seen.contains (creator.id)) continue;
                    seen[creator.id] = true;
                    var target = new MediaItem (creator.id, mode == "music" ? "artist" : "channel", creator.title);
                    target.artwork_uri = creator.artwork_uri;
                    action (item.creators.length == 1 ? (mode == "music" ? _("View Artist") : _("View Channel")) : creator.title,
                        "browse", target);
                }
                if (item.album != null && item.album.kind == "album") {
                    var album = item.album;
                    action (_("View Album"), "browse", album);
                }
            }
        }

        private Gtk.Button action (string title, string kind, MediaItem? target = null) {
            var button = new Gtk.Button.with_label (title); button.add_css_class ("flat");
            var label = button.child as Gtk.Label;
            if (label != null) { label.ellipsize = Pango.EllipsizeMode.END; label.max_width_chars = 32; }
            var owner = WeakRef (this);
            button.clicked.connect (() => {
                var menu = owner.get () as PlayerItemMenu;
                if (menu == null || menu.stopped) return;
                menu.close_menu ();
                switch (kind) {
                    case "radio": menu.coordinator.start_radio.begin (menu.item); break;
                    case "details": menu.browse_requested (menu.mode, menu.item); break;
                    case "browse": if (target != null) menu.browse_requested (menu.mode, target); break;
                }
            });
            append (button); return button;
        }

        public void stop () { stopped = true; sensitive = visible = false; }

        public void show_transport_options (bool visible) {
            if (visible && transport_options == null) {
                transport_options = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
                shuffle_option = new Gtk.ToggleButton.with_label (_("Shuffle"));
                shuffle_option.add_css_class ("flat");
                shuffle_option.toggled.connect (() => {
                    if (!stopped && !updating_options)
                        coordinator.options.begin (mode, shuffle_option.active, coordinator.queue (mode).repeat_mode);
                });
                repeat_option = new Gtk.Button ();
                repeat_option.add_css_class ("flat");
                repeat_option.clicked.connect (() => {
                    if (!stopped) {
                        var queue = coordinator.queue (mode);
                        coordinator.options.begin (mode, queue.shuffle, PlaybackControls.next_repeat_mode (queue.repeat_mode));
                    }
                });
                volume_option = new Gtk.Scale.with_range (Gtk.Orientation.HORIZONTAL, 0, 100, 5);
                volume_option.draw_value = false;
                volume_option.update_property (Gtk.AccessibleProperty.LABEL, _("Volume"), -1);
                volume_option.value_changed.connect (() => {
                    if (!stopped && !updating_options) coordinator.backend.volume = volume_option.get_value () / 100;
                });
                transport_options.append (shuffle_option);
                transport_options.append (repeat_option);
                var volume_label = new Gtk.Label (_("Volume"));
                volume_label.xalign = 0;
                volume_label.add_css_class ("caption-heading");
                transport_options.append (volume_label);
                transport_options.append (volume_option);
                transport_options.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
                prepend (transport_options);
            }
            if (transport_options == null) return;
            var root = get_root ();
            var focus = root == null ? null : root.get_focus ();
            if (!visible && focus != null && focus.is_ancestor (transport_options)) share.grab_focus ();
            transport_options.visible = visible;
            if (!visible) return;
            updating_options = true;
            var queue = coordinator.queue (mode);
            shuffle_option.active = queue.shuffle;
            repeat_option.label = PlaybackControls.repeat_label (queue.repeat_mode);
            volume_option.set_value (coordinator.backend.volume * 100);
            volume_option.update_property (Gtk.AccessibleProperty.VALUE_TEXT,
                _("%d%%").printf ((int) volume_option.get_value ()), -1);
            updating_options = false;
        }

        public Gtk.Popover create_popover () {
            margin_start = margin_end = margin_top = margin_bottom = 8;
            var scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.propagate_natural_height = true; scroll.max_content_height = 480;
            scroll.min_content_width = 220; scroll.child = this;
            var popover = new Gtk.Popover (); popover.child = scroll;
            return popover;
        }

        private void close_menu () {
            var popover = get_ancestor (typeof (Gtk.Popover)) as Gtk.Popover;
            if (popover != null) popover.popdown ();
        }
    }

    // GtkBox allocates a non-expanding child its natural width. Report the
    // proportional sidebar width explicitly, even for mixed suggestion kinds.
    internal class WatchSuggestionsSlot : Gtk.Widget {
        private Gtk.Widget child;
        private int requested_width = -1;
        public int target_width {
            get { return requested_width; }
            set { if (requested_width != value) { requested_width = value; queue_resize (); } }
        }
        public WatchSuggestionsSlot (Gtk.Widget child) { this.child = child; child.set_parent (this); valign = Gtk.Align.START; }
        public override Gtk.SizeRequestMode get_request_mode () { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }
        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            if (orientation == Gtk.Orientation.HORIZONTAL && requested_width >= 0) {
                minimum = natural = requested_width; minimum_baseline = natural_baseline = -1;
            } else child.measure (orientation, for_size, out minimum, out natural, out minimum_baseline, out natural_baseline);
        }
        public override void size_allocate (int width, int height, int baseline) { child.allocate (width, height, baseline, null); }
        public override void snapshot (Gtk.Snapshot snapshot) { snapshot_child (child, snapshot); }
        public override void dispose () { if (child != null) { child.unparent (); child = null; } base.dispose (); }
    }

    // A separate strip keeps the range thumb, buffering fill and input intact.
    internal class SponsorMarkers : Gtk.DrawingArea {
        private Gtk.Scale timeline;
        private SponsorSegment[] segments = {};
        private uint64 revision;
        private double duration;
        private const uint[] COLORS = {0x2ec27e, 0xf6d32d, 0xff7800, 0x62a0ea, 0xdc8add,
            0x00b8c7, 0xffbe6f, 0xed333b, 0x986a44, 0xffffff};

        public SponsorMarkers (Gtk.Scale scale) {
            timeline = scale;
            can_target = false;
            visible = false;
            add_css_class ("sponsor-markers");
            set_draw_func ((area, cr, width, height) => {
                ((SponsorMarkers) area).draw_segments (cr, height);
            });
        }

        public static string category_title (string category) {
            switch (category) {
                case "sponsor": return _("Sponsors");
                case "selfpromo": return _("Self-Promotion");
                case "interaction": return _("Subscribe and Like Reminders");
                case "intro": return _("Intros");
                case "outro": return _("Outros");
                case "preview": return _("Previews and Recaps");
                case "hook": return _("Hooks and Teasers");
                case "filler": return _("Filler and Tangents");
                case "music_offtopic": return _("Non-Music Segments");
                default: return _("Highlight");
            }
        }

        public void refresh (PlaybackCoordinator playback, double length) {
            bool show = length > 0 && playback.sponsor_segments.length > 0 && playback.loaded && playback.mode == "video";
            if (revision == playback.sponsor_revision && visible == show && (!show || duration == length)) return;
            revision = playback.sponsor_revision;
            duration = length;
            visible = show;
            segments = playback.sponsor_segments;
            var description = new StringBuilder ();
            if (visible) foreach (var segment in segments) {
                if (description.len > 0) description.append ("\n");
                description.append (category_title (segment.category) + " · " + PlaybackControls.clock (segment.start));
                if (segment.action == "skip") description.append (" – " + PlaybackControls.clock (segment.end));
            }
            timeline.tooltip_text = visible ? description.str : null;
            timeline.update_property (Gtk.AccessibleProperty.DESCRIPTION, description.str, -1);
            if (visible) queue_draw ();
        }

        private void draw_segments (Cairo.Context cr, int height) {
            var range = timeline.get_range_rect ();
            Graphene.Point origin = Graphene.Point ();
            if (duration <= 0 || range.width <= 0 ||
                !timeline.compute_point (this, Graphene.Point ().init (range.x, 0), out origin)) return;
            bool rtl = timeline.get_direction () == Gtk.TextDirection.RTL && timeline.get_flippable ();
            foreach (var segment in segments) {
                int index = 0;
                foreach (string category in CommunityService.ALL_CATEGORIES) {
                    if (category == segment.category) break;
                    index++;
                }
                uint color = COLORS[index];
                double size = double.max (3, (segment.end - segment.start) / duration * range.width);
                double x = segment.start / duration * range.width;
                if (rtl) x = range.width - x - size;
                cr.rectangle (origin.x + x.clamp (0, range.width - size), height - 5, size, 4);
                cr.set_source_rgb ((color >> 16) / 255.0, ((color >> 8) & 255) / 255.0, (color & 255) / 255.0);
                cr.fill_preserve ();
                cr.set_line_width (1);
                cr.set_source_rgba (0, 0, 0, 0.65);
                cr.stroke ();
            }
        }
    }

    // Shared controls keep the mini player, video overlay and music page in sync.
    public class PlaybackControls : Gtk.Box {
        private PlaybackCoordinator coordinator;
        private Gtk.Button play;
        private Gtk.ToggleButton shuffle;
        private Gtk.Button repeat;
        private Gtk.Scale timeline;
        private SponsorMarkers markers;
        private Gtk.Label elapsed;
        private Gtk.Label remaining;
        private Gtk.VolumeButton volume;
        private Gtk.Box? video_actions;
        private Gtk.GridLayoutChild? progress_cell;
        private Gtk.GridLayoutChild? play_cell;
        private Gtk.GridLayoutChild? actions_cell;
        private bool updating;
        private uint seek_timer;
        private bool dragging;
        private double seek_target;
        private string? seek_entry;
        private string seek_mode;
        public Gtk.Scale seek_bar { get { return timeline; } }
        public Gtk.Box progress_row { get; private set; }
        internal Gtk.Box transport_buttons { get; private set; }
        internal Gtk.Box? mini_time { get; private set; }
        public bool popover_open { get { return volume != null && volume.active; } }
        public bool show_duration { get { return remaining.visible; } set { remaining.visible = value; } }
        public bool show_queue_options {
            get { return shuffle != null && shuffle.visible; }
            set {
                if (shuffle == null || value == shuffle.visible) return;
                var root = get_root ();
                var focus = root == null ? null : root.get_focus ();
                if (!value && focus != null && (focus == shuffle || focus == repeat ||
                    focus.is_ancestor (shuffle) || focus.is_ancestor (repeat))) play.grab_focus ();
                shuffle.visible = repeat.visible = value;
                if (mini_time != null) transport_buttons.spacing = value ? 4 : 2;
            }
        }
        public bool stacked_video {
            get { return progress_cell != null && progress_cell.row == 0 && progress_cell.column == 0; }
            set {
                if (progress_cell == null || stacked_video == value) return;
                progress_cell.column = value ? 0 : 1;
                progress_cell.column_span = value ? 3 : 1;
                play_cell.row = actions_cell.row = value ? 1 : 0;
            }
        }
        public signal void expand_requested ();

        public PlaybackControls (PlaybackCoordinator coordinator, bool compact = false, bool video = false) {
            Object (orientation: video ? Gtk.Orientation.HORIZONTAL : Gtk.Orientation.VERTICAL, spacing: compact ? 0 : 8);
            this.coordinator = coordinator;
            add_css_class ("playback-controls");
            if (video) add_css_class ("inline-video-controls");
            var progress = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            progress_row = progress;
            elapsed = new Gtk.Label ("0:00"); elapsed.add_css_class ("numeric");
            remaining = new Gtk.Label ("0:00"); remaining.add_css_class ("numeric");
            elapsed.add_css_class ("elapsed-time"); remaining.add_css_class ("duration-time");
            if (compact) {
                elapsed.xalign = 0; remaining.xalign = 1;
                foreach (var time in new Gtk.Label[] {elapsed, remaining}) {
                    time.add_css_class ("caption");
                    if (video) { time.add_css_class ("dim-label"); time.width_chars = 8; }
                }
            }
            timeline = new Gtk.Scale.with_range (Gtk.Orientation.HORIZONTAL, 0, 1, 1);
            timeline.add_css_class ("playback-timeline");
            timeline.draw_value = false; timeline.hexpand = true;
            timeline.update_property (Gtk.AccessibleProperty.LABEL, _("Playback Position"),
                Gtk.AccessibleProperty.VALUE_TEXT, elapsed.label, -1);
            timeline.change_value.connect ((scroll, value) => {
                if (!updating && value.is_finite ()) {
                    seek_target = value.clamp (0, timeline.adjustment.upper); seek_mode = coordinator.mode;
                    seek_entry = coordinator.queue (seek_mode).current;
                    if (seek_timer != 0) Source.remove (seek_timer);
                    seek_timer = 0;
                    display_position (seek_target);
                    if (!dragging) seek_timer = Timeout.add (120, () => {
                        seek_timer = 0; commit_seek (); return Source.REMOVE;
                    });
                }
                return false;
            });
            timeline.restrict_to_fill_level = false;
            var pointer = new Gtk.EventControllerLegacy ();
            pointer.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            pointer.event.connect ((event) => {
                var kind = event.get_event_type ();
                if (kind == Gdk.EventType.BUTTON_PRESS || kind == Gdk.EventType.TOUCH_BEGIN) {
                    dragging = true;
                    if (seek_timer != 0) { Source.remove (seek_timer); seek_timer = 0; }
                }
                if (kind == Gdk.EventType.BUTTON_RELEASE || kind == Gdk.EventType.TOUCH_END) { dragging = false; commit_seek (); }
                if (kind == Gdk.EventType.TOUCH_CANCEL || kind == Gdk.EventType.GRAB_BROKEN) cancel_seek ();
                return false;
            });
            timeline.add_controller (pointer);
            unmap.connect (cancel_seek);
            var overlay = new Gtk.Overlay ();
            overlay.child = timeline;
            markers = new SponsorMarkers (timeline);
            overlay.add_overlay (markers);
            if (compact && !video) {
                progress.append (overlay);
                mini_time = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
                mini_time.add_css_class ("dim-label");
                mini_time.margin_end = 6;
                mini_time.valign = Gtk.Align.CENTER;
                mini_time.append (elapsed);
                mini_time.append (new Gtk.Label ("/"));
                mini_time.append (remaining);
            } else {
                progress.append (elapsed); progress.append (overlay); progress.append (remaining);
            }
            progress.hexpand = true;
            if (!video && !compact) append (progress);
            var buttons = new Gtk.Box (Gtk.Orientation.HORIZONTAL, compact ? 4 : 12);
            transport_buttons = buttons;
            buttons.add_css_class ("transport-buttons");
            buttons.halign = video ? Gtk.Align.START : Gtk.Align.CENTER;
            if (!video) {
                shuffle = new Gtk.ToggleButton (); shuffle.icon_name = "media-playlist-shuffle-symbolic";
                shuffle.tooltip_text = _("Shuffle");
                shuffle.update_property (Gtk.AccessibleProperty.LABEL, _("Shuffle"), -1);
                shuffle.toggled.connect (() => {
                    if (!updating) coordinator.options.begin (coordinator.mode, shuffle.active, coordinator.queue (coordinator.mode).repeat_mode);
                }); buttons.append (shuffle);
            }
            if (shuffle != null) shuffle.valign = Gtk.Align.CENTER;
            var previous = BrowsePane.icon_button ("media-skip-backward-symbolic", _("Previous (Ctrl+Alt+Left)"));
            previous.valign = Gtk.Align.CENTER;
            previous.clicked.connect (() => { coordinator.advance.begin (false, true); });
            if (!video) buttons.append (previous);
            play = BrowsePane.icon_button ("media-playback-start-symbolic", _("Play or Pause (Ctrl+Space)"));
            if (video) play.add_css_class ("flat");
            else {
                play.add_css_class ("circular"); play.add_css_class ("suggested-action");
                if (!compact) play.add_css_class ("large-play");
            }
            play.clicked.connect (() => { coordinator.play_pause.begin (); });
            buttons.append (play);
            var next = BrowsePane.icon_button ("media-skip-forward-symbolic", _("Next (Ctrl+Alt+Right)"));
            next.valign = Gtk.Align.CENTER;
            next.clicked.connect (() => { coordinator.advance.begin (false); });
            if (!video) {
                buttons.append (next);
                repeat = BrowsePane.icon_button ("media-playlist-repeat-symbolic", _("Repeat Off"));
                repeat.valign = Gtk.Align.CENTER;
                repeat.clicked.connect (() => {
                    var q = coordinator.queue (coordinator.mode);
                    coordinator.options.begin (coordinator.mode, q.shuffle, next_repeat_mode (q.repeat_mode));
                }); buttons.append (repeat);
                foreach (var button in new Gtk.Button[] {shuffle, previous, next, repeat})
                    button.add_css_class ("flat");
            }
            if (!compact || video) {
                volume = volume_button (video); volume.valign = Gtk.Align.CENTER; volume.value = coordinator.backend.volume;
                volume.tooltip_text = _("Volume");
                volume.value_changed.connect ((value) => { if (!updating) coordinator.backend.volume = value; });
                if (!video) progress.append (volume);
            }
            if (video) {
                var grid = new Gtk.Grid ();
                grid.column_spacing = 8; grid.row_spacing = 4; grid.valign = Gtk.Align.CENTER;
                video_actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
                video_actions.add_css_class ("video-action-buttons"); video_actions.halign = Gtk.Align.END;
                video_actions.append (volume);
                grid.attach (buttons, 0, 0);
                grid.attach (progress, 1, 0);
                grid.attach (video_actions, 2, 0);
                var layout = grid.get_layout_manager ();
                play_cell = (Gtk.GridLayoutChild) layout.get_layout_child (buttons);
                progress_cell = (Gtk.GridLayoutChild) layout.get_layout_child (progress);
                actions_cell = (Gtk.GridLayoutChild) layout.get_layout_child (video_actions);
                append (grid);
            } else append (buttons);
        }

        internal void append_video_action (Gtk.Widget button) {
            video_actions.append (button);
        }

        public void refresh () {
            updating = true;
            if (seek_entry != null && (seek_mode != coordinator.mode || coordinator.queue (seek_mode).current != seek_entry ||
                !coordinator.can_seek)) cancel_seek ();
            play.sensitive = !coordinator.busy || coordinator.preparing_switch || coordinator.decoder_recovering;
            if (shuffle != null) {
                var q = coordinator.queue (coordinator.mode);
                shuffle.active = q.shuffle; shuffle.sensitive = repeat.sensitive = !coordinator.busy;
                repeat.icon_name = q.repeat_mode == "one" ? "media-playlist-repeat-song-symbolic" : "media-playlist-repeat-symbolic";
                repeat.tooltip_text = repeat_label (q.repeat_mode);
                repeat.update_property (Gtk.AccessibleProperty.LABEL, repeat.tooltip_text, -1);
                if (q.repeat_mode == "off") repeat.remove_css_class ("accent"); else repeat.add_css_class ("accent");
            }
            bool playing = !coordinator.transport_paused;
            string icon = playing ? "media-playback-pause-symbolic" : "media-playback-start-symbolic";
            if (play.icon_name != icon) play.icon_name = icon;
            play.update_property (Gtk.AccessibleProperty.LABEL, playing ? _("Pause") : _("Play"), -1);
            timeline.sensitive = coordinator.can_seek;
            if (volume != null) volume.value = coordinator.backend.volume;
            updating = false;
            refresh_position ();
        }

        internal void refresh_position () {
            updating = true;
            double duration = coordinator.transport_duration;
            double position = coordinator.transport_position;
            double buffered = coordinator.loaded ? coordinator.backend.buffered_seconds : 0;
            if (!duration.is_finite ()) duration = 0;
            if (!position.is_finite ()) position = 0;
            if (!buffered.is_finite ()) buffered = 0;
            double upper = double.max (1, duration);
            markers.refresh (coordinator, duration);
            if (timeline.adjustment.upper != upper) timeline.set_range (0, upper);
            if (!dragging && seek_entry == null) timeline.set_value (position);
            timeline.show_fill_level = buffered > 0;
            timeline.fill_level = double.min (upper, position + buffered);
            display_position (seek_entry != null ? seek_target : position);
            remaining.label = coordinator.current_item != null && coordinator.current_item.live ? _("Live") : clock (duration);
            updating = false;
        }

        private void display_position (double position) {
            string text = clock (position);
            if (elapsed.label == text) return;
            elapsed.label = text;
            timeline.update_property (Gtk.AccessibleProperty.VALUE_TEXT, text, -1);
        }

        private void cancel_seek () {
            if (seek_timer != 0) { Source.remove (seek_timer); seek_timer = 0; }
            dragging = false; seek_entry = null;
        }

        private void commit_seek () {
            if (seek_timer != 0) { Source.remove (seek_timer); seek_timer = 0; }
            if (seek_entry != null && coordinator.mode == seek_mode && coordinator.queue (seek_mode).current == seek_entry)
                coordinator.seek (seek_target);
            seek_entry = null;
        }

        public override void dispose () { cancel_seek (); base.dispose (); }

        public static Gtk.VolumeButton volume_button (bool framed = true) {
            var button = new Gtk.VolumeButton ();
            button.get_minus_button ().icon_name = "value-decrease-symbolic";
            button.get_plus_button ().icon_name = "value-increase-symbolic";
            if (!framed) return button;
            // GTK 4.14 added has-frame; keep the GTK 4.12 fallback usable too.
            if (button.get_class ().find_property ("has-frame") != null) button.set ("has-frame", true);
            else {
                var child = button.get_first_child () as Gtk.Button;
                if (child != null) child.remove_css_class ("flat");
            }
            return button;
        }

        public static string clock (double seconds) {
            int value = seconds.is_finite () ? (int) double.max (0, seconds) : 0;
            return value >= 3600 ? "%d:%02d:%02d".printf (value / 3600, value / 60 % 60, value % 60) : "%d:%02d".printf (value / 60, value % 60);
        }

        internal static string next_repeat_mode (string current) {
            return current == "off" ? "all" : current == "all" ? "one" : "off";
        }

        internal static string repeat_label (string current) {
            return current == "off" ? _("Repeat Off") : current == "all" ? _("Repeat All") : _("Repeat One");
        }
    }

    // Keep the scene static between artwork changes. It holds a sampled color,
    // never another copy of the artwork or a separate image request.
    internal class MusicBackdrop : Gtk.Widget {
        private Gtk.Widget content;
        private Gdk.RGBA tint;
        internal bool has_accent { get; private set; }

        public MusicBackdrop (Gtk.Widget content) {
            layout_manager = new Gtk.BinLayout ();
            this.content = content; content.set_parent (this);
            hexpand = vexpand = true; add_css_class ("music-backdrop");
        }

        internal void set_texture (Gdk.Texture? texture) {
            has_accent = false;
            if (texture != null && texture.get_width () <= 512 && texture.get_height () <= 512) {
                var downloader = new Gdk.TextureDownloader (texture);
                downloader.set_format (Gdk.MemoryFormat.R8G8B8A8);
                size_t stride;
                var bytes = downloader.download_bytes (out stride);
                unowned uint8[] pixels = bytes.get_data ();
                double red = 0, green = 0, blue = 0, total = 0;
                int width = texture.get_width (), height = texture.get_height ();
                for (int y = 0; y < height; y += int.max (1, height / 12)) {
                    for (int x = 0; x < width; x += int.max (1, width / 12)) {
                        int offset = (int) (y * stride + x * 4);
                        double alpha = pixels[offset + 3] / 255.0;
                        double r = pixels[offset] / 255.0, g = pixels[offset + 1] / 255.0, b = pixels[offset + 2] / 255.0;
                        double high = double.max (r, double.max (g, b)), low = double.min (r, double.min (g, b));
                        double weight = alpha * (0.2 + high - low);
                        red += r * weight; green += g * weight; blue += b * weight; total += weight;
                    }
                }
                if (total > 0) {
                    tint = Gdk.RGBA () { red = (float) (red / total), green = (float) (green / total), blue = (float) (blue / total), alpha = 0.14f };
                    has_accent = true;
                }
            }
            queue_draw ();
        }

        public override void snapshot (Gtk.Snapshot snapshot) {
            if (has_accent) {
                float width = get_width (), height = get_height ();
                var clear = tint; clear.alpha = 0;
                snapshot.append_radial_gradient (Graphene.Rect ().init (0, 0, width, height),
                    Graphene.Point ().init (width * 0.30f, height * 0.25f), float.max (1, width * 0.85f), float.max (1, height * 0.85f), 0, 1,
                    new Gsk.ColorStop[] {Gsk.ColorStop () { offset = 0, color = tint }, Gsk.ColorStop () { offset = 1, color = clear }});
            }
            snapshot_child (content, snapshot);
        }
        public override void dispose () { if (content != null) { content.unparent (); content = null; } base.dispose (); }
    }

    public class PlayerPane : Gtk.Box {
        private PlaybackCoordinator coordinator;
        private Gtk.Stack modes;
        private Gtk.Box failure;
        private Gtk.Label failure_label;
        private Gtk.Button failure_retry;
        private Gtk.Button failure_helpers;
        private WatchDetails video_details;
        private WatchDetails music_details;
        private Gtk.Stack watch_details;
        private AspectContent video_frame;
        private Gtk.ScrolledWindow video_scroll;
        private Adw.BreakpointBin video_adaptive;
        private Gtk.Box video_layout;
        private WatchSuggestionsSlot suggestions_slot;
        private Gtk.Box suggestions_column;
        private Gtk.Box video_main;
        private Gtk.Stack suggestions;
        private VideoQueue video_queue;
        private Gtk.Box autoplay_prompt;
        private Gtk.Label autoplay_prompt_heading;
        private Gtk.Label autoplay_prompt_title;
        private Gtk.ToggleButton theater_button;
        private bool fullscreen_layout;
        private bool navigation_sidebar_hidden;
        private bool saving_theater;
        private bool closing;
        public bool theater_mode { get; private set; }
        public bool working { get { return saving_theater || (music_like != null && music_like.working) ||
            (floating_item_menu != null && floating_item_menu.working); } }
        private Artwork cover;
        private string? empty_section;
        private Gtk.Box music;
        private Gtk.Label music_title;
        private CreatorLinks music_artist;
        private Gtk.Button music_album;
        private Gtk.Label music_album_title;
        private Gtk.Button radio;
        private PlaybackControls music_controls;
        private Gtk.Box music_actions;
        private MediaLikeButton? music_like;
        private Gtk.Button music_save;
        internal bool phone_music {
            get { return music.has_css_class ("phone-player"); }
            set {
                if (value) music.add_css_class ("phone-player");
                else music.remove_css_class ("phone-player");
            }
        }
        private LibraryService? library_service;
        private Gtk.Button music_info;
        private Gtk.Button music_share;
        private Gtk.Button music_retry;
        private Gtk.Box music_item_menu;
        private PlaybackControls video_controls;
        private PlaybackControls floating_controls;
        private Gtk.Box floating_header;
        private Gtk.Label floating_title;
        private Gtk.MenuButton floating_options;
        private Gtk.MenuButton video_settings;
        private PlayerItemMenu? floating_item_menu;
        private string floating_menu_identity = "";
        private bool floating;
        private Gtk.Revealer overlay_controls;
        private Gtk.Revealer feedback;
        private Gtk.Label feedback_label;
        private uint feedback_timer;
        private Gtk.EventControllerFocus control_focus;
        private Gtk.DropDown captions;
        private Gtk.DropDown video_speed;
        private Gtk.DropDown video_quality;
        private Gtk.Label loaded_resolution;
        private Gtk.DropDown music_speed;
        private Gtk.Button fullscreen_button;
        private bool updating;
        private uint hide_timer;
        private ulong captions_handler;
        private bool was_paused = true;
        private Gtk.Box loading_indicator;
        private Gtk.Box music_loading_indicator;
        private Gtk.Label music_loading_label;
        private Gtk.Label loading_label;
        private Gtk.Button music_cancel_opening;
        private Gtk.Button cancel_opening;
        private Gtk.Widget video_surface;
        private uint video_focus_tick;
        private uint layout_tick;
        private double? relative_target;
        private double relative_origin;
        private int64 relative_at;
        private ulong seek_handler;
        private Artwork video_poster;
        private CommunityPresentation? poster_presentation;
        private bool video_started;
        private ulong restarted_handler;
        private uint click_timer;
        private double previous_volume = 1;
        private bool pointer_on_controls;
        private bool interacting_with_controls;
        private bool settings_open;
        private string identity = "";
        private string watch_identity = "";
        private string interaction_identity = "";
        private int announced_countdown;
        private MediaItem? displayed_item;
        public signal void collapse_requested ();
        public signal void expand_requested ();
        public signal void close_floating_requested ();
        public signal void fullscreen_requested ();
        public signal void options_requested ();
        public signal void creator_requested (MediaItem creator);
        public signal void media_details_requested (string section, MediaItem item);
        public signal void save_requested (MediaItem item);
        internal signal void timeline_visibility_changed ();

        public PlayerPane (PlaybackCoordinator coordinator, Gtk.Widget video_view, WatchDetails video_details, WatchDetails music_details,
                           bool theater_mode = false, LibraryService? service = null) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.coordinator = coordinator;
            this.library_service = service;
            add_css_class ("player-pane");
            this.video_details = video_details; this.music_details = music_details;
            this.theater_mode = theater_mode;
            failure = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            failure.margin_start = failure.margin_end = 12;
            failure.margin_top = failure.margin_bottom = 12;
            failure.add_css_class ("card");
            failure_label = new Gtk.Label (""); failure_label.wrap = true; failure_label.xalign = 0;
            failure_label.margin_start = failure_label.margin_end = 12; failure_label.margin_top = 12;
            failure.append (failure_label);
            var failure_actions = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            failure_actions.halign = Gtk.Align.START;
            failure_actions.margin_start = failure_actions.margin_end = 12; failure_actions.margin_bottom = 12;
            failure_retry = new Gtk.Button.with_label (_("Retry Playback"));
            failure_retry.add_css_class ("suggested-action");
            failure_retry.clicked.connect (() => { coordinator.retry.begin (); });
            failure_actions.append (failure_retry);
            failure_helpers = new Gtk.Button.with_label (_("Check Helpers"));
            failure_helpers.clicked.connect (() => { coordinator.show_helper_diagnostics (); });
            failure_actions.append (failure_helpers);
            var dismiss_failure = BrowsePane.icon_button ("window-close-symbolic", _("Dismiss Playback Error"));
            dismiss_failure.clicked.connect (() => { coordinator.dismiss_playback_error (); refresh (); });
            failure_actions.append (dismiss_failure);
            failure.append (failure_actions); failure.visible = false; append (failure);
            modes = UiMotion.crossfade_stack (); modes.vexpand = true;
            modes.vhomogeneous = false;
            append (modes);

            music = new Gtk.Box (Gtk.Orientation.VERTICAL, 12); music.add_css_class ("now-playing");
            music.valign = Gtk.Align.CENTER;
            cover = new Artwork (null, true, 160); cover.hexpand = true;
            cover.halign = Gtk.Align.FILL;
            cover.vexpand = false; cover.valign = Gtk.Align.CENTER;
            cover.add_css_class ("now-playing-cover");
            var cover_clamp = new Adw.Clamp (); cover_clamp.maximum_size = 440; cover_clamp.tightening_threshold = 360;
            cover_clamp.child = cover; music.append (cover_clamp);
            music_title = new Gtk.Label (_("Nothing Playing")); music_title.wrap = true;
            music_title.wrap_mode = Pango.WrapMode.WORD_CHAR;
            music_title.lines = 2; music_title.ellipsize = Pango.EllipsizeMode.END;
            music_title.xalign = 0.5f; music_title.justify = Gtk.Justification.CENTER; music_title.add_css_class ("title-1");
            music_artist = new CreatorLinks (); music_artist.text.xalign = 0.5f; music_artist.text.wrap = true;
            music_artist.text.justify = Gtk.Justification.CENTER;
            music_artist.creator_requested.connect ((creator) => { creator_requested (creator); });
            music_title.margin_top = 8;
            music.append (music_title); music.append (music_artist);
            music_album = new Gtk.Button (); music_album.add_css_class ("flat"); music_album.add_css_class ("music-album-link");
            music_album.halign = Gtk.Align.CENTER; music_album.visible = false;
            var album_content = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            album_content.append (new Gtk.Image.from_icon_name ("media-optical-symbolic"));
            music_album_title = new Gtk.Label (""); music_album_title.max_width_chars = 30; music_album_title.ellipsize = Pango.EllipsizeMode.END;
            album_content.append (music_album_title); music_album.child = album_content;
            music_album.clicked.connect (() => {
                var album = coordinator.current_item == null ? null : coordinator.current_item.album;
                if (album != null && album.kind == "album") media_details_requested ("music", album);
            });
            music.append (music_album);
            radio = new Gtk.Button.with_label (_("Start Radio")); radio.tooltip_text = _("Start Radio"); radio.add_css_class ("flat");
            radio.clicked.connect (() => {
                var seed = coordinator.current_item;
                if (coordinator.radio_seed != null) coordinator.stop_radio ();
                else if (seed != null) coordinator.start_radio.begin (seed);
            });
            music_loading_indicator = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            music_loading_indicator.halign = Gtk.Align.CENTER;
            var music_spinner = new Gtk.Spinner (); music_spinner.spinning = true;
            music_loading_indicator.append (music_spinner);
            music_loading_label = new Gtk.Label (""); music_loading_indicator.append (music_loading_label);
            music_loading_label.wrap = true; music_loading_label.wrap_mode = Pango.WrapMode.WORD_CHAR;
            music_loading_label.add_css_class ("dim-label");
            music_cancel_opening = new Gtk.Button.with_label (_("Cancel"));
            music_cancel_opening.clicked.connect (() => { coordinator.stop.begin (); });
            music_loading_indicator.append (music_cancel_opening);
            music_loading_indicator.visible = false; music.append (music_loading_indicator);
            music_actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8); music_actions.add_css_class ("music-player-actions");
            music_actions.halign = Gtk.Align.CENTER;
            music_info = new Gtk.Button.with_label (_("Song Details")); music_info.tooltip_text = _("View Media Details"); music_info.add_css_class ("flat");
            music_info.clicked.connect (() => { options_requested (); });
            music_share = new Gtk.Button.with_label (_("Copy Song Link")); music_share.tooltip_text = _("Copy Song Link"); music_share.add_css_class ("flat");
            music_share.clicked.connect (() => {
                var item = coordinator.current_item;
                if (closing || item == null || !item.playable) return;
                try {
                    get_clipboard ().set_text (LinkTarget.share_url (item.id, null, "music"));
                    coordinator.message (_("Song link copied"));
                } catch (LinkError e) { coordinator.message (_("Could not copy this song link")); }
            });
            music_controls = new PlaybackControls (coordinator); music.append (music_controls);
            music_save = BrowsePane.icon_button ("anthology-playlist-add-symbolic", _("Add to Playlist…"));
            music_save.add_css_class ("flat");
            music_save.add_css_class ("circular");
            music_save.visible = false;
            music_save.clicked.connect (() => { if (coordinator.current_item != null) save_requested (coordinator.current_item); });
            music_actions.append (music_save);
            var music_settings = BrowsePane.menu_button ("view-more-symbolic", _("Song Options"));
            music_settings.has_frame = false;
            music_settings.add_css_class ("circular");
            var music_settings_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            music_settings_box.add_css_class ("player-settings");
            music_settings_box.add_css_class ("music-options");
            music_settings_box.margin_start = music_settings_box.margin_end = music_settings_box.margin_top = music_settings_box.margin_bottom = 12;
            music_speed = new Gtk.DropDown.from_strings ({"0.5×", "1×", "1.25×", "1.5×", "2×"}); music_speed.selected = 1;
            music_speed.tooltip_text = _("Playback speed");
            music_speed.notify["selected"].connect (() => {
                if (!updating) coordinator.backend.speed (new double[] {0.5, 1, 1.25, 1.5, 2}[music_speed.selected]);
            });
            add_setting (music_settings_box, _("Playback speed"), music_speed);
            music_settings_box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            music_settings_box.append (radio);
            music_settings_box.append (music_info);
            music_settings_box.append (music_share);
            music_retry = new Gtk.Button.with_label (_("Retry Playback"));
            music_retry.visible = false;
            music_retry.clicked.connect (() => { coordinator.retry.begin (); }); music_settings_box.append (music_retry);
            music_item_menu = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); music_settings_box.append (music_item_menu);
            music_settings_box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            var music_collapse = new Gtk.Button.with_label (_("Collapse Player"));
            music_collapse.tooltip_text = _("Collapse Player");
            music_collapse.clicked.connect (() => { collapse_requested (); });
            music_settings_box.append (music_collapse);
            var options_scroll = new Gtk.ScrolledWindow ();
            options_scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            options_scroll.propagate_natural_height = true; options_scroll.max_content_height = 480;
            options_scroll.child = music_settings_box;
            var music_popover = new Gtk.Popover (); music_popover.child = options_scroll; music_settings.popover = music_popover;
            radio.clicked.connect (music_popover.popdown);
            music_info.clicked.connect (music_popover.popdown);
            music_share.clicked.connect (music_popover.popdown);
            music_retry.clicked.connect (music_popover.popdown);
            music_collapse.clicked.connect (music_popover.popdown);
            ContextMenu.bind (music, music_settings);
            music_actions.append (music_settings);
            music.append (music_actions);
            var now_playing_clamp = new Adw.Clamp (); now_playing_clamp.maximum_size = 480; now_playing_clamp.child = music;
            now_playing_clamp.hexpand = now_playing_clamp.vexpand = true;
            var music_scroll = new Gtk.ScrolledWindow (); music_scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            music_scroll.child = now_playing_clamp;
            var adaptive_music = new Adw.BreakpointBin (); adaptive_music.width_request = 300; adaptive_music.height_request = 240;
            var music_canvas = new Adw.Clamp (); music_canvas.maximum_size = 560;
            music_canvas.margin_start = music_canvas.margin_end = music_canvas.margin_top = music_canvas.margin_bottom = 24;
            music_canvas.child = music_scroll;
            var music_stage = new Adw.Clamp (); music_stage.orientation = Gtk.Orientation.VERTICAL;
            music_stage.maximum_size = music_stage.tightening_threshold = 880;
            music_stage.child = music_canvas; music_stage.vexpand = true;
            var backdrop = new MusicBackdrop (music_stage);
            cover.notify["texture"].connect (() => { backdrop.set_texture (cover.texture); });
            adaptive_music.child = backdrop;
            var narrow_music = new Adw.Breakpoint (Adw.BreakpointCondition.parse ("max-width: 720sp"));
            var short_music = new Adw.Breakpoint (Adw.BreakpointCondition.parse ("max-height: 720sp"));
            var short_narrow_music = new Adw.Breakpoint (Adw.BreakpointCondition.parse ("max-width: 720sp and max-height: 720sp"));
            var phone = new Adw.Breakpoint (Adw.BreakpointCondition.parse ("max-width: 480sp"));
            var short_phone = new Adw.Breakpoint (Adw.BreakpointCondition.parse ("max-width: 480sp and max-height: 720sp"));
            var small_phone = new Adw.Breakpoint (Adw.BreakpointCondition.parse ("max-width: 480sp and max-height: 520sp"));
            foreach (var breakpoint in new Adw.Breakpoint[] {narrow_music, short_narrow_music, phone, short_phone, small_phone}) {
                breakpoint.add_setter (music_canvas, "margin-start", 16);
                breakpoint.add_setter (music_canvas, "margin-end", 16);
                breakpoint.add_setter (music_canvas, "margin-top", 12);
                breakpoint.add_setter (music_canvas, "margin-bottom", 12);
            }
            foreach (var breakpoint in new Adw.Breakpoint[] {short_music, short_narrow_music, short_phone}) {
                breakpoint.add_setter (cover_clamp, "maximum-size", 240);
                breakpoint.add_setter (cover_clamp, "tightening-threshold", 200);
            }
            foreach (var breakpoint in new Adw.Breakpoint[] {phone, short_phone, small_phone}) {
                breakpoint.add_setter (this, "phone-music", true);
                breakpoint.add_setter (music, "spacing", 8);
                breakpoint.add_setter (music_controls.transport_buttons, "spacing", 8);
                breakpoint.add_setter (music_title, "margin-top", 0);
                breakpoint.add_setter (music_artist.text, "lines", 2);
                breakpoint.add_setter (music_settings_box, "spacing", 6);
            }
            small_phone.add_setter (cover, "display-size", 112);
            small_phone.add_setter (cover_clamp, "maximum-size", 112);
            small_phone.add_setter (cover_clamp, "tightening-threshold", 96);
            small_phone.add_setter (options_scroll, "max-content-height", 288);
            adaptive_music.add_breakpoint (narrow_music); adaptive_music.add_breakpoint (short_music);
            adaptive_music.add_breakpoint (short_narrow_music);
            adaptive_music.add_breakpoint (phone); adaptive_music.add_breakpoint (short_phone);
            adaptive_music.add_breakpoint (small_phone);
            adaptive_music.vexpand = true; modes.add_named (adaptive_music, "music");

            video_main = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            video_main.hexpand = true;
            var overlay = new Gtk.Overlay (); overlay.vexpand = true; overlay.add_css_class ("video-surface");
            video_view.hexpand = video_view.vexpand = true;
            video_view.focusable = true;
            video_view.update_property (Gtk.AccessibleProperty.LABEL, _("Video Playback"), -1);
            overlay.child = video_view;
            video_surface = video_view;
            video_poster = new Artwork ();
            video_poster.add_css_class ("video-loading-artwork");
            video_poster.hexpand = video_poster.vexpand = true;
            video_poster.halign = video_poster.valign = Gtk.Align.FILL;
            video_poster.can_target = false;
            video_poster.visible = false;
            overlay.add_overlay (video_poster);
            autoplay_prompt = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            autoplay_prompt.add_css_class ("card"); autoplay_prompt.add_css_class ("autoplay-prompt");
            autoplay_prompt.halign = autoplay_prompt.valign = Gtk.Align.CENTER;
            autoplay_prompt.margin_start = autoplay_prompt.margin_end = 16;
            autoplay_prompt.visible = false;
            autoplay_prompt_heading = new Gtk.Label (""); autoplay_prompt_heading.add_css_class ("heading");
            autoplay_prompt.append (autoplay_prompt_heading);
            autoplay_prompt_title = new Gtk.Label (""); autoplay_prompt_title.wrap = true;
            autoplay_prompt_title.max_width_chars = 30; autoplay_prompt_title.lines = 2;
            autoplay_prompt_title.ellipsize = Pango.EllipsizeMode.END;
            autoplay_prompt.append (autoplay_prompt_title);
            var autoplay_actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12); autoplay_actions.halign = Gtk.Align.CENTER;
            var autoplay_cancel = new Gtk.Button.with_label (_("Cancel"));
            autoplay_cancel.clicked.connect (() => { coordinator.cancel_video_autoplay (); });
            var autoplay_play = new Gtk.Button.with_label (_("Play Now")); autoplay_play.add_css_class ("suggested-action");
            autoplay_play.clicked.connect (() => { coordinator.play_video_next.begin (); });
            autoplay_actions.append (autoplay_cancel); autoplay_actions.append (autoplay_play);
            autoplay_prompt.append (autoplay_actions); overlay.add_overlay (autoplay_prompt);
            // FILE_LOADED precedes the decoded picture. Keep the thumbnail
            // through initial buffering, then leave subsequent stalls on video.
            restarted_handler = coordinator.backend.restarted.connect (() => {
                if (closing || !coordinator.loaded) return;
                video_started = true; video_poster.visible = false;
            });
            var clicks = new Gtk.GestureClick ();
            clicks.button = Gdk.BUTTON_PRIMARY;
            clicks.released.connect ((presses, x, y) => {
                var device = clicks.get_current_event_device ();
                video_clicked (presses, device != null && device.get_source () == Gdk.InputSource.TOUCHSCREEN,
                    x / double.max (1, video_view.get_width ()));
            });
            clicks.cancel.connect (cancel_pending_click);
            video_view.add_controller (clicks);
            feedback_label = new Gtk.Label ("");
            feedback_label.add_css_class ("video-feedback");
            feedback_label.add_css_class ("numeric");
            feedback = UiMotion.revealer ();
            feedback.halign = feedback.valign = Gtk.Align.CENTER;
            feedback.can_target = false;
            feedback.child = feedback_label;
            overlay.add_overlay (feedback);
            loading_indicator = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            loading_indicator.add_css_class ("player-loading");
            loading_indicator.halign = loading_indicator.valign = Gtk.Align.CENTER;
            loading_indicator.can_target = false;
            var spinner = new Gtk.Spinner (); spinner.spinning = true;
            loading_indicator.append (spinner);
            loading_label = new Gtk.Label (""); loading_indicator.append (loading_label);
            cancel_opening = new Gtk.Button.with_label (_("Cancel"));
            cancel_opening.clicked.connect (() => { coordinator.stop.begin (); });
            loading_indicator.append (cancel_opening);
            loading_indicator.visible = false; overlay.add_overlay (loading_indicator);
            var controls = new Adw.BreakpointBin ();
            controls.add_css_class ("video-controls");
            controls.width_request = 240;
            controls.height_request = 48;
            video_controls = new PlaybackControls (coordinator, false, true);
            controls.child = video_controls;
            var narrow_controls = new Adw.Breakpoint (Adw.BreakpointCondition.parse ("max-width: 450sp"));
            narrow_controls.add_setter (video_controls, "stacked-video", true);
            narrow_controls.add_setter (controls, "height-request", 74);
            controls.add_breakpoint ((owned) narrow_controls);
            var settings = BrowsePane.menu_button ("emblem-system-symbolic", _("Playback Settings"));
            video_settings = settings;
            var settings_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            settings_box.add_css_class ("player-settings");
            settings_box.margin_start = settings_box.margin_end = settings_box.margin_top = settings_box.margin_bottom = 12;
            video_quality = new Gtk.DropDown.from_strings ({_("Automatic"), "144p", "240p", "360p", "480p", "720p", "1080p", "1440p", "2160p", "4320p"});
            video_quality.tooltip_text = _("Video quality");
            video_quality.update_property (Gtk.AccessibleProperty.LABEL, _("Video quality"), -1);
            video_quality.notify["selected"].connect (() => {
                if (!updating && video_quality.selected < PlaybackCoordinator.VIDEO_HEIGHTS.length)
                    coordinator.configure_video_quality.begin (PlaybackCoordinator.VIDEO_HEIGHTS[video_quality.selected]);
            });
            add_setting (settings_box, _("Video quality"), video_quality);
            loaded_resolution = new Gtk.Label (null);
            loaded_resolution.xalign = 0;
            loaded_resolution.add_css_class ("caption");
            loaded_resolution.add_css_class ("dim-label");
            settings_box.append (loaded_resolution);
            video_speed = new Gtk.DropDown.from_strings ({"0.5×", "1×", "1.25×", "1.5×", "2×"}); video_speed.selected = 1;
            video_speed.tooltip_text = _("Playback speed");
            video_speed.notify["selected"].connect (() => { if (!updating) coordinator.backend.speed (new double[] {0.5, 1, 1.25, 1.5, 2}[video_speed.selected]); });
            add_setting (settings_box, _("Playback speed"), video_speed);
            captions = new Gtk.DropDown.from_strings ({_("Subtitles off")}); captions.tooltip_text = _("Subtitle track");
            captions.notify["selected"].connect (() => { if (!updating) coordinator.subtitle (captions.selected); });
            add_setting (settings_box, _("Subtitles"), captions);
            var settings_popover = new Gtk.Popover (); settings_popover.child = settings_box; settings.popover = settings_popover;
            ContextMenu.bind (video_view, settings);
            settings.notify["active"].connect (() => { settings_open = settings.active; reveal_controls (); });
            video_controls.append_video_action (settings);
            theater_button = new Gtk.ToggleButton ();
            theater_button.icon_name = "view-theater-symbolic";
            theater_button.tooltip_text = _("Theater Mode (T)");
            theater_button.update_property (Gtk.AccessibleProperty.LABEL, _("Theater Mode"), -1);
            theater_button.active = theater_mode;
            theater_button.toggled.connect (() => { configure_theater_mode (theater_button.active); });
            video_controls.append_video_action (theater_button);
            fullscreen_button = BrowsePane.icon_button ("view-fullscreen-symbolic", _("Toggle Fullscreen (F11)"));
            fullscreen_button.clicked.connect (() => { fullscreen_requested (); }); video_controls.append_video_action (fullscreen_button);
            overlay_controls = UiMotion.revealer (); overlay_controls.valign = Gtk.Align.END;
            overlay_controls.add_css_class ("video-controls-revealer");
            overlay_controls.child = controls; overlay_controls.reveal_child = true; overlay.add_overlay (overlay_controls);
            floating_header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            floating_header.add_css_class ("floating-video-header");
            floating_header.valign = Gtk.Align.START; floating_header.visible = false;
            floating_title = new Gtk.Label (""); floating_title.xalign = 0; floating_title.hexpand = true;
            floating_title.ellipsize = Pango.EllipsizeMode.END;
            floating_title.add_css_class ("heading"); floating_header.append (floating_title);
            floating_options = BrowsePane.menu_button ("view-more-symbolic", _("More Video Options"));
            floating_header.append (floating_options);
            ContextMenu.bind (floating_title, floating_options);
            ContextMenu.bind (floating_options, floating_options);
            var expand = BrowsePane.icon_button ("view-restore-symbolic", _("Show Player (Ctrl+P)"));
            expand.clicked.connect (() => { expand_requested (); }); floating_header.append (expand);
            var close_floating = BrowsePane.icon_button ("window-close-symbolic", _("Close Mini Player"));
            close_floating.clicked.connect (() => { close_floating_requested (); }); floating_header.append (close_floating);
            overlay.add_overlay (floating_header);
            floating_controls = new PlaybackControls (coordinator, true, true);
            floating_controls.add_css_class ("video-controls");
            floating_controls.show_duration = false;
            floating_controls.valign = Gtk.Align.END; floating_controls.visible = false;
            overlay.add_overlay (floating_controls);
            var motion = new Gtk.EventControllerMotion ();
            motion.motion.connect (() => { reveal_controls (); }); overlay.add_controller (motion);
            var control_motion = new Gtk.EventControllerMotion ();
            control_motion.enter.connect (() => { pointer_on_controls = true; reveal_controls (); });
            control_motion.leave.connect (() => { pointer_on_controls = false; reveal_controls (); }); controls.add_controller (control_motion);
            control_focus = new Gtk.EventControllerFocus ();
            control_focus.enter.connect (() => { reveal_controls (); }); controls.add_controller (control_focus);
            control_focus.leave.connect (() => { reveal_controls (); });
            var control_press = new Gtk.GestureClick ();
            control_press.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            control_press.pressed.connect (() => { interacting_with_controls = true; reveal_controls (); });
            control_press.released.connect (() => { interacting_with_controls = false; reveal_controls (); });
            control_press.stopped.connect (() => { interacting_with_controls = false; reveal_controls (); });
            controls.add_controller (control_press);
            var player_focus = new Gtk.EventControllerFocus ();
            player_focus.enter.connect (() => { reveal_controls (); }); add_controller (player_focus);
            var keys = new Gtk.EventControllerKey ();
            keys.key_pressed.connect ((keyval, keycode, modifiers) => { return handle_video_key (keyval, modifiers); });
            keys.propagation_phase = Gtk.PropagationPhase.CAPTURE; add_controller (keys);
            var floating_keys = new Gtk.EventControllerKey ();
            floating_keys.key_pressed.connect ((keyval, keycode, modifiers) => { return floating && handle_video_key (keyval, modifiers); });
            floating_keys.propagation_phase = Gtk.PropagationPhase.CAPTURE; overlay.add_controller (floating_keys);
            video_frame = new AspectContent (overlay, 16.0f / 9.0f);
            video_main.append (video_frame);
            watch_details = new Gtk.Stack ();
            watch_details.vhomogeneous = false;
            watch_details.add_named (video_details, "video"); watch_details.add_named (music_details, "music");
            video_main.append (watch_details);
            suggestions = new Gtk.Stack ();
            suggestions.vhomogeneous = false;
            suggestions.add_named (video_details.suggestions, "video");
            suggestions.add_named (music_details.suggestions, "music");
            suggestions.valign = Gtk.Align.START;
            video_queue = new VideoQueue (coordinator, service);
            video_queue.creator_requested.connect ((creator) => { creator_requested (creator); });
            video_queue.details_requested.connect ((mode, item) => { media_details_requested (mode, item); });
            video_queue.save_requested.connect ((item) => { save_requested (item); });
            suggestions_column = new Gtk.Box (Gtk.Orientation.VERTICAL, 16);
            suggestions_column.append (video_queue); suggestions_column.append (suggestions);
            suggestions_slot = new WatchSuggestionsSlot (suggestions_column);
            video_layout = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            video_layout.add_css_class ("watch-layout");
            video_layout.append (video_main); video_layout.append (suggestions_slot);
            video_scroll = new Gtk.ScrolledWindow (); video_scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            video_scroll.child = video_layout;
            video_adaptive = new Adw.BreakpointBin ();
            video_adaptive.width_request = 300; video_adaptive.height_request = 200;
            video_adaptive.child = video_scroll;
            var stacked_video = new Adw.Breakpoint (Adw.BreakpointCondition.parse ("max-width: 1250sp"));
            video_adaptive.add_breakpoint ((owned) stacked_video);
            video_adaptive.notify["current-breakpoint"].connect (update_video_layout);
            video_scroll.vadjustment.changed.connect (schedule_video_layout);
            video_scroll.hadjustment.changed.connect (schedule_video_layout);
            modes.add_named (video_adaptive, "video");
            update_video_layout ();
            captions_handler = coordinator.captions_changed.connect ((labels) => {
                bool previous = updating; updating = true;
                captions.model = new Gtk.StringList (labels); captions.selected = coordinator.selected_subtitle;
                updating = previous;
            });
            map.connect (reveal_controls);
            unmap.connect (cancel_interaction);
            foreach (var playback_controls in new PlaybackControls[] {music_controls, video_controls, floating_controls}) {
                playback_controls.map.connect (() => { timeline_visibility_changed (); });
                playback_controls.unmap.connect (() => { timeline_visibility_changed (); });
            }
            seek_handler = coordinator.seeked.connect (() => { relative_target = null; });
        }

        internal void video_clicked (int presses, bool touch = false, double fraction = 0.5) {
            video_surface.grab_focus ();
            reveal_controls ();
            cancel_pending_click ();
            if (presses == 2) {
                if (touch && (fraction < 1.0 / 3 || fraction > 2.0 / 3)) seek_relative (fraction < 0.5 ? -10 : 10);
                else if (floating) expand_requested ();
                else fullscreen_requested ();
                return;
            }
            // A tap exposes the controls; playback stays on the explicit button.
            if (touch) return;
            if (presses != 1) return;
            string mode = coordinator.mode;
            string? entry = coordinator.queue (mode).current;
            click_timer = Timeout.add ((uint) Gtk.Settings.get_default ().gtk_double_click_time, () => {
                click_timer = 0;
                if (coordinator.mode == mode && coordinator.queue (mode).current == entry) coordinator.play_pause.begin ();
                return Source.REMOVE;
            });
        }

        private void cancel_pending_click () {
            if (click_timer != 0) { Source.remove (click_timer); click_timer = 0; }
        }

        private void seek_relative (int seconds) {
            if (!coordinator.can_seek) return;
            double position = coordinator.transport_position;
            if (!position.is_finite ()) return;
            int64 now = get_monotonic_time ();
            double origin = position;
            double start = position;
            if (relative_target != null && now - relative_at < 1000000 &&
                position >= double.min (relative_origin, relative_target) - 0.5 &&
                position <= double.max (relative_origin, relative_target) + 0.5) {
                if ((position - relative_target).abs () > 0.5) start = relative_target;
                origin = relative_origin;
            }
            double target = double.max (0, start + seconds);
            if (coordinator.transport_duration > 0) target = double.min (target, coordinator.transport_duration);
            coordinator.seek (target);
            relative_origin = origin; relative_target = target; relative_at = now;
            video_controls.refresh ();
            string amount = seconds < 0 ? _("−%d s").printf (-seconds) : _("+%d s").printf (seconds);
            show_feedback (amount + " · " + PlaybackControls.clock (target));
        }

        private void show_feedback (string text) {
            feedback_label.label = text;
            feedback.reveal_child = true;
            if (feedback_timer != 0) Source.remove (feedback_timer);
            feedback_timer = Timeout.add (900, () => {
                feedback_timer = 0; feedback.reveal_child = false; return Source.REMOVE;
            });
        }

        internal bool handle_video_key (uint keyval, Gdk.ModifierType modifiers) {
            reveal_controls ();
            if (keyval == Gdk.Key.Escape && coordinator.autoplay_countdown > 0) {
                coordinator.cancel_video_autoplay (); return true;
            }
            if (modes.visible_child_name != "video" || (modifiers & (Gdk.ModifierType.CONTROL_MASK |
                Gdk.ModifierType.ALT_MASK | Gdk.ModifierType.SUPER_MASK | Gdk.ModifierType.META_MASK)) != 0) return false;
            var focus = get_root () == null ? null : get_root ().get_focus ();
            // Preserve native key handling for controls and chapter navigation.
            for (var widget = focus; widget != null && widget != this; widget = widget.get_parent ()) {
                if (widget is Gtk.Editable || widget is Gtk.TextView || widget is Gtk.Button ||
                    widget is Gtk.MenuButton || widget is Gtk.Range || widget is Gtk.DropDown ||
                    widget is Gtk.Popover || widget is WatchTimeline) return false;
            }
            Gtk.Widget scope = floating ? (Gtk.Widget) video_frame : this;
            if (focus != null && focus != scope && !focus.is_ancestor (scope)) return false;
            switch (keyval) {
                case Gdk.Key.space: coordinator.play_pause.begin (); return true;
                case Gdk.Key.Left: seek_relative (-5); return true;
                case Gdk.Key.Right: seek_relative (5); return true;
                case Gdk.Key.m: case Gdk.Key.M:
                    if (coordinator.backend.volume > 0) { previous_volume = coordinator.backend.volume; coordinator.backend.volume = 0; }
                    else coordinator.backend.volume = previous_volume;
                    show_feedback (coordinator.backend.volume == 0 ? _("Muted") : _("Sound On"));
                    return true;
                case Gdk.Key.f: case Gdk.Key.F: fullscreen_requested (); return true;
                case Gdk.Key.t: case Gdk.Key.T:
                    if (fullscreen_layout) return false;
                    configure_theater_mode (!theater_mode); return true;
                default: return false;
            }
        }

        private void reveal_controls () {
            overlay_controls.reveal_child = true;
            video_surface.set_cursor (null);
            if (hide_timer != 0) Source.remove (hide_timer);
            hide_timer = 0;
            if (floating || !video_surface.get_mapped () || controls_pinned ()) return;
            hide_timer = Timeout.add_seconds (3, () => {
                hide_timer = 0;
                if (!controls_pinned ()) {
                    overlay_controls.reveal_child = false;
                    video_surface.set_cursor_from_name ("none");
                }
                return Source.REMOVE;
            });
        }

        private bool controls_pinned () {
            return !coordinator.loaded || coordinator.backend.paused || coordinator.backend.buffering || coordinator.busy ||
                autoplay_prompt.visible || pointer_on_controls || interacting_with_controls || control_focus.contains_focus ||
                settings_open || video_controls.popover_open;
        }

        private static void add_setting (Gtk.Box destination, string title, Gtk.DropDown control) {
            var row = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            var label = new Gtk.Label (title); label.xalign = 0;
            label.add_css_class ("caption-heading"); label.add_css_class ("dim-label");
            control.hexpand = true; control.update_property (Gtk.AccessibleProperty.LABEL, title, -1);
            row.append (label); row.append (control); destination.append (row);
        }

        public void refresh (string? section = null) {
            if (section != null) empty_section = section;
            autoplay_prompt.visible = coordinator.autoplay_countdown > 0;
            autoplay_prompt_heading.label = ngettext ("Up Next in %d Second", "Up Next in %d Seconds",
                (ulong) coordinator.autoplay_countdown).printf (coordinator.autoplay_countdown);
            autoplay_prompt_title.label = coordinator.video_suggestion == null ? "" : coordinator.video_suggestion.title;
            if (coordinator.autoplay_countdown > announced_countdown && autoplay_prompt.get_mapped ()) {
#if GTK_HAS_ACCESSIBLE_ANNOUNCE
                autoplay_prompt.announce (autoplay_prompt_heading.label, Gtk.AccessibleAnnouncementPriority.HIGH);
#endif
            }
            announced_countdown = coordinator.autoplay_countdown;
            string occurrence = coordinator.mode + (coordinator.queue (coordinator.mode).current ?? "");
            if (!coordinator.loaded || interaction_identity != occurrence) video_started = false;
            if (interaction_identity != occurrence) { cancel_interaction (); interaction_identity = occurrence; }
            updating = true;
            bool new_error = failure_label.label != coordinator.playback_error;
            failure_label.label = coordinator.playback_error;
            failure.visible = coordinator.playback_error != "";
#if GTK_HAS_ACCESSIBLE_ANNOUNCE
            if (new_error && failure.get_mapped ())
                failure.announce (failure_label.label, Gtk.AccessibleAnnouncementPriority.HIGH);
#endif
            failure_retry.sensitive = coordinator.current_item != null && !coordinator.busy;
            failure_helpers.visible = coordinator.helper_error;
            captions.selected = coordinator.selected_subtitle;
            refresh_loading_text ();
            bool can_cancel_opening = coordinator.can_cancel_opening;
            music_cancel_opening.visible = cancel_opening.visible = loading_indicator.can_target = can_cancel_opening;
            music_loading_indicator.visible = loading_indicator.visible = coordinator.backend.buffering ||
                ((!coordinator.loaded || can_cancel_opening) && coordinator.status_text != "");
            var item = coordinator.current_item;
            bool video = item == null ? (empty_section ?? coordinator.mode) == "video" :
                coordinator.mode == "video" || item.kind == "video";
            modes.visible_child_name = video ? "video" : "music";
            string title = item == null ? _("Nothing Playing") : item.title;
            music_title.label = title;
            floating_title.label = title;
            music_info.sensitive = item != null;
            music_share.sensitive = item != null && item.playable;
            music_retry.visible = item != null && failure.visible;
            music_retry.sensitive = failure_retry.sensitive;
            music_info.update_property (Gtk.AccessibleProperty.LABEL, _("View Details for %s").printf (title), -1);
            if (get_mapped () && video) video_queue.refresh ();
            music_artist.set_item (item, true, false, CreatorLinks.song_statistics (item));
            var album = item == null ? null : item.album;
            music_album.visible = !video && album != null && album.kind == "album" && album.title.strip () != "";
            music_album.sensitive = !coordinator.busy;
            if (music_album.visible) {
                music_album_title.label = album.title;
                music_album.tooltip_text = _("View Album: %s").printf (album.title);
                music_album.update_property (Gtk.AccessibleProperty.LABEL, music_album.tooltip_text, -1);
            }
            radio.visible = item != null && item.kind == "song" && item.playable && !item.live;
            radio.sensitive = !coordinator.busy;
            radio.label = coordinator.radio_seed == null ? _("Start Radio") : _("Stop Radio");
            radio.tooltip_text = radio.label;
            radio.update_property (Gtk.AccessibleProperty.LABEL, radio.tooltip_text, -1);
            string next_watch = item == null ? "" : coordinator.mode + item.id;
            bool track_changed = next_watch != watch_identity;
            watch_identity = next_watch;
            var download = coordinator.download_artwork;
            string next_identity = item == null ? "" : coordinator.mode + item.display_signature () +
                (item.album == null ? "" : item.album.id + ":" + item.album.title) + (download?.identity ?? "");
            string menu_identity = occurrence + next_identity;
            if (menu_identity != floating_menu_identity) {
                floating_menu_identity = menu_identity;
                floating_options.popdown ();
                if (floating_item_menu != null) floating_item_menu.stop ();
                floating_options.popover = null; floating_item_menu = null;
                if (video && item != null) {
                    floating_item_menu = new PlayerItemMenu (coordinator, library_service, item, coordinator.mode, true);
                    floating_item_menu.save_requested.connect ((media) => { save_requested (media); });
                    floating_item_menu.browse_requested.connect ((mode, media) => { media_details_requested (mode, media); });
                    floating_options.popover = floating_item_menu.create_popover ();
                }
                floating_options.sensitive = item != null;
                ContextMenu.bind (floating_title, floating_options); ContextMenu.bind (floating_options, floating_options);
            }
            if (identity != next_identity || displayed_item != item) {
                while (music_item_menu.get_first_child () != null) music_item_menu.remove (music_item_menu.get_first_child ());
                if (!video && item != null && item.playable) {
                    var menu = new PlayerItemMenu (coordinator, library_service, item, coordinator.mode);
                    menu.save_requested.connect ((media) => { save_requested (media); });
                    menu.browse_requested.connect ((mode, media) => { media_details_requested (mode, media); });
                    music_item_menu.append (menu);
                }
                if (music_like != null) { music_actions.remove (music_like); music_like = null; }
                bool can_save = !video && item != null && item.playable && library_service != null;
                music_save.visible = can_save;
                if (can_save) {
                    music_like = new MediaLikeButton.icon_only (library_service, item, coordinator.mode);
                    music_like.message.connect ((text) => { if (!closing) coordinator.message (text); });
                    music_actions.prepend (music_like);
                }
                displayed_item = item;
                identity = next_identity;
                cover.set_download_item (item, download); video_poster.set_download_item (item, download);
                reveal_controls ();
                if (item != null) {
                    if (poster_presentation == null)
                        poster_presentation = new CommunityPresentation (video_poster, null, video_poster, item, coordinator.community);
                    else poster_presentation.set_item (item);
                }
                if (video && item != null) {
                    watch_details.visible_child_name = coordinator.mode;
                    suggestions.visible_child_name = coordinator.mode;
                    if (coordinator.mode == "video") { video_details.set_item (item); music_details.set_item (null); }
                    else { music_details.set_item (item); video_details.set_item (null); }
                    if (track_changed) video_scroll.vadjustment.value = 0;
                } else { video_details.set_item (null); music_details.set_item (null); }
            }
            video_poster.visible = video && item != null && !video_started;
            if (coordinator.backend.paused || !coordinator.loaded || coordinator.backend.buffering || coordinator.busy || autoplay_prompt.visible) reveal_controls ();
            else if (was_paused) reveal_controls ();
            was_paused = coordinator.backend.paused || !coordinator.loaded || coordinator.backend.buffering || coordinator.busy || autoplay_prompt.visible;
            for (uint i = 0; i < PlaybackCoordinator.VIDEO_HEIGHTS.length; i++)
                if (PlaybackCoordinator.VIDEO_HEIGHTS[i] == coordinator.video_height) video_quality.selected = i;
            video_quality.sensitive = !coordinator.busy;
            int video_width = coordinator.backend.video_pixel_width;
            int video_height = coordinator.backend.video_pixel_height;
            bool has_resolution = coordinator.loaded && video_width > 0 && video_height > 0;
            string resolution = has_resolution ? _("Loaded resolution %d × %d").printf (video_width, video_height) : "";
            if (loaded_resolution.label != resolution) {
                loaded_resolution.label = resolution;
                video_quality.update_property (Gtk.AccessibleProperty.DESCRIPTION, resolution, -1);
            }
            loaded_resolution.visible = has_resolution;
            uint rate_index = 1;
            double[] rates = {0.5, 1, 1.25, 1.5, 2};
            for (uint i = 0; i < rates.length; i++) if (rates[i] == coordinator.backend.playback_rate) rate_index = i;
            music_speed.selected = video_speed.selected = rate_index;
            music_speed.sensitive = video_speed.sensitive = !coordinator.busy;
            captions.sensitive = coordinator.loaded && !coordinator.busy && captions.model != null && captions.model.get_n_items () > 1;
            music_controls.refresh (); video_controls.refresh (); floating_controls.refresh ();
            music_artist.visible = music_artist.text.label != "";
            updating = false;
        }

        internal void cancel_interaction () {
            cancel_pending_click ();
            if (video_focus_tick != 0) { video_surface.remove_tick_callback (video_focus_tick); video_focus_tick = 0; }
            relative_target = null;
            if (hide_timer != 0) { Source.remove (hide_timer); hide_timer = 0; }
            if (feedback_timer != 0) { Source.remove (feedback_timer); feedback_timer = 0; }
            feedback.reveal_child = false;
            pointer_on_controls = interacting_with_controls = false;
            video_surface.set_cursor (null);
        }

        public void stop () {
            closing = true;
            if (layout_tick != 0) { video_scroll.remove_tick_callback (layout_tick); layout_tick = 0; }
            if (seek_handler != 0) { coordinator.disconnect (seek_handler); seek_handler = 0; }
            floating_options.popdown ();
            if (floating_item_menu != null) floating_item_menu.stop ();
            video_queue.stop ();
            cancel_interaction ();
            if (captions_handler != 0) { coordinator.disconnect (captions_handler); captions_handler = 0; }
            if (restarted_handler != 0) { coordinator.backend.disconnect (restarted_handler); restarted_handler = 0; }
        }

        public bool music_expanded { get { return modes.visible_child_name == "music"; } }

        internal bool timeline_visible {
            get {
                return music_controls.get_mapped () || video_controls.get_mapped () || floating_controls.get_mapped () ||
                    (coordinator.backend.buffering && (music_loading_indicator.get_mapped () || loading_indicator.get_mapped ()));
            }
        }

        private void refresh_loading_text () {
            string text = coordinator.backend.buffering ?
                _("Buffering… %d%%").printf ((int) coordinator.backend.buffer_percent) : coordinator.status_text;
            if (music_loading_label.label != text) music_loading_label.label = text;
            if (loading_label.label != text) loading_label.label = text;
        }

        internal void refresh_position () {
            if (music_controls.get_mapped ()) music_controls.refresh_position ();
            if (video_controls.get_mapped ()) video_controls.refresh_position ();
            if (floating_controls.get_mapped ()) floating_controls.refresh_position ();
            if (coordinator.backend.buffering) refresh_loading_text ();
        }

        internal bool contains_video_focus () {
            var root = video_surface.get_root ();
            var focused = root == null ? null : root.get_focus ();
            return focused != null && focused.is_ancestor (video_frame);
        }

        internal void restore_video_focus () {
            if (closing || video_focus_tick != 0) return;
            video_focus_tick = video_surface.add_tick_callback (() => {
                video_focus_tick = 0;
                if (!closing && video_surface.get_mapped ()) video_surface.grab_focus ();
                return Source.REMOVE;
            });
        }

        // Move the existing surface, poster and controls together so playback
        // and the GL context survive transitions to and from the mini player.
        public void set_floating_player (Gtk.Box? slot) {
            if (floating == (slot != null)) return;
            bool had_focus = contains_video_focus ();
            cancel_interaction ();
            floating = slot != null;
            var parent = video_frame.get_parent () as Gtk.Box;
            parent.remove (video_frame);
            video_frame.preferred_width = floating ? 360 : 640;
            overlay_controls.visible = !floating;
            floating_header.visible = floating_controls.visible = floating;
            ContextMenu.bind (video_surface, floating ? floating_options : video_settings);
            if (floating) slot.append (video_frame);
            else video_main.prepend (video_frame);
            update_video_layout ();
            if (had_focus) restore_video_focus ();
            if (!floating) reveal_controls ();
        }
        public void set_fullscreen (bool enabled) {
            fullscreen_layout = enabled;
            fullscreen_button.icon_name = enabled ? "view-restore-symbolic" : "view-fullscreen-symbolic";
            fullscreen_button.update_property (Gtk.AccessibleProperty.LABEL, enabled ? _("Leave Fullscreen (F11)") : _("Enter Fullscreen (F11)"), -1);
            update_video_layout ();
            reveal_controls ();
        }

        internal void set_navigation_sidebar_hidden (bool hidden) {
            if (navigation_sidebar_hidden == hidden) return;
            navigation_sidebar_hidden = hidden;
            update_video_layout ();
        }

        private void configure_theater_mode (bool enabled) {
            if (closing || fullscreen_layout || theater_mode == enabled) return;
            theater_mode = enabled;
            theater_button.active = enabled;
            update_video_layout ();
            video_scroll.vadjustment.value = 0;
            if (!saving_theater) save_theater_mode.begin ();
        }

        private async void save_theater_mode () {
            saving_theater = true;
            try {
                bool saved = theater_mode;
                do {
                    saved = theater_mode;
                    yield coordinator.library.run ((r) => { r.state.set_setting ("theater_mode", saved ? "true" : "false"); });
                } while (saved != theater_mode);
            } catch (Error e) {
                PlaybackCoordinator.diagnostic (e);
                if (!closing) coordinator.message (_("Could not save theater mode preference"));
            } finally { saving_theater = false; }
        }

        // GtkViewport updates its adjustments during allocation. Changing
        // child size requests there invalidates the layout before snapshot.
        private void schedule_video_layout () {
            if (closing || layout_tick != 0) return;
            layout_tick = video_scroll.add_tick_callback (() => {
                layout_tick = 0;
                update_video_layout ();
                return Source.REMOVE;
            });
        }

        private void update_theater_height () {
            int available = (int) video_scroll.vadjustment.page_size;
            int maximum = !floating && theater_mode && !fullscreen_layout && available > 0 ? int.max (180, available - 48) : int.MAX;
            if (video_frame.maximum_height != maximum) video_frame.maximum_height = maximum;
        }

        private void update_video_layout () {
            bool sidebar = video_adaptive.current_breakpoint == null && !theater_mode && !fullscreen_layout;
            int inset = 24;
            video_layout.orientation = sidebar ? Gtk.Orientation.HORIZONTAL : Gtk.Orientation.VERTICAL;
            video_layout.spacing = sidebar ? inset : 0;
            video_layout.margin_end = sidebar ? inset : 0;
            // The recommendations already have their own inset inside the layout.
            video_layout.margin_start = sidebar ? (navigation_sidebar_hidden ? 2 * inset : inset) : 0;
            video_layout.margin_top = sidebar ? 18 : 0;
            video_main.valign = fullscreen_layout ? Gtk.Align.FILL : Gtk.Align.START;
            video_main.vexpand = fullscreen_layout;
            // Keep both columns proportional as the viewport grows; none of
            // the watch content is capped at a centered desktop width.
            int viewport = video_adaptive.get_width ();
            if (viewport <= 0) viewport = (int) video_scroll.hadjustment.page_size;
            int content_width = viewport - video_layout.margin_start - video_layout.margin_end - video_layout.spacing;
            int sidebar_width = int.max (320, (int) (content_width * 0.30));
            suggestions_slot.target_width = sidebar ? sidebar_width : -1;
            suggestions_slot.hexpand = !sidebar;
            suggestions_slot.visible = watch_details.visible = !fullscreen_layout;
            bool queue_in_sidebar = sidebar || fullscreen_layout;
            if (queue_in_sidebar && video_queue.get_parent () == video_main) {
                video_main.remove (video_queue);
                suggestions_column.prepend (video_queue);
            } else if (!queue_in_sidebar && video_queue.get_parent () == suggestions_column) {
                suggestions_column.remove (video_queue);
                video_main.insert_child_after (video_queue, watch_details);
            }
            int recommendations_width = (sidebar ? sidebar_width : viewport) - 2 * inset;
            double thumbnail_share = !sidebar && viewport <= 550 ? 0.32 : 0.44;
            int thumbnail_width = int.max (96, int.min (272, (int) (recommendations_width * thumbnail_share)));
            video_details.set_suggestions_thumbnail_width (thumbnail_width);
            music_details.set_suggestions_thumbnail_width (thumbnail_width);
            video_queue.set_video_thumbnail_width (thumbnail_width);
            video_queue.margin_start = video_queue.margin_end = inset;
            video_queue.margin_top = sidebar ? 0 : 16;
            if (sidebar) video_queue.remove_css_class ("watch-section");
            else video_queue.add_css_class ("watch-section");
            video_frame.set_fill (fullscreen_layout && !floating);
            theater_button.visible = !fullscreen_layout;
            video_scroll.vscrollbar_policy = fullscreen_layout ? Gtk.PolicyType.NEVER : Gtk.PolicyType.AUTOMATIC;
            update_theater_height ();
        }
    }
}
