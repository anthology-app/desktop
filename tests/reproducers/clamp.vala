// Build with valac --pkg libadwaita-1 clamp.vala
class Thumbnail : Gtk.Widget {
    public override Gtk.SizeRequestMode get_request_mode () {
        return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH;
    }

    public override void measure (Gtk.Orientation orientation, int for_size,
                                  out int minimum, out int natural,
                                  out int minimum_baseline, out int natural_baseline) {
        minimum_baseline = natural_baseline = -1;
        minimum = natural = orientation == Gtk.Orientation.HORIZONTAL ? 208 :
            (for_size < 0 ? 208 : for_size) * 9 / 16;
    }
}

int main () {
    Adw.init ();
    var clamp = new Adw.Clamp ();
    clamp.unit = Adw.LengthUnit.PX;
    clamp.maximum_size = 320;
    clamp.child = new Thumbnail ();
    int minimum, natural;
    clamp.measure (Gtk.Orientation.VERTICAL, -1, out minimum, out natural, null, null);
    return 0;
}
