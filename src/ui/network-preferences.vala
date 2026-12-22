namespace Anthology {
    public class NetworkPreferencesGroup : Adw.PreferencesGroup {
        private Storage.Library library;
        private Adw.ComboRow mode;
        private Adw.EntryRow endpoint;
        private Adw.SwitchRow authentication;
        private Adw.EntryRow username;
        private Adw.PasswordEntryRow password;
        private Gtk.Button apply;
        private Gtk.Button test;
        private Gtk.Label status;
        private bool loading = true;
        private bool saving;
        private Cancellable lifetime = new Cancellable ();
        private Cancellable? testing;

        public NetworkPreferencesGroup (Storage.Library library) {
            this.library = library; title = _("Internet Connection");
            description = _("Device sync uses the local network or VPN");
            mode = new Adw.ComboRow (); mode.title = _("Proxy mode");
            mode.model = new Gtk.StringList ({_("System settings"), _("Direct connection"), _("Custom HTTP proxy")}); add (mode);
            endpoint = new Adw.EntryRow (); endpoint.title = _("HTTP proxy address");
            endpoint.input_purpose = Gtk.InputPurpose.URL;
            endpoint.tooltip_text = _("Use an HTTP address, such as http://127.0.0.1:8080; HTTPS and SOCKS proxies are unsupported"); add (endpoint);
            authentication = new Adw.SwitchRow (); authentication.title = _("Proxy Authentication"); add (authentication);
            username = new Adw.EntryRow (); username.title = _("Proxy username"); add (username);
            password = new Adw.PasswordEntryRow (); password.title = _("Proxy password");
            password.tooltip_text = _("Saved in the desktop keyring; leave both fields empty to keep existing credentials"); add (password);
            var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            actions.halign = Gtk.Align.END; actions.margin_top = 8;
            apply = new Gtk.Button.with_label (_("Apply")); apply.valign = Gtk.Align.CENTER; apply.add_css_class ("suggested-action");
            test = new Gtk.Button.with_label (_("Test Connection")); test.valign = Gtk.Align.CENTER;
            actions.append (test); actions.append (apply); add (actions);
            status = new Gtk.Label (""); status.xalign = 0; status.wrap = true; status.add_css_class ("dim-label"); add (status);
            mode.notify["selected"].connect (update_rows); authentication.notify["active"].connect (update_rows);
            endpoint.notify["text"].connect (edited); username.notify["text"].connect (edited); password.notify["text"].connect (edited);
            apply.clicked.connect (() => { save.begin (); });
            test.clicked.connect (() => { if (testing != null) testing.cancel (); else check.begin (); });
            sensitive = false; load.begin ();
        }

        private string selected_mode () { return mode.selected == 2 ? "custom" : mode.selected == 1 ? "direct" : "system"; }
        private void update_rows () {
            bool custom = mode.selected == 2;
            endpoint.visible = authentication.visible = custom;
            username.visible = password.visible = custom && authentication.active;
            edited ();
        }
        private void edited () {
            if (testing != null) testing.cancel ();
            if (!loading) status.label = "";
        }
        private void lock_inputs (bool locked) {
            mode.sensitive = endpoint.sensitive = authentication.sensitive = username.sensitive = password.sensitive = !locked;
        }
        private bool current (Cancellable token) { return token == lifetime && !token.is_cancelled (); }
        private async void load () {
            var token = lifetime;
            string selected = "system", address = ""; bool auth = false;
            try { yield library.run ((r) => {
                selected = r.state.setting ("proxy_mode"); address = r.state.setting ("proxy_endpoint"); auth = r.state.setting ("proxy_auth") == "true";
            }, token); }
            catch (Error ignored) {
                if (current (token)) {
                    update_rows ();
                    status.label = _("Network settings could not be loaded");
                }
                return;
            }
            if (!current (token)) return;
            mode.selected = selected == "custom" ? 2 : selected == "direct" ? 1 : 0;
            endpoint.text = address; authentication.active = auth;
            loading = false; sensitive = true; update_rows ();
            var current = NetworkProxy.get_default ().snapshot ();
            if (current.problem != null) status.label = current.problem;
        }
        private string failure (Error error) {
            if (error is IOError.NOT_SUPPORTED || error is IOError.INVALID_ARGUMENT)
                return _("Use a fixed HTTP proxy address without a username or password. HTTPS, SOCKS, and automatic proxy scripts are unsupported.");
            if (error is IOError.PERMISSION_DENIED)
                return _("Enter proxy credentials and check that the desktop keyring is unlocked");
            return _("Could not connect. Check the proxy address, credentials, and connection.");
        }
        private async void save () {
            if (loading || saving) return;
            var token = lifetime;
            saving = true; apply.sensitive = test.sensitive = false; status.label = _("Saving network settings…");
            lock_inputs (true);
            try {
                yield NetworkProxy.get_default ().configure (library, selected_mode (), endpoint.text, username.text, password.text, authentication.active, token);
                if (current (token)) {
                    endpoint.text = NetworkProxy.get_default ().snapshot ().endpoint; username.text = password.text = "";
                    status.label = _("Settings applied. Restart active downloads to use this connection.");
                }
            } catch (Error e) { if (current (token)) status.label = failure (e); }
            finally { saving = false; apply.sensitive = test.sensitive = true; lock_inputs (false); }
        }
        private async void check () {
            if (loading || saving || testing != null) return;
            var token = lifetime;
            var cancel = new Cancellable (); testing = cancel;
            ulong closing = token.connect (() => { cancel.cancel (); });
            test.label = _("Cancel Test"); apply.sensitive = false;
            status.label = _("Testing a connection to YouTube…");
            try {
                yield NetworkProxy.get_default ().test_connection (selected_mode (), endpoint.text, username.text, password.text, authentication.active, cancel);
                if (current (token) && !cancel.is_cancelled ()) status.label = _("Connection successful");
            } catch (Error e) { if (current (token)) status.label = cancel.is_cancelled () ? _("Connection test canceled") : failure (e); }
            finally {
                if (closing != 0) token.disconnect (closing);
                testing = null; test.label = _("Test Connection"); apply.sensitive = true;
            }
        }
        private void cancel_pending () {
            lifetime.cancel ();
            if (testing != null) testing.cancel ();
            username.text = password.text = "";
        }
        protected override void map () {
            if (lifetime.is_cancelled ()) {
                lifetime = new Cancellable (); loading = true; sensitive = false;
                load.begin ();
            }
            base.map ();
        }
        protected override void unmap () {
            cancel_pending ();
            base.unmap ();
        }
        protected override void unroot () {
            cancel_pending ();
            base.unroot ();
        }
    }
}
