namespace Anthology {
    public errordomain LinkError {
        INVALID,
        UNSUPPORTED,
        SHORTS
    }

    // Only normalized public identities leave this parser. Tracking parameters,
    // raw URLs and provider tokens never enter the library or playback queue.
    public class LinkTarget : Object {
        public string mode { get; private set; }
        public string kind { get; private set; }
        public string id { get; private set; }
        public double? start_seconds;
        public bool needs_resolution { get; private set; }

        private LinkTarget (string mode, string kind, string id) {
            this.mode = mode; this.kind = kind; this.id = id;
        }

        public static string share_url (string id, double? seconds = null, string mode = "video") throws LinkError {
            if (!(mode in new string[] {"video", "music"})) throw new LinkError.INVALID ("Cannot share an invalid media context.");
            if (!token (id, 11, 11)) throw new LinkError.INVALID ("Cannot share an invalid video identity.");
            string link = (mode == "music" ? "https://music.youtube.com/watch?v=" : "https://www.youtube.com/watch?v=") + id;
            if (seconds != null) {
                if (!seconds.is_finite ()) throw new LinkError.INVALID ("Cannot share an invalid playback timestamp.");
                // Match the parser's supported timestamp range and truncate the
                // fractional playback position before formatting a public link.
                int64 value = (int64) double.max (0, double.min (604800, seconds));
                link += "&t=" + value.to_string () + "s";
            }
            return link;
        }

        public static string public_url (string id, string kind, string mode = "video") throws LinkError {
            if (kind in new string[] {"video", "song", "live"}) return share_url (id, null, mode);
            if (!(mode in new string[] {"video", "music"}) || !token (id, 2))
                throw new LinkError.INVALID ("Cannot share an invalid public identity.");
            string host = mode == "music" ? "https://music.youtube.com" : "https://www.youtube.com";
            if (kind in new string[] {"channel", "artist"} && id.has_prefix ("UC") && id.length > 2) return host + "/channel/" + id;
            if (kind == "album" && id.has_prefix ("MPRE") && id.length > 4) return "https://music.youtube.com/browse/" + id;
            if (kind == "playlist") {
                string identity = id.has_prefix ("VL") ? id.substring (2) : id;
                if (token (identity, 2)) return host + "/playlist?list=" + identity;
            }
            throw new LinkError.INVALID ("This item has no public share link.");
        }

        public static bool looks_like_link (string input) {
            string value = input.strip ().ascii_down ();
            // Unsupported schemes are URL attempts too; never send a pasted
            // private/file URL to the provider as an ordinary search query.
            if (value.has_prefix ("//")) return true;
            if (Regex.match_simple ("^[a-z][a-z0-9+.-]*://", value)) return true;
            if (Regex.match_simple ("^(?:https?|file|ftp|data|javascript|mailto|tel):", value)) return true;
            foreach (string host in new string[] {"youtube.com", "www.youtube.com", "music.youtube.com", "m.youtube.com", "youtu.be", "www.youtu.be"})
                if (value == host || value.has_prefix (host + "/")) return true;
            return false;
        }

        private static bool token (string value, int minimum = 1, int maximum = 256) {
            if (value.length < minimum || value.length > maximum) return false;
            foreach (char c in value.to_utf8 ()) if (!c.isalnum () || c >= 128) {
                if (c != '_' && c != '-') return false;
            }
            return true;
        }

        private static void channel_suffix (string[] parts, int index) throws LinkError {
            if (parts.length <= index) return;
            if (parts[index] == "shorts") throw new LinkError.SHORTS (_("Shorts are not supported"));
            if (parts.length > index + 1 || !(parts[index] in new string[] {"", "videos", "streams", "playlists", "featured", "releases", "about"}))
                throw new LinkError.UNSUPPORTED (_("This YouTube channel page is not supported"));
        }

        private static double timestamp (string value) throws LinkError {
            if (value.length == 0 || value.length > 24)
                throw new LinkError.INVALID (_("The link has an invalid playback timestamp"));
            uint64 total = 0;
            uint64 number = 0;
            bool digits = false;
            int previous_unit = 4;
            foreach (char c in value.to_utf8 ()) {
                if (c.isdigit ()) { number = number * 10 + c - '0'; digits = true; }
                else {
                    int unit = c == 'h' ? 3 : c == 'm' ? 2 : c == 's' ? 1 : 0;
                    if (!digits || unit == 0 || unit >= previous_unit)
                        throw new LinkError.INVALID (_("The link has an invalid playback timestamp"));
                    total += number * (unit == 3 ? 3600 : unit == 2 ? 60 : 1);
                    number = 0; digits = false; previous_unit = unit;
                }
                if (number > 604800 || total > 604800)
                    throw new LinkError.INVALID (_("The link has an invalid playback timestamp"));
            }
            if (digits && previous_unit != 4)
                throw new LinkError.INVALID (_("The link has an invalid playback timestamp"));
            total += number;
            if ((!digits && previous_unit == 4) || total > 604800)
                throw new LinkError.INVALID (_("The link has an invalid playback timestamp"));
            return (double) total;
        }

