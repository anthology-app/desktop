namespace Anthology {
    public class PreferencesDialog : Adw.PreferencesDialog {
        private PlaybackCoordinator coordinator;
        private Adw.PreferencesGroup music_cache_group;
        private DownloadManager? downloads;
        private Adw.PreferencesGroup history_group;
        private Adw.PreferencesGroup playback_group;
        private Adw.SwitchRow hardware_decoding;
        private Adw.SwitchRow music_normalization;
        private HelperHealth helper_health;
        private Adw.ActionRow video_helper;
        private Adw.ActionRow music_helper;
        private Adw.ActionRow sample_row;
        private Gtk.Button sample_button;
        private Cancellable? sample_cancel;
        private Adw.ActionRow backup_row;
        private Adw.SpinRow preload;
        private Adw.SwitchRow video_previews;
        private Adw.SwitchRow music_cache_enabled;
        private Adw.SpinRow music_cache_size;
        private Adw.ActionRow music_cache_usage;
        private ulong music_cache_handler;
        private Adw.PreferencesGroup community_group;
        private Adw.SwitchRow sponsorblock;
        private Adw.SwitchRow dislikes;
        private Adw.SwitchRow dearrow_titles;
        private Adw.SwitchRow dearrow_thumbnails;
        private Adw.SwitchRow sponsor_highlights;
        private Adw.ExpanderRow sponsor_options;
        private Adw.ComboRow access_preset;
        private Adw.ExpanderRow access_options;
        private Adw.SwitchRow[] access_switches = {};
        private bool updating_access;
        private HashTable<string, Adw.ComboRow> sponsor_categories = new HashTable<string, Adw.ComboRow> (str_hash, str_equal);
        private Adw.PreferencesGroup downloads_group;
        private Adw.PreferencesGroup operation_group;
        private Adw.ActionRow operation_row;
        private Cancellable? operation_cancel;
        private ulong operation_handler;
        private Adw.SwitchRow history_paused;
        private Adw.ComboRow quality;
        private Adw.ActionRow music_folder;
        private Adw.ActionRow video_folder;
        private Adw.SwitchRow remember_playback;
        private Adw.SwitchRow remember_queue;
        private Adw.PreferencesGroup memory_group;
        private Adw.ActionRow reset_row;
        private Adw.ActionRow cache_row;
        private Adw.PreferencesGroup cache_group;
        private Adw.SpinRow artwork_size;
        private Adw.SpinRow metadata_size;
        private Adw.ActionRow artwork_usage;
        private Adw.ActionRow metadata_row;
        private int saved_artwork_size = 256;
        private int saved_metadata_size = 512;
        private bool history_and_cache_loaded;
        private bool updating;
        private SyncPreferencesPage? sync_page;
        private bool stopping;
        private Cancellable cancel = new Cancellable ();
        private const int[] HEIGHTS = {144, 240, 360, 480, 720, 1080, 1440, 2160, 4320};
        public bool working { get; private set; }
        public bool checking_helpers { get; private set; }
        public bool checking_sample { get { return sample_cancel != null; } }

        public PreferencesDialog (Adw.Application app, PlaybackCoordinator coordinator, DownloadManager? downloads, Window? navigation_window = null,
                                  HelperHealth? helper_health = null) {
            this.coordinator = coordinator; this.downloads = downloads;
            this.helper_health = helper_health ?? HelperHealth.get_default ();
            closed.connect (stop);
            insert_action_group ("app", app);
            title = _("Preferences");
            content_width = 720; content_height = 640;
            search_enabled = true;
            var general_page = preferences_page ("general", _("General"), "emblem-system-symbolic");
            var playback_page = preferences_page ("playback", _("Playback"), "media-playback-start-symbolic");
            var storage_page = preferences_page ("storage", _("Storage"), "drive-harddisk-symbolic");
            var privacy_page = preferences_page ("privacy", _("Privacy"), "changes-prevent-symbolic");
            var network_page = preferences_page ("network", _("Network"), "network-workgroup-symbolic");
            network_page.add (new NetworkPreferencesGroup (coordinator.library));
            downloads_group = new Adw.PreferencesGroup (); downloads_group.title = _("Downloads");
            downloads_group.visible = downloads != null; storage_page.add (downloads_group);
            operation_group = new Adw.PreferencesGroup (); operation_group.visible = false; storage_page.add (operation_group);
            if (navigation_window != null && navigation_window.sync_host != null) {
                sync_page = new SyncPreferencesPage (navigation_window.sync_host); add (sync_page);
            }
            if (app.lookup_action ("close-to-tray") != null) {
                var behavior = new Adw.PreferencesGroup (); behavior.title = _("Window Behavior");
                var tray = new Adw.SwitchRow ();
                tray.title = _("Close to Tray");
                tray.subtitle = _("Continue playback in the system tray after the window closes");
                tray.action_name = "app.close-to-tray";
                behavior.add (tray); general_page.add (behavior);
            }
            memory_group = new Adw.PreferencesGroup (); memory_group.title = _("On Startup");
            remember_playback = new Adw.SwitchRow (); remember_playback.title = _("Remember Last Played Items");
            remember_playback.subtitle = _("Restore the last video and song, including their positions");
            remember_playback.active = coordinator.remember_playback;
            remember_queue = new Adw.SwitchRow (); remember_queue.title = _("Remember Queues");
            remember_queue.subtitle = _("Keep queued videos and songs between sessions");
            remember_queue.active = coordinator.remember_queue;
            remember_playback.notify["active"].connect (() => { if (!updating && !working) save_memory.begin (); });
            remember_queue.notify["active"].connect (() => { if (!updating && !working) save_memory.begin (); });
            memory_group.add (remember_playback); memory_group.add (remember_queue); playback_page.add (memory_group);
            var decoding_group = new Adw.PreferencesGroup (); decoding_group.title = _("Video Playback");
            hardware_decoding = new Adw.SwitchRow (); hardware_decoding.title = _("Hardware Decoding");
            hardware_decoding.subtitle = _("Use the graphics processor when available");
            hardware_decoding.update_property (Gtk.AccessibleProperty.DESCRIPTION, hardware_decoding.subtitle, -1);
            hardware_decoding.active = coordinator.hardware_acceleration;
            hardware_decoding.notify["active"].connect (() => { if (!updating && !working) save_hardware_decoding.begin (); });
            decoding_group.add (hardware_decoding); playback_page.add (decoding_group);
            var video_group = new Adw.PreferencesGroup (); video_group.title = _("Video Browsing");
            video_previews = new Adw.SwitchRow (); video_previews.title = _("Video Previews");
            video_previews.subtitle = _("Load YouTube previews on hover or keyboard focus");
            video_previews.active = HoverPreviews.get_default ().enabled;
            video_previews.notify["active"].connect (() => { if (!updating && !working) save_video_previews.begin (); });
            video_group.add (video_previews); general_page.add (video_group);
            playback_group = new Adw.PreferencesGroup (); playback_group.title = _("Music Playback");
            music_normalization = new Adw.SwitchRow ();
            music_normalization.title = _("Normalize Music Volume");
            music_normalization.subtitle = _("Balance song volume; playback may take slightly longer to start");
            music_normalization.active = coordinator.music_normalization;
            music_normalization.notify["active"].connect (() => {
                if (!updating && !working && music_normalization.active != coordinator.music_normalization) save_normalization.begin ();
            });
            coordinator.bind_property ("music-normalization", music_normalization, "active", BindingFlags.SYNC_CREATE);
            playback_group.add (music_normalization);
            preload = new Adw.SpinRow.with_range (0, 5, 1);
            preload.title = _("Songs to preload");
            preload.subtitle = _("Prepare upcoming songs; 0 turns preloading off");
            preload.value = coordinator.music_preload;
            preload.notify["value"].connect (() => { if (!updating && !working) save_preload.begin (); });
            playback_group.add (preload); playback_page.add (playback_group);
            music_cache_group = new Adw.PreferencesGroup (); music_cache_group.title = _("Music Cache");
            music_cache_group.description = _("Replay songs offline without saving a download");
            storage_page.add (music_cache_group);
            music_cache_enabled = new Adw.SwitchRow ();
            music_cache_enabled.title = _("Cache Music While Playing");
            music_cache_enabled.subtitle = _("Use cached audio when playing a song again");
            music_cache_enabled.active = coordinator.music_cache.enabled;
            music_cache_enabled.notify["active"].connect (() => { if (!updating && !working) save_music_cache.begin (); });
            music_cache_group.add (music_cache_enabled);
            music_cache_size = new Adw.SpinRow.with_range (0, 10000, 25);
            music_cache_size.title = _("Maximum cached songs");
            music_cache_size.subtitle = _("Remove older songs at this limit; 0 turns caching off");
            music_cache_size.value = coordinator.music_cache.limit_songs;
            music_cache_size.notify["value"].connect (() => { if (!updating && !working) save_music_cache.begin (); });
            music_cache_group.add (music_cache_size);
            music_cache_usage = new Adw.ActionRow (); music_cache_usage.title = _("Storage used");
            music_cache_group.add (music_cache_usage);
            var clear_music = action_row (_("Clear Music Cache…"), _("Saved downloads are kept"), "user-trash-symbolic");
            clear_music.activated.connect (() => { clear_music_cache.begin (); }); music_cache_group.add (clear_music);
            music_cache_handler = coordinator.music_cache.changed.connect (() => { if (!stopping) refresh_music_usage.begin (); });
            refresh_music_usage.begin ();
            community_group = new Adw.PreferencesGroup (); community_group.title = _("Community Services");
            sponsorblock = new Adw.SwitchRow (); sponsorblock.title = _("SponsorBlock");
            sponsorblock.subtitle = _("Skip selected segments using a partial video hash sent to sponsor.ajay.app");
            sponsorblock.active = coordinator.community.sponsorblock;
            dislikes = new Adw.SwitchRow (); dislikes.title = _("Return YouTube Dislike");
            dislikes.subtitle = _("Send video IDs to returnyoutubedislikeapi.com for estimated counts");
            dislikes.active = coordinator.community.dislikes;
            sponsorblock.notify["active"].connect (() => { if (!updating && !working) save_community.begin (); });
            dislikes.notify["active"].connect (() => { if (!updating && !working) save_community.begin (); });
            community_group.add (sponsorblock);
            sponsor_options = new Adw.ExpanderRow (); sponsor_options.title = _("SponsorBlock Categories");
            sponsor_options.subtitle = _("Choose which segments to skip");
            foreach (string category in CommunityService.ALL_CATEGORIES) {
                var row = new Adw.ComboRow ();
                row.title = SponsorMarkers.category_title (category);
                if (category == "filler") row.subtitle = _("May skip substantial parts of a video");
                row.model = new Gtk.StringList ({_("Disabled"), _("Skip Automatically"), _("Ask to Skip")});
                row.selected = category_mode (category);
                row.notify["selected"].connect (() => { if (!updating && !working) save_community.begin (); });
                sponsor_categories[category] = row; sponsor_options.add_row (row);
            }
            sponsor_highlights = new Adw.SwitchRow (); sponsor_highlights.title = _("Show Highlight Button");
            sponsor_highlights.subtitle = _("Jump to a community-marked highlight");
            sponsor_highlights.active = coordinator.community.highlights;
            sponsor_highlights.notify["active"].connect (() => { if (!updating && !working) save_community.begin (); });
            sponsor_options.add_row (sponsor_highlights);
            sponsorblock.bind_property ("active", sponsor_options, "sensitive", BindingFlags.SYNC_CREATE);
            community_group.add (sponsor_options); community_group.add (dislikes);
            dearrow_titles = new Adw.SwitchRow (); dearrow_titles.title = _("DeArrow Titles");
            dearrow_titles.subtitle = _("Use community titles; send a partial video hash to sponsor.ajay.app");
            dearrow_titles.active = coordinator.community.dearrow_titles;
            dearrow_thumbnails = new Adw.SwitchRow (); dearrow_thumbnails.title = _("DeArrow Thumbnails");
            dearrow_thumbnails.subtitle = _("Use community images; send video IDs and timestamps to dearrow-thumb.ajay.app");
            dearrow_thumbnails.active = coordinator.community.dearrow_thumbnails;
            dearrow_titles.notify["active"].connect (() => { if (!updating && !working) save_community.begin (); });
            dearrow_thumbnails.notify["active"].connect (() => { if (!updating && !working) save_community.begin (); });
            community_group.add (dearrow_titles); community_group.add (dearrow_thumbnails); privacy_page.add (community_group);
            music_folder = action_row (_("Music download folder"), downloads == null ? "" : downloads.destination_for ("audio"), "folder-symbolic");
            video_folder = action_row (_("Video download folder"), downloads == null ? "" : downloads.destination_for ("video"), "folder-symbolic");
            music_folder.use_markup = video_folder.use_markup = false;
            music_folder.activated.connect (() => { choose_folder.begin ("audio"); });
            video_folder.activated.connect (() => { choose_folder.begin ("video"); });
            downloads_group.add (music_folder); downloads_group.add (video_folder);
            quality = new Adw.ComboRow (); quality.title = _("Maximum video quality");
            quality.model = new Gtk.StringList ({"144p", "240p", "360p", "480p", "720p", "1080p", "1440p", "2160p", "4320p"});
            if (downloads != null) for (uint i = 0; i < HEIGHTS.length; i++) if (HEIGHTS[i] == downloads.height) quality.selected = i;
            quality.notify["selected"].connect (() => { if (!updating && !working) save_quality.begin (); });
            downloads_group.add (quality);
            var verify = action_row (_("Verify Downloaded Files"), _("Find missing or changed files"), "anthology-verified-symbolic");
            verify.activated.connect (() => { verify_downloads.begin (); });
            downloads_group.add (verify);
            operation_row = new Adw.ActionRow (); operation_row.title = _("Download Operation");
            var cancel_operation = new Gtk.Button.with_label (_("Cancel")); cancel_operation.valign = Gtk.Align.CENTER;
            cancel_operation.clicked.connect (() => { if (operation_cancel != null) operation_cancel.cancel (); });
            operation_row.add_suffix (cancel_operation); operation_group.add (operation_row);
            if (downloads != null) operation_handler = downloads.operation_progress.connect ((operation, completed, total) => {
                if (!stopping && operation_cancel != null)
                    operation_row.subtitle = operation == "move" ?
                        ngettext ("%d of %d file processed", "%d of %d files processed", (ulong) total).printf (completed, total) :
                        ngettext ("%d of %d file checked", "%d of %d files checked", (ulong) total).printf (completed, total);
            });

            history_group = new Adw.PreferencesGroup (); history_group.title = _("Plays");
            history_paused = new Adw.SwitchRow (); history_paused.title = _("Pause Playback History");
            history_paused.subtitle = _("Stop recording plays and positions; keep existing history");
            history_paused.notify["active"].connect (() => { if (!updating && !working) save_history_setting.begin (); });
            history_group.add (history_paused);
            var clear = action_row (_("Clear Playback History…"), "", "user-trash-symbolic");
            clear.activated.connect (() => { clear_history.begin (); }); history_group.add (clear); privacy_page.add (history_group);
            privacy_page.add (new SearchPreferencesGroup (coordinator.library));
            if (navigation_window != null && navigation_window.mcp_server != null)
                privacy_page.add (mcp_preferences (navigation_window.mcp_server));

            var privacy = new Adw.PreferencesGroup (); privacy.title = _("Local Data");
            reset_row = action_row (_("Reset Recommendations…"), _("Reset hidden-item choices and refresh suggestions"), "user-trash-symbolic");
            reset_row.activated.connect (() => { reset_recommendations.begin (); }); privacy.add (reset_row);
            privacy_page.add (privacy);
            cache_group = new Adw.PreferencesGroup (); cache_group.title = _("Images and Browsing Data");
            artwork_size = new Adw.SpinRow.with_range (0, 10000, 25);
            artwork_size.title = _("Maximum cached images");
            artwork_size.subtitle = _("Cached songs and downloads keep their artwork. Set to 0 to keep images in memory only.");
            artwork_size.value = saved_artwork_size;
            artwork_size.notify["value"].connect (() => { if (!updating && !working) save_cache_sizes.begin (); });
            cache_group.add (artwork_size);
            metadata_size = new Adw.SpinRow.with_range (128, 8192, 128);
            metadata_size.title = _("Maximum cached browsing items");
            metadata_size.subtitle = _("Limit saved browsing results; library items and downloads are kept");
            metadata_size.value = saved_metadata_size;
            metadata_size.notify["value"].connect (() => { if (!updating && !working) save_cache_sizes.begin (); });
            cache_group.add (metadata_size);
            artwork_usage = new Adw.ActionRow (); artwork_usage.title = _("Image storage"); cache_group.add (artwork_usage);
            cache_row = action_row (_("Clear Image Cache…"), _("Images load again when needed"), "user-trash-symbolic");
            cache_row.activated.connect (() => { clear_artwork.begin (); }); cache_group.add (cache_row);
            metadata_row = action_row (_("Clear Browsing Cache…"), "", "user-trash-symbolic");
            metadata_row.activated.connect (() => { clear_metadata.begin (); }); cache_group.add (metadata_row);
            storage_page.add (cache_group);
            var backups = new Adw.PreferencesGroup (); backups.title = _("Library Backup");
            backup_row = action_row (_("Back Up or Restore…"), "", "document-save-symbolic");
            backup_row.activated.connect (() => { if (!working && !stopping) new BackupDialog (coordinator.library).present (this); });
            backups.add (backup_row); storage_page.add (backups);
            var diagnostics_group = new Adw.PreferencesGroup (); diagnostics_group.title = _("Troubleshooting");
            video_helper = new Adw.ActionRow (); video_helper.title = _("Video Helper"); video_helper.use_markup = false;
            music_helper = new Adw.ActionRow (); music_helper.title = _("Music Helper"); music_helper.use_markup = false;
            video_helper.subtitle = music_helper.subtitle = _("Checking…");
            video_helper.subtitle_lines = music_helper.subtitle_lines = 0;
            video_helper.focusable = music_helper.focusable = true;
            diagnostics_group.add (video_helper); diagnostics_group.add (music_helper);
            sample_row = new Adw.ActionRow ();
            sample_row.title = _("Public Playback Check"); sample_row.use_markup = false;
            sample_row.subtitle = _("Contact YouTube and play a public sample silently.");
            sample_row.subtitle_lines = 0;
            sample_button = new Gtk.Button.with_label (_("Run Check"));
            sample_button.valign = Gtk.Align.CENTER;
            sample_button.clicked.connect (() => {
                if (sample_cancel == null) check_sample.begin ();
                else { sample_button.sensitive = false; sample_cancel.cancel (); }
            });
            sample_row.add_suffix (sample_button);
            diagnostics_group.add (sample_row); general_page.add (diagnostics_group);
            map.connect (() => { check_helpers.begin (); });
            if (this.helper_health.cached_report != null) apply_helper_report (this.helper_health.cached_report);
            load_history_setting.begin ();
        }

        private async void save_normalization () {
            if (working || stopping) return;
            lock_controls (true);
            try { yield coordinator.configure_music_normalization (music_normalization.active); }
            catch (Error e) {
                updating = true; music_normalization.active = coordinator.music_normalization; updating = false;
                if (!stopping) add_toast (new Adw.Toast (_("Could not change music volume normalization")));
            } finally { lock_controls (false); }
        }

        private async void save_hardware_decoding () {
            if (working || stopping) return;
            lock_controls (true);
            try { yield coordinator.configure_hardware (hardware_decoding.active); }
            catch (Error e) {
                updating = true; hardware_decoding.active = coordinator.hardware_acceleration; updating = false;
                if (!stopping) add_toast (new Adw.Toast (_("Could not save hardware decoding preference")));
            } finally { lock_controls (false); }
        }

        private async void check_helpers () {
            if (checking_helpers || stopping) return;
            if (helper_health.cached_report != null) { apply_helper_report (helper_health.cached_report); return; }
            checking_helpers = true;
            // Dependency inspection is independent of settings and cache work.
            // Closing Preferences cancels an unfinished check.
            video_helper.subtitle = music_helper.subtitle = _("Checking…");
            try {
                var report = yield helper_health.check_cached (cancel);
                if (stopping) return;
                apply_helper_report (report);
            } catch (IOError.CANCELLED e) {
            } catch (Error e) {
                if (!stopping) {
                    video_helper.subtitle = music_helper.subtitle = _("Could not check playback helpers. Restart Anthology to retry.");
                    video_helper.add_css_class ("error"); music_helper.add_css_class ("error");
                }
            } finally { checking_helpers = false; }
        }

        private void apply_helper_report (HelperHealthResult report) {
            video_helper.subtitle = report.video; music_helper.subtitle = report.music;
            video_helper.remove_css_class ("error"); music_helper.remove_css_class ("error");
            if (!report.video_ready) video_helper.add_css_class ("error");
            if (!report.music_ready) music_helper.add_css_class ("error");
        }

        private async void check_sample () {
            if (stopping || sample_cancel != null) return;
            var token = new Cancellable ();
            sample_cancel = token;
            sample_row.remove_css_class ("error");
            sample_row.update_state (Gtk.AccessibleState.BUSY, true, -1);
            sample_row.subtitle = _("Checking public playback…");
            sample_button.label = _("Cancel");
            try {
                var result = yield helper_health.check_sample (token);
                if (stopping) return;
                sample_row.subtitle = result.description ();
                if (result != PlaybackSampleResult.PLAYABLE) sample_row.add_css_class ("error");
            } catch (Error e) {
                if (!stopping) sample_row.subtitle = _("Playback check canceled.");
            } finally {
                sample_cancel = null;
                if (!stopping) {
                    sample_row.update_state (Gtk.AccessibleState.BUSY, false, -1);
                    sample_button.label = _("Run Check");
                    sample_button.sensitive = true;
                }
            }
        }

        public void show_helper_diagnostics () {
            visible_page_name = "general";
            open_helper_diagnostics.begin ();
        }

        private async void open_helper_diagnostics () {
            while (!video_helper.get_mapped () && !stopping) {
                Timeout.add (10, () => { open_helper_diagnostics.callback (); return Source.REMOVE; }); yield;
            }
            if (stopping) return;
            video_helper.grab_focus ();
        }

        private async void save_video_previews () {
            lock_controls (true);
            bool enabled = video_previews.active;
            try {
                yield coordinator.library.run ((r) => { r.state.set_setting ("video_previews", enabled ? "true" : "false"); }, cancel);
                HoverPreviews.get_default ().enabled = enabled;
            } catch (Error e) {
                updating = true; video_previews.active = HoverPreviews.get_default ().enabled; updating = false;
                if (!stopping) add_toast (new Adw.Toast (_("Could not save video preview preference")));
            } finally { lock_controls (false); }
        }

        private async void refresh_music_usage () {
            try {
                var usage = yield coordinator.music_cache.usage ();
                if (!stopping) music_cache_usage.subtitle = coordinator.music_cache.available ?
                    ngettext ("%s used · %d song", "%s used · %d songs", (ulong) usage.songs).printf (GLib.format_size ((uint64) usage.bytes), usage.songs) :
                    _("Music caching is unavailable");
            } catch (Error ignored) {}
        }

        private async void save_music_cache () {
            lock_controls (true);
            try {
                yield coordinator.configure_music_cache (music_cache_enabled.active, (int) music_cache_size.value);
                yield refresh_music_usage ();
            } catch (Error e) {
                updating = true;
                music_cache_enabled.active = coordinator.music_cache.enabled; music_cache_size.value = coordinator.music_cache.limit_songs;
                updating = false;
                add_toast (new Adw.Toast (_("Could not update music cache preferences")));
            } finally { lock_controls (false); }
        }

        private async void clear_music_cache () {
            lock_controls (true);
            try {
                if (!(yield confirm_clear (_("Clear Music Cache?"), _("Remove cached music. Audio in use is kept until it is no longer needed.\n\nSaved downloads are kept."), _("Clear Cache")))) return;
                yield coordinator.configure_music_cache (coordinator.music_cache.enabled, coordinator.music_cache.limit_songs, true);
                yield refresh_music_usage ();
                add_toast (new Adw.Toast (_("Music cache cleared")));
            } catch (Error e) { add_toast (new Adw.Toast (_("Could not clear music cache"))); }
            finally { lock_controls (false); }
        }

        private Adw.PreferencesGroup mcp_preferences (McpServer server) {
            var group = new Adw.PreferencesGroup ();
            group.title = _("MCP Server");
            var help = new Gtk.Button.with_label (_("Help"));
            help.valign = Gtk.Align.CENTER;
            group.header_suffix = help;
            help.clicked.connect (show_mcp_help);
            var toggle = new Adw.SwitchRow ();
            toggle.title = _("Enable MCP Server");
            toggle.subtitle = _("Local clients can browse your library and see current playback. They may share results with a model provider.");
            toggle.update_property (Gtk.AccessibleProperty.DESCRIPTION, toggle.subtitle, -1);
            group.add (toggle);
            server.bind_property ("enabled", toggle, "active", BindingFlags.SYNC_CREATE);
            server.bind_property ("changing", toggle, "sensitive", BindingFlags.SYNC_CREATE | BindingFlags.INVERT_BOOLEAN);
            toggle.notify["active"].connect (() => {
                if (toggle.active == server.enabled || server.changing) return;
                bool enable = toggle.active;
                server.configure.begin (enable, (obj, result) => {
                    try { server.configure.end (result); }
                    catch (Error e) {
                        toggle.active = server.enabled;
                        if (!stopping) add_toast (new Adw.Toast (enable ? _("Could not enable the MCP server") :
                            _("The MCP server stopped, but its setting could not be saved")));
                    }
                });
            });
            access_preset = new Adw.ComboRow ();
            access_preset.title = _("Client Access");
            access_preset.model = new Gtk.StringList ({_("Read Only"), _("Playback Control"), _("Full Access"), _("Custom")});
            access_preset.use_subtitle = true;
            group.add (access_preset);
            access_options = new Adw.ExpanderRow ();
            access_options.title = _("Permissions");
            access_options.subtitle = _("Changes disconnect all clients. Reconnect to use the new permissions.");
            access_options.update_property (Gtk.AccessibleProperty.DESCRIPTION, access_options.subtitle, -1);
            group.add (access_options);
            string[] titles = {_("Control Playback"), _("Edit Library"), _("Manage Downloads"), _("Access History")};
            string[] details = {_("Play media, change settings for playback, and edit queues"),
                _("Change likes, follows, and playlists"), _("Read downloads and manage jobs in your configured folders"),
                _("Read viewing and listening history and use personalized recommendations")};
            for (int i = 0; i < titles.length; i++) {
                var row = new Adw.SwitchRow ();
                row.title = titles[i]; row.subtitle = details[i];
                row.update_property (Gtk.AccessibleProperty.DESCRIPTION, details[i], -1);
                access_options.add_row (row);
                access_switches += row;
                row.notify["active"].connect (() => {
                    if (updating_access || server.changing) return;
                    int mask = 0;
                    for (int j = 0; j < access_switches.length; j++)
                        if (access_switches[j].active) mask |= 1 << j;
                    save_access.begin (server, mask);
                });
            }
            server.bind_property ("changing", access_preset, "sensitive", BindingFlags.SYNC_CREATE | BindingFlags.INVERT_BOOLEAN);
            server.bind_property ("changing", access_options, "sensitive", BindingFlags.SYNC_CREATE | BindingFlags.INVERT_BOOLEAN);
            refresh_access (server.permissions);
            access_preset.notify["selected"].connect (() => {
                if (updating_access || server.changing) return;
                if (access_preset.selected == 3) { access_options.expanded = true; return; }
                save_access.begin (server, access_preset.selected == 2 ? McpServer.FULL :
                    access_preset.selected == 1 ? McpServer.PLAYBACK : 0);
            });
            var command = new Adw.EntryRow ();
            command.title = _("Connection Command");
            command.text = mcp_command ();
            command.editable = false;
            var copy = BrowsePane.icon_button ("edit-copy-symbolic", _("Copy Connection Command"));
            copy.valign = Gtk.Align.CENTER;
            copy.clicked.connect (() => {
                get_clipboard ().set_text (command.text);
                add_toast (new Adw.Toast (_("MCP command copied")));
            });
            command.add_suffix (copy);
            group.add (command);
            return group;
        }

        private void refresh_access (int mask) {
            updating_access = true;
            access_preset.selected = mask == 0 ? 0 : mask == McpServer.PLAYBACK ? 1 : mask == McpServer.FULL ? 2 : 3;
            for (int i = 0; i < access_switches.length; i++)
                access_switches[i].active = (mask & (1 << i)) != 0;
            updating_access = false;
        }

        private async void save_access (McpServer server, int mask) {
            try { yield server.set_permissions (mask); }
            catch (Error e) {
                if (!stopping) add_toast (new Adw.Toast (_("Could not save client permissions")));
            }
            refresh_access (server.permissions);
        }

        private static string mcp_command () {
            if (!Config.INSTALLED_HELPERS) {
                try { return Shell.quote (FileUtils.read_link ("/proc/self/exe")) + " --mcp"; }
                catch (FileError e) {}
            }
            return "anthology --mcp";
        }

        private void show_mcp_help () {
            var dialog = new Adw.AlertDialog (_("Connect an MCP Client"),
                _("Keep Anthology open. Add a local stdio server in your client and use the connection command. If asked separately, use the Anthology executable with --mcp as its argument.\n\nClients can send library and history results to their model provider."));
            dialog.add_response ("close", _("Close"));
            dialog.default_response = dialog.close_response = "close";
            dialog.present (this);
        }

        private Adw.PreferencesPage preferences_page (string name, string title, string icon) {
            var page = new Adw.PreferencesPage ();
            page.name = name; page.title = title; page.icon_name = icon;
            add (page);
            return page;
        }

        public void stop () {
            if (sync_page != null) sync_page.stop ();
            stopping = true; cancel.cancel (); can_close = true;
            if (sample_cancel != null) sample_cancel.cancel ();
            if (operation_cancel != null) operation_cancel.cancel ();
            if (downloads != null && operation_handler != 0) { downloads.disconnect (operation_handler); operation_handler = 0; }
            if (music_cache_handler != 0) { coordinator.music_cache.disconnect (music_cache_handler); music_cache_handler = 0; }
        }

        private Adw.ActionRow action_row (string title, string subtitle, string icon) {
            var row = new Adw.ActionRow ();
            row.title = title; row.subtitle = subtitle; row.activatable = true;
            row.add_suffix (new Gtk.Image.from_icon_name (icon));
            return row;
        }

        private void lock_controls (bool value) {
            working = value;
            can_close = !value;
            music_cache_group.sensitive = !value;
            video_previews.sensitive = hardware_decoding.sensitive = backup_row.sensitive = !value;
            history_group.sensitive = cache_group.sensitive = history_and_cache_loaded && !value;
            memory_group.sensitive = community_group.sensitive = playback_group.sensitive = downloads_group.sensitive = !value;
            reset_row.sensitive = !value && coordinator.recommendations != null;
        }

        private async void load_history_setting () {
            lock_controls (true);
            try {
                bool paused = false;
                yield coordinator.library.run ((r) => {
                    paused = r.activity.history_paused ();
                    saved_artwork_size = int.parse (r.state.setting ("artwork_cache_images"));
                    saved_metadata_size = r.state.cache_limit ();
                });
                updating = true; history_paused.active = paused;
                artwork_size.value = saved_artwork_size; metadata_size.value = saved_metadata_size; updating = false;
                history_and_cache_loaded = true;
                yield refresh_cache_usage ();
            } catch (Error e) {
                add_toast (new Adw.Toast (history_and_cache_loaded ? _("Could not load cache usage") :
                    _("Could not load history and cache preferences")));
            }
            finally { lock_controls (false); }
        }

        private async void refresh_cache_usage () throws Error {
            var usage = yield ArtworkCache.usage ();
            artwork_usage.subtitle = ngettext ("%s used · %d image", "%s used · %d images", (ulong) usage.images).printf (
                GLib.format_size ((uint64) usage.bytes), usage.images);
            int count = 0;
            yield coordinator.library.run ((r) => { count = r.state.cache_count (); });
            metadata_row.subtitle = ngettext ("%d cached browsing item", "%d cached browsing items", (ulong) count).printf (count);
        }

        private async void save_cache_sizes () {
            lock_controls (true);
            int artwork = (int) artwork_size.value, metadata = (int) metadata_size.value;
            try {
                yield coordinator.library.run ((r) => {
                    r.state.set_setting ("artwork_cache_images", artwork.to_string ());
                    r.state.set_setting ("metadata_cache_entries", metadata.to_string ());
                });
                saved_artwork_size = artwork; saved_metadata_size = metadata;
                yield ArtworkCache.configure (artwork);
                yield refresh_cache_usage ();
            } catch (Error e) {
                updating = true; artwork_size.value = saved_artwork_size; metadata_size.value = saved_metadata_size; updating = false;
                add_toast (new Adw.Toast (_("Could not update cache preferences")));
            } finally { lock_controls (false); }
        }

        private async void clear_metadata () {
            if (working || stopping) return;
            lock_controls (true);
            try {
                if (!(yield confirm_clear (_("Clear Browsing Cache?"),
                    _("Remove cached suggestions and subscription feeds. Earlier metadata can remain in the local sync journal.\n\nLibrary items, history, downloads, and recommendation feedback are kept."),
                    _("Clear Cache")))) return;
                if (coordinator.recommendations != null) yield coordinator.recommendations.clear_cache ();
                else yield coordinator.library.run ((r) => { r.state.clear_cache (); });
                yield refresh_cache_usage ();
                add_toast (new Adw.Toast (_("Browsing cache cleared")));
            } catch (Error e) { add_toast (new Adw.Toast (_("Could not clear browsing cache"))); }
            finally { lock_controls (false); }
        }

        private async void save_history_setting () {
            bool enabled = history_paused.active;
            lock_controls (true);
            try {
                yield coordinator.library.run ((r) => { r.state.set_setting ("playback_history_paused", enabled ? "true" : "false"); });
            } catch (Error e) {
                updating = true; history_paused.active = !enabled; updating = false;
                add_toast (new Adw.Toast (_("Could not save history preferences")));
            } finally { lock_controls (false); }
        }

        private async void save_memory () {
            lock_controls (true);
            try { yield coordinator.configure_memory (remember_playback.active, remember_queue.active); }
            catch (Error e) {
                updating = true;
                remember_playback.active = coordinator.remember_playback; remember_queue.active = coordinator.remember_queue;
                updating = false; add_toast (new Adw.Toast (_("Could not save playback memory preferences")));
            } finally { lock_controls (false); }
        }

        private async void choose_folder (string variant) {
            if (working || stopping || downloads == null) return;
            lock_controls (true);
            try {
                var chooser = new Gtk.FileDialog ();
                chooser.title = variant == "audio" ? _("Choose Music Download Folder") : _("Choose Video Download Folder");
                string current_folder = downloads.destination_for (variant);
                File? initial_folder = null;
                // A not-yet-used default folder may not exist. Portals ignore
                // nonexistent initial folders and open an unrelated location.
                yield Storage.FileSafety.run (() => {
                    // An unavailable old location must not prevent choosing a replacement.
                    if (DirUtils.create_with_parents (current_folder, 0700) != 0) return;
                    try { Storage.FileSafety.directory_identity (current_folder); }
                    catch (Error ignored) { return; }
                    initial_folder = File.new_for_path (current_folder);
                }, cancel);
                if (stopping) return;
                if (initial_folder != null) chooser.initial_folder = initial_folder;
                var selected = yield chooser.select_folder (get_root () as Gtk.Window, cancel);
                string? path = yield Storage.FileSafety.path_async (selected, cancel);
                if (path == null || stopping || path == downloads.destination_for (variant)) return;
                var confirmation = new Adw.AlertDialog (_("Change Download Folder?"),
                    _("Move downloads to the new folder. Files moved or changed outside Anthology stay where they are."));
                confirmation.add_response ("cancel", _("Cancel")); confirmation.add_response ("move", _("Change Folder"));
                confirmation.default_response = "move"; confirmation.close_response = "cancel";
                confirmation.set_response_appearance ("move", Adw.ResponseAppearance.SUGGESTED);
                if ((yield confirmation.choose (this, cancel)) != "move" || stopping) return;
                add_toast (new Adw.Toast (_("Moving downloads…")));
                operation_cancel = new Cancellable (); operation_row.title = _("Moving downloads…");
                operation_row.subtitle = _("Preparing files…"); operation_group.visible = true; can_close = true;
                yield downloads.change_destination (variant, path, operation_cancel);
                music_folder.subtitle = downloads.destination_for ("audio"); video_folder.subtitle = downloads.destination_for ("video");
                add_toast (new Adw.Toast (_("Download folder updated")));
            } catch (Gtk.DialogError.DISMISSED e) {
            } catch (IOError.CANCELLED e) {
            } catch (Error e) {
                PlaybackCoordinator.diagnostic (e);
                add_toast (new Adw.Toast (_("Could not move downloads. Check free space and folder permissions.")));
            } finally { operation_cancel = null; operation_group.visible = false; lock_controls (false); }
        }

        private async void verify_downloads () {
            if (working || stopping || downloads == null) return;
            lock_controls (true);
            string result = _("File check complete");
            ulong handler = downloads.message.connect ((text) => { result = text; });
            add_toast (new Adw.Toast (_("Checking downloaded files…")));
            try {
                operation_cancel = new Cancellable (); operation_row.title = _("Checking downloaded files…");
                operation_row.subtitle = _("Preparing files…"); operation_group.visible = true; can_close = true;
                yield downloads.verify_files (operation_cancel);
                if (!stopping) add_toast (new Adw.Toast (result));
            } catch (IOError.CANCELLED e) {
                if (!stopping) add_toast (new Adw.Toast (_("File check canceled")));
            } catch (Error e) {
                PlaybackCoordinator.diagnostic (e);
                if (!stopping) add_toast (new Adw.Toast (_("Could not check downloaded files")));
            } finally { operation_cancel = null; operation_group.visible = false; downloads.disconnect (handler); lock_controls (false); }
        }

        private async void save_preload () {
            int count = (int) preload.value;
            lock_controls (true);
            try { yield coordinator.configure_music_preload (count); }
            catch (Error e) {
                updating = true; preload.value = coordinator.music_preload; updating = false;
                add_toast (new Adw.Toast (_("Could not save preload preference")));
            } finally { lock_controls (false); }
        }

        private uint category_mode (string category) {
            return category in coordinator.community.manual_categories ? 2 :
                category in coordinator.community.skip_categories ? 1 : 0;
        }

        private async void save_community () {
            lock_controls (true);
            try {
                string[] categories = {}, manual = {};
                foreach (string category in CommunityService.ALL_CATEGORIES) {
                    uint selected = sponsor_categories[category].selected;
                    if (selected > 0) categories += category;
                    if (selected == 2) manual += category;
                }
                yield coordinator.community.configure (sponsorblock.active, dislikes.active, categories,
                    sponsor_highlights.active, dearrow_titles.active, dearrow_thumbnails.active, manual);
            }
            catch (Error e) {
                updating = true;
                sponsorblock.active = coordinator.community.sponsorblock; dislikes.active = coordinator.community.dislikes;
                dearrow_titles.active = coordinator.community.dearrow_titles;
                dearrow_thumbnails.active = coordinator.community.dearrow_thumbnails;
                sponsor_highlights.active = coordinator.community.highlights;
                foreach (string category in CommunityService.ALL_CATEGORIES)
                    sponsor_categories[category].selected = category_mode (category);
                updating = false;
                add_toast (new Adw.Toast (_("Could not save community service preferences")));
            } finally { lock_controls (false); }
        }

        private async void save_quality () {
            if (downloads == null || quality.selected >= HEIGHTS.length) return;
            lock_controls (true);
            try { yield downloads.preferences (HEIGHTS[quality.selected]); }
            catch (Error e) {
                updating = true;
                for (uint i = 0; i < HEIGHTS.length; i++) if (HEIGHTS[i] == downloads.height) quality.selected = i;
                updating = false; add_toast (new Adw.Toast (_("Could not save download quality")));
            } finally { lock_controls (false); }
        }

        private async void clear_history () {
            if (working || stopping) return;
            lock_controls (true);
            var confirmation = new Adw.AlertDialog (_("Clear Playback History?"),
                _("Clear plays and saved positions, including shared copies at the next sync. The local recovery journal keeps earlier activity even with sync off."));
            confirmation.add_response ("cancel", _("Cancel")); confirmation.add_response ("clear", _("Clear History"));
            confirmation.default_response = confirmation.close_response = "cancel";
            confirmation.set_response_appearance ("clear", Adw.ResponseAppearance.DESTRUCTIVE);
            try {
                string response = yield confirmation.choose (this, cancel);
                if (response != "clear" || stopping) return;
                yield coordinator.clear_history ();
                add_toast (new Adw.Toast (_("Playback history cleared")));
            } catch (Error e) { add_toast (new Adw.Toast (_("Could not clear playback history"))); }
            finally { lock_controls (false); }
        }

        private async void reset_recommendations () {
            if (working || stopping || coordinator.recommendations == null) return;
            lock_controls (true);
            try {
                if (!(yield confirm_clear (_("Reset Recommendations?"),
                    _("Show hidden items again and rebuild Video and Music suggestions."),
                    _("Reset Recommendations")))) return;
                yield coordinator.recommendations.reset ();
                add_toast (new Adw.Toast (_("Recommendations reset")));
            } catch (Error e) {
                PlaybackCoordinator.diagnostic (e); add_toast (new Adw.Toast (_("Could not reset recommendations")));
            } finally { lock_controls (false); }
        }

        private async bool confirm_clear (string heading, string body, string action) throws Error {
            var confirmation = new Adw.AlertDialog (heading, body);
            confirmation.add_response ("cancel", _("Cancel")); confirmation.add_response ("clear", action);
            confirmation.default_response = confirmation.close_response = "cancel";
            confirmation.set_response_appearance ("clear", Adw.ResponseAppearance.DESTRUCTIVE);
            return (yield confirmation.choose (this, cancel)) == "clear" && !stopping;
        }

        private async void clear_artwork () {
            if (working || stopping) return;
            lock_controls (true);
            try {
                if (!(yield confirm_clear (_("Clear Image Cache?"),
                    _("Thumbnails and covers will reload as needed."),
                    _("Clear Cache")))) return;
                yield ArtworkCache.clear (); yield refresh_cache_usage ();
                add_toast (new Adw.Toast (_("Image cache cleared")));
            }
            catch (Error e) { add_toast (new Adw.Toast (_("Could not clear image cache"))); }
            finally { lock_controls (false); }
        }
    }
}
