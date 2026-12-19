// Only used by the opt-in desktop check, against its temporary library.
private async void seed (string directory) throws Error {
    var library = yield Anthology.Storage.Library.open (Path.build_filename (directory, "anthology", "library.sqlite3"));
    yield library.run ((r) => {
        var media = r.catalog.save_media ("dQw4w9WgXcQ", "video", "Public desktop playback sample");
        var first = r.state.new_queue_entry (media.id);
        var second = r.state.new_queue_entry (media.id);
        var queue = new Anthology.Storage.QueueSnapshot ();
        queue.entries = {first, second}; queue.current_entry = first.id;
        r.state.save_queue ("video", queue);
        r.state.set_setting ("close_to_tray", "true");
        r.downloads.request (media.id, "audio", 0, directory);
        r.downloads.request (media.id, "video", 720, directory);
    });
    yield library.close ();
}
int main (string[] args) {
    if (args.length != 3 || args[1] != "--live") return 2;
    var loop = new MainLoop ();
    int status = 1;
    seed.begin (args[2], (obj, result) => {
        try { seed.end (result); status = 0; } catch (Error e) { stderr.printf ("Desktop fixture setup failed.\n"); }
        loop.quit ();
    });
    loop.run (); return status;
}
