namespace Anthology {
    public delegate void PlaylistAction ();

    // One set of library actions for browsing, saved media, and playlist tracks.
    // Only mapped owners observe saved-state changes or hold pending reads.
    public class MediaLibraryActions : Object {
        public Menu menu { get; private set; }
        public bool working { get { return loading || writing; } }
        public bool liked { get; private set; }
        public bool saving { get { return writing; } }
        public string pending_label { owned get { return pending_liked ? _("Saving like…") : _("Removing like…"); } }
        public bool like_enabled { get { return like_action.enabled; } }
        public signal void message (string text);
        public signal void state_changed ();
        public signal void operation_started ();
        public signal void operation_finished ();
        private WeakRef owner;
        private LibraryService service;
        private MediaItem item;
        private string mode;
        private PlaylistAction choose_playlist;
        private SimpleAction like_action;
        private Cancellable read_cancel = new Cancellable ();
        private ulong like_handler;
        private ulong map_handler;
        private ulong unmap_handler;
        private uint64 generation;
        private bool watching;
        private bool loading;
        private bool writing;
        private bool pending_liked;
        private bool known;

        public MediaLibraryActions (Gtk.Widget owner, LibraryService service, MediaItem item, string mode,
                                    owned PlaylistAction choose_playlist) {
            this.owner = WeakRef (owner); this.service = service; this.item = item; this.mode = mode;
            this.choose_playlist = (owned) choose_playlist;
            menu = new Menu ();
            var actions = new SimpleActionGroup ();
            var save = new SimpleAction ("save", null);
            save.set_enabled (item.playable);
            save.activate.connect (() => { this.choose_playlist (); });
            actions.add_action (save);
            like_action = new SimpleAction ("like", null);
            like_action.set_enabled (false);
            like_action.activate.connect (() => { save_like.begin (!liked); });
            actions.add_action (like_action);
            if (service.downloads != null && item.playable && !item.live) {
                var download = new SimpleAction ("download", null);
                download.activate.connect (() => {
                    var widget = this.owner.get () as Gtk.Widget;
                    if (widget != null) new DownloadDialog (widget.get_root () as Gtk.Window,
                        service.downloads, item, mode).present ();
                });
                actions.add_action (download);
            }
            owner.insert_action_group ("library", actions);
            map_handler = owner.map.connect (connect_state);
            unmap_handler = owner.unmap.connect (disconnect_state);
            update_menu ();
            if (owner.get_mapped ()) connect_state ();
        }

        private void update_menu () {
            like_action.set_enabled (watching && known && !working && item.playable);
            menu.remove_all ();
            if (item.playable) {
                menu.append (_("Add to Playlist…"), "library.save");
                menu.append (writing ? pending_label : liked ? _("Unlike") : _("Like"), "library.like");
                if (service.downloads != null && !item.live) menu.append (_("Download…"), "library.download");
            }
            state_changed ();
        }

        private void connect_state () {
            if (!item.playable) return;
            watching = true;
            if (like_handler == 0) like_handler = service.media_like_changed.connect ((id, section, enabled) => {
                if (id == "" && section == mode) {
                    generation++; read_cancel.cancel (); read_cancel = new Cancellable (); read_state.begin (read_cancel); return;
                }
                if (id != item.id || section != mode) return;
                generation++; liked = enabled; known = true; update_menu ();
            });
            read_cancel.cancel (); read_cancel = new Cancellable ();
            read_state.begin (read_cancel);
        }

        private async void read_state (Cancellable token) {
            uint64 serial = generation;
            loading = true; update_menu (); operation_started ();
            try {
                bool enabled = yield service.media_is_liked (item, mode, token);
                if (watching && !token.is_cancelled () && serial == generation) { liked = enabled; known = true; }
            } catch (Error e) {
                if (!(e is IOError.CANCELLED)) {
                    PlaybackCoordinator.diagnostic (e);
                    if (watching && read_cancel == token) message (_("Could not load the liked status"));
                }
            } finally {
                if (read_cancel == token) { loading = false; if (watching) update_menu (); }
                operation_finished ();
            }
        }

