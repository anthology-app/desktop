namespace Anthology {
    // A height-for-width bin: scrolling pages must measure the viewport at its
    // actual aspect ratio rather than allocating only the controls' height.
    public class AspectContent : Gtk.Widget {
        private Gtk.Widget child;
        private float ratio;
        public int preferred_width { get; set; default = 640; }
        private bool fill;
        public int maximum_height { get; set; default = int.MAX; }

        public AspectContent (Gtk.Widget child, float ratio, int preferred_width = 640) {
            this.child = child; this.ratio = ratio; this.preferred_width = preferred_width;
            child.set_parent (this);
            hexpand = true;
            overflow = Gtk.Overflow.HIDDEN;
            notify["maximum-height"].connect (queue_resize);
            notify["preferred-width"].connect (queue_resize);
        }

        public void set_fill (bool enabled) {
            fill = enabled; vexpand = enabled; queue_resize ();
        }

        public override Gtk.SizeRequestMode get_request_mode () { return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH; }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
                                      out int minimum_baseline, out int natural_baseline) {
            minimum_baseline = natural_baseline = -1;
            if (orientation == Gtk.Orientation.HORIZONTAL) { minimum = 0; natural = preferred_width; }
            else {
                minimum = fill ? 0 : int.min (maximum_height, (int) ((for_size < 0 ? preferred_width : for_size) / ratio));
                natural = fill ? 360 : minimum;
            }
        }

        public override void size_allocate (int width, int height, int baseline) { child.allocate (width, height, baseline, null); }
        public override void snapshot (Gtk.Snapshot snapshot) { snapshot_child (child, snapshot); }
        public override void dispose () {
            if (child != null) { child.unparent (); child = null; }
            base.dispose ();
        }
    }
}
