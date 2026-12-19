using Anthology;

private async void inspect (string path, bool video) throws Error {
    var child = new Subprocess.newv ({"ffprobe", "-v", "error", "-show_entries",
        "stream=codec_type:stream_disposition=attached_pic:stream_tags=title:format=duration:format_tags=title", "-of", "json", path},
        SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_SILENCE);
    string output;
    yield child.communicate_utf8_async (null, null, out output, null);
    if (!child.get_successful ()) throw new IOError.INVALID_DATA ("External media inspection failed");
    var parser = new Json.Parser (); parser.load_from_data (output);
    var root = parser.get_root ().get_object ();
    bool audio_track = false, video_track = false, title_tag = false;
    if (root.get_object_member ("format").has_member ("tags")) {
        foreach (string key in root.get_object_member ("format").get_object_member ("tags").get_members ())
            if (key.ascii_down () == "title") title_tag = true;
    }
    foreach (var node in root.get_array_member ("streams").get_elements ()) {
        var stream = node.get_object ();
        if (stream.has_member ("tags")) foreach (string key in stream.get_object_member ("tags").get_members ())
            if (key.ascii_down () == "title") title_tag = true;
        bool artwork = stream.has_member ("disposition") && stream.get_object_member ("disposition").get_int_member ("attached_pic") != 0;
        if (stream.get_string_member ("codec_type") == "audio") audio_track = true;
        if (stream.get_string_member ("codec_type") == "video" && !artwork) video_track = true;
    }
    var format = root.get_object_member ("format");
    double duration = double.parse (format.get_string_member ("duration"));
    if (!audio_track || video_track != video || duration < 15 || duration > 30 ||
        !title_tag)
        throw new IOError.INVALID_DATA ("Downloaded tracks, duration or metadata failed inspection");
    stdout.printf ("Full %s download: external tracks, duration and title metadata verified\n", video ? "video" : "audio");
}
private async void exercise () throws Error {
    string folder = DirUtils.make_tmp ("anthology-live-downloads-XXXXXX");
    string path = Path.build_filename (folder, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var manager = new DownloadManager (library);
    try {
        yield manager.start ();
        var item = new MediaItem ("jNQXAC9IVRw", "video", "Public download probe");
        yield manager.add (item, "video", "video", 360, folder);
        yield manager.add (item, "music", "audio", 0, folder);
        while (manager.working) { Timeout.add (50, () => { exercise.callback (); return Source.REMOVE; }); yield; }
        if (manager.rows.length != 2) throw new IOError.FAILED ("Download job count differs");
        Storage.StoredFile[] files = {};
        yield library.run ((r) => {
            foreach (var job in r.downloads.jobs ()) if (job.state != "completed")
                throw new IOError.FAILED ("Live service download did not complete");
            files = r.downloads.files ();
        });
        foreach (var file in files) yield inspect (file.path, file.variant == "video");
        yield manager.close ();
        yield library.close ();
        library = yield Storage.Library.open (path);
        yield library.run ((r) => {
            foreach (var job in r.downloads.jobs ()) assert (job.state == "completed");
            foreach (var file in r.downloads.files ()) assert (Storage.FileSafety.fingerprint (file.path) == file.fingerprint);
        });
        stdout.printf ("Full download restart: intact completed files restored\n");
    } finally {
        yield manager.close ();
        try {
            yield library.close ();
            var entries = Dir.open (folder); string? name;
            while ((name = entries.read_name ()) != null) FileUtils.unlink (Path.build_filename (folder, name));
            DirUtils.remove (folder);
        } catch (Error e) { stderr.printf ("Temporary download cleanup failed.\n"); }
    }
}
int main (string[] args) {
    if (args.length != 2 || args[1] != "--live") { stderr.printf ("Pass --live to contact public services.\n"); return 64; }
    var loop = new MainLoop (); int result = 0;
    exercise.begin ((obj, res) => {
        try { exercise.end (res); } catch (Error e) { stderr.printf ("Live download check failed (code %d).\n", e.code); result = 1; }
        loop.quit ();
    });
    loop.run (); return result;
}
