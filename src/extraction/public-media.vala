namespace Anthology {
    internal class MediaTimestamp : Object {
        public string text { get; private set; }
        public double start { get; private set; }
        public double end { get; private set; }

        public MediaTimestamp (string text, double start, double end) {
            this.text = text; this.start = start; this.end = end;
        }

        public MediaTimestamp.chapter (Json.Object chapter) {
            this (chapter.get_string_member ("title"), chapter.get_double_member ("start_seconds"),
                chapter.get_double_member ("end_seconds"));
        }
    }

    internal class PublicMedia : Object {
        private Provider provider;

        public PublicMedia (Provider provider) { this.provider = provider; }

        public async Json.Object metadata (string id, Cancellable cancel) throws Error {
            var raw = yield provider.request ("video", "media_details", id, cancel);
            cancel.set_error_if_cancelled ();
            ResultValidator.validate (raw, "media_details");
            if (raw.get_object_member ("item").get_string_member ("id") != id)
                throw new HelperError.PROTOCOL ("Public metadata identity does not match the request");
            return raw;
        }

        public static string excerpt (string text, int max_chars) {
            return text.char_count () <= max_chars ? text : text.substring (0, text.index_of_nth_char (max_chars));
        }
    }
}
