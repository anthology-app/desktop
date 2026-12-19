namespace Anthology {
    private class DesktopArtwork : Object {
        public File file { get; private set; }
        private string directory;

        public DesktopArtwork (string extension) throws Error {
            directory = DirUtils.mkdtemp (Path.build_filename (Environment.get_user_runtime_dir (), "anthology-mpris-XXXXXX"));
            if (directory == null) throw new IOError.FAILED ("Could not create a desktop artwork directory");
            file = File.new_for_path (Path.build_filename (directory, "cover." + extension));
        }

        ~DesktopArtwork () {
            if (file != null) FileUtils.unlink (file.get_path ());
            if (directory != null) DirUtils.remove (directory);
        }
    }

    public class DesktopIntegration : Object {
        public signal void show_requested ();
        public signal void quit_requested ();
        public signal void tray_changed (bool available);
        public bool tray_available { get; private set; }
        public bool close_to_tray { get; private set; }
        public MprisPlayer player { get; private set; }
        public string tray_name { get; private set; }
        private Storage.Library library;
        private PlaybackCoordinator coordinator;
        private DBusConnection connection;
        private DBusProxy? watcher;
        private uint[] registrations = {};
        private uint mpris_owner;
        private uint tray_owner;
        private uint watcher_watch;
        private uint timer;
        private uint sleep_subscription;
        private DBusConnection? system_bus;
        private Cancellable cancel = new Cancellable ();
        private bool closing;
        private bool tray_owned;
        private bool registered;
        private int generation;
        private int setting_writes;
        private ulong change_handler;
        private ulong seek_handler;
        private ulong network_handler;
        private ulong artwork_refreshed_handler;
        private ulong artwork_cache_handler;
        private Cancellable? artwork_cancel;
        private DesktopArtwork? artwork;
        private int artwork_jobs;
        private Variant? previous_properties;
        private NetworkMonitor monitor;
        public const string MPRIS_NAME = "org.mpris.MediaPlayer2.Anthology";
        public const string MPRIS_PATH = "/org/mpris/MediaPlayer2";
        private const string WATCHER = "org.kde.StatusNotifierWatcher";
        private const string WATCHER_PATH = "/StatusNotifierWatcher";

        public DesktopIntegration (Storage.Library library, PlaybackCoordinator coordinator, DBusConnection connection) throws Error {
            this.library = library; this.coordinator = coordinator; this.connection = connection;
            tray_name = Config.FLATPAK ? "com.vysp3r.Anthology.Tray" : "org.kde.StatusNotifierItem-%u-1".printf (Posix.getpid ());
            var root = new MprisRoot ();
            root.show_requested.connect (() => { if (!closing) show_requested (); });
            root.quit_requested.connect (() => { if (!closing) quit_requested (); });
            player = new MprisPlayer (coordinator);
            var tray = new StatusItem ();
            tray.show_requested.connect (() => { if (!closing) show_requested (); });
            tray.pause_requested.connect (() => { if (!closing) coordinator.play_pause.begin (); });
            var menu = new TrayMenu ();
            menu.selected.connect ((id) => {
                if (closing) return;
                if (id == 1) show_requested ();
                else if (id == 2) coordinator.play_pause.begin ();
                else if (id == 3) quit_requested ();
            });
            try {
                registrations += connection.register_object<MprisRoot> (MPRIS_PATH, root);
                registrations += connection.register_object<MprisPlayer> (MPRIS_PATH, player);
                registrations += connection.register_object<StatusItem> ("/StatusNotifierItem", tray);
                registrations += connection.register_object<TrayMenu> ("/MenuBar", menu);
            } catch (Error e) {
                foreach (uint id in registrations) connection.unregister_object (id);
                throw e;
            }
            string mpris_name = Config.FLATPAK ? "org.mpris.MediaPlayer2.com.vysp3r.Anthology" : MPRIS_NAME;
            mpris_owner = Bus.own_name_on_connection (connection, mpris_name, BusNameOwnerFlags.NONE, null, null);
            tray_owner = Bus.own_name_on_connection (connection, tray_name, BusNameOwnerFlags.NONE,
                () => { tray_owned = true; register_tray.begin (); },
                () => { tray_owned = false; set_available (false); });
            watcher_watch = Bus.watch_name_on_connection (connection, WATCHER, BusNameWatcherFlags.NONE,
                (c, name, owner) => { watch_tray.begin (owner); },
                () => { generation++; watcher = null; registered = false; set_available (false); });
            change_handler = coordinator.changed.connect (() => { publish (); });
            seek_handler = coordinator.seeked.connect ((seconds) => { if (!closing) player.seeked (MprisPlayer.microseconds (seconds)); });
            artwork_refreshed_handler = ArtworkCache.events ().refreshed.connect ((identity) => {
                if (artwork == null && artwork_cancel == null &&
                    (identity == player.artwork_source || identity == player.artwork_download_identity))
                    prepare_artwork (player.artwork_source, coordinator.download_artwork);
            });
            artwork_cache_handler = ArtworkCache.events ().disk_availability_changed.connect (() => { publish (true); });
            // Poll only for backend-driven pause, duration, speed and volume changes.
            // Position is deliberately excluded from PropertiesChanged per MPRIS.
            timer = Timeout.add (500, () => { publish (); return Source.CONTINUE; });
            monitor = NetworkMonitor.get_default ();
            network_handler = monitor.network_changed.connect ((available) => { coordinator.network_changed (available); });
            watch_sleep.begin ();
        }

        public async void restore () throws Error {
            bool enabled = false;
            yield library.run ((r) => { enabled = r.state.setting ("close_to_tray") == "true"; }, cancel);
            close_to_tray = enabled;
        }
        public async void save_close_to_tray (bool enabled) throws Error {
            if (closing || setting_writes > 0) return;
            setting_writes++;
            try {
                yield library.run ((r) => { r.state.set_setting ("close_to_tray", enabled ? "true" : "false"); }, cancel);
                close_to_tray = enabled;
            } finally { setting_writes--; }
        }
        public bool should_hide () { return !closing && close_to_tray && tray_available; }
        private void set_available (bool available) {
            if (tray_available == available) return;
            tray_available = available;
            tray_changed (available);
        }
        private async void watch_tray (string owner) {
            int request = ++generation;
            registered = false; set_available (false);
            try {
                var proxy = yield new DBusProxy (connection, DBusProxyFlags.DO_NOT_AUTO_START, null, owner, WATCHER_PATH, WATCHER, cancel);
                if (closing || request != generation) return;
                watcher = proxy;
                proxy.g_properties_changed.connect (() => { if (watcher == proxy) update_host (); });
                proxy.g_signal.connect ((sender, name, args) => {
                    if (watcher != proxy) return;
                    // Hosts use both explicit signals and PropertiesChanged.
                    if (name == "StatusNotifierHostUnregistered") set_available (false);
                    else refresh_host.begin (proxy);
                });
                yield register_tray ();
            } catch (Error e) { if (!closing) set_available (false); }
        }
        private async void register_tray () {
            var proxy = watcher;
            if (closing || !tray_owned || proxy == null) return;
            registered = false; set_available (false);
            try {
                yield proxy.call ("RegisterStatusNotifierItem", new Variant ("(s)", tray_name), DBusCallFlags.NO_AUTO_START, 2000, cancel);
                if (closing || watcher != proxy) return;
                registered = true;
                yield refresh_host (proxy);
            } catch (Error e) { if (watcher == proxy) set_available (false); }
        }
        private async void refresh_host (DBusProxy proxy) {
            try {
                var result = yield connection.call (proxy.get_name (), WATCHER_PATH, "org.freedesktop.DBus.Properties", "GetAll",
                    new Variant ("(s)", WATCHER), new VariantType ("(a{sv})"), DBusCallFlags.NO_AUTO_START, 2000, cancel);
                if (closing || watcher != proxy) return;
                var values = result.get_child_value (0);
                foreach (string key in new string[] {"IsStatusNotifierHostRegistered", "RegisteredStatusNotifierItems"}) {
                    var value = values.lookup_value (key, null);
                    if (value != null) proxy.set_cached_property (key, value);
                }
                update_host ();
            } catch (Error e) { if (watcher == proxy) set_available (false); }
        }
        private void update_host () {
            if (watcher == null || closing || !registered || !tray_owned) { set_available (false); return; }
            var host = watcher.get_cached_property ("IsStatusNotifierHostRegistered");
            var items = watcher.get_cached_property ("RegisteredStatusNotifierItems");
            bool listed = false;
            if (items != null && items.is_of_type (VariantType.STRING_ARRAY)) {
                foreach (string item in items.dup_strv ()) if (item == tray_name + "/StatusNotifierItem" ||
                    item == connection.get_unique_name () + "/StatusNotifierItem" || item == tray_name) listed = true;
            }
            set_available (listed && host != null && host.is_of_type (VariantType.BOOLEAN) && host.get_boolean ());
        }
        private async void watch_sleep () {
            try {
                var bus = yield Bus.get (BusType.SYSTEM, cancel);
                if (closing) return;
                system_bus = bus;
                sleep_subscription = bus.signal_subscribe ("org.freedesktop.login1", "org.freedesktop.login1.Manager",
                    "PrepareForSleep", "/org/freedesktop/login1", null, DBusSignalFlags.NONE,
                    (c, sender, path, iface, name, args) => { coordinator.prepare_for_sleep.begin (args.get_child_value (0).get_boolean ()); });
            } catch (Error e) { /* logind is optional; desktops without it still work. */ }
        }
        internal static Variant variant_map (HashTable<string, Variant> values) {
            var result = new VariantBuilder (new VariantType ("a{sv}"));
            foreach (string key in values.get_keys ()) result.add ("{sv}", key, values[key]);
            return result.end ();
        }
        private void prepare_artwork (string? uri, DownloadArtwork? download, bool fetch_on_miss = false) {
            artwork_cancel?.cancel ();
            artwork_cancel = null;
            if ((download == null && uri == null) || ArtworkCache.disk_limit_images == 0) return;
            var token = new Cancellable ();
            artwork_cancel = token;
            load_artwork.begin (uri, download, fetch_on_miss, token);
        }

        private async void load_artwork (string? uri, DownloadArtwork? download, bool fetch_on_miss, Cancellable token) {
            artwork_jobs++;
            try {
                string extension = "png";
                Bytes? bytes = null;
                if (download != null) {
                    try {
                        if (fetch_on_miss) {
                            var cover = yield ArtworkCache.load_download (download, token);
                            bytes = cover.save_to_png_bytes ();
                        } else bytes = yield ArtworkCache.read_for_desktop (download.identity, token, out extension);
                    } catch (Error ignored) { token.set_error_if_cancelled (); }
                }
                if (bytes == null) {
                    if (uri == null) return;
                    try { bytes = yield ArtworkCache.read_for_desktop (uri, token, out extension); }
                    catch (Error e) {
                        if (!fetch_on_miss) throw e;
                        token.set_error_if_cancelled ();
                        var cover = yield ArtworkCache.load (uri, token);
                        bytes = cover.save_to_png_bytes ();
                        extension = "png";
                    }
                }
                // A private snapshot stays readable across cache pruning while advertised.
                var snapshot = new DesktopArtwork (extension);
                string? tag;
                yield snapshot.file.replace_contents_async (bytes.get_data (), null, false,
                    FileCreateFlags.PRIVATE, token, out tag);
                token.set_error_if_cancelled ();
                artwork = snapshot;
                player.artwork_file_uri = snapshot.file.get_uri ();
                publish ();
            } catch (Error ignored) { /* Missing or unusable artwork leaves metadata without a cover. */ }
            finally {
                if (artwork_cancel == token) artwork_cancel = null;
                artwork_jobs--;
            }
        }

        private void publish (bool reset_artwork = false) {
            if (closing) return;
            var current_source = coordinator.current_item?.display_artwork_uri;
            var download = coordinator.download_artwork;
            // Let playback check for a local file before contacting the artwork provider.
            if (download == null && coordinator.busy &&
                (player.artwork_source != current_source || player.artwork_download_identity != null))
                current_source = null;
            DesktopArtwork? previous_artwork = null;
            bool source_changed = player.artwork_source != current_source ||
                player.artwork_download_identity != download?.identity;
            if (reset_artwork || source_changed) {
                previous_artwork = (owned) artwork;
                player.artwork_source = current_source;
                player.artwork_download_identity = download?.identity;
                player.artwork_file_uri = null;
                prepare_artwork (current_source, download, source_changed);
            }
            var values = new VariantBuilder (new VariantType ("a{sv}"));
            values.add ("{sv}", "PlaybackStatus", new Variant.string (player.playback_status));
            values.add ("{sv}", "Metadata", variant_map (player.metadata));
            values.add ("{sv}", "LoopStatus", new Variant.string (player.loop_status));
            values.add ("{sv}", "Shuffle", new Variant.boolean (player.shuffle));
            values.add ("{sv}", "Rate", new Variant.double (player.rate));
            values.add ("{sv}", "Volume", new Variant.double (player.volume));
            values.add ("{sv}", "CanPlay", new Variant.boolean (player.can_play));
            values.add ("{sv}", "CanPause", new Variant.boolean (player.can_pause));
            values.add ("{sv}", "CanSeek", new Variant.boolean (player.can_seek));
            values.add ("{sv}", "CanGoNext", new Variant.boolean (player.can_go_next));
            values.add ("{sv}", "CanGoPrevious", new Variant.boolean (player.can_go_previous));
            var current = values.end ();
            if (previous_properties != null && previous_properties.equal (current)) return;
            previous_properties = current;
            try {
                connection.emit_signal (null, MPRIS_PATH, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                    new Variant ("(s@a{sv}^as)", "org.mpris.MediaPlayer2.Player", current, new string[] {}));
            } catch (Error e) { PlaybackCoordinator.diagnostic (e); }
            previous_artwork = null;
        }
        public async void close () {
            if (closing) return;
            closing = true; cancel.cancel ();
            Source.remove (timer);
            coordinator.disconnect (change_handler); coordinator.disconnect (seek_handler);
            ArtworkCache.events ().disconnect (artwork_refreshed_handler);
            ArtworkCache.events ().disconnect (artwork_cache_handler);
            artwork_cancel?.cancel ();
            monitor.disconnect (network_handler);
            if (system_bus != null && sleep_subscription != 0) system_bus.signal_unsubscribe (sleep_subscription);
            Bus.unwatch_name (watcher_watch); watcher = null;
            foreach (uint id in registrations) connection.unregister_object (id);
            Bus.unown_name (mpris_owner); Bus.unown_name (tray_owner);
            player.artwork_file_uri = null;
            artwork = null;
            set_available (false);
            while (setting_writes > 0 || artwork_jobs > 0) {
                Timeout.add (10, () => { close.callback (); return Source.REMOVE; }); yield;
            }
        }
    }
}
