namespace Anthology {
    internal class WelcomeDialog : Adw.Dialog {
        private Gtk.Button setup;
        private Gtk.Button later;
        private Gtk.Label feedback;
        private Gtk.Spinner spinner;
        private Cancellable? download;
        private bool ready;
        private bool failed;
        private bool dismissed;

        public WelcomeDialog () {
            title = _("Welcome to Anthology");
            content_width = 540;
            content_height = 450;

            var toolbar = new Adw.ToolbarView ();
            var header = new Adw.HeaderBar ();
            header.show_title = false;
            toolbar.add_top_bar (header);

            var screen = new Adw.StatusPage ();
            screen.icon_name = "com.vysp3r.Anthology";
            screen.title = title;
            ready = Config.FLATPAK;
            screen.description = ready ? _("yt-dlp is ready.") :
                _("Set up yt-dlp to play and download media. If you skip this step, Anthology will set it up on first use.");

            var actions = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            actions.halign = Gtk.Align.CENTER;
            var status = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            status.halign = Gtk.Align.CENTER;
            status.margin_bottom = 8;
            spinner = new Gtk.Spinner ();
            spinner.visible = false;
            status.append (spinner);
            feedback = new Gtk.Label ("");
            feedback.wrap = true;
            feedback.wrap_mode = Pango.WrapMode.WORD_CHAR;
            feedback.justify = Gtk.Justification.CENTER;
            feedback.notify["label"].connect (() => { status.visible = feedback.label != ""; });
            status.append (feedback);
            status.visible = false;
            actions.append (status);

            setup = new Gtk.Button.with_label (_("Set Up Playback"));
            setup.add_css_class ("suggested-action");
            setup.halign = Gtk.Align.CENTER;
            setup.clicked.connect (() => {
                if (ready) close ();
                else if (download == null) download_now.begin ();
            });
            actions.append (setup);
            later = new Gtk.Button.with_label (_("Do This Later"));
            later.add_css_class ("flat");
            later.halign = Gtk.Align.CENTER;
            later.clicked.connect (() => {
                if (download != null) download.cancel ();
                else close ();
            });
            actions.append (later);
            update_actions ();

            screen.child = actions;
            var scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.child = screen;
            toolbar.content = scroll;
            child = toolbar;
            default_widget = setup;

            closed.connect (() => {
                dismissed = true;
                if (download != null) download.cancel ();
            });
        }

        private void update_actions () {
            setup.sensitive = download == null;
            setup.label = ready ? _("Done") : failed ? _("Try Again") : _("Set Up Playback");
            later.visible = !ready;
            later.label = download == null ? _("Do This Later") : _("Cancel");
        }

        protected virtual async void provision (Cancellable cancel) throws Error {
            yield ExtractorUpdates.provision (cancel);
        }

        private async void download_now () {
            var cancel = new Cancellable ();
            download = cancel;
            failed = false;
            feedback.remove_css_class ("error");
            feedback.label = _("Downloading yt-dlp…");
            spinner.visible = true;
            spinner.start ();
            update_actions ();
            later.grab_focus ();
            try {
                yield provision (cancel);
                if (!dismissed) {
                    ready = true;
                    feedback.label = _("yt-dlp is ready.");
                }
            } catch (Error e) {
                if (!dismissed) {
                    failed = !(e is IOError.CANCELLED);
                    if (failed) feedback.add_css_class ("error");
                    feedback.label = failed ? _("Could not download yt-dlp. Try again or continue without it.") : _("Setup canceled");
                }
            } finally {
                download = null;
                if (!dismissed) {
                    spinner.stop ();
                    spinner.visible = false;
                    update_actions ();
                    setup.grab_focus ();
                }
            }
        }
    }

    internal class WelcomeTour : Gtk.Box {
        private Adw.Carousel pages;

        public WelcomeTour () {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 8);
            pages = new Adw.Carousel ();
            pages.vexpand = true;
            pages.allow_scroll_wheel = false;
            pages.margin_start = pages.margin_end = 48;
            append_page ("com.vysp3r.Anthology", _("Welcome to Anthology"),
                _("Watch YouTube and listen to YouTube Music without an account.") + "\n\n" +
                _("Use Anthology on Android too? Pair it in Preferences → Sync."));
            append_page ("video-display-symbolic", _("Videos"),
                _("Search YouTube or open a link.") + "\n" +
                _("Watch videos and explore channels.") + "\n" +
                _("Save videos to your library."));
            append_page ("audio-x-generic-symbolic", _("Music"),
                _("Find songs, albums, and artists.") + "\n" +
                _("Build a queue or save your favorites."));
            append_page ("folder-download-symbolic", _("Playback Setup"),
                _("Anthology uses yt-dlp to play and save media.") + "\n\n" +
                (Config.FLATPAK ? _("Update the Flatpak to update yt-dlp.") :
                 _("If you skip setup, Anthology downloads yt-dlp when playback or a download first needs it. Later updates run in the background.")));

            var overlay = new Gtk.Overlay ();
            overlay.child = pages;
            var back = arrow ("go-previous-symbolic", _("Previous Page"), Gtk.Align.START);
            var next = arrow ("go-next-symbolic", _("Next Page"), Gtk.Align.END);
            overlay.add_overlay (back);
            overlay.add_overlay (next);
            append (overlay);
            var dots = new Adw.CarouselIndicatorDots ();
            dots.carousel = pages;
            dots.margin_bottom = 16;
            append (dots);

            back.visible = false;
            back.clicked.connect (() => {
                if (pages.position >= 1) pages.scroll_to (pages.get_nth_page ((uint) Math.round (pages.position) - 1), true);
            });
            next.clicked.connect (() => {
                uint index = (uint) Math.round (pages.position) + 1;
                if (index < pages.n_pages) pages.scroll_to (pages.get_nth_page (index), true);
            });
            pages.page_changed.connect ((index) => {
                bool at_start = index == 0;
                bool at_end = index + 1 == pages.n_pages;
                if (at_start && back.has_focus) next.grab_focus ();
                if (at_end && next.has_focus) back.grab_focus ();
                back.visible = !at_start;
                next.visible = !at_end;
            });
        }

        private static Gtk.Button arrow (string icon, string label, Gtk.Align alignment) {
            var button = BrowsePane.icon_button (icon, label);
            button.halign = alignment;
            button.valign = Gtk.Align.CENTER;
            button.margin_start = button.margin_end = 8;
            button.add_css_class ("circular");
            button.add_css_class ("flat");
            return button;
        }

        private void append_page (string icon, string heading, string description) {
            var status = new Adw.StatusPage ();
            status.icon_name = icon;
            status.title = heading;
            status.description = description;
            var scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.child = status;
            pages.append (scroll);
        }
    }
}
