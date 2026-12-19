using Anthology;

[CCode (cname = "anthology_test_proxy_fixture_options", cheader_filename = "proxy-inspect.h")]
private extern bool fixture_options (string ca_file, string driver);
[CCode (cname = "anthology_test_proxy_protocol_option", cheader_filename = "proxy-inspect.h")]
private extern string? protocol_option (string name);

int main (string[] args) {
    if (args.length < 5) return 2;
    if (args.length < 6 || args[5] != "--uncaptured") NetworkProxy.capture_environment ();
    var player = new NativePlayer ("null");
    if (player == null) return 1;
    int configured = player.configure_proxy (args[2]);
    bool preserved = protocol_option ("request_size") == "1048576" && protocol_option ("multiple_requests") == "1" &&
        protocol_option ("short_seek_size") == "1048576";
    bool loaded = false, restarted = false, failed = false, ended = false;
    bool supported = fixture_options (args[3], args[4]);
    if (configured >= 0 && supported) {
        if (player.load (args[1], null, {"X-Anthology-Fixture: active"}) < 0) failed = true;
        int64 deadline = get_monotonic_time () + 6000000;
        while (!ended && !failed && get_monotonic_time () < deadline) {
            int state = player.poll ();
            loaded = loaded || (state & 1) != 0; restarted = restarted || (state & 8) != 0;
            failed = failed || (state & 2) != 0; ended = ended || (state & 4) != 0;
            if (!ended && !failed) Thread.usleep (1000);
        }
    }
    player.shutdown ();
    var result = new Json.Object (); result.set_int_member ("configured", configured); result.set_boolean_member ("preserved", preserved);
    result.set_boolean_member ("supported", supported);
    result.set_boolean_member ("loaded", loaded); result.set_boolean_member ("restarted", restarted);
    result.set_boolean_member ("failed", failed); result.set_boolean_member ("ended", ended);
    var node = new Json.Node (Json.NodeType.OBJECT); node.set_object (result); stdout.printf ("%s\n", Json.to_string (node, false));
    return 0;
}
