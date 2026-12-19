using Anthology;

private class MemoryProxySecrets : ProxySecrets {
    public HashTable<string, string> values = new HashTable<string, string> (str_hash, str_equal);
    public int loads;
    public int saves;
    public bool unavailable;
    public override async string? load (string endpoint, Cancellable? cancel = null) throws Error {
        loads++; if (cancel != null) cancel.set_error_if_cancelled ();
        if (unavailable) throw new IOError.PERMISSION_DENIED ("Fixture keyring unavailable");
        return values[endpoint];
    }
    public override async void save (string endpoint, string? secret, Cancellable? cancel = null) throws Error {
        saves++; if (cancel != null) cancel.set_error_if_cancelled ();
        if (unavailable) throw new IOError.PERMISSION_DENIED ("Fixture keyring unavailable");
        if (secret == null) values.remove (endpoint); else values[endpoint] = secret;
    }
}

private class FixtureProxyResolver : Object, ProxyResolver {
    public string route = "direct://";
    public int calls;
    public bool is_supported () { return true; }
    public string[] lookup (string uri, Cancellable? cancellable = null) throws Error {
        calls++; if (cancellable != null) cancellable.set_error_if_cancelled ();
        return {route, "direct://"};
    }
    public async string[] lookup_async (string uri, Cancellable? cancellable = null) throws Error { return lookup (uri, cancellable); }
}

private class HttpProxyFixture : Object {
    public Soup.Server server = new Soup.Server (null);
    public string endpoint;
    public int requests;
    public string body;
    public string? authorization;
    public HttpProxyFixture (string body) throws Error {
        this.body = body;
        server.add_handler (null, (server, message, path, query) => {
            requests++;
            if (authorization != null && message.get_request_headers ().get_one ("Proxy-Authorization") != authorization) {
                message.set_status (407, null);
                message.get_response_headers ().replace ("Proxy-Authenticate", "Basic realm=\"fixture\"");
                return;
            }
            message.set_status (200, null);
            message.set_response ("text/plain", Soup.MemoryUse.COPY, body.data);
        });
        server.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
        endpoint = server.get_uris ().data.to_string ();
    }
}

private async string request (Soup.Session session, string uri) throws Error {
    NetworkProxy.configure_session (session);
    var message = new Soup.Message ("GET", uri);
    message.add_flags (Soup.MessageFlags.NO_REDIRECT);
    var bytes = yield session.send_and_read_async (message, Priority.DEFAULT, null);
    assert (message.status_code == 200);
    var data = new ByteArray (); data.append (bytes.get_data ()); data.append ({0});
    return (string) data.data;
}

