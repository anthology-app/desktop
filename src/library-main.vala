private async int run_library (string[] args) {
    if (args.length < 2 || args.length > 3 || !(args[1] in new string[] {
            "status", "pause-history", "resume-history", "clear-history", "clear-cache"})) {
        stderr.printf ("Usage: anthology-library status|pause-history|resume-history|clear-history|clear-cache [DATABASE]\n");
        return 2;
    }
    Anthology.Storage.Library? library = null;
    var cancel = new Cancellable ();
    uint interrupt = Unix.signal_add (Posix.Signal.INT, () => { cancel.cancel (); return Source.CONTINUE; });
    uint terminate = Unix.signal_add (Posix.Signal.TERM, () => { cancel.cancel (); return Source.CONTINUE; });
    int status = 0;
    try {
        library = yield Anthology.Storage.Library.open (args.length == 3 ? args[2] : null, cancel);
        yield library.run ((repositories) => {
            switch (args[1]) {
                case "pause-history": case "resume-history":
                    string paused = args[1] == "pause-history" ? "true" : "false";
                    repositories.state.set_setting ("playback_history_paused", paused);
                    repositories.state.set_setting ("search_history_paused", paused);
                    break;
                case "clear-history": repositories.activity.clear_history (); break;
                case "clear-cache": repositories.state.clear_cache (); break;
            }
        }, cancel);
    } catch (Error e) {
        // Storage errors contain fixed messages/codes, never paths or personal records.
        stderr.printf ("Library: %s\n", e.message);
        status = 1;
    } finally {
        if (library != null) {
            try { yield library.close (); }
            catch (Error e) { stderr.printf ("Library shutdown failed\n"); status = 1; }
        }
        Source.remove (interrupt);
        Source.remove (terminate);
    }
    if (status == 0) stdout.printf ("Library %s: ok\n", args[1]);
    return status;
}

int main (string[] args) {
    var loop = new MainLoop ();
    int status = 1;
    run_library.begin (args, (obj, result) => { status = run_library.end (result); loop.quit (); });
    loop.run ();
    return status;
}
