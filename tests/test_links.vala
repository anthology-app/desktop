using Anthology;

private void check (string url, string mode, string kind, string id, double? start = null, bool resolve = false) {
    try {
        var link = LinkTarget.parse (url);
        assert (link.mode == mode && link.kind == kind && link.id == id);
        assert (link.start_seconds == start && link.needs_resolution == resolve);
    } catch (Error e) { error ("Valid link was rejected: %s", e.message); }
}

private void reject (string url, int expected = -1) {
    try { LinkTarget.parse (url); assert_not_reached (); }
    catch (LinkError e) {
        assert (expected < 0 || e.code == expected);
        assert ((url == "" || !e.message.contains (url)) && !e.message.contains ("PRIVATE"));
    }
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/links/media", () => {
        check ("https://www.youtube.com/watch?v=aaaaaaaaaaa&si=PRIVATE_TRACKING", "video", "video", "aaaaaaaaaaa");
        check ("https://www.youtube.com/watch?v=aaaaaaaaaaa&label=Rock%20%26%20Roll", "video", "video", "aaaaaaaaaaa");
        check ("https://www.youtube.com/watch?v=aaaaaaaaaaa&label=Part%26t%3D90", "video", "video", "aaaaaaaaaaa");
        check ("https://www.youtube.com/watch?v=aaaaaaaaaaa&label=100%25&t=12%73", "video", "video", "aaaaaaaaaaa", 12);
        check (" https://youtu.be/aaaaaaaaaaa?t=90&si=PRIVATE_TRACKING ", "video", "video", "aaaaaaaaaaa", 90);
        check ("https://music.youtube.com/watch?v=bbbbbbbbbbb&t=1h2m3s", "music", "song", "bbbbbbbbbbb", 3723);
        check ("http://m.youtube.com/watch?v=aaaaaaaaaaa&start=0", "video", "video", "aaaaaaaaaaa", 0);
        check ("youtube.com/watch?v=aaaaaaaaaaa#t=2m", "video", "video", "aaaaaaaaaaa", 120);
        check ("youtube.com/watch?v=aaaaaaaaaaa&ref=https://example.invalid&t=12", "video", "video", "aaaaaaaaaaa", 12);
        check ("YOUTU.BE/aaaaaaaaaaa?ref=https://example.invalid#t=2m", "video", "video", "aaaaaaaaaaa", 120);
        check ("//YOUTU.BE/aaaaaaaaaaa?t=12", "video", "video", "aaaaaaaaaaa", 12);
        check ("//music.youtube.com/watch?v=bbbbbbbbbbb", "music", "song", "bbbbbbbbbbb");
        check ("https://www.youtube.com/watch?v=aaaaaaaaaaa&list=PLfixture", "video", "video", "aaaaaaaaaaa");
        check ("https://www.youtu.be/aaaaaaaaaaa", "video", "video", "aaaaaaaaaaa");
        check ("YOUTUBE.COM/watch?v=aaaaaaaaaaa", "video", "video", "aaaaaaaaaaa");
    });
    Test.add_func ("/links/collections", () => {
        check ("https://www.youtube.com/playlist?list=PLfixture&si=PRIVATE", "video", "playlist", "PLfixture");
        check ("https://music.youtube.com/playlist?list=VLPLfixture", "music", "playlist", "PLfixture");
        check ("music.youtube.com/playlist?list=VLPLfixture&ref=https://example.invalid", "music", "playlist", "PLfixture");
        check ("https://www.youtube.com/channel/UCfixture/videos", "video", "channel", "UCfixture");
        check ("https://music.youtube.com/channel/UCfixture", "music", "artist", "UCfixture");
        check ("https://music.youtube.com/browse/MPREfixture", "music", "album", "MPREfixture");
        check ("https://music.youtube.com/browse/UCfixture", "music", "artist", "UCfixture");
        check ("https://www.youtube.com/@fixture/videos", "video", "channel", "@fixture", null, true);
        check ("https://youtube.com/c/fixture", "video", "channel", "c/fixture", null, true);
        check ("https://youtube.com/user/fixture", "video", "channel", "user/fixture", null, true);
        check ("https://youtube.com/@caf%C3%A9", "video", "channel", "@café", null, true);
    });
    Test.add_func ("/links/rejections", () => {
        foreach (string url in new string[] {"", "not a URL", "file:///PRIVATE", "mailto:PRIVATE@example.invalid", "data:text/plain,PRIVATE", "https://example.invalid/PRIVATE",
            "//example.invalid/PRIVATE", "//youtube.com@example.invalid/PRIVATE",
            "https://youtube.com.evil.invalid/watch?v=aaaaaaaaaaa", "https://youtube.com@evil.invalid/PRIVATE",
            "https://user:PRIVATE@youtube.com/watch?v=aaaaaaaaaaa", "https://youtube.com:444/watch?v=aaaaaaaaaaa",
            "https://youtube.com/watch?v=too-short", "https://youtu.be/aaaaaaaaaaa/PRIVATE", "https://youtube.com/watch?list=PLfixture",
            "https://youtube.com/playlist?list=PRIVATE%2Fbad", "https://youtube.com/browse/PRIVATE", "https://youtube.com/feed/subscriptions",
            "https://music.youtube.com/browse/PRIVATE", "https://youtube.com/watch?v=aaaaaaaaaaa&t=-1",
            "https://youtube.com/watch?v=aaaaaaaaaaa&t=1m2h", "https://youtube.com/watch?v=aaaaaaaaaaa&t=1h20",
            "https://youtube.com/watch?v=aaaaaaaaaaa&t=999999999999999999999999", "https://youtube.com/@bad!name",
            "https://youtube.com/@fixture/PRIVATE", "https://youtube.com/channel/UCfixture/PRIVATE",
            "https://youtube.com/watch?v=aaaaaaaaaaa\nPRIVATE"}) reject (url);
        reject ("https://youtube.com/shorts/aaaaaaaaaaa", LinkError.SHORTS);
        reject ("https://music.youtube.com/shorts/aaaaaaaaaaa", LinkError.SHORTS);
        reject ("https://youtube.com/shorts", LinkError.SHORTS);
        reject ("https://youtube.com/@fixture/shorts", LinkError.SHORTS);
    });
    Test.add_func ("/links/search-detection", () => {
        foreach (string value in new string[] {"https://youtu.be/aaaaaaaaaaa", "http://example.invalid/PRIVATE", "file:///PRIVATE",
            "mailto:PRIVATE@example.invalid", "data:text/plain,PRIVATE", "javascript:PRIVATE", "//example.invalid/PRIVATE",
            "youtube.com/watch?v=aaaaaaaaaaa", "www.youtube.com/@fixture", "music.youtube.com/watch?v=aaaaaaaaaaa"})
            assert (LinkTarget.looks_like_link (value));
        foreach (string value in new string[] {"Beethoven piano", "a video about youtube.com", "youtube tutorials", "fixture"})
            assert (!LinkTarget.looks_like_link (value));
    });
    Test.add_func ("/links/canonical-sharing", () => {
        try {
            string id = "Ab3_-9xyZ01";
            string canonical = "https://www.youtube.com/watch?v=" + id;
            assert (LinkTarget.share_url (id) == canonical);
            assert (LinkTarget.share_url (id, null, "music") == "https://music.youtube.com/watch?v=" + id);
            check (LinkTarget.share_url (id, null, "music"), "music", "song", id);
            assert (LinkTarget.share_url (id, 83.99) == canonical + "&t=83s");
            assert (LinkTarget.share_url (id, 0) == canonical + "&t=0s");
            assert (LinkTarget.share_url (id, -10) == canonical + "&t=0s");
            assert (LinkTarget.share_url (id, 99999999) == canonical + "&t=604800s");
            check (LinkTarget.share_url (id, 83.99), "video", "video", id, 83);
            check (LinkTarget.share_url (id, double.MAX), "video", "video", id, 604800);
        } catch (LinkError e) { error ("Canonical sharing failed: %s", e.message); }
        foreach (string id in new string[] {"", "short", "aaaaaaaaaaa?si=PRIVATE", "https://youtu.be/aaaaaaaaaaa", "aaaaaaaaaaé", "aaaaaaaaaaa\nPRIVATE", "aaaaaaaaaaa/PRIVATE"}) {
            try { LinkTarget.share_url (id); assert_not_reached (); }
            catch (LinkError expected) { assert (!expected.message.contains ("PRIVATE")); }
        }
        foreach (double seconds in new double[] {double.NAN, double.INFINITY, -double.INFINITY}) {
            try { LinkTarget.share_url ("aaaaaaaaaaa", seconds); assert_not_reached (); }
            catch (LinkError expected) {}
        }
        foreach (string mode in new string[] {"", "live", "https://PRIVATE.invalid"}) {
            try { LinkTarget.share_url ("aaaaaaaaaaa", null, mode); assert_not_reached (); }
            catch (LinkError expected) { assert (!expected.message.contains ("PRIVATE")); }
        }
    });
    Test.add_func ("/links/public-item-urls", () => {
        try {
            assert (LinkTarget.public_url ("aaaaaaaaaaa", "song", "music") == "https://music.youtube.com/watch?v=aaaaaaaaaaa");
            assert (LinkTarget.public_url ("UCfixture", "channel") == "https://www.youtube.com/channel/UCfixture");
            assert (LinkTarget.public_url ("UCfixture", "artist", "music") == "https://music.youtube.com/channel/UCfixture");
            assert (LinkTarget.public_url ("MPREfixture", "album", "music") == "https://music.youtube.com/browse/MPREfixture");
            assert (LinkTarget.public_url ("VLPLfixture", "playlist") == "https://www.youtube.com/playlist?list=PLfixture");
        } catch (LinkError e) { assert_not_reached (); }
        foreach (string kind in new string[] {"video", "channel", "artist", "album", "playlist", "unavailable"}) {
            foreach (string id in new string[] {"", "https://private.invalid/PRIVATE", "file:///PRIVATE", "fixture?token=PRIVATE", "fixture\nPRIVATE"}) {
                try { LinkTarget.public_url (id, kind); assert_not_reached (); }
                catch (LinkError expected) { assert (!expected.message.contains ("PRIVATE")); }
            }
        }
        try { LinkTarget.public_url ("VL", "playlist"); assert_not_reached (); } catch (LinkError expected) {}
    });
    return Test.run ();
}