private async void routing_and_credentials () throws Error {
    string directory = DirUtils.make_tmp ("anthology-proxy-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var secrets = new MemoryProxySecrets ();
    var network = NetworkProxy.get_default (); network.secrets = secrets;
    assert ((yield network.proxy_for ("https://www.youtube.com/")) == ""); // Captured NO_PROXY remains effective in System mode.
    var first = new HttpProxyFixture ("first"); var second = new HttpProxyFixture ("second");
    var session = new Soup.Session.with_options ("timeout", 3, null);
    // This port is deliberately unserved. Only the proxy can return its body.
    var listener = new SocketListener (); uint16 port = listener.add_any_inet_port (null); listener.close ();
    string target = "http://127.0.0.1:%u/fixture".printf (port);
    yield network.configure (library, "custom", first.endpoint);
    assert (secrets.loads == 0 && secrets.saves == 0);
    assert ((yield request (session, target)) == "first" && first.requests == 1);
    yield network.configure (library, "custom", second.endpoint);
    assert ((yield request (session, target)) == "second" && second.requests == 1 && first.requests == 1);
    yield network.configure (library, "direct", second.endpoint);
    try { yield request (session, target); assert_not_reached (); } catch (Error expected) {}
    assert (second.requests == 1 && first.requests == 1);
    assert ((yield request (session, first.endpoint + "direct")) == "first"); // Direct ignores a hostile inherited proxy too.

    foreach (string invalid in new string[] {"https://proxy.invalid:443", "socks5://proxy.invalid:1080", "http://user:secret@proxy.invalid:80",
            "http://proxy.invalid:0", "http://proxy.invalid/path", "http://proxy.invalid?private=value"}) {
        try { NetworkProxy.validate_endpoint (invalid); assert_not_reached (); } catch (Error expected) {}
    }
    yield network.configure (library, "custom", first.endpoint, "fixture-user", "fixture-secret", true);
    first.authorization = "Basic " + Base64.encode ("fixture-user:fixture-secret".data);
    assert ((yield request (session, target)) == "first"); // Proxy credentials also handle a real HTTP 407 challenge.
    string route = yield network.proxy_for ("https://www.youtube.com/");
    assert (route.contains ("fixture-user") && route.contains ("fixture-secret"));
    assert (!network.snapshot ().endpoint.contains ("fixture-user") && !network.snapshot ().endpoint.contains ("fixture-secret"));
    yield library.run ((r) => {
        var rows = r.database.prepare ("SELECT value FROM settings WHERE id GLOB 'proxy_*'");
        while (r.database.next (rows)) {
            string value = rows.column_text (0); assert (!value.contains ("fixture-user") && !value.contains ("fixture-secret"));
        }
        string backup = r.backup.export_data (true);
        assert (!backup.contains ("proxy_mode") && !backup.contains ("proxy_endpoint") && !backup.contains ("fixture-secret"));
    });
    var restored = new NetworkProxy (secrets, new FixtureProxyResolver ());
    yield restored.load (library);
    assert ((yield restored.proxy_for (target)).contains ("fixture-secret"));
    secrets.unavailable = true;
    yield restored.load (library);
    try { yield restored.proxy_for (target); assert_not_reached (); } catch (IOError.PERMISSION_DENIED expected) {}
    // Direct/System remain an escape hatch while hidden custom input and the
    // keyring are invalid. Inactive credential fields must not be consulted.
    int keyring_reads = secrets.loads;
    yield network.configure (library, "direct", "socks5://invalid-hidden-input:0", "", "", false);
    assert ((yield network.proxy_for (target)) == "" && secrets.loads == keyring_reads);
    assert (network.snapshot ().endpoint == NetworkProxy.validate_endpoint (first.endpoint));
    secrets.unavailable = false;
    try { yield network.configure (library, "custom", second.endpoint, "", "", true); assert_not_reached (); }
    catch (IOError.PERMISSION_DENIED expected) {}
    assert (network.snapshot ().mode == "direct"); // Saved credentials belong to their own endpoint.
    var platform = new FixtureProxyResolver (); platform.route = "socks5://127.0.0.1:1080";
    var system = new NetworkProxy (secrets, platform);
    yield system.configure (library, "system", "");
    try { yield system.proxy_for (target); assert_not_reached (); } catch (IOError.NOT_SUPPORTED expected) {}
    assert (platform.calls == 1); // Unsupported system proxy never falls through to direct.
    platform.route = "http://127.0.0.1:3128";
    assert ((yield system.proxy_for (target)) == platform.route);
    var cancel = new Cancellable (); cancel.cancel ();
    try { yield system.proxy_for (target, cancel); assert_not_reached (); } catch (IOError.CANCELLED expected) {}
    yield network.configure (library, "direct", "");
    first.server.disconnect (); second.server.disconnect (); session.abort ();
    yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    assert (DirUtils.remove (directory) == 0);
}

int main (string[] args) {
    Environment.set_variable ("http_proxy", "http://127.0.0.1:9", true);
    Environment.set_variable ("https_proxy", "http://127.0.0.1:9", true);
    Environment.set_variable ("all_proxy", "http://127.0.0.1:9", true);
    Environment.set_variable ("no_proxy", "*", true);
    NetworkProxy.capture_environment ();
    foreach (string name in new string[] {"http_proxy", "https_proxy", "all_proxy", "no_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY"})
        assert (Environment.get_variable (name) == null);
    Test.init (ref args);
    Test.add_func ("/network/proxy/routing-reused-sessions-credentials-and-fail-closed", () => {
        var loop = new MainLoop ();
        routing_and_credentials.begin ((o, r) => {
            try { routing_and_credentials.end (r); } catch (Error e) { error ("Proxy fixture failed (%s, %d)", e.domain.to_string (), e.code); }
            loop.quit ();
        }); loop.run ();
    });
    return Test.run ();
}
