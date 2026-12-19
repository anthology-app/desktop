namespace Anthology {
    internal class McpMedia : Object {
        private PublicMedia media;

        public McpMedia (Provider provider) { media = new PublicMedia (provider); }

        public async Json.Object details (Json.Object args, Cancellable cancel) throws Error {
            string mode;
            string id = identity (args, out mode);
            int limit = McpTools.page_limit (args), offset = McpTools.page_offset (args);
            bool description = !args.has_member ("include_description") || McpTools.boolean (args, "include_description");
            var raw = yield media.metadata (id, cancel);
            var item = new MediaItem.from_json (raw.get_object_member ("item"));
            if (mode == "music" && !item.live) item.kind = "song";
            var result = McpTools.describe (item, mode);
            if (item.view_count_text != null) result.set_string_member ("views", item.view_count_text);
            if (item.published_text != null) result.set_string_member ("published", item.published_text);
            if (description && item.description != null) {
                result.set_string_member ("description", PublicMedia.excerpt (item.description, 4000));
                if (item.description.char_count () > 4000) result.set_boolean_member ("description_truncated", true);
            }
            var creators = new Json.Array ();
            foreach (var creator in item.creators) {
                var value = new Json.Object ();
                value.set_string_member ("id", creator.id);
                value.set_string_member ("name", creator.title);
                creators.add_object_element (value);
            }
            if (creators.get_length () > 0) result.set_array_member ("creators", creators);
            var chapters = new Json.Array ();
            var source = raw.get_array_member ("chapters");
            for (int i = offset; i < int.min (offset + limit, (int) source.get_length ()); i++) {
                var chapter = new MediaTimestamp.chapter (source.get_object_element (i));
                var value = new Json.Object ();
                value.set_string_member ("title", chapter.text);
                add_timestamp (value, id, mode, chapter.start, chapter.end);
                chapters.add_object_element (value);
            }
            result.set_array_member ("chapters", chapters);
            if (offset + limit < source.get_length ()) result.set_int_member ("next_offset", offset + limit);
            return result;
        }

        private static string identity (Json.Object args, out string mode) throws Error {
            string value = McpTools.required (args, "id_or_url");
            if (LinkTarget.looks_like_link (value)) {
                try {
                    var link = LinkTarget.parse (value);
                    if (!(link.kind in new string[] {"video", "song"}))
                        throw new LinkError.INVALID ("Choose a public video or song.");
                    mode = McpTools.section (args, link.mode);
                    return link.id;
                } catch (LinkError e) { throw new McpError.INVALID (e.message); }
            }
            mode = McpTools.section (args, "video");
            return McpTools.public_id (value, "video", mode);
        }

        private static void add_timestamp (Json.Object value, string id, string mode, double start, double end) throws LinkError {
            value.set_double_member ("start_seconds", start);
            value.set_double_member ("end_seconds", end);
            value.set_string_member ("url", LinkTarget.share_url (id, start, mode));
        }
    }
}
