namespace Anthology {
    internal delegate string? PairingAddress ();
    [CCode (cname = "anthology_sync_qr_texture")]
    private extern Gdk.Texture? sync_qr_texture (string text);

    public class SyncPreferencesPage : Adw.PreferencesPage {
        private SyncHost host;
        private Adw.SwitchRow enabled_row;
        private Adw.SwitchRow history_row;
        private Adw.SwitchRow resume_row;
        private string[]? detected_addresses;
        private string? pairing_address;
        private string[] addresses = {};
        private Adw.ExpanderRow advanced;
        private Adw.EntryRow computer_address;
        private Adw.ComboRow network_address;
        private Adw.SwitchRow manual_address;
        private string custom_address = "";
        private Gtk.Button copy_address;
        private Adw.ActionRow pair_row;
        private Adw.PreferencesGroup paired;
        private HashTable<string, Adw.ActionRow> device_rows = new HashTable<string, Adw.ActionRow> (str_hash, str_equal);
        private HashTable<string, Gtk.ProgressBar> device_progress = new HashTable<string, Gtk.ProgressBar> (str_hash, str_equal);
        private Adw.ActionRow? empty_devices;
        private SyncPairingDialog? pairing;
        private ulong handler;
        private bool updating;
        private bool stopped;

        public SyncPreferencesPage (SyncHost host, string[]? detected_addresses = null) {
            this.host = host;
            this.detected_addresses = detected_addresses;
            name = "sync"; title = _("Sync"); icon_name = "emblem-synchronizing-symbolic";
            var setup = new Adw.PreferencesGroup (); setup.title = _("Sync With Android");
            setup.description = _("Keep Anthology running to sync over the local network or VPN");
            enabled_row = new Adw.SwitchRow (); enabled_row.title = _("Enable Sync"); enabled_row.use_markup = false; setup.add (enabled_row);
            pair_row = new Adw.ActionRow (); pair_row.title = _("Pair Device…");
            pair_row.subtitle = _("Scan a QR code or copy a pairing code to Anthology Android");
            pair_row.activatable = true; pair_row.add_suffix (new Gtk.Image.from_icon_name ("go-next-symbolic"));
            pair_row.activated.connect (show_pairing); setup.add (pair_row);
            var sharing = new Adw.ExpanderRow (); sharing.title = _("Sharing Options");
            sharing.subtitle = _("Library items sync automatically; history and progress are optional");
            history_row = new Adw.SwitchRow (); history_row.title = _("Share Playback History");
            history_row.subtitle = _("Include plays and changes to history");
            resume_row = new Adw.SwitchRow (); resume_row.title = _("Share Playback Progress");
            resume_row.subtitle = _("Use shared positions when opening an item");
            sharing.add_row (history_row); sharing.add_row (resume_row); setup.add (sharing);
            advanced = new Adw.ExpanderRow (); advanced.title = _("Advanced");
            advanced.subtitle = _("Choose a network or VPN address");
            computer_address = new Adw.EntryRow (); computer_address.title = _("Computer address");
            computer_address.editable = false;
            copy_address = BrowsePane.icon_button ("edit-copy-symbolic", _("Copy Computer Address"));
            copy_address.valign = Gtk.Align.CENTER;
            copy_address.clicked.connect (() => { if (pairing_address != null) get_clipboard ().set_text (pairing_address); });
            computer_address.add_suffix (copy_address); advanced.add_row (computer_address);
            network_address = new Adw.ComboRow (); network_address.title = _("Network address");
            network_address.notify["selected"].connect (() => { if (!updating) select_address (); });
            advanced.add_row (network_address);
            manual_address = new Adw.SwitchRow (); manual_address.title = _("Use a Different Address");
            advanced.add_row (manual_address);
            manual_address.notify["active"].connect (() => {
                if (updating) return;
                if (manual_address.active && custom_address == "") custom_address = pairing_address ?? "";
                select_address ();
            });
            computer_address.notify["text"].connect (() => {
                if (!updating && manual_address.active) { custom_address = computer_address.text; select_address (); }
            });
            setup.add (advanced);
            enabled_row.notify["active"].connect (save_settings);
            history_row.notify["active"].connect (save_settings);
            resume_row.notify["active"].connect (save_settings); add (setup);
            paired = new Adw.PreferencesGroup (); paired.title = _("Paired Devices");
            add (paired);
            handler = host.changed.connect (update); update ();
        }