        private async void save_like (bool enabled) {
            if (!like_action.enabled) return;
            uint64 serial = generation;
            pending_liked = enabled; writing = true; update_menu (); operation_started ();
            try {
                yield service.set_media_liked (item, mode, enabled);
                if (watching && serial == generation) { liked = enabled; known = true; }
            } catch (Error e) {
                if (!(e is IOError.CANCELLED)) {
                    PlaybackCoordinator.diagnostic (e);
                    if (watching) message (_("Could not update the liked status"));
                }
            } finally { writing = false; if (watching) update_menu (); operation_finished (); }
        }

        public void disconnect_state () {
            watching = false; known = false; loading = false;
            read_cancel.cancel ();
            if (like_handler != 0) {
                if (SignalHandler.is_connected (service, like_handler)) service.disconnect (like_handler);
                like_handler = 0;
            }
            like_action.set_enabled (false);
            state_changed ();
        }

        public override void dispose () {
            disconnect_state ();
            var widget = owner.get () as Gtk.Widget;
            if (widget != null) {
                if (map_handler != 0 && SignalHandler.is_connected (widget, map_handler)) widget.disconnect (map_handler);
                if (unmap_handler != 0 && SignalHandler.is_connected (widget, unmap_handler)) widget.disconnect (unmap_handler);
            }
            owner.set (null);
            map_handler = unmap_handler = 0;
            base.dispose ();
        }
    }

    public class MediaLikeButton : Gtk.ToggleButton {
        private MediaLibraryActions actions;
        private Adw.ButtonContent? content;
        private int64 count = -1;
        private uint operations;
        private bool disposing;
        public bool working { get { return actions.working; } }
        public signal void message (string text);
        public signal void operation_started ();
        public signal void operation_finished ();

        public MediaLikeButton.icon_only (LibraryService service, MediaItem item, string mode) {
            this (service, item, mode, false);
            add_css_class ("flat");
            add_css_class ("circular");
            add_css_class ("player-like");
            update_icon ();
        }

        private void update_icon () {
            icon_name = actions.liked ? "thumbs-up-symbolic" : "anthology-thumbs-up-outline-symbolic";
        }

        public MediaLikeButton (LibraryService service, MediaItem item, string mode, bool show_icon = true) {
            if (show_icon) {
                content = new Adw.ButtonContent ();
                content.icon_name = "thumbs-up-symbolic";
                child = content;
            }
            actions = new MediaLibraryActions (this, service, item, mode, () => {});
            actions.state_changed.connect (update_state);
            actions.message.connect ((text) => { message (text); });
            actions.operation_started.connect (() => {
                if (!disposing) { operations++; operation_started (); }
            });
            actions.operation_finished.connect (() => {
                if (operations > 0) { operations--; operation_finished (); }
            });
            clicked.connect (() => { activate_action_variant ("library.like", null); });
            update_state ();
        }

        public void set_count (int64 count) { this.count = count; update_state (); }

        private void update_state () {
            if (disposing) return;
            active = actions.liked; sensitive = actions.like_enabled;
            string text = actions.liked ? _("Unlike") : _("Like");
            string caption = actions.saving ? actions.pending_label : count < 0 ? text : _("%s · %s").printf (text, count.to_string ());
            if (content != null) content.label = caption;
            else if (icon_name != null) update_icon ();
            else label = caption;
            tooltip_text = actions.saving ? actions.pending_label : text;
            update_property (Gtk.AccessibleProperty.LABEL, caption, -1);
            ((Gtk.Accessible) this).update_state (Gtk.AccessibleState.BUSY, actions.working, -1);
        }

        public override void dispose () {
            if (!disposing) {
                disposing = true;
                actions.disconnect_state ();
                // Destroying a header must release its parent's pending-work
                // count even when the cancelled worker callback arrives later.
                while (operations > 0) { operations--; operation_finished (); }
            }
            base.dispose ();
        }
    }
}
