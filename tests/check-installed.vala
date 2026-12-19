// Explicit installed-layout probe using the application's actual provider path.
private async int check (string[] args) {
    if (args.length < 3 || args.length > 4) return 2;
    try {
        var provider = new Anthology.HelperProvider ();
        var options = new Json.Object ();
        if (args[2] == "video_search") options.set_string_member ("filter", "all");
        if (args[2] == "music_search") options.set_string_member ("filter", "songs");
        var result = yield provider.request_page (args[1], args[2], args.length == 4 ? args[3] : "", options);
        stdout.printf ("Installed provider request passed (%u items).\n",
            result.has_member ("items") ? result.get_array_member ("items").get_length () : 0);
        return 0;
    } catch (Error e) {
        // HelperClient errors are fixed internal messages, with no provider text.
        stderr.printf ("Installed provider request failed: %s\n", e.message);
        return 1;
    }
}

int main (string[] args) {
    var loop = new MainLoop ();
    int result = 1;
    check.begin (args, (obj, response) => { result = check.end (response); loop.quit (); });
    loop.run ();
    return result;
}