        public static LinkTarget parse (string input) throws LinkError {
            string value = input.strip ();
            if (value.length == 0 || value.length > 4096 || !value.validate () || value.contains ("\r") || value.contains ("\n"))
                throw new LinkError.INVALID (_("Enter a public YouTube or YouTube Music link"));
            string lower = value.ascii_down ();
            if (lower.has_prefix ("//")) value = "https:" + value;
            else foreach (string prefix in new string[] {"youtube.com/", "www.youtube.com/", "music.youtube.com/", "m.youtube.com/", "youtu.be/", "www.youtu.be/"}) {
                if (lower.has_prefix (prefix)) { value = "https://" + value; break; }
            }
            Uri uri;
            // Split query parameters before decoding their names and values.
            try { uri = Uri.parse (value, UriFlags.ENCODED_QUERY); }
            catch (Error ignored) { throw new LinkError.INVALID (_("Enter a valid public YouTube link")); }
            string host = (uri.get_host () ?? "").ascii_down ();
            string scheme = uri.get_scheme () ?? "";
            if (!(scheme in new string[] {"https", "http"}) || uri.get_userinfo () != null ||
                !(uri.get_port () in new int[] {-1, 80, 443}) ||
                !(host in new string[] {"youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be", "www.youtu.be"}))
                throw new LinkError.UNSUPPORTED (_("Only public YouTube and YouTube Music links are supported"));
            string path = uri.get_path ();
            if (path == "/shorts" || path.has_prefix ("/shorts/"))
                throw new LinkError.SHORTS (_("Shorts are not supported"));
            HashTable<string, string> parameters;
            try { parameters = Uri.parse_params (uri.get_query () ?? ""); }
            catch (Error ignored) { throw new LinkError.INVALID (_("The link has invalid parameters")); }
            string mode = host == "music.youtube.com" ? "music" : "video";
            LinkTarget target;
            if (host == "youtu.be" || host == "www.youtu.be") {
                string identity = path.has_prefix ("/") ? path.substring (1) : path;
                if (!token (identity, 11, 11)) throw new LinkError.INVALID (_("The link has an invalid video ID"));
                target = new LinkTarget (mode, "video", identity);
            } else if (path == "/watch" || path == "/watch/") {
                string identity = parameters["v"] ?? "";
                if (!token (identity, 11, 11)) throw new LinkError.INVALID (_("The link has an invalid video ID"));
                target = new LinkTarget (mode, mode == "music" ? "song" : "video", identity);
            } else if (path == "/playlist" || path == "/playlist/") {
                string identity = parameters["list"] ?? "";
                if (identity.has_prefix ("VL")) identity = identity.substring (2);
                if (!token (identity, 2)) throw new LinkError.INVALID (_("The link has an invalid playlist ID"));
                target = new LinkTarget (mode, "playlist", identity);
            } else if (path.has_prefix ("/channel/")) {
                string[] parts = path.substring (9).split ("/");
                string identity = parts[0];
                if (!identity.has_prefix ("UC") || !token (identity, 3))
                    throw new LinkError.INVALID (_("The link has an invalid channel ID"));
                channel_suffix (parts, 1);
                target = new LinkTarget (mode, mode == "music" ? "artist" : "channel", identity);
            } else if (mode == "music" && path.has_prefix ("/browse/")) {
                string identity = path.substring (8);
                string kind = identity.has_prefix ("MPRE") ? "album" : identity.has_prefix ("UC") ? "artist" : "";
                if (kind == "" || !token (identity, 3))
                    throw new LinkError.UNSUPPORTED (_("This YouTube Music page is not supported"));
                target = new LinkTarget (mode, kind, identity);
            } else if (path.has_prefix ("/@") || path.has_prefix ("/c/") || path.has_prefix ("/user/")) {
                string[] parts = path.substring (1).split ("/");
                string identity = parts[0].has_prefix ("@") ? parts[0] : parts.length >= 2 ? parts[0] + "/" + parts[1] : "";
                bool valid = Regex.match_simple ("^(?:@[\\p{L}\\p{N}\\p{M}._-]{1,100}|(?:c|user)/[A-Za-z0-9._-]{1,100})$", identity);
                if (!valid) throw new LinkError.INVALID (_("The link has an invalid channel name"));
                channel_suffix (parts, parts[0].has_prefix ("@") ? 1 : 2);
                target = new LinkTarget (mode, mode == "music" ? "artist" : "channel", identity);
                target.needs_resolution = true;
            } else throw new LinkError.UNSUPPORTED (_("This YouTube page is not supported"));
            if (target.kind == "video" || target.kind == "song") {
                string? time = parameters["t"] ?? parameters["start"];
                string fragment = uri.get_fragment () ?? "";
                if (time == null && fragment.has_prefix ("t=")) time = fragment.substring (2);
                if (time != null) target.start_seconds = timestamp (time);
            }
            return target;
        }
    }
}
