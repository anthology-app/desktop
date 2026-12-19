using Anthology;

private class CoverTransport : ArtworkTransport {
    public int calls;
    public Bytes cover;
    public CoverTransport (Bytes cover) { this.cover = cover; }
    public override async ArtworkResponse fetch (string uri, string? etag, string? modified, Cancellable cancel) throws Error {
        calls++;
        var result = new ArtworkResponse ();
        result.bytes = cover;
        return result;
    }
}

private async void encode (string path, string[] arguments) throws Error {
    string[] command = {"ffmpeg", "-nostdin", "-v", "error"};
    foreach (string value in arguments) command += value;
    command += path;
    var process = new Subprocess.newv (command, SubprocessFlags.NONE);
    yield process.wait_check_async ();
}

private void check_color (Gdk.Texture texture, int channel) {
    var downloader = new Gdk.TextureDownloader (texture);
    downloader.set_format (Gdk.MemoryFormat.R8G8B8A8);
    size_t stride;
    var pixels = downloader.download_bytes (out stride);
    unowned uint8[] bytes = pixels.get_data ();
    assert (bytes[channel] > 180);
    assert (bytes[(channel + 1) % 3] < 70 && bytes[(channel + 2) % 3] < 70);
}

private async void exercise (string root) throws Error {
    string cover_path = Path.build_filename (root, "cover.png");
    string plain_video = Path.build_filename (root, "plain.mp4");
    string covered_video = Path.build_filename (root, "covered.mp4");
    string plain_audio = Path.build_filename (root, "plain.m4a");
    string covered_audio = Path.build_filename (root, "covered.m4a");
    var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 32, 32);
    pixbuf.fill (0x00ff00ff);
    pixbuf.save (cover_path, "png");
    uint8[] png;
    pixbuf.save_to_buffer (out png, "png");

    yield encode (plain_video, {"-f", "lavfi", "-i", "color=c=blue:s=64x48:d=0.3", "-c:v", "mpeg4"});
    yield encode (covered_video, {"-i", plain_video, "-i", cover_path, "-map", "0:v", "-map", "1:v",
        "-c", "copy", "-disposition:v:1", "attached_pic"});
    yield encode (plain_audio, {"-f", "lavfi", "-i", "sine=duration=0.3", "-c:a", "aac"});
    yield encode (covered_audio, {"-i", plain_audio, "-i", cover_path, "-map", "0:a", "-map", "1:v",
        "-c", "copy", "-disposition:v", "attached_pic"});

    string[] paths = {plain_video, covered_video, covered_audio, plain_audio};
    string[] fingerprints = {};
    foreach (string path in paths) fingerprints += Storage.FileSafety.fingerprint (path);
    string library_path = Path.build_filename (root, "library.sqlite3");
    string cover_uri = "https://i.ytimg.com/vi/00000000003/hqdefault.jpg";
    var library = yield Storage.Library.open (library_path);
    DownloadArtwork[] artwork = new DownloadArtwork[paths.length];
    Storage.DownloadArtworkEntry[] retained = {};
    yield library.run ((r) => {
        for (int i = 0; i < paths.length; i++) {
            string variant = i < 2 ? "video" : "audio";
            int quality = variant == "video" ? 720 : 0;
            var item = new MediaItem ("%011d".printf (i), i < 2 ? "video" : "song", "Fixture");
            if (i == 3) item.artwork_uri = cover_uri;
            var media = LibraryService.save_item (r, item, i < 2 ? "video" : "music");
            var file = r.downloads.register_file (media.id, variant, quality, paths[i], 100, true);
            r.downloads.set_fingerprint (file.id, fingerprints[i]);
            var job = r.downloads.request (media.id, variant, quality, root, null, true);
            r.downloads.transition (job.id, "running");
            r.downloads.finish_job (job.id, file.id);
            r.downloads.attach_owners (job.id, file.id);
            artwork[i] = new DownloadArtwork (file.id, paths[i], fingerprints[i], variant);
        }
        retained = r.downloads.artwork_entries ();
        assert (retained.length == 4);
        var rows = r.downloads.page (4);
        assert (rows.length == 4);
        foreach (var row in rows) assert (row.artwork != null && row.artwork.id == row.job.file_id);
    });
    yield ArtworkCache.retain_download_artwork (retained);
    yield ArtworkCache.configure (1);
    ArtworkCache.network_enabled = false;
    check_color (yield ArtworkCache.load_download (artwork[0]), 2);
    check_color (yield ArtworkCache.load_download (artwork[1]), 1);
    check_color (yield ArtworkCache.load_download (artwork[2]), 1);
    assert ((yield ArtworkCache.usage ()).images == 3);
    for (int i = 0; i < paths.length; i++) assert (Storage.FileSafety.fingerprint (paths[i]) == fingerprints[i]);

    var transport = new CoverTransport (new Bytes (png));
    ArtworkCache.transport = transport;
    ArtworkCache.network_enabled = true;
    var song = new MediaItem ("00000000003", "song", "Fixture");
    song.artwork_uri = cover_uri;
    yield ArtworkCache.prefetch_download (artwork[3], song, new Cancellable ());
    assert (transport.calls == 1 && (yield ArtworkCache.usage ()).images == 4);
    yield ArtworkCache.load ("https://i.ytimg.com/vi/00000000004/hqdefault.jpg");
    yield ArtworkCache.load ("https://i.ytimg.com/vi/00000000005/hqdefault.jpg");
    assert ((yield ArtworkCache.usage ()).images == 5);

    // Cold loads still work after regular browsing images rotate out. Remove
    // these fixture inputs to prove the images are being read from disk.
    ArtworkCache.network_enabled = false;
    ArtworkCache.release_memory ();
    FileUtils.unlink (plain_video);
    FileUtils.unlink (covered_audio);
    check_color (yield ArtworkCache.load_download (artwork[0]), 2);
    check_color (yield ArtworkCache.load_download (artwork[2]), 1);
    check_color (yield ArtworkCache.load (cover_uri), 1);
    yield ArtworkCache.clear ();
    assert ((yield ArtworkCache.usage ()).images == 0);
    yield ArtworkCache.configure (0);
    check_color (yield ArtworkCache.load_download (artwork[1]), 1);
    assert ((yield ArtworkCache.usage ()).images == 0);

    yield library.close ();
    ArtworkCache.transport = null;
    foreach (string path in paths) FileUtils.unlink (path);
    FileUtils.unlink (cover_path);
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (library_path + suffix);
}

int main (string[] args) {
    if (Environment.find_program_in_path ("ffmpeg") == null) return 77;
    string root;
    try { root = DirUtils.make_tmp ("anthology-download-artwork-XXXXXX"); }
    catch (Error e) { return 1; }
    Environment.set_variable ("XDG_CACHE_HOME", root, true);
    var loop = new MainLoop ();
    int result = 0;
    exercise.begin (root, (source, task) => {
        try { exercise.end (task); }
        catch (Error e) { stderr.printf ("Download artwork fixture: %s\n", e.message); result = 1; }
        loop.quit ();
    });
    loop.run ();
    DirUtils.remove (ArtworkCache.directory ());
    DirUtils.remove (Path.build_filename (root, "anthology"));
    DirUtils.remove (root);
    return result;
}
