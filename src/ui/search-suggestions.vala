namespace Anthology {
    // A nonmodal popover keeps typing in the entry. Arrow keys can move into
    // its ordinary list rows and buttons; Escape always returns to the entry.
    public class SearchSuggestions : Object {
        public signal void activated ();
        public bool working { get { return requests > 0; } }
        private Gtk.SearchEntry entry;
        private Gtk.Popover popover;
        private Gtk.ListBox list;
        private Gtk.EventControllerFocus focus;
        private Gtk.EventControllerKey keys;
        private Gtk.Box content;
        private SearchService service;
        private string mode;
        private Cancellable cancel = new Cancellable ();
        private Cancellable lifetime = new Cancellable ();
        private uint timer;
        private uint focus_idle;
        private uint64 generation;
        private int requests;
        private bool stopping;
        private bool local_scope;
        public bool library_only {
            set {
                local_scope = value;
                hide ();
            }
        }
        private bool dismissed;
        private ulong text_handler;
        private ulong search_handler;
        private ulong map_handler;
        private ulong unmap_handler;
        private ulong root_focus_handler;
        private Gtk.Window? window;
        private bool had_focus;

        public SearchSuggestions (Gtk.SearchEntry entry, string mode, Storage.Library library, Provider provider) {
            this.entry = entry; this.mode = mode; service = new SearchService (library, provider);
            popover = new Gtk.Popover ();
            popover.autohide = false; popover.has_arrow = false;
            popover.position = Gtk.PositionType.BOTTOM;
            popover.set_parent (entry);
            content = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            content.margin_top = content.margin_bottom = 6;
            list = new Gtk.ListBox ();
            list.selection_mode = Gtk.SelectionMode.NONE;
            list.activate_on_single_click = true;
            list.add_css_class ("navigation-sidebar");
            list.update_property (Gtk.AccessibleProperty.LABEL, _("Search Suggestions"), -1);
            list.row_activated.connect ((row) => {
                var suggestion = row.get_data<Storage.SearchSuggestion> ("suggestion");
                if (suggestion != null) {
                    entry.text = suggestion.text;
                    // Return focus before closing the popup. In particular,
                    // keyboard activation must not leave focus on an unmapped
                    // row and cancel the user's next edit during popdown.
                    entry.grab_focus (); hide (); activated ();
                }
            });
            var scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.propagate_natural_height = true; scroll.max_content_height = 360;
            scroll.child = list; content.append (scroll); popover.child = content;
            focus = new Gtk.EventControllerFocus ();
            focus.enter.connect (check_focus);
            focus.leave.connect (check_focus);
            entry.add_controller (focus);
            map_handler = entry.map.connect (map_entry);
            unmap_handler = entry.unmap.connect (unmap_entry);
            keys = new Gtk.EventControllerKey ();
            keys.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            keys.key_pressed.connect ((key, code, modifiers) => {
                if (key == Gdk.Key.Escape && popover.visible) { hide (); dismissed = true; entry.grab_focus (); return true; }
                var root = entry.get_root ();
                var focused = root == null ? null : root.get_focus ();
                if (key == Gdk.Key.Down && popover.visible && (focused == null || !focused.is_ancestor (list))) {
                    var first = list.get_row_at_index (0);
                    if (first != null) { first.grab_focus (); return true; }
                }
                var first = list.get_row_at_index (0);
                if (key == Gdk.Key.Up && first != null && focused != null && (focused == first || focused.is_ancestor (first))) {
                    entry.grab_focus (); return true;
                }
                return false;
            });
            entry.add_controller (keys);
            text_handler = entry.notify["text"].connect (() => { dismissed = false; schedule (); });
            search_handler = library.search_changed.connect (() => { if (!dismissed) schedule (); });
            if (entry.get_mapped ()) map_entry ();
        }

        private bool has_search_focus () {
            var root = entry.get_root ();
            var focused = root == null ? null : root.get_focus ();
            return entry.get_mapped () && focused != null && (focused == entry || focused.is_ancestor (entry));
        }

        private void map_entry () {
            window = entry.get_root () as Gtk.Window;
            if (window != null) root_focus_handler = window.notify["focus-widget"].connect (check_focus);
            check_focus ();
        }

        private void unmap_entry () {
            if (root_focus_handler != 0) { window.disconnect (root_focus_handler); root_focus_handler = 0; }
            window = null;
            if (focus_idle != 0) { Source.remove (focus_idle); focus_idle = 0; }
            hide ();
            had_focus = dismissed = false;
        }

        private void check_focus () {
            if (stopping || focus_idle != 0) return;
            // GTK updates the focus delegate and popover descendants during
            // the same event. Inspect the settled root focus after mapping.
            focus_idle = Idle.add (() => {
                focus_idle = 0;
                bool focused = has_search_focus ();
                if (focused && !had_focus && !dismissed) schedule ();
                else if (!focused && had_focus) { hide (); dismissed = false; }
                had_focus = focused;
                return Source.REMOVE;
            });
        }

        private void schedule () {
            if (stopping || local_scope) return;
            cancel.cancel (); cancel = new Cancellable (); generation++;
            if (timer != 0) { Source.remove (timer); timer = 0; }
            if (!has_search_focus () || dismissed) return;
            string query = entry.text.strip ();
            if (query != "" && !Storage.SearchRepository.valid_query (query)) { popover.popdown (); return; }
            timer = Timeout.add (150, () => { timer = 0; refresh.begin (query, generation, cancel); return Source.REMOVE; });
        }

        private bool current (uint64 serial, Cancellable token) {
            return !stopping && !local_scope && !dismissed && !token.is_cancelled () && serial == generation && has_search_focus ();
        }

        private async void refresh (string query, uint64 serial, Cancellable token) {
            requests++;
            try {
                var local = yield service.local (mode, query, token);
                if (!current (serial, token)) return;
                render (local);
                if (query.char_count () < 2) return;
                // Local results appear first. Only settled input reaches the
                // optional live provider, and editing cancels obsolete work.
                Timeout.add (200, () => { refresh.callback (); return Source.REMOVE; }); yield;
                if (!current (serial, token)) return;
                var remote = yield service.live (mode, query, token);
                if (!current (serial, token)) return;
                render (SearchService.blend (local, remote));
            } catch (Error ignored) { /* Suggestions are optional; retain local matches on failure. */ }
            finally { requests--; }
        }

        private void render (Storage.SearchSuggestion[] suggestions) {
            // Do not replace rows after the user has moved keyboard focus into
            // them. The next edit will refresh the complete set of matches.
            var root = entry.get_root ();
            var focused = root == null ? null : root.get_focus ();
            if (focused != null && focused.is_ancestor (list)) return;
            bool narrow = window != null && window.get_width () <= Adw.LengthUnit.SP.to_px (550, entry.get_settings ());
            BrowsePane.clear (list);
            foreach (var suggestion in suggestions) {
                var row = new Gtk.ListBoxRow ();
                row.set_data<Storage.SearchSuggestion> ("suggestion", suggestion);
                var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
                box.margin_start = box.margin_end = 10; box.margin_top = box.margin_bottom = 6;
                box.append (new Gtk.Image.from_icon_name (suggestion.source == "history" ? "document-open-recent-symbolic" :
                    suggestion.source == "library" ? "folder-music-symbolic" : "system-search-symbolic"));
                var label = new Gtk.Label (suggestion.text);
                label.xalign = 0; label.hexpand = true; label.ellipsize = Pango.EllipsizeMode.END;
                if (narrow) {
                    label.wrap = true; label.wrap_mode = Pango.WrapMode.WORD_CHAR; label.lines = 2;
                }
                var text_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2); text_box.hexpand = true; text_box.append (label);
                var source = new Gtk.Label (suggestion.source == "history" ? _("Recent search") :
                    suggestion.source == "library" ? _("From the library") : _("YouTube suggestion"));
                source.ellipsize = Pango.EllipsizeMode.END;
                source.xalign = 0; source.add_css_class ("dim-label"); source.add_css_class ("caption"); text_box.append (source);
                box.append (text_box);
                if (suggestion.source == "history") {
                    var remove = BrowsePane.icon_button ("edit-delete-symbolic", _("Remove “%s” from search history").printf (suggestion.text));
                    remove.add_css_class ("flat");
                    if (narrow) remove.width_request = remove.height_request = 44;
                    string text = suggestion.text;
                    remove.clicked.connect (() => { remove_history.begin (text); });
                    box.append (remove);
                }
                row.child = box; list.append (row);
            }
            if (suggestions.length == 0) { popover.popdown (); return; }
            popover.width_request = int.max (240, entry.get_width ());
            if (!popover.visible) popover.popup ();
            // Row replacement can move GTK's focus while the native popup is
            // already visible. This render only runs while typing in search;
            // keep the entry focused for the delayed live request and editing.
            entry.grab_focus ();
        }

        private async void remove_history (string query) {
            var root = entry.get_root ();
            var previous_focus = root == null ? null : root.get_focus ();
            requests++;
            try { yield service.remove (mode, query, lifetime); }
            catch (Error ignored) {}
            finally { requests--; }
            if (!stopping && has_search_focus () && root != null && root.get_focus () == previous_focus) {
                entry.grab_focus (); schedule ();
            }
        }

        public async void remember (string query) {
            requests++;
            try { yield service.remember (mode, query, lifetime); }
            catch (Error ignored) {}
            finally { requests--; }
        }

        public void hide () {
            dismissed = true;
            generation++; cancel.cancel ();
            if (timer != 0) { Source.remove (timer); timer = 0; }
            popover.popdown ();
        }

        public void stop () {
            if (stopping) return;
            stopping = true; lifetime.cancel (); hide ();
            unmap_entry ();
            service.library.disconnect (search_handler); entry.disconnect (text_handler);
            entry.disconnect (map_handler); entry.disconnect (unmap_handler);
            entry.remove_controller (focus); entry.remove_controller (keys);
            popover.unparent ();
        }
    }

    public class SearchPreferencesGroup : Adw.PreferencesGroup {
        private Storage.Library library;
        private Adw.SwitchRow paused;
        private Adw.SwitchRow live;
        private Gtk.Button clear;
        private bool updating = true;

        public SearchPreferencesGroup (Storage.Library library) {
            this.library = library;
            title = _("Search");
            description = _("Recent searches are stored only on this device");
            paused = new Adw.SwitchRow ();
            paused.title = _("Pause Search History");
            paused.subtitle = _("Stop saving searches; keep existing search history");
            paused.sensitive = false; add (paused);
            paused.notify["active"].connect (() => { if (!updating) save.begin (paused, "search_history_paused"); });
            live = new Adw.SwitchRow ();
            live.title = _("Live YouTube Suggestions");
            live.subtitle = _("Send partial searches to YouTube while typing");
            live.sensitive = false; add (live);
            live.notify["active"].connect (() => { if (!updating) save.begin (live, "live_search_suggestions"); });
            var history = new Adw.ActionRow ();
            history.title = _("Clear Search History");
            clear = BrowsePane.icon_button ("user-trash-symbolic", _("Clear Search History"));
            clear.valign = Gtk.Align.CENTER; clear.add_css_class ("flat"); history.add_suffix (clear); history.activatable_widget = clear;
            clear.clicked.connect (() => { clear_history.begin (); }); add (history);
            load.begin ();
        }

        private async void load () {
            bool enabled = false, history_paused = false;
            try { yield library.run ((r) => {
                enabled = r.state.setting ("live_search_suggestions") == "true";
                history_paused = r.search.history_paused ();
            }); }
            catch (Error e) {
                description = _("Could not load search preferences");
                sensitive = false;
                return;
            }
            live.active = enabled; paused.active = history_paused;
            updating = false; live.sensitive = paused.sensitive = true;
        }

        private async void save (Adw.SwitchRow row, string key) {
            bool enabled = row.active; row.sensitive = false;
            try {
                yield library.run ((r) => { r.state.set_setting (key, enabled ? "true" : "false"); });
                library.search_changed ();
            } catch (Error e) {
                updating = true; row.active = !enabled; updating = false;
                report_error (_("Could not save search preferences"));
            }
            row.sensitive = true;
        }

        private async void clear_history () {
            clear.sensitive = false;
            try { yield library.run ((r) => { r.search.clear (); }); library.search_changed (); }
            catch (Error e) { report_error (_("Could not clear search history")); }
            clear.sensitive = true;
        }

        private void report_error (string message) {
            var dialog = get_ancestor (typeof (Adw.PreferencesDialog)) as Adw.PreferencesDialog;
            if (dialog != null) dialog.add_toast (new Adw.Toast (message));
        }
    }
}
