private async void suite (string[] args) {
    try {
        string directory = DirUtils.make_tmp ("anthology-download-test-XXXXXX");
        string unrelated = Path.build_filename (directory, "unrelated");
        FileUtils.set_contents (unrelated, "keep");
        foreach (string mode in new string[] {"success", "failure", "cancel", "escape"}) {
            var cancel = new Cancellable ();
            uint timer = 0;
            if (mode == "cancel") timer = Timeout.add (150, () => { timer = 0; cancel.cancel (); return Source.REMOVE; });
            var job = new Anthology.DownloadJob ({args[1], args[2], mode});
            try {
                yield job.run ("download_video", "aaaaaaaaaaa", directory, 5, cancel);
                assert (mode == "success");
            } catch (Error e) {
                assert (mode != "success");
                if (mode == "cancel") assert (e is IOError.CANCELLED);
                if (mode == "escape") assert (e is Anthology.HelperError.PROTOCOL);
            }
            if (timer != 0) Source.remove (timer);
            var entries = Dir.open (directory);
            string? name;
            int count = 0;
            while ((name = entries.read_name ()) != null) {
                assert (!name.has_prefix (".anthology-"));
                count++;
                if (name != "unrelated") {
                    assert (mode == "success");
                    FileUtils.unlink (Path.build_filename (directory, name));
                }
            }
            assert (count == (mode == "success" ? 2 : 1));
            stdout.printf ("ok: staging %s\n", mode);
        }
        string text;
        FileUtils.get_contents (unrelated, out text);
        assert (text == "keep");
        FileUtils.unlink (unrelated);
        DirUtils.remove (directory);
    } catch (Error e) { assert_not_reached (); }
}

int main (string[] args) {
    Test.init (ref args);
    var loop = new MainLoop ();
    suite.begin (args, (obj, res) => { suite.end (res); loop.quit (); });
    loop.run ();
    return 0;
}