        private void update () {
            if (stopped) return;
            updating = true;
            enabled_row.active = host.enabled; history_row.active = host.share_history; resume_row.active = host.share_resume;
            enabled_row.sensitive = history_row.sensitive = resume_row.sensitive = !host.busy;
            pair_row.sensitive = host.available && !host.busy;
            var candidates = detected_addresses ?? host.pairing_addresses ();
            if (string.joinv ("\n", candidates) != string.joinv ("\n", addresses)) {
                string? previous = pairing_address;
                addresses = candidates;
                network_address.model = new Gtk.StringList (addresses);
                network_address.selected = 0;
                for (uint i = 0; i < addresses.length; i++) if (addresses[i] == previous) network_address.selected = i;
            }
            select_address ();
            int64 pending = host.status.has_member ("pending") ? host.status.get_int_member ("pending") : 0;
            enabled_row.subtitle = host.available ? (pending == 0 ? _("Ready to sync") :
                ngettext ("Ready · %lld pending change", "Ready · %lld pending changes", (ulong) pending).printf (pending)) :
                (host.enabled ? (host.error != "" ? host.error : _("Starting sync…")) : _("Off · library items and paired devices are kept"));
            var present = new HashTable<string, bool> (str_hash, str_equal);
            foreach (var element in host.devices.get_elements ()) {
                var device = element.get_object (); if (device.get_boolean_member ("revoked")) continue;
                string id = device.get_string_member ("device_id"); present.insert (id, true);
                var row = device_rows.lookup (id);
                if (row == null) {
                    row = new Adw.ActionRow (); row.use_markup = false;
                    var actions = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
                    actions.valign = Gtk.Align.CENTER;
                    var bar = new Gtk.ProgressBar ();
                    bar.visible = false;
                    bar.update_property (Gtk.AccessibleProperty.LABEL, _("Library transfer progress"), -1);
                    device_progress.insert (id, bar);
                    var revoke = new Gtk.Button.with_label (_("Disconnect")); revoke.halign = Gtk.Align.END;
                    revoke.add_css_class ("destructive-action");
                    revoke.update_property (Gtk.AccessibleProperty.LABEL, _("Disconnect %s").printf (device.get_string_member ("name")), -1);
                    revoke.clicked.connect (() => { disconnect_device.begin (id, revoke); });
                    actions.append (revoke); actions.append (bar); row.add_suffix (actions);
                    paired.add (row); device_rows.insert (id, row);
                }
                row.title = device.get_string_member ("name");
                var progress = host.transfer_progress (id);
                var bar = device_progress.lookup (id);
                int64 total = progress == null ? 0 : progress.confirmed + progress.sent + progress.remaining;
                int64 connected = device.get_int_member ("last_connected");
                int64 completed = device.get_int_member ("last_completed_sync");
                string timestamps = connected == 0 ? _("Paired · waiting for first sync") :
                    _("Last connected: %s").printf (new DateTime.from_unix_local (connected / TimeSpan.SECOND).format ("%x %X")) + "\n" +
                    (completed == 0 ? _("No completed sync recorded") :
                        _("Last sync completed: %s").printf (new DateTime.from_unix_local (completed / TimeSpan.SECOND).format ("%x %X")));
                row.tooltip_text = total > 0 ? timestamps : null;
                bar.visible = total > 0;
                if (progress != null && total > 0) {
                    bar.fraction = (double) progress.confirmed / total;
                    row.subtitle = (get_monotonic_time () - progress.updated < 30 * TimeSpan.SECOND ?
                        _("Sending · %s of %s updates") : _("Waiting for Android · %s of %s updates"))
                        .printf (progress.confirmed.to_string (), total.to_string ());
                } else {
                    row.subtitle = timestamps;
                }
            }
            foreach (string id in device_rows.get_keys ()) if (!present.contains (id)) {
                paired.remove (device_rows.lookup (id)); device_rows.remove (id); device_progress.remove (id);
            }
            if (present.size () == 0 && empty_devices == null) {
                empty_devices = new Adw.ActionRow (); empty_devices.title = _("No Paired Devices"); paired.add (empty_devices);
            } else if (present.size () > 0 && empty_devices != null) { paired.remove (empty_devices); empty_devices = null; }
            if (!host.available && pairing != null) pairing.close ();
            updating = false;
        }

        private void save_settings () {
            if (!updating && !stopped && !host.busy) apply_settings.begin (enabled_row.active, history_row.active, resume_row.active);
        }
        private async void apply_settings (bool enabled, bool history, bool resume) {
            try { yield host.configure (enabled, history, resume); }
            catch (Error e) {
                if (!stopped) { update (); enabled_row.subtitle = _("Could not save sync settings. Try again when the library is available."); }
                return;
            }
            if (!stopped) update ();
        }
        private async void disconnect_device (string id, Gtk.Button button) {
            button.sensitive = false;
            try { yield host.revoke (id); }
            catch (Error e) { enabled_row.subtitle = _("Could not disconnect the device"); button.sensitive = true; }
        }

        private void show_pairing () {
            if (stopped || !host.available || host.busy || pairing != null) return;
            var dialog = new SyncPairingDialog (host, () => { return pairing_address; });
            pairing = dialog;
            dialog.closed.connect (pairing_closed);
            dialog.connection_requested.connect (() => {
                if (pairing != null) pairing.close ();
                advanced.expanded = true; advanced.grab_focus ();
            });
            dialog.present (this);
        }

