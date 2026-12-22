// Two public samples with the same hash prefix. Pin the wire targets independently of the service so
// a change from prefix to full-ID requests fails before sending anything.
using Anthology;

private const string SAMPLE = "dQw4w9WgXcQ";
private const string SEGMENTS = "https://sponsor.ajay.app/api/skipSegments/5f6b?category=sponsor&category=intro&actionType=skip&category=poi_highlight&actionType=poi";
private const string BRANDING = "https://sponsor.ajay.app/api/branding/5f6b";
private const string VOTES = "https://returnyoutubedislikeapi.com/votes?videoId=" + SAMPLE;

private class LiveCommunity : CommunityService {
    public bool valid_branding;
    private string[] sent = {};

    public LiveCommunity (Storage.Library library) { base (library); }

    public override async Json.Node get_json (string url, Cancellable cancel) throws Error {
        if (!(url in new string[] {SEGMENTS, BRANDING, VOTES}) || url in sent)
            throw new IOError.INVALID_ARGUMENT ("Unexpected community request");
        sent += url;
        Json.Node root;
        try {
            root = yield base.get_json (url, cancel);
        } catch (Error e) {
            stderr.printf ("Request failed (%s, %d).\n", e.domain.to_string (), e.code);
            throw e;
        }
        if (url == BRANDING && root.get_node_type () == Json.NodeType.OBJECT) {
            var video = root.get_object ().get_member (SAMPLE);
            if (video != null && video.get_node_type () == Json.NodeType.OBJECT) {
                var titles = video.get_object ().get_member ("titles");
                var thumbnails = video.get_object ().get_member ("thumbnails");
                valid_branding = titles != null && titles.get_node_type () == Json.NodeType.ARRAY &&
                    thumbnails != null && thumbnails.get_node_type () == Json.NodeType.ARRAY;
            }
        }
        return root;
    }
}

private async bool exercise () throws Error {
    string directory = DirUtils.make_tmp ("anthology-community-live-XXXXXX");
    string path = Path.build_filename (directory, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var service = new LiveCommunity (library);
    var cancel = new Cancellable ();
    bool segments = false, branding = false, votes = false;
    try {
        yield service.configure (true, true, {"sponsor", "intro"}, true, true, true);
        try {
            segments = (yield service.sponsors ("ifI_fwg55k8", cancel)).length > 0;
        } catch (Error ignored) {}
        stdout.printf ("SponsorBlock matching segments: %s\n", segments.to_string ());
        var replacement = yield service.branding (SAMPLE, cancel);
        branding = service.valid_branding && service.cached_branding (SAMPLE) == replacement;
        stdout.printf ("DeArrow matching arrays: %s (title %s, thumbnail %s)\n", branding.to_string (),
            (replacement.title != null).to_string (), (replacement.timestamp >= 0).to_string ());
        try {
            var counts = yield service.vote_counts (SAMPLE, cancel);
            votes = counts.likes >= 0 && counts.dislikes >= 0;
        } catch (Error ignored) {}
        stdout.printf ("Return YouTube Dislike matching counts: %s\n", votes.to_string ());
    } finally {
        yield service.close ();
        try { yield library.close (); } catch (Error e) { PlaybackCoordinator.diagnostic (e); }
        foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
        DirUtils.remove (directory);
    }
    return segments && branding && votes;
}

int main (string[] args) {
    if (args.length != 2 || args[1] != "--live") {
        stderr.printf ("Pass --live to contact public community services.\n");
        return 2;
    }
    NetworkProxy.capture_environment ();
    var loop = new MainLoop ();
    int status = 1;
    exercise.begin ((obj, res) => {
        try { if (exercise.end (res)) status = 0; }
        catch (Error e) { stderr.printf ("Community probe failed (%s, %d).\n", e.domain.to_string (), e.code); }
        loop.quit ();
    });
    loop.run ();
    return status;
}
