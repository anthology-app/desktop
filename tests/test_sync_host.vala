using Anthology;

private string json (Json.Object object) {
    var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (object); return Json.to_string (node, false);
}

private async Json.Object request (Soup.Session client, string address, string path, Json.Object data,
                                   string pin, uint expected, string? token = null) throws Error {
    var message = new Soup.Message ("POST", address + path);
    message.accept_certificate.connect ((certificate, errors) => {
        try { return SyncCrypto.fingerprint (certificate.certificate_pem) == pin; } catch (Error ignored) { return false; }
    });
    message.set_request_body_from_bytes ("application/json", new Bytes (json (data).data));
    if (token != null) message.get_request_headers ().replace ("Authorization", "Bearer " + token);
    var bytes = yield client.send_and_read_async (message, Priority.DEFAULT, null);
    assert (message.get_status () == expected);
    var parser = new Json.Parser (); parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
    return parser.get_root ().get_object ();
}

private Json.Object pairing (string code, string actor) {
    string secret = code.substring (code.index_of ("&secret=") + 8);
    var data = new Json.Object (); data.set_int_member ("version", 1);
    data.set_string_member ("device_id", actor); data.set_string_member ("device_name", "Synthetic Android");
    data.set_string_member ("secret", secret); return data;
}

private async void exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-sync-host-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var host = new SyncHost (library);
    yield host.refresh (); assert (!host.enabled && !host.available);
    bool refused_disabled = false;
    try { host.start_test_host (SyncCrypto.new_identity ()); } catch (IOError.PERMISSION_DENIED e) { refused_disabled = true; }
    assert (refused_disabled);
    yield library.run ((r) => { r.sync.set_enabled (true, true, true); });
    yield library.run ((r) => {
        var head = r.host.head (); string epoch = head.get_string_member ("epoch");
        r.host.verify_checkpoint (head); assert (r.host.head ().get_string_member ("epoch") == epoch);
        head.set_int_member ("sequence", head.get_int_member ("sequence") + 100);
        r.host.verify_checkpoint (head); assert (r.host.head ().get_string_member ("epoch") != epoch);
    });
    yield host.refresh ();
    string pem = SyncCrypto.new_identity ();
    string checkpoint = Path.build_filename (directory, "sync-head.json");
    yield host.start_test_host_with_checkpoint (pem, checkpoint);
    var checkpoint_info = File.new_for_path (checkpoint).query_info ("unix::mode", FileQueryInfoFlags.NONE);
    assert ((checkpoint_info.get_attribute_uint32 ("unix::mode") & 0777) == 0600);
    assert (host.available && host.fingerprint.length == 64);
    foreach (string candidate in host.pairing_addresses ()) {
        var uri = Uri.parse (candidate, UriFlags.NONE);
        var ip = new InetAddress.from_string (uri.get_host ());
        assert (ip != null && SyncHost.local_address (ip) && !ip.get_is_loopback ());
        assert (ip.family != SocketFamily.IPV6 || !ip.get_is_link_local ());
        assert (uri.get_scheme () == "https" && uri.get_port () == host.port);
    }
    string address = "https://127.0.0.1:" + host.port.to_string ();
    foreach (string invalid in new string[] {"https://0.0.0.0:47831", "https://[::]:47831", "https://192.168.1.10:0", "https://:47831", "https://8.8.8.8:47831", "https://224.0.0.1:47831"}) {
        bool rejected = false;
        try { host.create_pairing (invalid); } catch (Error expected) { rejected = true; }
        assert (rejected && !host.pairing_active);
    }
    var client = new Soup.Session (); client.timeout = 5;
    var empty = new Json.Object (); empty.set_int_member ("version", 1); empty.set_array_member ("changes", new Json.Array ());
    yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 401);
    string actor = "0123456789abcdef0123456789abcdef";
    string previous = host.create_pairing (address);
    string code = host.create_pairing (address);
    yield request (client, address, "/sync/v1/pair", pairing (previous, actor), host.fingerprint, 403);
    var paired = yield request (client, address, "/sync/v1/pair", pairing (code, actor), host.fingerprint, 200);
    string token = paired.get_string_member ("token"); assert (token.length == 64);
    assert (!host.pairing_active);
    yield request (client, address, "/sync/v1/pair", pairing (code, actor), host.fingerprint, 403);
    string second_actor = "fedcba9876543210fedcba9876543210";
    var second_device = yield request (client, address, "/sync/v1/pair", pairing (host.create_pairing (address), second_actor), host.fingerprint, 200);
    string second_token = second_device.get_string_member ("token"); assert (second_token != token);
    yield host.refresh (); assert (host.devices.get_length () == 2);
    var exchange = yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, token);
    assert (exchange.get_int_member ("version") == 1 && exchange.get_string_member ("group_id") == paired.get_string_member ("group_id"));
    // Exercise actual HTTPS pagination and the final durable acknowledgement.
    yield library.run ((r) => {
        for (int i = 0; i < 150; i++) r.playlists.create ("Batch fixture", "video");
        var media = r.catalog.save_media ("aaaaaaaaaaa", "video", "Private activity fixture");
        r.activity.record_play (media.id, "video");
    });
    exchange = yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, token);
    assert (exchange.get_boolean_member ("more") && exchange.get_array_member ("changes").get_length () == 128);
    assert (exchange.get_int_member ("remaining") == 22);
    var progress = host.transfer_progress (actor);
    assert (progress != null && progress.confirmed == 0 && progress.sent == 128 && progress.remaining == 22);
    assert (!exchange.get_boolean_member ("complete"));
    yield library.run ((r) => {
        var devices = r.host.devices ();
        var device = devices.get_object_element (0);
        assert (device.get_string_member ("device_id") == actor);
        assert (device.get_int_member ("last_connected") > 0 && device.get_int_member ("last_completed_sync") == 0);
    });
    assert (host.transfer_progress (second_actor) == null);
    var retry = yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, token);
    assert (retry.get_array_member ("changes").equal (exchange.get_array_member ("changes")));
    progress = host.transfer_progress (actor);
    assert (progress.confirmed == 0 && progress.sent == 128 && progress.remaining == 22);
    int64 first_cursor = exchange.get_int_member ("cursor");
    empty.set_int_member ("cursor", first_cursor);
    exchange = yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, token);
    assert (!exchange.get_boolean_member ("more") && exchange.get_array_member ("changes").get_length () == 22);
    assert (!exchange.get_boolean_member ("complete"));
    assert (exchange.get_int_member ("remaining") == 0);
    progress = host.transfer_progress (actor);
    assert (progress.confirmed == 0 && progress.sent == 150 && progress.remaining == 0);
    retry = yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, token);
    assert (retry.get_array_member ("changes").equal (exchange.get_array_member ("changes")));
    progress = host.transfer_progress (actor);
    assert (progress.confirmed == 0 && progress.sent == 150 && progress.remaining == 0);
    empty.set_int_member ("cursor", exchange.get_int_member ("cursor"));
    empty.set_int_member ("ack", first_cursor - 1);
    retry = yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, token);
    assert (retry.get_array_member ("changes").get_length () == 0);
    progress = host.transfer_progress (actor);
    assert (progress.confirmed == 127 && progress.sent == 23 && progress.remaining == 0);
    empty.set_int_member ("ack", first_cursor);
    yield library.run ((r) => {
        var media = r.catalog.find_media ("aaaaaaaaaaa");
        r.activity.record_play (media.id, "video");
    });
    // Advance across a private journal entry while the last public page is unacknowledged.
    for (int i = 0; i < 2; i++) {
        exchange = yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, token);
        assert (exchange.get_array_member ("changes").get_length () == 0);
        assert (!exchange.get_boolean_member ("more") && !exchange.get_boolean_member ("complete"));
        if (i == 0) assert (exchange.get_int_member ("cursor") > empty.get_int_member ("cursor"));
        progress = host.transfer_progress (actor);
        assert (progress != null && progress.confirmed == 128 && progress.sent == 22 && progress.remaining == 0);
        empty.set_int_member ("cursor", exchange.get_int_member ("cursor"));
    }
    empty.set_int_member ("ack", exchange.get_int_member ("cursor"));
    exchange = yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, token);
    assert (exchange.get_array_member ("changes").get_length () == 0);
    assert (host.transfer_progress (actor) == null);
    assert (!exchange.get_boolean_member ("complete")); // An older client may still have uploads.
    empty.set_boolean_member ("upload_complete", true);
    exchange = yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, token);
    assert (exchange.get_boolean_member ("complete"));
    yield library.run ((r) => {
        var devices = r.host.devices ();
        var device = devices.get_object_element (0);
        assert (device.get_int_member ("last_completed_sync") == device.get_int_member ("last_connected"));
        assert (device.get_int_member ("last_completed_sync") > 0);
    });
    var incompatible = new Json.Object (); incompatible.set_int_member ("version", 999);
    yield request (client, address, "/sync/v1/exchange", incompatible, host.fingerprint, 409, token);
    yield request (client, address, "/sync/v1/disconnect", empty, host.fingerprint, 200, token);
    yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 401, token);
    yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, second_token);
    code = host.create_pairing (address, 1);
    Timeout.add (1200, () => { exercise.callback (); return Source.REMOVE; }); yield;
    yield request (client, address, "/sync/v1/pair", pairing (code, actor), host.fingerprint, 403);
    bool invalid_pin = false;
    try { yield request (client, address, "/sync/v1/pair", empty, string.nfill (64, '0'), 200); }
    catch (TlsError e) { invalid_pin = true; }
    assert (invalid_pin);
    // A revoked actor may explicitly pair again, with a fresh independent credential.
    code = host.create_pairing (address);
    var renewed = yield request (client, address, "/sync/v1/pair", pairing (code, actor), host.fingerprint, 200);
    assert (renewed.get_string_member ("token") != token);
    code = host.create_pairing (address);
    var rotated = yield request (client, address, "/sync/v1/pair", pairing (code, actor), host.fingerprint, 200);
    yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 401, renewed.get_string_member ("token"));
    yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, rotated.get_string_member ("token"));
    yield host.configure (false, true, true);
    assert (!host.available && !host.enabled && !host.pairing_active);
    bool stopped = false;
    try { yield request (client, address, "/sync/v1/exchange", empty, host.fingerprint, 200, token); }
    catch (Error e) { stopped = true; }
    assert (stopped);
    uint original_port = host.port;
    client.abort (); yield host.close ();
    yield library.run ((r) => { r.sync.set_enabled (true, true, true); });
    // An occupied preferred port must fall back automatically and persist the
    // selected endpoint so the next app start reuses it for existing pairings.
    var occupied = new SocketListener (); occupied.add_inet_port ((uint16) original_port, null);
    var fallback = new SyncHost (library); yield fallback.refresh ();
    yield fallback.start_test_host_with_checkpoint (pem, checkpoint);
    assert (fallback.available && fallback.port != original_port && fallback.port > 0);
    uint fallback_port = fallback.port;
    var check_client = new Soup.Session ();
    var unauthenticated = new Json.Object (); unauthenticated.set_int_member ("version", 1);
    yield request (check_client, "https://127.0.0.1:" + fallback.port.to_string (), "/sync/v1/exchange", unauthenticated, fallback.fingerprint, 401);
    check_client.abort (); yield fallback.close (); occupied.close ();
    var restarted = new SyncHost (library); yield restarted.refresh ();
    yield restarted.start_test_host_with_checkpoint (pem, checkpoint);
    assert (restarted.port == fallback_port && restarted.available);
    yield restarted.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    FileUtils.unlink (checkpoint);
    DirUtils.remove (directory);
}

int main (string[] args) {
    Test.init (ref args);
    var loop = new MainLoop (); int result = 0;
    exercise.begin ((source, response) => {
        try { exercise.end (response); }
        catch (Error e) { stderr.printf ("Synthetic sync host check failed: %s\n", e.message); result = 1; }
        loop.quit ();
    });
    loop.run (); return result;
}
