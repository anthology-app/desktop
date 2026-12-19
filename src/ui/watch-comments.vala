namespace Anthology {
    // Bounded, read-only pages; comment authors never create artwork loads.
    public class WatchComments : Gtk.Box {
        public bool working { get; private set; }
        private Provider provider;
        private string identity = "";
        private Cancellable cancel = new Cancellable ();
        private uint64 generation;
        private bool attempted;
        private bool closing;
        private Gtk.Box rows;
        private Gtk.Label status;
        private Gtk.Expander expander;
        private Gtk.Button retry;
        private Gtk.Button more;
        private LoadingIndicator loading;
        private DescriptionLayout[] previews = {};
        private string? continuation;
        private uint pages;
        private bool retry_more;
        private HashTable<string, bool> comment_ids = new HashTable<string, bool> (str_hash, str_equal);
        private HashTable<string, bool> cursors = new HashTable<string, bool> (str_hash, str_equal);
        private const uint MAX_PAGES = 100;

        public WatchComments (Provider provider) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 16);
            this.provider = provider;
            add_css_class ("watch-comments");
            visible = false;
            var heading = new Gtk.Label (_("Comments"));
            heading.xalign = 0; heading.add_css_class ("heading");
            expander = new Gtk.Expander (null);
            expander.label_widget = heading;
            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 16); content.margin_top = 16;
            expander.child = content; append (expander);
            rows = new Gtk.Box (Gtk.Orientation.VERTICAL, 20); content.append (rows);
            status = new Gtk.Label (""); status.xalign = 0; status.wrap = true;
            status.add_css_class ("dim-label"); status.visible = false; content.append (status);
            loading = new LoadingIndicator (_("Loading comments…")); content.append (loading);
            retry = new Gtk.Button.with_label (_("Try Again"));
            retry.halign = Gtk.Align.START; retry.visible = false; content.append (retry);
            retry.clicked.connect (() => {
                provider.invalidate_browsing ("video", "comments", identity);
                if (!retry_more) attempted = false;
                load.begin (retry_more, true);
            });
            more = new Gtk.Button.with_label (_("Load More"));
            more.halign = Gtk.Align.START; more.visible = false; content.append (more);
            more.clicked.connect (() => { load.begin (true); });
            expander.notify["expanded"].connect (() => {
                if (expander.expanded) load.begin ();
                else cancel_load ();
            });
            map.connect (() => { load.begin (); });
            unmap.connect (cancel_load);
        }

        private void cancel_load () {
            if (!working) return;
            cancel.cancel (); generation++;
            working = false; attempted = pages > 0; loading.loading = false;
            more.sensitive = true; more.visible = continuation != null && pages < MAX_PAGES;
            update_state (Gtk.AccessibleState.BUSY, false, -1);
        }

        public void set_item (MediaItem? item) {
            if (closing) return;
            string next = item != null && item.playable && !item.live &&
                Regex.match_simple ("^[A-Za-z0-9_-]{11}$", item.id) ? item.id : "";
            if (next == identity) return;
            cancel.cancel (); generation++; identity = next;
            working = false; attempted = false; loading.loading = false;
            continuation = null; pages = 0; retry_more = false; cursors.remove_all ();
            update_state (Gtk.AccessibleState.BUSY, false, -1);
            clear_rows (); status.visible = retry.visible = more.visible = false;
            expander.expanded = false;
            visible = identity != "";
        }

        private void clear_rows () {
            comment_ids.remove_all ();
            foreach (var preview in previews) preview.stop ();
            previews = {};
            while (rows.get_first_child () != null) rows.remove (rows.get_first_child ());
        }

        private void add_comment (Json.Object comment) {
            var row = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            row.add_css_class ("watch-comment");
            var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            string name = comment.get_string_member ("author");
            var author = new Gtk.Label (name == "" ? _("YouTube viewer") : name);
            author.xalign = 0; author.hexpand = true;
            author.ellipsize = Pango.EllipsizeMode.END; author.add_css_class ("heading");
            header.append (author);
            var published = new Gtk.Label (comment.get_string_member ("published_text"));
            published.ellipsize = Pango.EllipsizeMode.END;
            published.add_css_class ("caption"); published.add_css_class ("dim-label"); header.append (published);
            row.append (header);
            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            var text = new Gtk.Label (""); text.xalign = 0; text.wrap = true;
            text.wrap_mode = Pango.WrapMode.WORD_CHAR; text.selectable = true;
            text.add_css_class ("comment-text"); content.append (text);
            var expand = new Gtk.Button.with_label (_("Show More"));
            expand.halign = Gtk.Align.START; expand.add_css_class ("flat"); content.append (expand);
            var preview = new DescriptionLayout (content, text, expand);
            preview.set_text (comment.get_string_member ("text"));
            previews += preview; row.append (preview);
            string[] metadata = {};
            if (comment.get_boolean_member ("pinned")) metadata += _("Pinned");
            if (comment.get_boolean_member ("channel_owner")) metadata += _("Creator");
            string likes = comment.get_string_member ("like_count_text");
            if (likes != "" && likes != "0") metadata += likes == "1" ? _("1 like") : _("%s likes").printf (likes);
            if (metadata.length > 0) {
                var details = new Gtk.Label (string.joinv (" · ", metadata));
                details.xalign = 0; details.wrap = true;
                details.add_css_class ("caption"); details.add_css_class ("dim-label"); row.append (details);
            }
            rows.append (row);
        }

        private async void load (bool next_page = false, bool explicit_retry = false) {
            if (closing || !get_mapped () || !expander.expanded || identity == "" || working ||
                (next_page ? continuation == null || pages >= MAX_PAGES : attempted)) return;
            string? requested_cursor = next_page ? continuation : null;
            attempted = working = true; retry.visible = status.visible = false;
            retry_more = next_page; more.sensitive = false;
            cancel = new Cancellable (); var token = cancel; uint64 serial = generation;
            loading.text = next_page ? _("Loading more comments…") : _("Loading comments…");
            loading.loading = true; update_state (Gtk.AccessibleState.BUSY, true, -1);
            try {
                var options = new Json.Object (); options.set_int_member ("limit", 5);
                if (requested_cursor != null) options.set_string_member ("continuation", requested_cursor);
                var response = explicit_retry
                    ? yield provider.retry_page ("video", "comments", identity, options, token)
                    : yield provider.request_page ("video", "comments", identity, options, token);
                if (closing || token.is_cancelled () || serial != generation) return;
                ResultValidator.validate (response, "comments");
                if (!next_page) { clear_rows (); cursors.remove_all (); pages = 0; }
                foreach (var node in response.get_array_member ("comments").get_elements ()) {
                    var comment = node.get_object ();
                    string id = comment.get_string_member ("id");
                    if (comment_ids.contains (id)) continue;
                    comment_ids[id] = true; add_comment (comment);
                }
                pages++;
                if (requested_cursor != null) cursors[requested_cursor] = true;
                string? next = response.get_null_member ("continuation") ? null : response.get_string_member ("continuation");
                continuation = next != null && next != "" && !cursors.contains (next) && pages < MAX_PAGES ? next : null;
                status.label = _("No comments");
                status.visible = rows.get_first_child () == null;
            } catch (Error ignored) {
                if (!closing && !token.is_cancelled () && serial == generation) {
                    status.label = (ignored is HelperError.RATE_LIMITED) ? BrowsePane.provider_error_description (ignored, provider, "video") :
                        next_page ? _("Could not load more comments") : _("Could not load comments");
                    status.visible = retry.visible = true;
                }
            } finally {
                if (serial == generation) {
                    working = false; loading.loading = false;
                    more.sensitive = true; more.visible = !retry.visible && continuation != null && pages < MAX_PAGES;
                    update_state (Gtk.AccessibleState.BUSY, false, -1);
                }
            }
        }

        public void stop () {
            closing = true; generation++; cancel.cancel ();
            working = false; loading.loading = false; clear_rows ();
            continuation = null; more.visible = retry.visible = false; cursors.remove_all ();
            update_state (Gtk.AccessibleState.BUSY, false, -1);
        }
    }
}
