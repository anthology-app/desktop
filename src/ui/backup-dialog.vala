namespace Anthology {
    public class BackupDialog : Adw.Dialog {
        private Storage.Library library;
        private Cancellable cancel = new Cancellable ();
        private Adw.SwitchRow include_history;
        private Gtk.Button export_button;
        private Gtk.Button restore_button;
        private Gtk.Button cancel_button;
        private Gtk.Label status;
        private bool working;
        private bool dismissed;

        public BackupDialog (Storage.Library library) {
            this.library = library;
            title = _("Library Backup"); content_width = 480; content_height = 360;
            var toolbar = new Adw.ToolbarView (); toolbar.add_top_bar (new Adw.HeaderBar ());
            var page = new Adw.PreferencesPage ();
            var group = new Adw.PreferencesGroup ();
            group.description = _("Backs up the library and preferences. Downloads and caches stay on this device.");
            include_history = new Adw.SwitchRow ();
            include_history.title = _("Include Playback History");
            include_history.subtitle = _("Includes saved positions");
            group.add (include_history); page.add (group);
            var actions = new Adw.PreferencesGroup ();
            var buttons = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            export_button = new Gtk.Button.with_label (_("Export Backup…")); export_button.add_css_class ("suggested-action");
            export_button.clicked.connect (() => { export_backup.begin (); }); buttons.append (export_button);
            restore_button = new Gtk.Button.with_label (_("Restore Backup…"));
            restore_button.clicked.connect (() => { restore_backup.begin (); }); buttons.append (restore_button);
            cancel_button = new Gtk.Button.with_label (_("Cancel Operation")); cancel_button.visible = false;
            cancel_button.clicked.connect (() => { cancel.cancel (); }); buttons.append (cancel_button);
            status = new Gtk.Label (""); status.wrap = true; status.xalign = 0;
            buttons.append (status); actions.add (buttons); page.add (actions);
            toolbar.content = page; child = toolbar;
            closed.connect (() => { dismissed = true; cancel.cancel (); });
        }

        private void set_working (bool value) {
            working = value;
            export_button.sensitive = restore_button.sensitive = include_history.sensitive = !value;
            cancel_button.visible = value;
        }

        private Gtk.FileDialog chooser (string title) {
            var dialog = new Gtk.FileDialog (); dialog.title = title;
            var filter = new Gtk.FileFilter (); filter.name = _("Anthology Library Backup"); filter.add_pattern ("*.json");
            var filters = new ListStore (typeof (Gtk.FileFilter)); filters.append (filter);
            dialog.filters = filters; dialog.default_filter = filter; return dialog;
        }

        private async void export_backup () {
            if (working || dismissed) return;
            set_working (true); bool history = include_history.active;
            try {
                var dialog = chooser (_("Export Library Backup")); dialog.initial_name = "anthology-library.json";
                var file = yield dialog.save (get_root () as Gtk.Window, cancel);
                if ((yield Storage.FileSafety.path_async (file, cancel)) == null)
                    throw new IOError.NOT_SUPPORTED ("Backup requires a local file");
                status.label = _("Exporting library…");
                yield library.run ((r) => {
                    string data = r.backup.export_data (history, cancel);
                    string? etag;
                    file.replace_contents (data.data, null, false,
                        FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION, out etag, cancel);
                }, cancel);
                if (!dismissed) status.label = _("Library backup saved");
            } catch (Gtk.DialogError.DISMISSED ignored) {
            } catch (IOError.CANCELLED ignored) {
                if (!dismissed) status.label = _("Export canceled");
            } catch (Error e) {
                PlaybackCoordinator.diagnostic (e);
                if (!dismissed) status.label = _("Could not save the backup. Check folder permissions and free space.");
            } finally { cancel = new Cancellable (); set_working (false); }
        }

        private static string read_backup (File file, Cancellable cancel) throws Error {
            var input = file.read (cancel);
            try {
                var bytes = new ByteArray ();
                uint8[] chunk = new uint8[65536]; ssize_t count;
                while ((count = input.read (chunk, cancel)) > 0) {
                    if (bytes.len + count > Storage.BackupRepository.MAX_BYTES)
                        throw new Storage.StorageError.INVALID ("Backup exceeds size limit");
                    foreach (uint8 value in chunk[0:count]) if (value == 0)
                        throw new Storage.StorageError.INVALID ("Backup contains NUL data");
                    bytes.append (chunk[0:count]);
                }
                bytes.append ({0});
                string data = (string) bytes.data;
                if (!data.validate ()) throw new Storage.StorageError.INVALID ("Backup is not UTF-8");
                return data;
            } finally { try { input.close (null); } catch (Error ignored) {} }
        }

        private async void restore_backup () {
            if (working || dismissed) return;
            set_working (true);
            try {
                var file = yield chooser (_("Restore Library Backup")).open (get_root () as Gtk.Window, cancel);
                if ((yield Storage.FileSafety.path_async (file, cancel)) == null)
                    throw new IOError.NOT_SUPPORTED ("Backup requires a local file");
                var confirmation = new Adw.AlertDialog (_("Restore Library?"),
                    _("Merge the backup into your library. Existing playlists, preferences, and saved positions are kept."));
                confirmation.add_response ("cancel", _("Cancel")); confirmation.add_response ("restore", _("Restore"));
                confirmation.default_response = confirmation.close_response = "cancel";
                confirmation.set_response_appearance ("restore", Adw.ResponseAppearance.SUGGESTED);
                if ((yield confirmation.choose (this, cancel)) != "restore" || dismissed) return;
                status.label = _("Restoring library…");
                yield library.run ((r) => { r.backup.restore_data (read_backup (file, cancel), cancel); }, cancel);
                library.history_changed (); library.activity_changed ("*", "music"); library.activity_changed ("*", "video");
                if (!dismissed) status.label = _("Library restored. Restart Anthology to apply imported preferences.");
            } catch (Gtk.DialogError.DISMISSED ignored) {
            } catch (IOError.CANCELLED ignored) {
                if (!dismissed) status.label = _("Restore canceled; the library was kept");
            } catch (Storage.StorageError.INVALID e) {
                if (!dismissed) status.label = _("Backup invalid, unsupported, or too large. The library was kept.");
            } catch (Error e) {
                PlaybackCoordinator.diagnostic (e);
                if (!dismissed) status.label = _("Could not restore the backup. Check the file and try again; the library was kept.");
            } finally { cancel = new Cancellable (); set_working (false); }
        }
    }
}
