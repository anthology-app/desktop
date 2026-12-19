private async int run_probe (string[] args) {
    if (args.length < 3 || args.length > 4 || !(args[1] in new string[] {"video", "music", "resolve"})) {
        stderr.printf ("Usage: anthology-probe video|music|resolve OPERATION [QUERY_OR_ID]\nRun from the source root; see README.md for setup.\n");
        return 2;
    }
    var cancel = new Cancellable ();
    uint interrupt = Unix.signal_add (Posix.Signal.INT, () => { cancel.cancel (); return Source.CONTINUE; });
    uint terminate = Unix.signal_add (Posix.Signal.TERM, () => { cancel.cancel (); return Source.CONTINUE; });
    string[] command;
    if (args[1] == "video") {
        command = {"deno", "run", "--cached-only", "--frozen", "--allow-net", "--allow-env", "--allow-read", "--no-prompt", "helpers/video/main.js"};
    } else {
        command = {"python3", "helpers/music/main.py", "--managed-extractor"};
    }
    try {
        var result = yield new Anthology.HelperClient ().call (command, args[2], args.length == 4 ? args[3] : "", 45000, cancel);
        // Only print a safe summary. Stream URLs and request values stay in memory.
        stdout.printf ("%s %s: ok", args[1], args[2]);
        if (result.has_member ("items")) stdout.printf (" (%u items)", result.get_array_member ("items").get_length ());
        if (result.has_member ("streams")) stdout.printf (" (%u streams)", result.get_array_member ("streams").get_length ());
        if (result.has_member ("versions")) {
            var node = new Json.Node (Json.NodeType.OBJECT);
            node.set_object (result.get_object_member ("versions"));
            stdout.printf (" %s", Json.to_string (node, false));
        }
        stdout.printf ("\n");
        return 0;
    } catch (Error e) {
        stderr.printf ("%s %s: %s\n", args[1], args[2], e.message);
        return 1;
    } finally {
        Source.remove (interrupt);
        Source.remove (terminate);
    }
}

int main (string[] args) {
    var loop = new MainLoop ();
    int status = 1;
    run_probe.begin (args, (obj, res) => { status = run_probe.end (res); loop.quit (); });
    loop.run ();
    return status;
}
