namespace Anthology {
    // Reuse the visible menu button so pointer, touch and keyboard actions
    // always have the same contents and enabled state.
    internal class ContextMenu : Object {
        private weak Gtk.Widget owner;
        private weak Gtk.MenuButton? button;
        private weak Gtk.Popover? positioned;
        private ulong closed_handler;
        private bool had_arrow;
        private Gtk.GestureClick click;
        private Gtk.GestureLongPress hold;

        // Queue rows can be bound by GTK long before they are visible. Build
        // the popover on first use, including for a positioned context click.
        internal static void defer_menu (Gtk.MenuButton button, MenuModel menu) {
            button.set_data<MenuModel> ("deferred-menu", menu);
            button.set_create_popup_func (create_menu);
        }

        private static void create_menu (Gtk.MenuButton button) {
            var menu = button.steal_data<MenuModel> ("deferred-menu");
            if (menu != null) {
                button.menu_model = menu;
                button.set_create_popup_func (null);
            }
        }

        public static void bind (Gtk.Widget owner, Gtk.MenuButton? button) {
            var binding = owner.get_data<ContextMenu> ("context-menu");
            if (binding == null) {
                binding = new ContextMenu (owner);
                owner.set_data<ContextMenu> ("context-menu", binding);
            }
            binding.reset_anchor ();
            if (binding.button != null) binding.button.popdown ();
            binding.button = button;
        }

        private ContextMenu (Gtk.Widget owner) {
            this.owner = owner;
            click = new Gtk.GestureClick ();
            click.button = Gdk.BUTTON_SECONDARY;
            click.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            click.pressed.connect ((presses, x, y) => {
                if (!native_menu (this.owner.pick (x, y, Gtk.PickFlags.DEFAULT)) && popup (x, y))
                    click.set_state (Gtk.EventSequenceState.CLAIMED);
            });
            owner.add_controller (click);
            hold = new Gtk.GestureLongPress ();
            hold.touch_only = true;
            hold.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            hold.pressed.connect ((x, y) => {
                if (!native_menu (this.owner.pick (x, y, Gtk.PickFlags.DEFAULT)) && popup (x, y))
                    hold.set_state (Gtk.EventSequenceState.CLAIMED);
            });
            owner.add_controller (hold);
            var keys = new Gtk.EventControllerKey ();
            keys.key_pressed.connect ((key, code, modifiers) => {
                if (!is_context_key (key, modifiers)) return false;
                var root = this.owner.get_root ();
                return !native_menu (root == null ? null : root.get_focus ()) && popup ();
            });
            owner.add_controller (keys);
            owner.unmap.connect (() => { if (button != null) button.popdown (); reset_anchor (); });
        }

        internal static bool is_context_key (uint key, Gdk.ModifierType modifiers) {
            var mask = modifiers & Gtk.accelerator_get_default_mod_mask ();
            return (key == Gdk.Key.Menu && mask == 0) || (key == Gdk.Key.F10 && mask == Gdk.ModifierType.SHIFT_MASK);
        }

        // Arrow navigation can focus the wrapper above a bound item.
        internal static bool is_list_focus (Gtk.Widget view, Gtk.Widget item) {
            var root = view.get_root (); if (root == null) return false;
            var focus = root.get_focus ();
            for (Gtk.Widget? parent = item.get_parent (); parent != null && parent != view; parent = parent.get_parent ())
                if (parent == focus) return true;
            return false;
        }

        private bool native_menu (Gtk.Widget? target) {
            for (; target != null && target != owner; target = target.get_parent ()) {
                if (target is Gtk.Popover || target is Gtk.Editable || target is Gtk.TextView ||
                    (target is Gtk.Label && (((Gtk.Label) target).selectable ||
                        ((Gtk.Label) target).get_current_uri () != null))) return true;
            }
            return false;
        }

        internal bool popup (double x = -1, double y = -1) {
            if (button == null || !button.get_mapped () || !button.is_sensitive ()) return false;
            if (button.popover == null) create_menu (button);
            if (button.popover == null || button.popover.visible) return false;
            reset_anchor ();
            if (x >= 0 && y >= 0) {
                Graphene.Point point;
                if (owner.compute_point (button, Graphene.Point ().init ((float) x, (float) y), out point)) {
                    positioned = button.popover; had_arrow = positioned.has_arrow;
                    positioned.has_arrow = false;
                    positioned.set_pointing_to ({(int) point.x, (int) point.y, 1, 1});
                    closed_handler = positioned.closed.connect (reset_anchor);
                }
            }
            button.popup ();
            return true;
        }

        private void reset_anchor () {
            if (positioned != null) {
                if (closed_handler != 0) positioned.disconnect (closed_handler);
                positioned.set_pointing_to (null); positioned.has_arrow = had_arrow;
            }
            positioned = null; closed_handler = 0;
        }

        public override void dispose () { reset_anchor (); base.dispose (); }
    }
}
