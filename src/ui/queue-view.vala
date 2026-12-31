namespace Anthology {
    private class QueueBinding : Object {
        public SimpleActionGroup actions;
        public LibraryResult result;
        private ulong position_handler;
        private PlaybackCoordinator coordinator;
        public QueueWatch? watch;
        public QueueBinding (SimpleActionGroup actions, LibraryResult result, PlaybackCoordinator coordinator) {
            this.actions = actions; this.result = result; this.coordinator = coordinator;
            // Capturing the actions in the factory's closure would keep their
            // own activation handlers alive after the row is unbound.
            position_handler = result.position_changed.connect (update_position);
            update_position (result.position, result.total);
        }
        public void update_position (int position, int total) {
            ((SimpleAction) actions.lookup_action ("up")).set_enabled (!coordinator.busy && position > 0);
            ((SimpleAction) actions.lookup_action ("down")).set_enabled (!coordinator.busy && position >= 0 && position + 1 < total);
        }
        public void stop () {
            watch?.stop ();
            if (position_handler != 0) { result.disconnect (position_handler); position_handler = 0; }
        }
    }

    internal class QueueWatch : Object {
        private Cancellable cancel = new Cancellable ();
        private weak MediaCard? card;
        private PlaybackCoordinator coordinator;
        private string mode;
        private string identity;
        public QueueWatch (MediaCard card, PlaybackCoordinator coordinator, string mode) {
            this.card = card; this.coordinator = coordinator; this.mode = mode; identity = card.item.id;
            card.watch_state_requested.connect (edit_watch_state);
            card.options.popover.map.connect (refresh_watch_state);
            refresh_watch_state ();
        }

        private void edit_watch_state (string action) {
            if (card == null || cancel.is_cancelled ()) return;
            coordinator.edit_watch_state.begin (card.item, mode, action, null, (source, result) => {
                if (coordinator.edit_watch_state.end (result) && !cancel.is_cancelled ()) refresh_watch_state ();
            });
        }

        private void refresh_watch_state () { read_watch_state.begin (); }
        private async void read_watch_state () {
            try {
                Storage.WatchState? state = null;
                yield coordinator.library.run_read ((r) => { state = r.activity.watch_state (identity, mode); }, cancel);
                if (!cancel.is_cancelled () && card != null) card.set_watch_state (state);
            } catch (Error e) { if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e); }
        }
        public void stop () { cancel.cancel (); }
    }

    // Both queue presentations bind only the rows near the viewport. Transport
    // sensitivity changes update controls in place without replacing model items.
    public class QueueView : Object {
        public Gtk.ListView widget { get; private set; }
        public ListStore model { get; private set; }
        public uint count { get { return model.get_n_items (); } }
        public uint bound_count { get { return bound.size (); } }
        public signal void creator_requested (MediaItem creator);
        public signal void selected (string section, MediaItem item);
        public signal void details_requested (string section, MediaItem item);
        public signal void save_requested (string section, MediaItem item);
        public signal void message (string text);
        private PlaybackCoordinator coordinator;
        private string section = "video";
        private uint64 display_revision = uint64.MAX;
        private bool last_upcoming_only;
        private bool last_busy;
        private int video_thumbnail_width = 112;
        public int current_position { get; private set; default = -1; }
        private HashTable<MediaRow, QueueBinding> bound = new HashTable<MediaRow, QueueBinding> (direct_hash, direct_equal);

        public QueueView (PlaybackCoordinator coordinator, bool duration = true, LibraryService? service = null) {
            this.coordinator = coordinator;
            model = new ListStore (typeof (LibraryResult));
            var factory = new Gtk.SignalListItemFactory ();
            factory.bind.connect ((object) => {
                var list_item = (Gtk.ListItem) object;
                var result = (LibraryResult) list_item.item;
                string mode = section, entry = result.entry.id;
                var row = new MediaRow (result.item, duration, mode == "video"); row.focusable = false;
                row.creator_requested.connect ((creator) => {
                    if (creator.kind in new string[] {"artist", "channel"}) creator_requested (creator);
                    else details_requested (mode, creator);
                });
                row.activated.connect (() => { activate_entry (mode, entry, result.item); });
                if (result.subtitle == "current") {
                    row.add_css_class ("playing-row");
                    row.update_property (Gtk.AccessibleProperty.DESCRIPTION, _("Current queue item"), -1);
                }
                var card = row.card;
                if (mode == "video") {
                    if (video_thumbnail_width < 112) card.set_video_thumbnail_width (video_thumbnail_width);
                    card.bind_community (coordinator.community);
                }
                card.options.visible = true;
                card.options.tooltip_text = _("Queue Actions for %s").printf (result.item.title);
                card.options.update_property (Gtk.AccessibleProperty.LABEL, card.options.tooltip_text, -1);
                card.playback_busy = coordinator.busy;
                card.details_requested.connect (() => { details_requested (mode, result.item); });
                card.enqueue_requested.connect (() => { coordinator.add.begin (result.item, mode); });
                card.play_next_requested.connect (() => { coordinator.play_entry_next.begin (mode, entry); });
                if (mode == "video") {
                    var drag = new Gtk.DragSource (); drag.actions = Gdk.DragAction.MOVE;
                    drag.prepare.connect (() => {
                        if (coordinator.busy || result.position < 0) return null;
                        var value = Value (typeof (string)); value.set_string (mode + ":" + entry);
                        return new Gdk.ContentProvider.for_value (value);
                    });
                    row.add_controller (drag);
                    var drop = new Gtk.DropTarget (typeof (string), Gdk.DragAction.MOVE);
                    drop.drop.connect ((target, value, x, y) => {
                        string? source = value.get_string ();
                        if (coordinator.busy || result.position < 0 || source == null || !source.has_prefix (mode + ":")) return false;
                        string before = entry;
                        if (y > target.get_widget ().get_height () / 2.0) {
                            int[] order = coordinator.queue (mode).upcoming (int.MAX, true);
                            before = "";
                            for (int i = 0; i + 1 < order.length; i++)
                                if (coordinator.queue (mode).tracks[order[i]].entry.id == entry)
                                    before = coordinator.queue (mode).tracks[order[i + 1]].entry.id;
                        }
                        coordinator.reorder_entry.begin (mode, source.substring (mode.length + 1), before);
                        return true;
                    });
                    row.add_controller (drop);
                }
                card.radio_requested.connect (() => { coordinator.start_radio.begin (result.item); });
                card.message.connect ((text) => { message (text); });
                if (service != null) card.bind_library_actions (service, mode, () => { save_requested (mode, result.item); });
                ContextMenu.bind (row, card.options);
                var actions = new SimpleActionGroup ();
                var up = new SimpleAction ("up", null);
                var down = new SimpleAction ("down", null);
                up.activate.connect (() => { coordinator.edit_entry.begin (mode, entry, -1, false, true); });
                down.activate.connect (() => { coordinator.edit_entry.begin (mode, entry, 1, false, true); });
                actions.add_action (up); actions.add_action (down);
                var remove = new SimpleAction ("remove", null); remove.set_enabled (!coordinator.busy);
                remove.activate.connect (() => { coordinator.edit_entry.begin (mode, entry, 0, true); }); actions.add_action (remove);
                card.insert_action_group ("queue", actions);
                var edits = new Menu ();
                edits.append (_("Move Up"), "queue.up"); edits.append (_("Move Down"), "queue.down");
                edits.append (_("Remove From Queue"), "queue.remove"); card.menu.append_section (null, edits);
                var binding = new QueueBinding (actions, result, coordinator);
                bound[row] = binding;
                if (result.item.kind == "video" && !result.item.live) binding.watch = new QueueWatch (card, coordinator, mode);
                list_item.child = row; list_item.selectable = false; list_item.activatable = result.item.playable;
            });
            factory.unbind.connect ((object) => {
                var list_item = (Gtk.ListItem) object;
                var row = list_item.child as MediaRow;
                if (row != null && bound.contains (row)) { bound[row].stop (); bound.remove (row); }
                list_item.child = null;
            });
            widget = new Gtk.ListView (new Gtk.NoSelection (model), factory);
            widget.single_click_activate = true;
            var context_keys = new Gtk.EventControllerKey ();
            context_keys.key_pressed.connect ((key, code, modifiers) => {
                if (!ContextMenu.is_context_key (key, modifiers)) return false;
                foreach (var row in bound.get_keys ()) {
                    if (ContextMenu.is_list_focus (widget, row.card)) return row.card.open_context_menu ();
                }
                return false;
            });
            widget.add_controller (context_keys);
            widget.activate.connect ((position) => {
                var result = model.get_item (position) as LibraryResult;
                if (result != null) activate_entry (section, result.entry.id, result.item);
            });
        }

        internal void set_video_thumbnail_width (int width) {
            // Fit the narrow watch layout without enlarging ordinary queue rows.
            width = width.clamp (96, 112);
            if (video_thumbnail_width == width) return;
            video_thumbnail_width = width;
            foreach (var row in bound.get_keys ()) row.card.set_video_thumbnail_width (width);
        }

        private void activate_entry (string mode, string entry, MediaItem item) {
            int index = coordinator.queue (mode).entry_index (entry);
            if (index < 0) return;
            selected (mode, item); coordinator.select.begin (mode, index);
        }

        public void refresh (string section, bool upcoming_only = false) {
            if (last_busy != coordinator.busy) {
                last_busy = coordinator.busy;
                foreach (var row in bound.get_keys ()) {
                    var binding = bound[row]; var result = binding.result;
                    row.card.playback_busy = last_busy;
                    binding.update_position (result.position, result.total);
                    ((SimpleAction) binding.actions.lookup_action ("remove")).set_enabled (!last_busy);
                }
            }
            var q = coordinator.queue (section);
            if (display_revision == q.display_revision && this.section == section && last_upcoming_only == upcoming_only) return;
            display_revision = q.display_revision; this.section = section; last_upcoming_only = upcoming_only;
            int[] pending = q.upcoming (q.tracks.length, true);
            var positions = new HashTable<string, int> (str_hash, str_equal);
            for (int i = 0; i < pending.length; i++) positions[q.tracks[pending[i]].entry.id] = i + 1;
            var order = new GenericArray<QueueTrack> ();
            if (!upcoming_only) {
                foreach (var track in q.tracks) if (track.entry.id != q.current && !positions.contains (track.entry.id)) order.add (track);
                int current = q.index (); if (current >= 0) order.add (q.tracks[current]);
            }
            foreach (int index in pending) order.add (q.tracks[index]);
            LibraryResult[] desired = new LibraryResult[order.length];
            current_position = -1;
            for (uint i = 0; i < order.length; i++) {
                var track = order[i];
                bool current = track.entry.id == q.current;
                if (current) current_position = (int) i;
                var result = new LibraryResult (track.item, current ? "current" : "");
                result.queue_display_signature = track.item.display_signature () +
                    (track.item.duration == null ? "" : track.item.duration.to_string ()) +
                    (track.item.view_count_text ?? "") + (track.item.published_text ?? "");
                result.entry = track.entry; result.position = positions[track.entry.id] - 1; result.total = pending.length;
                desired[i] = result;
            }
            reconcile (desired);
        }

        private void reconcile (LibraryResult[] desired) {
            uint count = model.get_n_items ();
            var entries = new HashTable<string, LibraryResult> (str_hash, str_equal);
            var existing = new LibraryResult[count];
            for (uint i = 0; i < count; i++) {
                existing[i] = (LibraryResult) model.get_item (i);
                entries[existing[i].entry.id] = existing[i];
            }
            for (int i = 0; i < desired.length; i++) {
                var previous = entries[desired[i].entry.id];
                if (previous != null && previous.same_content (desired[i])) {
                    VirtualMediaView.update_position (previous, desired[i]);
                    desired[i] = previous;
                }
            }
            int first = 0, old_end = existing.length, new_end = desired.length;
            while (first < old_end && first < new_end && existing[first] == desired[first]) first++;
            while (first < old_end && first < new_end && existing[old_end - 1] == desired[new_end - 1]) { old_end--; new_end--; }
            if (first == old_end && first == new_end) return;

            // A drag rotates one section by one item. Leave the intervening
            // rows bound so their menus and focus survive the edit.
            if (old_end == new_end && old_end - first > 1) {
                bool moved_down = existing[first] == desired[new_end - 1];
                bool moved_up = existing[old_end - 1] == desired[first];
                for (int i = first; i + 1 < old_end && (moved_down || moved_up); i++) {
                    moved_down = moved_down && existing[i + 1] == desired[i];
                    moved_up = moved_up && existing[i] == desired[i + 1];
                }
                if (moved_down || moved_up) {
                    int from = moved_down ? first : old_end - 1;
                    int to = moved_down ? new_end - 1 : first;
                    model.remove (from); model.insert (to, existing[from]);
                    return;
                }
            }
            GLib.Object[] changed = new GLib.Object[new_end - first];
            for (int i = first; i < new_end; i++) changed[i - first] = desired[i];
            model.splice (first, old_end - first, changed);
        }

        public void stop () {
            foreach (var binding in bound.get_values ()) binding.stop ();
            model.remove_all (); bound.remove_all (); widget.factory = null; widget.model = null;
        }
    }
}
