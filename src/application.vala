namespace Anthology {
    public class Application : Adw.Application {
        private Window? window;
        private WelcomeDialog? welcome;
        private Adw.ApplicationWindow? startup_window;
        private Storage.Library? library;
        private PlaybackCoordinator? coordinator;
        private MpvBackend? backend;
        private LibraryService? saved_content;
        private DownloadManager? downloads;
        private DesktopIntegration? desktop;
        private SyncHost? sync_host;
        private McpServer? mcp_server;
        private SimpleAction tray_setting;
        private uint shutdown_deadline;
        private bool initializing;
        private bool closing;
        private Cancellable cancel = new Cancellable ();
        private uint interrupt;
        private uint terminate;
        private LinkTarget[] pending_links = {};
        private string? pending_link_error;
        private bool opening_links;
        private ulong proxy_handler;
        private uint64 proxy_retry_generation;
        private int proxy_retries;
        private const int MAX_PENDING_LINKS = 32;

        public Application () { Object (application_id: "com.vysp3r.Anthology", flags: ApplicationFlags.HANDLES_OPEN); }

        protected override void startup () {
            base.startup ();
            Gtk.IconTheme.get_for_display (Gdk.Display.get_default ()).add_resource_path ("/com/vysp3r/Anthology/icons");
            Gtk.Window.set_default_icon_name ("com.vysp3r.Anthology");
            var css = new Gtk.CssProvider ();
            css.load_from_resource ("/com/vysp3r/Anthology/style.css");
            Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
            var quit_action = new SimpleAction ("quit", null);
            quit_action.activate.connect (() => { finish.begin (); });
            add_action (quit_action);
            tray_setting = new SimpleAction.stateful ("close-to-tray", null, new Variant.boolean (false));
            tray_setting.set_enabled (false);
            tray_setting.change_state.connect ((state) => { save_tray_setting.begin (state.get_boolean ()); });
            add_action (tray_setting);
            set_accels_for_action ("app.quit", {"<Control>q"});
            interrupt = Unix.signal_add (Posix.Signal.INT, () => { finish.begin (); return Source.CONTINUE; });
            terminate = Unix.signal_add (Posix.Signal.TERM, () => { finish.begin (); return Source.CONTINUE; });
        }

        protected override void activate () {
            if (closing) return;
            if (window != null) { window.present (); if (!initializing) open_pending_links.begin (); return; }
            if (startup_window != null) { startup_window.present (); return; }
            startup_window = new Adw.ApplicationWindow (this);
            startup_window.title = _("Anthology");
            startup_window.set_default_size (600, 450);
            var status = new Adw.StatusPage ();
            status.title = _("Opening your library…");
            status.icon_name = "com.vysp3r.Anthology";
            startup_window.content = status;
            startup_window.close_request.connect (() => { finish.begin (); return true; });
            startup_window.present ();
            initialize.begin (status);
        }

        protected override void open (File[] files, string hint) {
            if (closing) return;
            int examined = 0;
            foreach (var file in files) {
                if (++examined > MAX_PENDING_LINKS || pending_links.length >= MAX_PENDING_LINKS) {
                    pending_link_error = _("Too many links opened at once. Open fewer links and try again.");
                    break;
                }
                try { pending_links += LinkTarget.parse (file.get_uri ()); }
                catch (LinkError e) { pending_link_error = e.message; }
            }
            activate ();
        }

        private async void open_pending_links () {
            if (opening_links || initializing || closing || window == null) return;
            opening_links = true;
            try {
                while (!closing && pending_links.length > 0) {
                    while (!closing && coordinator.busy) {
                        Timeout.add (20, () => { open_pending_links.callback (); return Source.REMOVE; }); yield;
                    }
                    if (closing) break;
                    var target = pending_links[0];
                    pending_links = pending_links[1:pending_links.length];
                    yield window.open_link (target);
                }
                if (!closing && pending_link_error != null) {
                    window.show_link_error (pending_link_error);
                    pending_link_error = null;
                }
            } finally { opening_links = false; }
        }

        private async void initialize (Adw.StatusPage status) {
            initializing = true;
            try {
                library = yield Storage.Library.open (null, cancel);
                yield NetworkProxy.restore (library, cancel);
                int artwork_images = 256; bool previews = true; bool sidebar_hidden = false; bool theater_mode = false;
                bool show_welcome = false;
                yield library.run ((r) => {
                    artwork_images = int.parse (r.state.setting ("artwork_cache_images"));
                    sidebar_hidden = r.state.setting ("navigation_rail") == "true";
                    previews = r.state.setting ("video_previews") == "true";
                    theater_mode = r.state.setting ("theater_mode") == "true";
                    show_welcome = r.state.setting ("welcome_seen") != "true";
                }, cancel);
                HoverPreviews.get_default ().enabled = previews;
                if (closing) return;
                backend = new MpvBackend ();
                var helper = new HelperProvider ();
                helper.snapshot_library = library;
                var provider = new MusicFallbackProvider (library, helper);
                coordinator = new PlaybackCoordinator (library, provider, backend);
                yield coordinator.prepare_preloading ();
                yield coordinator.music_cache.track_artwork (library);
                downloads = new DownloadManager (library);
                yield downloads.track_artwork ();
                yield ArtworkCache.configure (artwork_images);
                coordinator.recommendations = new RecommendationService (library, provider);
                yield coordinator.restore ();
                proxy_handler = NetworkProxy.get_default ().changed.connect (() => {
                    retry_proxy.begin (++proxy_retry_generation);
                });
                if (closing) return;
                saved_content = new LibraryService (library, provider);
                coordinator.recommendations.subscriptions = saved_content;
                sync_host = new SyncHost (library);
                sync_host.incoming_committed.connect (() => { if (!closing) saved_content.notify_remote_commit (); });
                yield downloads.start ();
                if (closing) return;
                saved_content.downloads = downloads;
                saved_content.changed.connect (() => {
                    if (saved_content.change_category < 0 || saved_content.change_category == 3) downloads.refresh ();
                    if (saved_content.change_category < 0 || saved_content.change_category == 0 || saved_content.change_category == 3)
                        coordinator.recommendations.changed ();
                });
                window = new Window (this, coordinator, provider, backend.view, saved_content, sidebar_hidden, theater_mode);
                window.sync_host = sync_host;
                mcp_server = new McpServer (coordinator, provider, saved_content, downloads);
                window.mcp_server = mcp_server;
                try { yield mcp_server.restore (cancel); }
                catch (Error e) { if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e); }
                yield window.restore_window_state ();
                if (closing) return;
                saved_content.start ();
                window.close_requested.connect (() => {
                    if (desktop != null && desktop.should_hide ()) window.visible = false;
                    else finish.begin ();
                });
                try {
                    desktop = new DesktopIntegration (library, coordinator, get_dbus_connection ());
                    desktop.show_requested.connect (() => { if (!closing) activate (); });
                    desktop.quit_requested.connect (() => { finish.begin (); });
                    desktop.tray_changed.connect ((available) => {
                        if (!available && !closing && window != null && !window.visible) window.present ();
                    });
                    yield desktop.restore ();
                    tray_setting.set_state (new Variant.boolean (desktop.close_to_tray));
                    tray_setting.set_enabled (true);
                } catch (Error e) { PlaybackCoordinator.diagnostic (e); }
                if (closing) return;
                window.present ();
                sync_host.restore.begin ();
                startup_window.destroy ();
                startup_window = null;
                if (show_welcome && pending_links.length == 0) {
                    welcome = new WelcomeDialog ();
                    welcome.closed.connect (() => { welcome = null; });
                    welcome.present (window);
                    remember_welcome.begin ();
                }
            } catch (Error e) {
                if (!closing) {
                    PlaybackCoordinator.diagnostic (e);
                    status.title = _("Could Not Start Anthology");
                    status.description = _("Could not open the library or player. Restart Anthology and try again.");
                }
            } finally {
                initializing = false;
                if (!closing && window != null) open_pending_links.begin ();
            }
        }

        private async void remember_welcome () {
            try { yield library.run ((r) => { r.state.set_setting ("welcome_seen", "true"); }, cancel); }
            catch (Error e) { if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e); }
        }

        private async void retry_proxy (uint64 serial) {
            proxy_retries++;
            try {
                if (closing || coordinator == null || coordinator.current_item == null || (!coordinator.loaded && !coordinator.busy)) return;
                uint64 selection = coordinator.selection_revision;
                if (coordinator.busy) {
                    var finished = new ProviderCompletion ();
                    ulong handler = coordinator.notify["busy"].connect (() => {
                        if (!coordinator.busy) finished.mark_completed ();
                    });
                    if (!coordinator.busy) finished.mark_completed ();
                    try { yield finished.wait (cancel); }
                    finally { coordinator.disconnect (handler); }
                }
                if (!closing && serial == proxy_retry_generation && coordinator.current_item != null &&
                    selection == coordinator.selection_revision &&
                    (!coordinator.loaded || coordinator.backend.uses_native_network))
                    yield coordinator.retry (false, coordinator.backend.paused);
            } catch (Error e) { if (!(e is IOError.CANCELLED)) PlaybackCoordinator.diagnostic (e); }
            finally { proxy_retries--; }
        }

        private async void save_tray_setting (bool enabled) {
            if (closing || desktop == null || !tray_setting.enabled) return;
            tray_setting.set_enabled (false);
            try {
                yield desktop.save_close_to_tray (enabled);
                tray_setting.set_state (new Variant.boolean (desktop.close_to_tray));
            } catch (Error e) { PlaybackCoordinator.diagnostic (e); }
            if (!closing) tray_setting.set_enabled (true);
        }

        private async void finish () {
            if (closing) return;
            closing = true;
            proxy_retry_generation++;
            if (proxy_handler != 0) { NetworkProxy.get_default ().disconnect (proxy_handler); proxy_handler = 0; }
            pending_links = {};
            pending_link_error = null;
            hold ();
            tray_setting.set_enabled (false);
            // A stuck decoder or filesystem must not leave an invisible process.
            // Accepted SQLite work normally drains well before this deadline.
            shutdown_deadline = Timeout.add (8000, () => {
                HelperClient.terminate_all ();
                stderr.printf ("Anthology shutdown deadline exceeded.\n");
                Posix._exit (1);
                return Source.REMOVE;
            });
            cancel.cancel ();
            if (welcome != null) welcome.close ();
            while (initializing) {
                Timeout.add (10, () => { finish.callback (); return Source.REMOVE; });
                yield;
            }
            // Start cancellation in every service immediately; drain before SQLite closes.
            int pending = 0;
            pending++; ExtractorUpdates.stop.begin (() => { pending--; });
            if (sync_host != null) { pending++; sync_host.close.begin (() => { pending--; }); }
            if (mcp_server != null) { pending++; mcp_server.close.begin (() => { pending--; }); }
            if (desktop != null) { pending++; desktop.close.begin (() => { pending--; }); }
            if (window != null) { pending++; window.prepare_close.begin (() => { pending--; }); }
            if (saved_content != null) { pending++; saved_content.close.begin (() => { pending--; }); }
            if (downloads != null) { pending++; downloads.close.begin (() => { pending--; }); }
            if (coordinator != null) { pending++; coordinator.close.begin (() => { pending--; }); }
            else if (backend != null) { pending++; backend.close.begin (() => { pending--; }); }
            while (pending > 0) {
                Timeout.add (10, () => { finish.callback (); return Source.REMOVE; }); yield;
            }
            while (proxy_retries > 0) {
                Timeout.add (10, () => { finish.callback (); return Source.REMOVE; }); yield;
            }
            if (library != null) {
                try { yield library.close (); } catch (Error e) { PlaybackCoordinator.diagnostic (e); }
            }
            if (window != null) window.destroy ();
            if (startup_window != null) startup_window.destroy ();
            if (interrupt != 0) Source.remove (interrupt);
            if (terminate != 0) Source.remove (terminate);
            if (shutdown_deadline != 0) Source.remove (shutdown_deadline);
            release ();
            quit ();
        }
    }
}

int main (string[] args) {
    if (args.length == 2 && args[1] == "--mcp") return Anthology.McpStdio.run ();
    Anthology.NetworkProxy.capture_environment ();
    Intl.setlocale (LocaleCategory.ALL, "");
    // libmpv requires C numeric parsing; GTK must preserve this override.
    Intl.setlocale (LocaleCategory.NUMERIC, "C");
    Gtk.disable_setlocale ();
    Intl.bindtextdomain ("anthology", Anthology.Config.LOCALEDIR);
    Intl.bind_textdomain_codeset ("anthology", "UTF-8");
    Intl.textdomain ("anthology");
    return new Anthology.Application ().run (args);
}
