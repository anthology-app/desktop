namespace Anthology {
    // Fast local reads should finish without flashing a spinner. Each owner
    // ends its indicator on success, failure, cancellation, and shutdown.
    public class LoadingIndicator : Gtk.Box {
        private Gtk.Spinner spinner;
        private Gtk.Label label;
        private uint delay;
        private bool active;
        public string text { set { label.label = value; } }
        public bool loading {
            get { return active; }
            set {
                if (active == value) return;
                active = value;
                if (delay != 0) { Source.remove (delay); delay = 0; }
                if (value) {
                    delay = Timeout.add (180, () => {
                        delay = 0; visible = true; spinner.spinning = true;
                        return Source.REMOVE;
                    });
                } else { visible = false; spinner.spinning = false; }
            }
        }

        public LoadingIndicator (string text) {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 8);
            add_css_class ("loading-indicator"); add_css_class ("dim-label");
            valign = Gtk.Align.CENTER; visible = false;
            spinner = new Gtk.Spinner (); spinner.width_request = spinner.height_request = 16; append (spinner);
            label = new Gtk.Label (text); label.wrap = true;
            label.wrap_mode = Pango.WrapMode.WORD_CHAR; append (label);
        }

        public override void dispose () {
            if (delay != 0) { Source.remove (delay); delay = 0; }
            base.dispose ();
        }
    }

    // Pulse the whole group together so the cards never shift or take focus.
    public class MediaSkeletons : Gtk.Box {
        private Adw.TimedAnimation pulse;
        private ulong motion_handler;

        private void sync_motion () {
            if (get_settings ().gtk_enable_animations) pulse.play ();
            else pulse.reset ();
        }

        public MediaSkeletons (bool compact = false, int count = 6, bool square = false, bool single_column = false) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            var placeholders = new Gtk.FlowBox ();
            placeholders.selection_mode = Gtk.SelectionMode.NONE; placeholders.homogeneous = true;
            placeholders.min_children_per_line = 1;
            placeholders.max_children_per_line = single_column ? 1 : compact ? 2 : 4;
            placeholders.column_spacing = placeholders.row_spacing = compact ? 8 : 16;
            append (placeholders);
            pulse = new Adw.TimedAnimation (this, 1.0, 0.58, 950,
                new Adw.PropertyAnimationTarget (placeholders, "opacity"));
            pulse.easing = Adw.Easing.EASE_IN_OUT_SINE;
            pulse.alternate = true;
            pulse.repeat_count = 0;
            map.connect (() => {
                motion_handler = get_settings ().notify["gtk-enable-animations"].connect (sync_motion);
                sync_motion ();
            });
            unmap.connect (() => {
                get_settings ().disconnect (motion_handler);
                motion_handler = 0;
                pulse.reset ();
            });
            valign = Gtk.Align.START;
            margin_start = margin_end = 24; margin_top = margin_bottom = 12;
            can_target = can_focus = false;
            add_css_class ("media-skeletons");
            update_state (Gtk.AccessibleState.HIDDEN, true, -1);
            for (int i = 0; i < count; i++) {
                var card = new Gtk.Box (compact ? Gtk.Orientation.HORIZONTAL : Gtk.Orientation.VERTICAL, 12);
                card.width_request = 180;
                card.add_css_class ("skeleton-card");
                var artwork = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
                artwork.width_request = compact ? 48 : 160;
                artwork.height_request = compact ? 48 : square ? 160 : 110;
                artwork.add_css_class ("skeleton-artwork"); card.append (artwork);
                var lines = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
                lines.hexpand = true; lines.valign = Gtk.Align.CENTER;
                for (int line = 0; line < 2; line++) {
                    var bar = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
                    bar.height_request = line == 0 ? 12 : 8;
                    bar.margin_end = line == 0 ? 12 : 36;
                    bar.add_css_class ("skeleton-line"); lines.append (bar);
                }
                card.append (lines); placeholders.insert (card, -1);
            }
        }
    }
}
