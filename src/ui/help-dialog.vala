namespace Anthology {
    public class HelpDialog : Adw.Dialog {
        public signal void shortcuts_requested ();

        public HelpDialog () {
            title = _("Anthology Help"); content_width = 600; content_height = 580;
            var toolbar = new Adw.ToolbarView ();
            toolbar.add_top_bar (new Adw.HeaderBar ());
            var navigation = new Adw.NavigationView ();
            var tour_content = new Adw.ToolbarView ();
            tour_content.add_top_bar (new Adw.HeaderBar ());
            tour_content.content = new WelcomeTour ();
            var tour_page = new Adw.NavigationPage (tour_content, _("Anthology Tour"));
            var page = new Adw.PreferencesPage ();
            var topics = new Adw.PreferencesGroup ();
            add_topic (topics, _("Playback Setup"), {
                Config.FLATPAK ? _("yt-dlp is ready.") : _("Choose Set Up Playback on the welcome screen, or open the tour here."),
                Config.FLATPAK ? _("Update the Flatpak to update yt-dlp.") :
                    _("If you skip setup, Anthology downloads yt-dlp when playback or a download first needs it. Later updates run in the background."),
                _("If playback fails, go to Preferences → General → Troubleshooting and choose Run Check under Public Playback Check.")
            });
            add_topic (topics, _("Search and Browsing"), {
                _("Choose Video or Music, then open Search with the header button or Ctrl+F. Enter a search or paste a YouTube link."),
                _("Choose Your Library to search saved media, history, playlists, and downloads on this device."),
                _("Use the arrow keys to choose a suggestion. Press Escape to keep typing.")
            });
            add_topic (topics, _("Playback and Queues"), {
                _("Use an item’s menu to play it next or add it to the queue."),
                _("For music, open Up Next. It opens beside the content on wide windows and on its own page on narrow windows. Video queues are on the watch page."),
                _("Open Playback Statistics from the main menu to check the active decoder and dropped frames. Try Use Copy-Based Decoding if you see graphics problems."),
                _("Desktop media controls can show the current cover while Anthology is hidden if artwork caching is enabled.")
            });
            add_topic (topics, _("Library and Downloads"), {
                _("Choose Download from an item’s menu. Find the file under Offline → Downloads."),
                _("Clearing the cache keeps your downloads.")
            });
            add_topic (topics, _("History and Privacy"), {
                _("Manage playback and search history separately in Preferences → Privacy."),
                _("Pausing keeps existing history and playback positions."),
                _("Live suggestions are off by default. When enabled, they send partial searches to YouTube.")
            });
            add_topic (topics, _("Community Services"), {
                _("In Preferences → Privacy, turn on each service separately. SponsorBlock and DeArrow look up partial video hashes. DeArrow thumbnails and Return YouTube Dislike send video IDs."),
                _("Choose Skip Automatically or Ask to Skip for each SponsorBlock category. Use Undo to return to a skipped segment. Jump to Highlight goes to the next highlight and wraps to the first."),
                _("Open a video’s menu and choose Show Original Metadata to see the provider’s title and thumbnail. Dislike counts are estimates.")
            });
            add_topic (topics, _("Sync With Android"), {
                _("In Preferences → Sync, turn on Enable Sync and choose Pair Device."),
                _("Scan the QR code or copy the pairing code. Use the same local network or VPN."),
                _("Keep Anthology running. Sharing history and progress is optional.")
            });
            add_topic (topics, _("Connect an MCP Client"), {
                _("In Preferences → Privacy → MCP Server, turn on Enable MCP Server. Choose Copy Connection Command and paste it into your client’s local stdio setup."),
                _("All clients running as your desktop user share the same access. Read Only allows browsing and current playback information. Playback Control also lets clients play media and edit queues."),
                _("Full Access includes history, library edits, and downloads. Expand Permissions to choose each separately. Reconnect clients after changing access.")
            });
            var tour = new Adw.ActionRow ();
            tour.title = _("Take the Tour");
            tour.activatable = true;
            tour.add_suffix (new Gtk.Image.from_icon_name ("go-next-symbolic"));
            tour.activated.connect (() => { navigation.push (tour_page); });
            topics.add (tour);
            page.add (topics);
            var shortcuts = new Adw.PreferencesGroup (); shortcuts.title = _("Keyboard Shortcuts");
            var grid = new Gtk.Grid (); grid.column_spacing = 24; grid.row_spacing = 12;
            add_shortcut (grid, 0, _("Search"), "<Control>f");
            add_shortcut (grid, 1, _("Up Next"), "<Control>j");
            add_shortcut (grid, 2, _("Play or Pause"), "<Control>space");
            add_shortcut (grid, 3, _("Fullscreen"), "F11");
            add_shortcut (grid, 4, _("Help"), "F1");
            shortcuts.add (grid);
            var button = new Gtk.Button.with_label (_("View All Shortcuts"));
            button.halign = Gtk.Align.START; button.margin_top = 16;
            button.clicked.connect (() => { shortcuts_requested (); }); shortcuts.add (button);
            page.add (shortcuts);
            toolbar.content = page;
            navigation.add (new Adw.NavigationPage (toolbar, title));
            child = navigation;
        }

        private static void add_shortcut (Gtk.Grid grid, int row, string title, string accelerator) {
            var label = new Gtk.Label (title); label.xalign = 0; label.hexpand = true;
            label.wrap = true; grid.attach (label, 0, row);
            var shortcut = new Gtk.ShortcutLabel (accelerator); shortcut.halign = Gtk.Align.END;
            grid.attach (shortcut, 1, row);
        }

        private static void add_topic (Adw.PreferencesGroup group, string title, string[] points) {
            var topic = new Adw.ExpanderRow ();
            topic.title = title;
            foreach (string point in points) {
                var row = new Adw.ActionRow ();
                row.use_markup = false;
                row.title = point;
                row.title_lines = 0;
                topic.add_row (row);
            }
            group.add (topic);
        }
    }
}
