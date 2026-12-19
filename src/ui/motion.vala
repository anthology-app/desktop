namespace Anthology {
    internal class UiMotion : Object {
        public const uint TRANSITION_DURATION = 180;
        public const uint SCROLL_DURATION = 220;

        public static Gtk.Stack crossfade_stack () {
            var stack = new Gtk.Stack ();
            stack.transition_type = Gtk.StackTransitionType.CROSSFADE;
            stack.transition_duration = TRANSITION_DURATION;
            return stack;
        }

        public static Gtk.Revealer revealer (Gtk.RevealerTransitionType type = Gtk.RevealerTransitionType.CROSSFADE) {
            var widget = new Gtk.Revealer ();
            widget.transition_type = type;
            widget.transition_duration = TRANSITION_DURATION;
            return widget;
        }
    }

    // Home and library shelves share paging, interruption, and reduced motion.
    internal class PageScroller : Object {
        private Gtk.ScrolledWindow scroll;
        private Adw.TimedAnimation animation;
        private Gtk.EventControllerLegacy input;
        private Gtk.EventControllerFocus focus;
        private ulong motion_handler;
        private ulong map_handler;
        private ulong unmap_handler;
        private ulong bounds_handler;

        public PageScroller (Gtk.ScrolledWindow scroll) {
            this.scroll = scroll;
            animation = new Adw.TimedAnimation (scroll, 0, 0, UiMotion.SCROLL_DURATION,
                new Adw.PropertyAnimationTarget (scroll.hadjustment, "value"));
            animation.easing = Adw.Easing.EASE_OUT_CUBIC;
            input = new Gtk.EventControllerLegacy ();
            input.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            input.event.connect ((event) => {
                if (event.get_event_type () in new Gdk.EventType[] {
                    Gdk.EventType.SCROLL, Gdk.EventType.TOUCH_BEGIN, Gdk.EventType.BUTTON_PRESS, Gdk.EventType.KEY_PRESS})
                    animation.pause ();
                return false;
            });
            scroll.add_controller (input);
            focus = new Gtk.EventControllerFocus ();
            focus.enter.connect (pause);
            scroll.add_controller (focus);
            map_handler = scroll.map.connect (connect_motion);
            unmap_handler = scroll.unmap.connect (stop);
            // A resize or model replacement invalidates the pending page target.
            bounds_handler = scroll.hadjustment.changed.connect (pause);
            if (scroll.get_mapped ()) connect_motion ();
        }

        public void page (int direction) {
            var adjustment = scroll.hadjustment;
            double origin = animation.state == Adw.AnimationState.PLAYING ? animation.value_to : adjustment.value;
            animation.pause ();
            animation.value_from = adjustment.value;
            animation.value_to = (origin + direction * adjustment.page_size * 0.8).clamp (
                adjustment.lower, double.max (adjustment.lower, adjustment.upper - adjustment.page_size));
            animation.play ();
        }

        private void pause () { animation.pause (); }

        private void connect_motion () {
            if (motion_handler != 0) return;
            motion_handler = scroll.get_settings ().notify["gtk-enable-animations"].connect (() => {
                if (!scroll.get_settings ().gtk_enable_animations && animation.state == Adw.AnimationState.PLAYING)
                    animation.skip ();
            });
        }

        public void stop () {
            animation.pause ();
            if (motion_handler != 0) { scroll.get_settings ().disconnect (motion_handler); motion_handler = 0; }
        }

        public override void dispose () {
            stop ();
            if (map_handler != 0) { scroll.disconnect (map_handler); map_handler = 0; }
            if (unmap_handler != 0) { scroll.disconnect (unmap_handler); unmap_handler = 0; }
            if (bounds_handler != 0) { scroll.hadjustment.disconnect (bounds_handler); bounds_handler = 0; }
            if (input != null) { scroll.remove_controller (input); input = null; }
            if (focus != null) { scroll.remove_controller (focus); focus = null; }
            base.dispose ();
        }
    }
}
