private async int download_probe (string[] args) {
    if (args.length < 4 || args.length > 5) {
        stderr.printf ("Usage: anthology-download-probe download_video|download_music PUBLIC_ID EXISTING_FOLDER [SECONDS=10]\n");
        return 2;
    }
    var cancel = new Cancellable ();
    uint interrupt = Unix.signal_add (Posix.Signal.INT, () => { cancel.cancel (); return Source.CONTINUE; });
    uint terminate = Unix.signal_add (Posix.Signal.TERM, () => { cancel.cancel (); return Source.CONTINUE; });
    var job = new Anthology.DownloadJob ();
    job.progress.connect ((event) => {
        stdout.printf ("%s: %" + int64.FORMAT + " bytes (total %" + int64.FORMAT + ")\n",
            event.get_string_member ("stage"), event.get_int_member ("downloaded_bytes"), event.get_int_member ("total_bytes"));
        stdout.flush ();
    });
    try {
        int seconds = 10;
        if (args.length == 5 && !int.try_parse (args[4], out seconds))
            throw new Anthology.HelperError.INVALID_REQUEST ("Invalid clip duration");
        yield job.run (args[1], args[2], args[3], seconds, cancel);
        stdout.printf ("Download complete; ordinary media file saved in the chosen folder.\n");
        return 0;
    } catch (Error e) {
        // Filesystem errors can contain local paths; keep experiment output bounded and private.
        if (e is Anthology.HelperError || e is IOError.CANCELLED)
            stderr.printf ("Download: %s.\n", e.message);
        else stderr.printf ("Cannot save the download or clean its staging folder. Check folder permissions and free space.\n");
        return 1;
    } finally {
        Source.remove (interrupt);
        Source.remove (terminate);
    }
}

int main (string[] args) {
    var loop = new MainLoop ();
    int status = 1;
    download_probe.begin (args, (obj, res) => { status = download_probe.end (res); loop.quit (); });
    loop.run ();
    return status;
}