        private void select_address () {
            pairing_address = manual_address.active ? custom_address.strip () :
                (network_address.selected < addresses.length ? addresses[network_address.selected] : null);
            bool was_updating = updating; updating = true;
            computer_address.editable = manual_address.active;
            string displayed_address = manual_address.active ? custom_address :
                (pairing_address != null && pairing_address != "" ? pairing_address : _("No local network address available"));
            if (computer_address.text != displayed_address) computer_address.text = displayed_address;
            network_address.visible = !manual_address.active && addresses.length > 1;
            updating = was_updating;
            copy_address.sensitive = pairing_address != null && pairing_address != "";
        }

        private void pairing_closed () {
            if (pairing == null) return;
            pairing = null;
        }

        public void stop () {
            stopped = true; if (handler != 0) { host.disconnect (handler); handler = 0; }
            if (pairing != null) pairing.close ();
        }
    }

    internal class SyncPairingDialog : Adw.Dialog {
        private SyncHost host;
        private PairingAddress address;
        private Gtk.Label message;
        private Gtk.Button connection_settings;
        private Gtk.Box code_box;
        private Gtk.Picture qr;
        private string pairing_code = "";
        private Gtk.Button copy;
        private Gtk.Button generate;
        private ulong handler;
        public signal void connection_requested ();

        public SyncPairingDialog (SyncHost host, owned PairingAddress address) {
            this.host = host;
            this.address = (owned) address;
            title = _("Pair With Anthology Android"); content_width = 460; content_height = 620;
            var toolbar = new Adw.ToolbarView (); toolbar.add_top_bar (new Adw.HeaderBar ());
            var scroller = new Gtk.ScrolledWindow (); scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 16);
            box.margin_start = box.margin_end = box.margin_top = box.margin_bottom = 24;
            var instruction = new Gtk.Label (_("In Android Settings → Sync, scan the QR code or paste the pairing code."));
            instruction.wrap = true; box.append (instruction);
            message = new Gtk.Label ("");
            message.wrap = true; message.wrap_mode = Pango.WrapMode.WORD_CHAR;
            message.visible = false; box.append (message);
            code_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 16); code_box.visible = false;
            qr = new Gtk.Picture (); qr.can_shrink = true; qr.set_size_request (220, 220); qr.content_fit = Gtk.ContentFit.CONTAIN;
            qr.update_property (Gtk.AccessibleProperty.LABEL, _("Pairing QR code. Use Copy Pairing Code to pair without a camera."), -1);
            code_box.append (qr);
            var expiry = new Gtk.Label (_("Keep this single-use code private. It expires in five minutes."));
            expiry.wrap = true; code_box.append (expiry);
            box.append (code_box);
            var actions = new Gtk.FlowBox ();
            actions.selection_mode = Gtk.SelectionMode.NONE; actions.homogeneous = true;
            actions.min_children_per_line = 1; actions.max_children_per_line = 2;
            actions.column_spacing = actions.row_spacing = 8;
            copy = new Gtk.Button.with_label (_("Copy Pairing Code")); copy.add_css_class ("suggested-action");
            copy.hexpand = true; copy.width_request = 170; copy.visible = false;
            copy.clicked.connect (copy_code);
            actions.insert (copy, -1);
            copy.get_parent ().focusable = false;
            copy.bind_property ("visible", copy.get_parent (), "visible", BindingFlags.SYNC_CREATE);
            generate = new Gtk.Button.with_label (_("Create Pairing Code"));
            generate.hexpand = true; generate.width_request = 170;
            generate.clicked.connect (create_code); actions.insert (generate, -1);
            generate.get_parent ().focusable = false;
            box.append (actions);
            connection_settings = new Gtk.Button.with_label (_("Connection Settings"));
            connection_settings.visible = false;
            connection_settings.clicked.connect (() => { connection_requested (); }); box.append (connection_settings);
            scroller.child = box; toolbar.content = scroller; child = toolbar;
            handler = host.changed.connect (update_code);
            closed.connect (stop);
            create_code ();
        }

        private void copy_code () {
            if (host.pairing_active && pairing_code != "") get_clipboard ().set_text (pairing_code);
        }

        private void update_code () {
            if (code_box.visible && !host.pairing_active) {
                clear_code (); message.label = _("Code expired or already used."); message.visible = true;
            }
        }

        private void stop () {
            if (handler != 0) { host.disconnect (handler); handler = 0; }
            clear_code ();
        }

        private void clear_code () {
            code_box.visible = copy.visible = false; pairing_code = ""; qr.paintable = null;
            generate.label = _("Create Pairing Code");
        }

        private void create_code () {
            try {
                string? selected_address = address ();
                if (selected_address == null || selected_address == "") {
                    message.label = _("Connect both devices to the same network or VPN.");
                    message.visible = connection_settings.visible = true;
                    return;
                }
                string code = host.create_pairing (selected_address);
                qr.paintable = sync_qr_texture (code); qr.visible = qr.paintable != null;
                pairing_code = code; code_box.visible = copy.visible = true; message.visible = false;
                connection_settings.visible = false; generate.label = _("New Pairing Code");
            } catch (Error e) {
                clear_code ();
                message.label = _("Check the computer address in Advanced sync settings");
                message.visible = connection_settings.visible = true;
            }
        }
    }
}
