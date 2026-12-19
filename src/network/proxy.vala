namespace Anthology {
    public class ProxySecrets : Object {
        private static Secret.Schema schema () {
            return new Secret.Schema ("com.vysp3r.Anthology.Proxy", Secret.SchemaFlags.NONE,
                "endpoint", Secret.SchemaAttributeType.STRING, null);
        }
        public virtual async string? load (string endpoint, Cancellable? cancel = null) throws Error {
            return yield Secret.password_lookup (schema (), cancel, "endpoint", endpoint, null);
        }
        public virtual async void save (string endpoint, string? secret, Cancellable? cancel = null) throws Error {
            if (secret == null) { yield Secret.password_clear (schema (), cancel, "endpoint", endpoint, null); return; }
            if (!(yield Secret.password_store (schema (), Secret.COLLECTION_DEFAULT, _("Anthology proxy credentials"), secret,
                    cancel, "endpoint", endpoint, null))) throw new IOError.PERMISSION_DENIED ("Proxy credentials could not be saved");
        }
    }

    public class ProxyConfiguration : Object {
        public string mode { get; private set; }
        public string endpoint { get; private set; }
        public bool use_auth { get; private set; }
        public string username { get; private set; }
        public string password { get; private set; }
        public string? problem { get; private set; }
        public uint64 generation { get; internal set; }
        internal ProxyResolver system;

        internal ProxyConfiguration (string mode, string endpoint, bool use_auth, string username, string password,
                                     ProxyResolver system, string? problem = null) {
            this.mode = mode; this.endpoint = endpoint; this.use_auth = use_auth;
            this.username = username; this.password = password; this.system = system; this.problem = problem;
        }

        internal string custom_uri () throws Error {
            if (problem != null) throw new IOError.PERMISSION_DENIED ("Proxy credentials are unavailable");
            string address = NetworkProxy.validate_endpoint (endpoint);
            if (!use_auth) return address;
            if (username == "" || password == "") throw new IOError.PERMISSION_DENIED ("Proxy credentials are unavailable");
            return "http://" + Uri.escape_string (username, null, false) + ":" + Uri.escape_string (password, null, false) + "@" + address.substring (7);
        }

        public ProxyResolver resolver () { return new InternetProxyResolver (this); }
    }

    // An immutable resolver snapshot is safe on MusicCache's streaming worker.
    // Credentials are already in memory; this code never accesses the keyring.
    private class InternetProxyResolver : Object, ProxyResolver {
        private ProxyConfiguration configuration;
        public InternetProxyResolver (ProxyConfiguration configuration) { this.configuration = configuration; }
        public bool is_supported () { return true; }
        private string[] fixed_route () throws Error {
            if (configuration.mode == "direct") return {"direct://"};
            if (configuration.mode == "custom") return {configuration.custom_uri ()};
            if (configuration.mode != "system") throw new IOError.INVALID_ARGUMENT ("Invalid proxy mode");
            return {};
        }
        public string[] lookup (string uri, Cancellable? cancellable = null) throws Error {
            if (cancellable != null) cancellable.set_error_if_cancelled ();
            var fixed = fixed_route ();
            return fixed.length > 0 ? fixed : NetworkProxy.select_routes (configuration.system.lookup (uri, cancellable));
        }
        public async string[] lookup_async (string uri, Cancellable? cancellable = null) throws Error {
            if (cancellable != null) cancellable.set_error_if_cancelled ();
            var fixed = fixed_route ();
            return fixed.length > 0 ? fixed : NetworkProxy.select_routes (yield configuration.system.lookup_async (uri, cancellable));
        }
    }

    private class SystemInternetProxyResolver : Object, ProxyResolver {
        private ProxyResolver desktop;
        private ProxyResolver bypass;
        private string? http;
        private string? https;
        private string? all;
        private bool bypass_all;
        public SystemInternetProxyResolver (string? http, string? https, string? all, string? ignored) {
            this.http = http; this.https = https; this.all = all;
            desktop = ProxyResolver.get_default ();
            string[] hosts = {};
            if (ignored != null) foreach (string host in ignored.split (",")) {
                string value = host.strip ();
                if (value == "*") bypass_all = true;
                else if (value != "") hosts += value;
            }
            // This resolver only evaluates bypass patterns; its marker route is
            // never used to open a socket or returned to an internet caller.
            bypass = new SimpleProxyResolver ("http://bypass.invalid:1", hosts);
        }
        public bool is_supported () { return true; }
        private string? explicit_route (string uri) throws Error {
            string? scheme = Uri.parse (uri, UriFlags.NONE).get_scheme ();
            return scheme == "https" ? https ?? all : scheme == "http" ? http ?? all : all;
        }
        public string[] lookup (string uri, Cancellable? cancellable = null) throws Error {
            if (cancellable != null) cancellable.set_error_if_cancelled ();
            if (bypass_all) return {"direct://"};
            string? route = explicit_route (uri);
            if (route == null && NetworkProxy.system_automatic ()) throw new IOError.NOT_SUPPORTED ("Automatic proxy scripts are unsupported");
            var ignored = bypass.lookup (uri, cancellable);
            if (ignored.length > 0 && ignored[0] == "direct://") return {"direct://"};
            return route == null ? desktop.lookup (uri, cancellable) : new string[] {route};
        }
        public async string[] lookup_async (string uri, Cancellable? cancellable = null) throws Error {
            if (cancellable != null) cancellable.set_error_if_cancelled ();
            if (bypass_all) return {"direct://"};
            string? route = explicit_route (uri);
            if (route == null && NetworkProxy.system_automatic ()) throw new IOError.NOT_SUPPORTED ("Automatic proxy scripts are unsupported");
            var ignored = bypass.lookup (uri, cancellable);
            if (ignored.length > 0 && ignored[0] == "direct://") return {"direct://"};
            if (route != null) return {route};
            return yield desktop.lookup_async (uri, cancellable);
        }
    }

    public class NetworkProxy : Object {
        public signal void changed ();
        private static NetworkProxy? instance;
        private static Mutex singleton_mutex;
        private static ProxyResolver? captured_system;
        private static bool environment_captured;
        private Mutex mutex;
        private ProxyConfiguration configuration;
        private uint64 clock;
        public ProxySecrets secrets { get; set; }
        public ProxyResolver system_resolver { get; set; }

        public NetworkProxy (ProxySecrets? secrets = null, ProxyResolver? system = null) {
            this.secrets = secrets ?? new ProxySecrets ();
            system_resolver = system ?? captured_system ?? new SystemInternetProxyResolver (null, null, null, null);
            configuration = new ProxyConfiguration ("system", "", false, "", "", system_resolver);
        }
        public static NetworkProxy get_default () {
            singleton_mutex.lock ();
            if (instance == null) instance = new NetworkProxy ();
            var result = instance;
            singleton_mutex.unlock (); return result;
        }

        // Call once at the very start of main, before GTK, mpv or worker threads.
        // System keeps the captured policy; explicit modes cannot inherit a
        // process-wide bypass or an unexpected FFmpeg proxy environment value.
        public static void capture_environment () {
            if (environment_captured) return;
            string? http = environment_proxy ("http_proxy", "HTTP_PROXY");
            string? https = environment_proxy ("https_proxy", "HTTPS_PROXY");
            string? all = environment_proxy ("all_proxy", "ALL_PROXY");
            string? ignored = environment_proxy ("no_proxy", "NO_PROXY");
            foreach (string name in new string[] {"http_proxy", "https_proxy", "all_proxy", "no_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY"})
                Environment.unset_variable (name);
            captured_system = new SystemInternetProxyResolver (http, https, all, ignored);
            environment_captured = true;
        }
        internal static bool environment_ready () { return environment_captured; }
        private static string? environment_proxy (string lower, string upper) {
            string? value = Environment.get_variable (lower) ?? Environment.get_variable (upper);
            return value == "" ? null : value;
        }
        public ProxyConfiguration snapshot () {
            mutex.lock (); var result = configuration; mutex.unlock (); return result;
        }
        private void apply (ProxyConfiguration next) {
            mutex.lock (); next.generation = ++clock; configuration = next; mutex.unlock ();
            changed ();
        }

        public static string validate_endpoint (string input) throws Error {
            if (input.length > 1024 || !input.validate ()) throw new IOError.INVALID_ARGUMENT ("Invalid HTTP proxy address");
            Uri uri;
            try { uri = Uri.parse (input.strip (), UriFlags.NONE); }
            catch (Error ignored) { throw new IOError.INVALID_ARGUMENT ("Invalid HTTP proxy address"); }
            if (uri.get_scheme () != "http" || (uri.get_host () ?? "") == "" || uri.get_userinfo () != null ||
                uri.get_query () != null || uri.get_fragment () != null || !(uri.get_path () in new string[] {"", "/"}) ||
                uri.get_port () == 0 || uri.get_port () > 65535 || uri.get_port () < -1)
                throw new IOError.NOT_SUPPORTED ("Only HTTP proxy endpoints without embedded credentials are supported");
            string host = uri.get_host ().ascii_down ();
            return "http://" + (host.contains (":") ? "[" + host + "]" : host) + ":" + (uri.get_port () < 0 ? 80 : uri.get_port ()).to_string ();
        }

        internal static bool system_automatic () {
            var source = SettingsSchemaSource.get_default ();
            var schema = source == null ? null : source.lookup ("org.gnome.system.proxy", true);
            if (schema == null || !schema.has_key ("mode")) return false;
            return new Settings.full (schema, null, null).get_string ("mode") == "auto";
        }

        internal static string[] select_routes (string[] routes) throws Error {
            if (routes.length == 0) throw new IOError.NOT_FOUND ("System proxy route is unavailable");
            string route = routes[0];
            if (route == "direct://") return {route};
            try {
                var uri = Uri.parse (route, UriFlags.NONE);
                if (uri.get_scheme () == "http" && (uri.get_host () ?? "") != "" && uri.get_query () == null && uri.get_fragment () == null &&
                    uri.get_port () != 0 && uri.get_port () <= 65535 && uri.get_port () >= -1) return {route};
            } catch (Error ignored) {}
            throw new IOError.NOT_SUPPORTED ("The system proxy route is unsupported; choose a fixed HTTP proxy");
        }

        private static string encode_credentials (string username, string password) {
            var file = new KeyFile (); file.set_string ("proxy", "username", username); file.set_string ("proxy", "password", password);
            return file.to_data ();
        }
        private static void decode_credentials (string? secret, out string username, out string password) throws Error {
            if (secret == null) throw new IOError.PERMISSION_DENIED ("Proxy credentials are unavailable");
            var file = new KeyFile (); file.load_from_data (secret, secret.length, KeyFileFlags.NONE);
            username = file.get_string ("proxy", "username"); password = file.get_string ("proxy", "password");
            if (username == "" || password == "" || username.length > 1024 || password.length > 4096)
                throw new IOError.PERMISSION_DENIED ("Proxy credentials are unavailable");
        }

        public static async void restore (Storage.Library library, Cancellable? cancel = null) throws Error {
            yield get_default ().load (library, cancel);
        }
        public async void load (Storage.Library library, Cancellable? cancel = null) throws Error {
            string mode = "system", endpoint = "", username = "", password = ""; bool auth = false; string? problem = null;
            yield library.run ((r) => { mode = r.state.setting ("proxy_mode"); endpoint = r.state.setting ("proxy_endpoint"); auth = r.state.setting ("proxy_auth") == "true"; }, cancel);
            if (mode == "custom") {
                try {
                    endpoint = validate_endpoint (endpoint);
                    if (auth) decode_credentials (yield secrets.load (endpoint, cancel), out username, out password);
                } catch (Error e) {
                    if (e is IOError.CANCELLED) throw e;
                    problem = _("Proxy settings or credentials are unavailable. Check Preferences → Network.");
                }
            }
            apply (new ProxyConfiguration (mode, endpoint, auth, username, password, system_resolver, problem));
        }

        private async ProxyConfiguration draft (string mode, string input, string username, string password, bool auth, Cancellable? cancel) throws Error {
            if (!(mode in new string[] {"system", "direct", "custom"})) throw new IOError.INVALID_ARGUMENT ("Invalid proxy mode");
            var current = snapshot ();
            string endpoint = "";
            if (mode == "custom") endpoint = input.strip () == "" ? "" : validate_endpoint (input);
            else try { if (current.endpoint != "") endpoint = validate_endpoint (current.endpoint); } catch (Error ignored) {}
            bool active_auth = mode == "custom" ? auth : current.use_auth;
            string user = username, pass = password;
            if (mode != "custom" || !active_auth) user = pass = "";
            if (mode == "custom" && endpoint == "") throw new IOError.INVALID_ARGUMENT ("An HTTP proxy address is required");
            if (mode == "custom" && active_auth) {
                if (user == "" && pass == "") decode_credentials (yield secrets.load (endpoint, cancel), out user, out pass);
                if (user == "" || pass == "" || user.length > 1024 || pass.length > 4096)
                    throw new IOError.PERMISSION_DENIED ("Proxy username and password are required");
            }
            return new ProxyConfiguration (mode, endpoint, active_auth, user, pass, system_resolver);
        }

        public async void configure (Storage.Library library, string mode, string input, string username = "", string password = "", bool auth = false,
                                     Cancellable? cancel = null) throws Error {
            var next = yield draft (mode, input, username, password, auth, cancel);
            string? previous = null;
            var current = snapshot ();
            bool changed_secret = next.mode == "custom" && (next.use_auth ||
                (!next.use_auth && next.endpoint != "" && current.use_auth && current.endpoint == next.endpoint));
            if (changed_secret) {
                previous = yield secrets.load (next.endpoint, cancel);
                yield secrets.save (next.endpoint, next.use_auth ? encode_credentials (next.username, next.password) : null, cancel);
            }
            try {
                yield library.run ((r) => {
                    r.state.set_setting ("proxy_mode", next.mode); r.state.set_setting ("proxy_endpoint", next.endpoint);
                    r.state.set_setting ("proxy_auth", next.use_auth ? "true" : "false");
                }, cancel);
            } catch (Error e) {
                if (changed_secret) try { yield secrets.save (next.endpoint, previous, null); } catch (Error ignored) {}
                throw e;
            }
            apply (next);
        }

        public static void configure_session (Soup.Session session) {
            var configuration = get_default ().snapshot ();
            var previous = session.get_data<ProxyConfiguration> ("anthology-proxy");
            if (previous != null && previous.generation == configuration.generation) return;
            if (previous != null) session.abort ();
            session.set_proxy_resolver (configuration.resolver ());
            session.set_data<ProxyConfiguration> ("anthology-proxy", configuration);
        }

        public async string proxy_for (string destination, Cancellable? cancel = null) throws Error {
            var routes = yield snapshot ().resolver ().lookup_async (destination, cancel);
            return routes[0] == "direct://" ? "" : routes[0];
        }
        public static async Json.Object helper_options (Json.Object? options, string destination, Cancellable? cancel = null) throws Error {
            var result = new Json.Object ();
            if (options != null) foreach (string key in options.get_members ()) result.set_member (key, options.get_member (key).copy ());
            result.set_string_member ("proxy", yield get_default ().proxy_for (destination, cancel));
            return result;
        }

        public async void test_connection (string mode, string endpoint, string username, string password, bool auth, Cancellable? cancel = null) throws Error {
            var configuration = yield draft (mode, endpoint, username, password, auth, cancel);
            var session = new Soup.Session.with_options ("timeout", 10, "user-agent", "Anthology", null);
            session.set_proxy_resolver (configuration.resolver ());
            var message = new Soup.Message ("HEAD", "https://www.youtube.com/generate_204");
            message.add_flags (Soup.MessageFlags.NO_REDIRECT);
            var input = yield session.send_async (message, Priority.DEFAULT, cancel);
            try {
                if (message.status_code < 200 || message.status_code >= 400) throw new IOError.FAILED ("Connection test failed");
            } finally { try { yield input.close_async (Priority.DEFAULT, null); } catch (Error ignored) {} }
        }
    }
}
