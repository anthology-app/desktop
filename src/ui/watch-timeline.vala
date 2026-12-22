namespace Anthology {
    internal class WatchTimeline : Gtk.Box {
        private PublicMedia media;
        private PlaybackCoordinator? playback;
        private ulong playback_handler;
        private MediaItem? item;
        private Cancellable? lookup;
        private Json.Array? fallback_chapters;
        private Json.Array? chapter_data;
        private bool lookup_finished;
        private bool watch_mapped;
        private bool closing;
        private int requests;
        private Gtk.Expander chapters;
        private Gtk.Scrollbar scrollbar;
        private uint scrollbar_tick;
        private ListStore chapter_rows = new ListStore (typeof (MediaTimestamp));

        public bool working { get { return requests > 0; } }

        public WatchTimeline (PublicMedia media) {
            Object (orientation: Gtk.Orientation.VERTICAL);
            this.media = media;
            visible = false;
            var heading = new Gtk.Label (_("Chapters"));
            heading.xalign = 0; heading.add_css_class ("heading");
            chapters = new Gtk.Expander (null);
            chapters.label_widget = heading;
            var list = create_chapter_list ();
            list.activate.connect ((position) => {
                var entry = chapter_rows.get_item (position) as MediaTimestamp;
                if (entry != null && playback != null && item != null && playback.current_item?.id == item.id)
                    playback.seek (entry.start);
            });
            var scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.EXTERNAL;
            scroll.vscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.propagate_natural_height = true;
            scroll.child = list;
            // Give the scrollbar its own space below the chapter cards.
            scrollbar = new Gtk.Scrollbar (Gtk.Orientation.HORIZONTAL, scroll.hadjustment);
            scrollbar.visible = false;
            scroll.hadjustment.changed.connect (schedule_scrollbar);
            var strip = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            strip.margin_top = 8;
            strip.append (scroll);
            strip.append (scrollbar);
            chapters.child = strip;
            append (chapters);
        }

        private void schedule_scrollbar () {
            // The list updates its adjustment during allocation. Changing the
            // next sibling's visibility then invalidates GtkBox's child sizes.
            if (closing || scrollbar_tick != 0) return;
            scrollbar_tick = add_tick_callback (() => {
                scrollbar_tick = 0;
                var adjustment = scrollbar.adjustment;
                scrollbar.visible = adjustment.upper > adjustment.page_size;
                return Source.REMOVE;
            });
        }

        private Gtk.ListView create_chapter_list () {
            var factory = new Gtk.SignalListItemFactory ();
            factory.setup.connect ((obj) => {
                var row = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
                row.width_request = 160;
                var time = new Gtk.Label (null);
                time.xalign = 0;
                time.add_css_class ("numeric"); time.add_css_class ("dim-label");
                var text = new Gtk.Label (null);
                text.xalign = 0;
                text.max_width_chars = 16;
                text.single_line_mode = true;
                text.ellipsize = Pango.EllipsizeMode.END;
                row.append (time); row.append (text);
                ((Gtk.ListItem) obj).child = row;
            });
            factory.bind.connect ((obj) => {
                var row = (Gtk.ListItem) obj;
                var entry = (MediaTimestamp) row.item;
                ((Gtk.Label) row.child.get_first_child ()).label = PlaybackControls.clock (entry.start);
                ((Gtk.Label) row.child.get_last_child ()).label = entry.text;
                row.child.tooltip_text = entry.text;
            });
            var selection = new Gtk.SingleSelection (chapter_rows);
            selection.autoselect = false;
            selection.can_unselect = true;
            var list = new Gtk.ListView (selection, factory);
            list.orientation = Gtk.Orientation.HORIZONTAL;
            list.add_css_class ("chapter-timestamps");
            list.single_click_activate = true;
            list.update_property (Gtk.AccessibleProperty.LABEL, _("Chapter timestamps"), -1);
            return list;
        }

        public void set_playback (PlaybackCoordinator? coordinator) {
            if (playback != null && playback_handler != 0) playback.disconnect (playback_handler);
            playback = coordinator;
            playback_handler = playback == null ? 0 : playback.changed.connect (refresh);
            refresh ();
        }

        public void set_item (MediaItem? next) {
            if (closing) return;
            if (item?.id != next?.id) {
                cancel_lookup ();
                fallback_chapters = null;
                lookup_finished = false;
                chapters.expanded = false;
            }
            item = next;
            refresh ();
        }

        public void set_watch_mapped (bool mapped) {
            // Retry a failed lookup on reopening, while keeping successful empty results.
            if (mapped && !watch_mapped && fallback_chapters == null) lookup_finished = false;
            watch_mapped = mapped;
            if (!mapped) cancel_lookup ();
            refresh ();
        }

        private void refresh () {
            if (closing) return;
            Json.Array? available = null;
            bool current_video = playback != null && item != null && item.kind == "video" && !item.live &&
                playback.current_item?.id == item.id;
            if (current_video)
                available = playback.chapters_for (item) ?? fallback_chapters;
            if (available != chapter_data) {
                chapter_data = available;
                chapter_rows.remove_all ();
                if (available != null) foreach (var node in available.get_elements ())
                    chapter_rows.append (new MediaTimestamp.chapter (node.get_object ()));
            }
            visible = chapter_rows.get_n_items () > 0;
            // Downloaded videos may open without extraction metadata.
            if (current_video && available == null && playback.loaded && watch_mapped && lookup == null && !lookup_finished)
                load_chapters.begin (item.id);
        }

        private async void load_chapters (string id) {
            var token = new Cancellable ();
            lookup = token;
            requests++;
            try {
                var result = yield media.metadata (id, token);
                if (!token.is_cancelled ()) {
                    fallback_chapters = result.get_array_member ("chapters");
                    if (playback != null) playback.publish_chapters (id, fallback_chapters);
                }
            } catch (Error error) {
                if (!token.is_cancelled ()) PlaybackCoordinator.diagnostic (error);
            } finally {
                requests--;
                if (!token.is_cancelled ()) {
                    lookup = null;
                    lookup_finished = true;
                    refresh ();
                }
            }
        }

        private void cancel_lookup () {
            if (lookup == null) return;
            lookup.cancel ();
            lookup = null;
        }

        public void stop () {
            if (closing) return;
            closing = true;
            if (scrollbar_tick != 0) {
                remove_tick_callback (scrollbar_tick);
                scrollbar_tick = 0;
            }
            cancel_lookup ();
            set_playback (null);
        }
    }
}
