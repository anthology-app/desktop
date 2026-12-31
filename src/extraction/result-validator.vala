namespace Anthology {
    // Validate the normalized boundary before callers use JSON-GLib's typed getters.
    public class ResultValidator : Object {
        private static void require_type (Json.Object obj, string key, Type type) throws HelperError {
            if (!obj.has_member (key) || obj.get_member (key).get_value_type () != type)
                throw new HelperError.PROTOCOL ("Invalid normalized field");
        }

        private static Json.Array require_array (Json.Object obj, string key) throws HelperError {
            if (!obj.has_member (key) || obj.get_member (key).get_node_type () != Json.NodeType.ARRAY)
                throw new HelperError.PROTOCOL ("Invalid normalized array");
            return obj.get_array_member (key);
        }

        private static Json.Object require_object (Json.Node node) throws HelperError {
            if (node.get_node_type () != Json.NodeType.OBJECT)
                throw new HelperError.PROTOCOL ("Invalid normalized object");
            return node.get_object ();
        }

        private static void validate_artwork (Json.Object item) throws HelperError {
            if (!item.has_member ("artwork_uri") || item.get_null_member ("artwork_uri")) return;
            require_type (item, "artwork_uri", typeof (string));
            string value = item.get_string_member ("artwork_uri");
            bool allowed = false;
            try {
                var uri = Uri.parse (value, UriFlags.NONE);
                string host = uri.get_host () ?? "";
                foreach (string domain in new string[] {"ytimg.com", "ggpht.com", "googleusercontent.com"})
                    if (host == domain || host.has_suffix ("." + domain)) allowed = true;
                if (uri.get_scheme () != "https" || uri.get_userinfo () != null || (uri.get_port () != -1 && uri.get_port () != 443)) allowed = false;
            } catch (Error ignored) {}
            if (value.length > 4096 || !allowed) throw new HelperError.PROTOCOL ("Invalid public artwork URI");
        }

        private static void validate_items (Json.Array items) throws HelperError {
            if (items.get_length () > 50) throw new HelperError.PROTOCOL ("Too many normalized items");
            foreach (var node in items.get_elements ()) {
                var item = require_object (node);
                require_type (item, "id", typeof (string));
                require_type (item, "title", typeof (string));
                if (item.has_member ("byline") && !item.get_null_member ("byline")) {
                    require_type (item, "byline", typeof (string));
                    if (item.get_string_member ("byline").length > 4096)
                        throw new HelperError.PROTOCOL ("Creator byline exceeds bounds");
                }
                if (item.has_member ("description") && !item.get_null_member ("description")) {
                    require_type (item, "description", typeof (string));
                    if (item.get_string_member ("description").char_count () > 32768)
                        throw new HelperError.PROTOCOL ("Description exceeds bounds");
                }
                require_type (item, "kind", typeof (string));
                require_type (item, "is_live", typeof (bool));
                require_type (item, "shorts_status", typeof (string));
                validate_artwork (item);
                foreach (string field in new string[] {"album_id", "album_title"}) if (item.has_member (field)) {
                    require_type (item, field, typeof (string));
                    if (item.get_string_member (field).length > (field == "album_id" ? 256 : 4096))
                        throw new HelperError.PROTOCOL ("Album metadata exceeds bounds");
                    if (field == "album_id" && !Regex.match_simple ("^[A-Za-z0-9_-]{2,256}$", item.get_string_member (field)))
                        throw new HelperError.PROTOCOL ("Invalid album identity");
                }
                foreach (string field in new string[] {"view_count_text", "like_count_text", "published_text"}) {
                    if (!item.has_member (field) || item.get_null_member (field)) continue;
                    require_type (item, field, typeof (string));
                    if (item.get_string_member (field).length > 256)
                        throw new HelperError.PROTOCOL ("Display metadata exceeds bounds");
                }
                if (item.get_string_member ("id").length == 0 ||
                    !(item.get_string_member ("kind") in new string[] {"video", "live", "song", "channel", "artist", "album", "playlist"}) ||
                    !(item.get_string_member ("shorts_status") in new string[] {"regular", "unknown"}))
                    throw new HelperError.PROTOCOL ("Invalid normalized identity or content kind");
                if (item.has_member ("unavailable")) require_type (item, "unavailable", typeof (bool));
                if (item.has_member ("upstream_id") && !item.get_null_member ("upstream_id"))
                    require_type (item, "upstream_id", typeof (string));
                foreach (var creator_node in require_array (item, "creators").get_elements ()) {
                    var creator = require_object (creator_node);
                    require_type (creator, "name", typeof (string));
                    validate_artwork (creator);
                    if (creator.has_member ("id") && !creator.get_null_member ("id")) require_type (creator, "id", typeof (string));
                }
            }
        }

        private static void validate_continuation (Json.Object result, int limit = 16000) throws HelperError {
            require_type (result, "complete", typeof (bool));
            if (!result.has_member ("continuation") ||
                !(result.get_member ("continuation").is_null () || result.get_member ("continuation").get_value_type () == typeof (string)))
                throw new HelperError.PROTOCOL ("Invalid continuation");
            if (!result.get_null_member ("continuation") && result.get_string_member ("continuation").length > limit)
                throw new HelperError.PROTOCOL ("Continuation exceeds bounds");
        }

        public static void validate (Json.Object result, string operation) throws HelperError {
            if (operation == "search_suggestions") {
                var suggestions = require_array (result, "suggestions");
                if (suggestions.get_length () > 8) throw new HelperError.PROTOCOL ("Too many search suggestions");
                foreach (var node in suggestions.get_elements ()) {
                    if (node.get_value_type () != typeof (string) || node.get_string ().strip () == "" ||
                        node.get_string ().char_count () > 256 || node.get_string ().length > 1024)
                        throw new HelperError.PROTOCOL ("Invalid search suggestion");
                }
            } else if (operation == "comments") {
                validate_continuation (result);
                var comments = require_array (result, "comments");
                if (comments.get_length () > 5) throw new HelperError.PROTOCOL ("Too many comments");
                foreach (var node in comments.get_elements ()) {
                    var comment = require_object (node);
                    foreach (string field in new string[] {"id", "text", "author", "published_text", "like_count_text"}) {
                        require_type (comment, field, typeof (string));
                        int limit = field == "text" ? 8192 : field == "published_text" ? 128 : field == "like_count_text" ? 64 : 256;
                        if (comment.get_string_member (field).char_count () > limit)
                            throw new HelperError.PROTOCOL ("Comment exceeds bounds");
                    }
                    if (comment.get_string_member ("id").strip () == "" || comment.get_string_member ("text").strip () == "")
                        throw new HelperError.PROTOCOL ("Missing comment identity or text");
                    require_type (comment, "pinned", typeof (bool));
                    require_type (comment, "channel_owner", typeof (bool));
                }
            } else if (operation == "video_preview") {
                require_type (result, "id", typeof (string)); require_type (result, "uri", typeof (string));
                if (!Regex.match_simple ("^[A-Za-z0-9_-]{11}$", result.get_string_member ("id")))
                    throw new HelperError.PROTOCOL ("Invalid preview identity");
                var image = new Json.Object (); image.set_string_member ("artwork_uri", result.get_string_member ("uri")); validate_artwork (image);
                foreach (string key in new string[] {"columns", "rows", "frames"}) require_type (result, key, typeof (int64));
                int64 columns = result.get_int_member ("columns"), rows = result.get_int_member ("rows"), frames = result.get_int_member ("frames");
                if (columns < 1 || columns > 20 || rows < 1 || rows > 20 || frames < 1 || frames > columns * rows)
                    throw new HelperError.PROTOCOL ("Invalid preview grid");
            } else if (operation == "capabilities") {
                var versions = result.has_member ("versions") ? require_object (result.get_member ("versions")) : null;
                if (versions == null) throw new HelperError.PROTOCOL ("Missing dependency versions");
                foreach (string key in versions.get_members ()) {
                    require_type (versions, key, typeof (string));
                    string version = versions.get_string_member (key);
                    if (version.length == 0 || version.length > 128)
                        throw new HelperError.PROTOCOL ("Invalid dependency version");
                    for (int i = 0; i < version.length; i++) {
                        if (!version[i].isalnum () && version[i] != '.' && version[i] != '-' && version[i] != '+')
                            throw new HelperError.PROTOCOL ("Invalid dependency version");
                    }
                }
                require_array (result, "operations");
                require_type (result, "account_free", typeof (bool));
                if (result.has_member ("extractor_pending")) require_type (result, "extractor_pending", typeof (bool));
            } else if (operation == "provision_extractor" || operation == "refresh_extractor") {
                foreach (string key in result.get_members ()) {
                    if (key != "dependency_stamp") throw new HelperError.PROTOCOL ("Invalid extractor setup result");
                    require_type (result, key, typeof (string));
                    if (!Regex.match_simple ("^[a-f0-9]{64}$", result.get_string_member (key)))
                        throw new HelperError.PROTOCOL ("Invalid extractor dependency stamp");
                }
            } else if (operation.has_prefix ("download_")) {
                require_type (result, "path", typeof (string));
                require_type (result, "bytes", typeof (int64));
                if (!Path.is_absolute (result.get_string_member ("path")) || result.get_int_member ("bytes") <= 0)
                    throw new HelperError.PROTOCOL ("Invalid download result");
            } else if (operation == "media_details") {
                if (!result.has_member ("item")) throw new HelperError.PROTOCOL ("Missing public media metadata");
                var item = require_object (result.get_member ("item"));
                var items = new Json.Array ();
                items.add_object_element (item);
                validate_items (items);
                if (!(item.get_string_member ("kind") in new string[] {"video", "song", "live"}))
                    throw new HelperError.PROTOCOL ("Invalid public media kind");
                validate_chapters (result);
            } else if (operation.has_prefix ("resolve_")) {
                require_type (result, "id", typeof (string));
                require_type (result, "kind", typeof (string));
                require_type (result, "is_live", typeof (bool));
                if (result.has_member ("chapters")) validate_chapters (result);
                if (result.has_member ("source_id")) {
                    require_type (result, "source_id", typeof (string));
                    if (!Regex.match_simple ("^[A-Za-z0-9_-]{11}$", result.get_string_member ("source_id")) ||
                        result.get_string_member ("source_id") == result.get_string_member ("id") ||
                        result.get_string_member ("kind") != "song" || result.get_boolean_member ("is_live"))
                        throw new HelperError.PROTOCOL ("Invalid alternative recording source");
                }
                if (result.has_member ("item")) {
                    var item = require_object (result.get_member ("item"));
                    var items = new Json.Array (); items.add_object_element (item);
                    validate_items (items);
                    if (item.get_string_member ("id") != result.get_string_member ("id") ||
                        item.get_string_member ("kind") != result.get_string_member ("kind") ||
                        item.get_boolean_member ("is_live") != result.get_boolean_member ("is_live") ||
                        !(item.get_string_member ("kind") in new string[] {"video", "song", "live"}))
                        throw new HelperError.PROTOCOL ("Invalid resolved display metadata");
                }
                var streams = require_array (result, "streams");
                if (streams.get_length () == 0) throw new HelperError.PROTOCOL ("No resolved streams");
                foreach (var node in streams.get_elements ()) {
                    var stream = require_object (node);
                    require_type (stream, "url", typeof (string));
                    require_type (stream, "audio_codec", typeof (string));
                    require_type (stream, "video_codec", typeof (string));
                    if (!stream.get_string_member ("url").has_prefix ("https://"))
                        throw new HelperError.PROTOCOL ("Invalid stream URL scheme");
                    if (!stream.has_member ("headers")) throw new HelperError.PROTOCOL ("Missing stream headers");
                    var headers = require_object (stream.get_member ("headers"));
                    foreach (string key in headers.get_members ()) {
                        require_type (headers, key, typeof (string));
                        if (key.length == 0 || key.contains (":") || key.contains ("\r") || key.contains ("\n") ||
                            headers.get_string_member (key).contains ("\r") || headers.get_string_member (key).contains ("\n"))
                            throw new HelperError.PROTOCOL ("Invalid stream header");
                    }
                }
                foreach (var node in require_array (result, "subtitles").get_elements ()) {
                    var subtitle = require_object (node);
                    require_type (subtitle, "url", typeof (string));
                    require_type (subtitle, "language", typeof (string));
                    require_type (subtitle, "format", typeof (string));
                    require_type (subtitle, "automatic", typeof (bool));
                    if (!subtitle.get_string_member ("url").has_prefix ("https://"))
                        throw new HelperError.PROTOCOL ("Invalid caption URL");
                }
            } else {
                validate_artwork (result);
                validate_items (require_array (result, "items"));
                validate_continuation (result, Protocol.uses_music_cursor (operation) ? Protocol.MAX_MUSIC_CURSOR : 16000);
                if (result.has_member ("title")) require_type (result, "title", typeof (string));
                if (result.has_member ("release_type")) {
                    require_type (result, "release_type", typeof (string));
                    if (!(result.get_string_member ("release_type") in new string[] {"single", "ep"}))
                        throw new HelperError.PROTOCOL ("Invalid release type");
                }
                foreach (string field in new string[] {"source_count", "total_items"}) {
                    if (result.has_member (field)) {
                        require_type (result, field, typeof (int64));
                        if (result.get_int_member (field) < 0) throw new HelperError.PROTOCOL ("Invalid page count");
                    }
                }
                if (result.has_member ("snapshot_safe")) require_type (result, "snapshot_safe", typeof (bool));
                foreach (string field in new string[] {"albums", "singles", "related_artists"})
                    if (result.has_member (field)) validate_items (require_array (result, field));
                foreach (string field in new string[] {"description", "monthly_listeners", "songs_playlist", "handle", "subscriber_count_text", "video_count_text"}) if (result.has_member (field)) {
                    require_type (result, field, typeof (string));
                    if (result.get_string_member (field).length > (field == "description" ? 16384 : 256))
                        throw new HelperError.PROTOCOL ("Detail metadata exceeds bounds");
                }
                foreach (string field in new string[] {"channel_tabs", "channel_sorts"}) if (result.has_member (field)) {
                    var values = require_array (result, field);
                    if (values.get_length () > 3) throw new HelperError.PROTOCOL ("Too many channel options");
                    foreach (var node in values.get_elements ()) {
                        if (node.get_value_type () != typeof (string) ||
                            !(node.get_string () in (field == "channel_tabs" ?
                                new string[] {"videos", "live", "playlists"} : new string[] {"newest", "popular", "oldest"})))
                            throw new HelperError.PROTOCOL ("Invalid channel option");
                    }
                }
                foreach (string field in new string[] {"channel_tab", "channel_sort"}) if (result.has_member (field)) {
                    require_type (result, field, typeof (string));
                    if (!(result.get_string_member (field) in (field == "channel_tab" ?
                        new string[] {"videos", "live", "playlists"} : new string[] {"newest", "popular", "oldest"})))
                        throw new HelperError.PROTOCOL ("Invalid channel selection");
                }
                if (result.has_member ("metadata")) {
                    var metadata = new Json.Array ();
                    metadata.add_object_element (require_object (result.get_member ("metadata")));
                    validate_items (metadata);
                }
            }
        }

        private static void validate_chapters (Json.Object result) throws HelperError {
            var chapters = require_array (result, "chapters");
            if (chapters.get_length () > 200) throw new HelperError.PROTOCOL ("Too much media metadata");
            foreach (var node in chapters.get_elements ()) {
                var chapter = require_object (node);
                require_type (chapter, "title", typeof (string));
                double start = chapter_time (chapter, "start_seconds"), end = chapter_time (chapter, "end_seconds");
                if (end <= start || chapter.get_string_member ("title").char_count () > 512)
                    throw new HelperError.PROTOCOL ("Invalid media chapter");
            }
        }

        private static double chapter_time (Json.Object chapter, string key) throws HelperError {
            var node = chapter.get_member (key);
            if (node == null || !(node.get_value_type () in new Type[] {typeof (int64), typeof (double)}))
                throw new HelperError.PROTOCOL ("Invalid media chapter timestamp");
            double value = node.get_double ();
            if (!value.is_finite () || value < 0 || value > 604800)
                throw new HelperError.PROTOCOL ("Invalid media chapter timestamp");
            return value;
        }
    }
}
