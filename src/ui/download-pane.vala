namespace Anthology {
    // Keep each job's widgets alive across progress and state changes so unrelated
    // rows keep keyboard focus and open controls.
    internal class DownloadItem : Gtk.Box {
        private DownloadRow record;
        public string id { get { return record.job.id; } }
        private Gtk.Label title_label;
        private Gtk.Label subtitle_label;
        internal Artwork thumbnail { get; private set; }
        private Gtk.ProgressBar progress;
        private Gtk.Button cancel;
        private Gtk.Button retry;
        private Gtk.Button open;
        private Gtk.Button play;
        private Gtk.Button remove;
        internal Gtk.MenuButton options;
        internal Menu menu;
        private SimpleActionGroup actions;
        private string menu_state = "";
        public signal void operate (string action);
        public signal void open_folder (string directory);
        public bool compact { get; set; }

        public DownloadItem (DownloadRow record) {
            Object (orientation: Gtk.Orientation.VERTICAL);
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            box.margin_start = box.margin_end = 18; box.margin_top = box.margin_bottom = 12;
            var details = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            thumbnail = new Artwork (null, record.job.variant == "audio", 56);
            thumbnail.valign = Gtk.Align.CENTER;
            details.append (thumbnail);
            var labels = new Gtk.Box (Gtk.Orientation.VERTICAL, 4); labels.hexpand = true;
            title_label = new Gtk.Label (""); title_label.xalign = 0; title_label.wrap = true;
            title_label.wrap_mode = Pango.WrapMode.WORD_CHAR; title_label.lines = 2;
            title_label.ellipsize = Pango.EllipsizeMode.END; labels.append (title_label);
            subtitle_label = new Gtk.Label (""); subtitle_label.xalign = 0; subtitle_label.wrap = true;
            subtitle_label.wrap_mode = Pango.WrapMode.WORD_CHAR;
            subtitle_label.add_css_class ("dim-label"); subtitle_label.add_css_class ("caption"); labels.append (subtitle_label);
            details.append (labels);
            var controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4); controls.valign = Gtk.Align.CENTER;
            controls.add_css_class ("download-actions");
            cancel = BrowsePane.icon_button ("process-stop-symbolic", _("Cancel Download"));
            retry = BrowsePane.icon_button ("view-refresh-symbolic", _("Retry Download"));
            open = BrowsePane.icon_button ("folder-open-symbolic", _("Open Download Folder"));
            play = BrowsePane.icon_button ("media-playback-start-symbolic", _("Play Downloaded Media"));
            remove = BrowsePane.icon_button ("list-remove-symbolic", _("Remove Download"));
            actions = new SimpleActionGroup ();
            foreach (string name in new string[] {"cancel", "retry", "open", "play", "release", "troubleshoot"}) {
                string action_name = name;
                var action = new SimpleAction (name, null);
                action.activate.connect (() => {
                    if (action_name != "open") operate (action_name);
                    else if (this.record.file_path != null) open_folder (Path.get_dirname (this.record.file_path));
                }); actions.add_action (action);
            }
            insert_action_group ("download", actions);
            cancel.action_name = "download.cancel"; retry.action_name = "download.retry";
            open.action_name = "download.open"; play.action_name = "download.play"; remove.action_name = "download.release";
            controls.append (cancel); controls.append (retry); controls.append (play); controls.append (open); controls.append (remove);
            options = BrowsePane.menu_button ("view-more-symbolic", _("Download Actions"));
            menu = new Menu (); options.menu_model = menu; controls.append (options);
            ContextMenu.bind (this, options);
            details.append (controls); box.append (details);
            progress = new Gtk.ProgressBar (); progress.show_text = true; box.append (progress);
            append (box); update (record);
            notify["compact"].connect (() => {
                var focus = get_root ()?.get_focus ();
                if (compact && focus != null && (focus == open || focus == remove ||
                    focus.is_ancestor (open) || focus.is_ancestor (remove))) options.grab_focus ();
                update (this.record);
            });
        }

        internal static string failed_status (string? failure) {
            switch (failure) {
                case "network": return _("Connection failed. Check your internet connection and retry.");
                case "storage": return _("Could not save the file. Check available space and the download folder in Preferences.");
                case "permission": return _("Cannot write to the download folder. Check permissions or choose a different folder in Preferences.");
                case "dependency": return _("Download tools are unavailable. In Preferences → General → Troubleshooting, choose Run Check under Public Playback Check.");
                case "changed": return _("File moved or changed. Retry to download a new copy.");
                case "provider": return _("Could not download this media. Check that it is available and retry.");
                default: return _("Failed or file changed · retry to download again");
            }
        }

        public void update (DownloadRow record) {
            this.record = record;
            var job = record.job;
            title_label.label = record.title;
            thumbnail.set_download_item (record.artwork_item, record.artwork);
            thumbnail.visible = record.artwork != null;
            cancel.update_property (Gtk.AccessibleProperty.LABEL, _("Cancel Download of %s").printf (record.title), -1);
            retry.update_property (Gtk.AccessibleProperty.LABEL, _("Retry Download of %s").printf (record.title), -1);
            open.update_property (Gtk.AccessibleProperty.LABEL, _("Open Download Folder for %s").printf (record.title), -1);
            play.update_property (Gtk.AccessibleProperty.LABEL, _("Play Downloaded %s").printf (record.title), -1);
            remove.update_property (Gtk.AccessibleProperty.LABEL, _("Remove Download of %s").printf (record.title), -1);
            progress.update_property (Gtk.AccessibleProperty.LABEL, _("Download progress for %s").printf (record.title), -1);
            string state;
            switch (job.state) {
                case "pending": state = _("Waiting"); break;
                case "running": state = _("Downloading…"); break;
                case "interrupted": state = job.failure == null ? _("Interrupted · retry to continue") : failed_status (job.failure); break;
                case "failed": state = failed_status (job.failure); break;
                case "cancelled": state = _("Canceled"); break;
                default: state = _("Available offline"); break;
            }
            string variant = job.variant == "audio" ? _("Audio") : _("Video · up to %dp").printf (job.quality);
            subtitle_label.label = variant + " · " + state;
            cancel.visible = job.state == "pending" || job.state == "running";
            retry.visible = !cancel.visible && job.state != "completed";
            bool completed = job.state == "completed";
            bool dependency = job.failure == "dependency";
            bool can_open = completed && record.file_path != null;
            open.visible = can_open && !compact;
            remove.visible = record.individual && !compact;
            play.visible = job.state == "completed";
            options.tooltip_text = _("Download Actions for %s").printf (record.title);
            options.update_property (Gtk.AccessibleProperty.LABEL, options.tooltip_text, -1);
            ((SimpleAction) actions.lookup_action ("cancel")).set_enabled (cancel.visible);
            ((SimpleAction) actions.lookup_action ("retry")).set_enabled (retry.visible);
            ((SimpleAction) actions.lookup_action ("open")).set_enabled (can_open);
            ((SimpleAction) actions.lookup_action ("play")).set_enabled (play.visible);
            ((SimpleAction) actions.lookup_action ("release")).set_enabled (record.individual);
            ((SimpleAction) actions.lookup_action ("troubleshoot")).set_enabled (dependency);
            string state_key = job.state + record.individual.to_string () + can_open.to_string () + (job.failure ?? "");
            if (menu_state != state_key) {
                menu_state = state_key; menu.remove_all ();
                if (play.visible) menu.append (_("Play Downloaded Media"), "download.play");
                if (can_open) menu.append (_("Open Download Folder"), "download.open");
                if (cancel.visible) menu.append (_("Cancel Download"), "download.cancel");
                if (retry.visible) menu.append (_("Retry Download"), "download.retry");
                if (dependency) menu.append (_("Open Troubleshooting"), "download.troubleshoot");
                if (record.individual) {
                    var removal = new Menu (); removal.append (_("Remove Download"), "download.release");
                    menu.append_section (null, removal);
                }
            }
            update_progress (record);
        }

        public void apply_progress (Storage.Job snapshot) {
            if (record.job.state != "running" || snapshot.revision < record.job.revision) return;
            record.job = snapshot;
            update_progress (record);
        }

        public void update_progress (DownloadRow record) {
            this.record = record;
            var job = record.job;
            progress.visible = job.state == "running";
            if (job.total_bytes > 0) {
                progress.fraction = double.min (1, (double) job.downloaded_bytes / job.total_bytes);
                progress.text = _("%s of %s").printf (format_size (job.downloaded_bytes), format_size (job.total_bytes));
            } else { progress.pulse (); progress.text = format_size (job.downloaded_bytes); }
        }
    }

    public class DownloadPane : Gtk.Box {
        public signal void play_requested (MediaItem item, string mode, string job_id);
        public signal void troubleshooting_requested ();
        public signal void show_requested ();
        public signal void message (string text, bool troubleshooting);
        public bool compact { get; set; }
        private Gtk.DropDown filter;
        private Adw.StatusPage empty;
        public bool inline_feedback { get; set; default = true; }
        private Gtk.Button troubleshooting;
        private const int PAGE_SIZE = 50;
        private int filtered_limit = PAGE_SIZE;
        private bool filtered_has_more;
        private Cancellable? filter_request;
        private string? search_target;
        private uint reveal_tick;
        private uint64 search_generation;
        private Cancellable lifetime = new Cancellable ();
        private bool disconnected;
        private DownloadManager manager;
        private ListStore model = new ListStore (typeof (DownloadRow));
        private Gtk.ListView list;
        private Gtk.Button more;
        private LoadingIndicator loading;
        private Gtk.Stack states;
        private Gtk.Label status;
        private ulong changed_handler;
        private ulong message_handler;
        private ulong progress_handler;
        private ulong failed_handler;
        private HashTable<string, DownloadItem> items = new HashTable<string, DownloadItem> (str_hash, str_equal);
        public DownloadPane (DownloadManager manager) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 8);
            this.manager = manager;
            var controls = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            controls.margin_start = controls.margin_end = 18;
            var description = new Gtk.Label (_("Files you saved for offline playback."));
            description.xalign = 0;
            description.wrap = true;
            description.add_css_class ("dim-label");
            controls.append (description);
            filter = new Gtk.DropDown.from_strings ({_("All Downloads"), _("Active"), _("Needs Attention"), _("Ready to Play")});
            filter.update_property (Gtk.AccessibleProperty.LABEL, _("Filter downloads"), -1);
            filter.halign = Gtk.Align.START;
            controls.append (filter);
            loading = new LoadingIndicator (_("Loading…"));
            controls.append (loading);
            append (controls);
            status = BrowsePane.status_label ();
            status.margin_start = status.margin_end = 18;
            append (status);
            troubleshooting = new Gtk.Button.with_label (_("Open Troubleshooting"));
            troubleshooting.halign = Gtk.Align.CENTER;
            troubleshooting.visible = false;
            troubleshooting.clicked.connect (() => { troubleshooting_requested (); });
            append (troubleshooting);
            var factory = new Gtk.SignalListItemFactory ();
            factory.bind.connect ((object) => {
                var slot = (Gtk.ListItem) object;
                var record = (DownloadRow) slot.item;
                string id = record.job.id;
                var item = new DownloadItem (record);
                item.operate.connect ((action) => {
                    if (action == "troubleshoot") troubleshooting_requested ();
                    else operate.begin (id, action);
                });
                bind_property ("compact", item, "compact", BindingFlags.SYNC_CREATE);
                item.open_folder.connect ((directory) => { open_folder.begin (directory); });
                slot.activatable = slot.selectable = false;
                slot.child = item;
                items[id] = item;
            });
            factory.unbind.connect ((object) => {
                var slot = (Gtk.ListItem) object;
                var item = slot.child as DownloadItem;
                if (item != null && items[item.id] == item) items.remove (item.id);
                slot.child = null;
            });
            list = new Gtk.ListView (new Gtk.NoSelection (model), factory);
            var context_keys = new Gtk.EventControllerKey ();
            context_keys.key_pressed.connect ((key, code, modifiers) => {
                if (!ContextMenu.is_context_key (key, modifiers)) return false;
                foreach (var item in items.get_values ()) {
                    if (ContextMenu.is_list_focus (list, item)) return item.get_data<ContextMenu> ("context-menu").popup ();
                }
                return false;
            });
            list.add_controller (context_keys);
            list.add_css_class ("boxed-list");
            list.show_separators = true;
            empty = new Adw.StatusPage (); empty.title = _("No Downloads");
            empty.description = _("Choose Download from an item’s menu, or download a saved playlist");
            empty.icon_name = "folder-download-symbolic";
            states = UiMotion.crossfade_stack (); states.vhomogeneous = false;
            var scroll = new Gtk.ScrolledWindow (); scroll.hscrollbar_policy = Gtk.PolicyType.NEVER; scroll.child = list;
            states.add_named (empty, "empty"); states.add_named (scroll, "downloads");
            states.vexpand = true;
            append (states);
            more = new Gtk.Button.with_label (_("Load More Downloads"));
            more.halign = Gtk.Align.CENTER;
            more.clicked.connect (() => { load_more.begin (list); });
            append (more);
            changed_handler = manager.changed.connect (reload);
            progress_handler = manager.progress_changed.connect (update_progress);
            message_handler = manager.message.connect ((text) => { report (text); });
            failed_handler = manager.job_failed.connect ((failure) => {
                report (DownloadItem.failed_status (failure), failure == "dependency");
            });
            filter.notify["selected"].connect (() => {
                cancel_reveal ();
                filtered_limit = PAGE_SIZE;
                filtered_has_more = false;
                more.visible = false;
                model.remove_all ();
                reload ();
            });
            map.connect (reload);
            unmap.connect (() => {
                cancel_reveal ();
                if (filter_request != null) filter_request.cancel ();
                status.label = "";
                troubleshooting.visible = false;
            });
            reload ();
        }

        private void reload () {
            if (filter_request != null) {
                filter_request.cancel ();
                filter_request = null;
                loading.loading = false;
            }
            if (filter.selected == Storage.DownloadFilter.ALL) {
                show_rows (manager.rows, manager.has_more, manager.loading_more);
                queue_reveal ();
            } else if (get_mapped ()) {
                load_filtered.begin ();
            }
        }

        private async void load_filtered () {
            var token = new Cancellable ();
            filter_request = token;
            loading.text = _("Loading…");
            loading.loading = true;
            var selected = (Storage.DownloadFilter) filter.selected;
            int limit = filtered_limit;
            more.sensitive = false;
            try {
                Storage.DownloadListEntry[] page = {};
                yield manager.library.run_read ((r) => {
                    page = r.downloads.page (limit + 1, null, selected);
                }, token, "downloads-list");
                token.set_error_if_cancelled ();
                var known = new HashTable<string, DownloadRow> (str_hash, str_equal);
                for (uint i = 0; i < model.get_n_items (); i++) {
                    var row = (DownloadRow) model.get_item (i);
                    known[row.job.id] = row;
                }
                var rows = new DownloadRow[int.min (limit, page.length)];
                for (int i = 0; i < rows.length; i++) {
                    var entry = page[i];
                    var record = known[entry.job.id];
                    if (record == null) record = new DownloadRow (entry);
                    else record.update (entry);
                    rows[i] = record;
                }
                filtered_has_more = page.length > limit;
                show_rows (rows, filtered_has_more, false);
            } catch (Error e) {
                if (!token.is_cancelled ()) {
                    report (_("Could not load downloads. Try again."));
                    more.sensitive = more.visible = true;
                }
            } finally {
                if (filter_request == token) {
                    filter_request = null;
                    loading.loading = false;
                }
            }
        }

        private void show_rows (DownloadRow[] rows, bool has_more, bool busy) {
            loading.text = _("Loading more…");
            loading.loading = busy;
            int old_count = (int) model.get_n_items ();
            int start = 0;
            while (start < old_count && start < rows.length && model.get_item (start) == rows[start]) start++;
            int end = 0;
            while (end < old_count - start && end < rows.length - start &&
                    model.get_item (old_count - 1 - end) == rows[rows.length - 1 - end]) end++;
            if (start < old_count - end || start < rows.length - end) {
                Object[] added = new Object[rows.length - end - start];
                for (int i = 0; i < added.length; i++) added[i] = rows[start + i];
                model.splice (start, old_count - end - start, added);
            }
            foreach (var row in rows) {
                var item = items[row.job.id];
                if (item != null) item.update (row);
            }
            bool all = filter.selected == Storage.DownloadFilter.ALL;
            empty.title = all ? _("No Downloads") : _("No Downloads Match");
            empty.description = all ? _("Choose Download from an item’s menu, or download a saved playlist") : "";
            states.visible_child_name = rows.length == 0 ? "empty" : "downloads";
            more.visible = has_more || busy;
            more.sensitive = !busy;
        }

        private void update_progress (string id, Storage.Job snapshot) {
            var item = items[id];
            if (item != null) item.apply_progress (snapshot);
        }

        private async void load_more (Gtk.ListView list) {
            uint start = model.get_n_items ();
            try {
                if (filter.selected == Storage.DownloadFilter.ALL) yield manager.load_more ();
                else {
                    if (filter_request != null) return;
                    if (filtered_has_more) filtered_limit += PAGE_SIZE;
                    yield load_filtered ();
                }
                if (model.get_n_items () > start) list.scroll_to (start, Gtk.ListScrollFlags.FOCUS, null);
            } catch (Error error) {
                if (!(error is IOError.CANCELLED)) report (_("Could not load more downloads. Try again."));
            }
        }

        private void report (string text, bool dependency = false) {
            if (disconnected) return;
            if (!inline_feedback || !get_mapped ()) { message (text, dependency); return; }
            status.label = text;
            troubleshooting.visible = dependency;
        }

        private async void open_folder (string directory) {
            // Even the async launcher can resolve the URI back to a GVfs file
            // on the calling context. Keep both conversions on the worker.
            var token = lifetime;
            try {
                yield Storage.FileSafety.run (() => {
                    string uri = File.new_for_path (directory).get_uri ();
                    token.set_error_if_cancelled ();
                    AppInfo.launch_default_for_uri (uri, null);
                }, token);
            }
            catch (Error e) { report (_("Could not open the download folder")); }
        }

        private void cancel_reveal () {
            search_generation++;
            search_target = null;
            if (reveal_tick != 0) { remove_tick_callback (reveal_tick); reveal_tick = 0; }
        }

        // Wait for the pane to map and the list to bind its new model. Each
        // completed page triggers reload, so only one page is requested at a time.
        private void queue_reveal () {
            if (search_target == null || reveal_tick != 0 || !get_mapped () || manager.loading_more) return;
            int frames = 0;
            reveal_tick = add_tick_callback (() => {
                var row = manager.row (search_target);
                uint position = 0;
                if (row != null && model.find (row, out position)) {
                    // The virtual row may only be allocated after scrolling.
                    // Focus its action button once the list has measured it.
                    var item = items[search_target];
                    if (frames > 0 && item != null && item.get_mapped () && item.get_height () > 0) {
                        item.options.grab_focus ();
                        list.scroll_to (position, Gtk.ListScrollFlags.NONE, null);
                    } else if (frames++ < 10) {
                        list.scroll_to (position, Gtk.ListScrollFlags.NONE, null);
                        return Source.CONTINUE;
                    }
                } else if (manager.has_more) {
                    reveal_tick = 0;
                    load_search_page.begin (search_generation);
                    return Source.REMOVE;
                }
                reveal_tick = 0;
                search_target = null;
                return Source.REMOVE;
            });
        }

        private async void load_search_page (uint64 generation) {
            try { yield manager.load_more (); }
            catch (Error e) {
                if (generation != search_generation) return;
                cancel_reveal ();
                if (!(e is IOError.CANCELLED)) report (_("Could not load more downloads. Try again."));
            }
        }

        internal async void open_search_result (string id) {
            cancel_reveal ();
            uint64 generation = search_generation;
            bool ready = false;
            try {
                if (id != "") yield manager.library.run_read ((r) => {
                    ready = r.downloads.job (id).state == "completed";
                }, lifetime, "downloads-list");
            } catch (Error e) {
                if (!disconnected && generation == search_generation) show_requested ();
                return;
            }
            if (disconnected || generation != search_generation) return;
            if (ready) { yield operate (id, "play"); return; }
            filter.selected = (uint) Storage.DownloadFilter.ALL;
            if (id != "") search_target = id;
            show_requested ();
            queue_reveal ();
        }

        private async void operate (string id, string action) {
            try {
                if (action == "play") {
                    MediaItem? item = null; string mode = "video";
                    yield manager.library.run ((r) => {
                        var job = r.downloads.job (id);
                        if (job.state != "completed") throw new IOError.NOT_FOUND ("Download is no longer completed");
                        var media = r.catalog.get_media (job.media_id);
                        mode = job.variant == "audio" ? "music" : "video";
                        item = LibraryService.load_item (r, media, mode);
                        if (job.variant == "audio") item.kind = "song";
                    }, lifetime);
                    if (!disconnected) play_requested (item, mode, id);
                } else if (action == "cancel") {
                    yield manager.cancel_job (id);
                    report (_("Download canceled"));
                } else if (action == "retry") {
                    yield manager.retry (id);
                    report (_("Download queued"));
                } else {
                    yield manager.release (id);
                    report (_("Download removed"));
                }
            } catch (Error e) { if (!(e is IOError.CANCELLED)) report (_("Could not update this download")); }
        }
        public void disconnect_manager () {
            disconnected = true;
            loading.loading = false;
            cancel_reveal ();
            lifetime.cancel ();
            if (filter_request != null) filter_request.cancel ();
            if (failed_handler != 0) { manager.disconnect (failed_handler); failed_handler = 0; }
            if (changed_handler != 0) { manager.disconnect (changed_handler); changed_handler = 0; }
            if (message_handler != 0) { manager.disconnect (message_handler); message_handler = 0; }
            if (progress_handler != 0) { manager.disconnect (progress_handler); progress_handler = 0; }
        }
        public override void dispose () { disconnect_manager (); base.dispose (); }
    }

    public class DownloadDialog : Adw.MessageDialog {
        private DownloadManager manager;
        private MediaItem? item;
        private string mode;
        private string? playlist_id;
        private bool settings;
        private Gtk.DropDown variant;
        private Gtk.DropDown quality;
        private Adw.ActionRow folder;
        private string destination;
        private Gtk.CheckButton defaults;
        private const int[] HEIGHTS = {144, 240, 360, 480, 720, 1080, 1440, 2160, 4320};
        public DownloadDialog (Gtk.Window? parent, DownloadManager manager, MediaItem? item,
                               string mode, string? playlist_id = null, bool settings = false) {
            Object (transient_for: parent, modal: true, heading: settings ? _("Download Preferences") : _("Download"));
            this.manager = manager; this.item = item; this.mode = mode; this.playlist_id = playlist_id; this.settings = settings;
            if (settings) body = _("Change folders in Preferences → Storage.");
            else if (item != null) body = item.title;
            destination = manager.directory;
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            var fields = BrowsePane.list ();
            fields.margin_start = fields.margin_end = fields.margin_top = fields.margin_bottom = 0;
            box.append (fields);
            variant = new Gtk.DropDown.from_strings ({_("Video"), _("Audio Only")});
            variant.selected = mode == "music" ? 1 : 0;
            var format_row = option_row (_("Format"), variant);
            format_row.visible = !settings;
            fields.append (format_row);
            quality = new Gtk.DropDown.from_strings ({"144p", "240p", "360p", "480p", "720p", "1080p", "1440p", "2160p", "4320p"});
            for (int i = 0; i < HEIGHTS.length; i++) if (HEIGHTS[i] == manager.height) quality.selected = i;
            var quality_row = option_row (_("Video Quality"), quality);
            fields.append (quality_row);
            folder = new Adw.ActionRow ();
            folder.title = _("Save To");
            folder.use_markup = false;
            folder.subtitle_selectable = true;
            fields.append (folder);
            defaults = new Gtk.CheckButton.with_label (_("Remember Video Quality"));
            box.append (defaults);
            update_options (quality_row);
            variant.notify["selected"].connect (() => { update_options (quality_row); });
            extra_child = box;
            add_response ("cancel", _("Cancel")); add_response ("save", settings ? _("Save") : _("Download"));
            set_response_appearance ("save", Adw.ResponseAppearance.SUGGESTED);
            default_response = "save"; close_response = "cancel";
            response.connect ((id) => { if (id == "save") submit.begin (); });
        }
        private static Adw.ActionRow option_row (string title, Gtk.DropDown choice) {
            var row = new Adw.ActionRow ();
            row.title = title;
            choice.update_property (Gtk.AccessibleProperty.LABEL, title, -1);
            choice.valign = Gtk.Align.CENTER;
            row.add_suffix (choice);
            row.activatable_widget = choice;
            return row;
        }

        private void update_options (Adw.ActionRow quality_row) {
            bool video = variant.selected == 0;
            quality_row.visible = settings || video;
            defaults.visible = !settings && video;
            folder.subtitle = manager.destination_for (video ? "video" : "audio");
        }

        private async void submit () {
            try {
                int height = HEIGHTS[quality.selected];
                string kind = variant.selected == 1 ? "audio" : "video";
                if (settings || (kind == "video" && defaults.active)) yield manager.preferences (height);
                if (!settings) {
                    int cap = kind == "audio" ? 0 : height;
                    if (playlist_id != null) yield manager.playlist (playlist_id, kind, cap, destination);
                    else if (item != null) yield manager.add (item, mode, kind, cap, destination);
                    manager.message (playlist_id != null ? _("Playlist downloads added") : _("Download added"));
                }
            } catch (Error e) {
                PlaybackCoordinator.diagnostic (e);
                manager.message (_("Could not save download. Check folder permissions and available space."));
            }
        }
    }
}
