using Anthology;

private async void delay () { Timeout.add (10, () => { delay.callback (); return Source.REMOVE; }); yield; }
private Gtk.Widget? find_type (Gtk.Widget root, Type type) {
    if (root.get_type ().is_a (type) && root.get_mapped ()) return root;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_type (child, type); if (found != null) return found;
    }
    return null;
}
private uint count_type (Gtk.Widget root, Type type) {
    uint count = root.get_type ().is_a (type) ? 1 : 0;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) count += count_type (child, type);
    return count;
}
private MediaCard? artist_card (Gtk.Widget root) {
    if (root is MediaCard && ((MediaCard) root).item.id == "UCfixture" && ((MediaCard) root).item.kind == "artist" && root.get_mapped ())
        return root as MediaCard;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = artist_card (child); if (found != null) return found;
    }
    return null;
}
private Gtk.Button? named_button (Gtk.Widget root, string text) {
    if (root is Gtk.Button && root.tooltip_text == text && root.get_mapped ()) return root as Gtk.Button;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = named_button (child, text); if (found != null) return found;
    }
    return null;
}
private async void wait_button (CreatorFollowButton button, string text) {
    for (int i = 0; i < 400 && (button.working || !button.sensitive || button.tooltip_text != text); i++) yield delay ();
    assert (!button.working && button.sensitive && button.tooltip_text == text);
    var content = button.child as Adw.ButtonContent;
    assert (content != null && content.label == text && content.icon_name != "");
}
private Gtk.Label? menu_label (Gtk.Widget root, string text) {
    if (root is Gtk.Label && ((Gtk.Label) root).label == text) return root as Gtk.Label;
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = menu_label (child, text); if (found != null) return found;
    }
    return null;
}
private async void wait_menu (MediaCard card, string text) {
    assert (count_type (card, typeof (CreatorFollowButton)) == 0);
    // Follow-state checks do not need a compositor grab while actions refresh.
    card.options.popover.autohide = false;
    assert (card.open_context_menu ());
    Gtk.Label? label = null;
    for (int i = 0; i < 400; i++) {
        label = menu_label (card.options.popover, text);
        if (label != null && label.is_sensitive ()) break;
        yield delay ();
    }
    if (label == null || !label.is_sensitive ()) Test.message ("Expected enabled %s for %s", text, card.item.title);
    assert (label != null && label.is_sensitive ());
    card.options.popdown ();
    card.options.popover.autohide = true;
}
private async void wait_pane (BrowsePane pane) {
    for (int i = 0; i < 400 && pane.working; i++) yield delay ();
    assert (!pane.working); for (int i = 0; i < 8; i++) yield delay ();
}
private async void capture (Gtk.Widget widget, string name) {
    string? folder = Environment.get_variable ("ANTHOLOGY_UI_SCREENSHOTS"); if (folder == null) return;
    var paintable = new Gtk.WidgetPaintable (widget); widget.queue_draw ();
    for (int i = 0; i < 5; i++) yield delay ();
    var snapshot = new Gtk.Snapshot (); paintable.snapshot (snapshot, widget.get_width (), widget.get_height ());
    var node = snapshot.to_node (); assert (node != null);
    assert (widget.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (folder, name + ".png")));
}

private async void exercise (Adw.Application app) throws Error {
    Gtk.IconTheme.get_for_display (Gdk.Display.get_default ()).add_resource_path ("/com/vysp3r/Anthology/icons");
    string folder = DirUtils.make_tmp ("anthology-creator-follow-XXXXXX"), path = Path.build_filename (folder, "library.sqlite3");
    var library = yield Storage.Library.open (path);
    var provider = new FakeProvider ();
    var service = new LibraryService (library, provider);
    var recommendations = new RecommendationService (library, provider);
    var artist = new MediaItem ("UCfixture", "artist", "Fixture artist");
    var channel = new MediaItem ("UCfixture", "channel", "Fixture channel");
    yield library.run ((r) => {
        var creator = r.catalog.save_creator (artist.id, "artist", artist.title);
        var song = r.catalog.save_media ("aaaaaaaaaaa", "song", "Fixture song", 120);
        r.catalog.link_creator (song.id, creator.id); r.activity.record_play (song.id, "music");
    });
    var cards = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
    var first = new MediaCard (artist), second = new MediaCard (artist), video = new MediaCard (channel);
    first.bind_creator_follow (service); first.bind_creator_follow (service);
    second.bind_creator_follow (service); video.bind_creator_follow (service);
    cards.append (first); cards.append (second); cards.append (video);
    var window = new Adw.ApplicationWindow (app); window.resizable = false;
    window.set_default_size (900, 760); window.content = cards; window.present ();
    for (int i = 0; i < 12; i++) yield delay ();
    yield wait_menu (first, "Follow"); yield wait_menu (second, "Follow"); yield wait_menu (video, "Subscribe");
    assert (first.activate_action_variant ("creator.follow", null));
    yield wait_menu (first, "Unfollow"); yield wait_menu (second, "Unfollow"); yield wait_menu (video, "Subscribe");
    yield library.run ((r) => { assert (r.catalog.is_followed (artist.id, "artist") && !r.catalog.is_followed (channel.id, "channel")); });

    var pane = new BrowsePane ("music", provider, service, recommendations); window.content = pane;
    pane.show_item (artist); yield wait_pane (pane);
    var detail_follow = find_type (pane.navigation.visible_page, typeof (CreatorFollowButton)) as CreatorFollowButton;
    assert (detail_follow != null); yield wait_button (detail_follow, "Unfollow");
    foreach (string label in new string[] {"Play", "Shuffle", "Start Radio"}) {
        var action = named_button (pane.navigation.visible_page, label);
        assert (action != null && action.child is Adw.ButtonContent && ((Adw.ButtonContent) action.child).icon_name != "");
    }
    yield capture (window, "artist-detail-follow-icons");
    detail_follow.clicked (); yield wait_button (detail_follow, "Follow");
    yield service.set_creator_followed (artist, true); yield wait_button (detail_follow, "Unfollow");
    pane.search.text = "fixture"; yield pane.find (); yield wait_pane (pane);
    var search_artist = artist_card (pane.navigation.visible_page); assert (search_artist != null);
    yield wait_menu (search_artist, "Unfollow");
    assert (search_artist.activate_action_variant ("creator.follow", null)); yield wait_menu (search_artist, "Follow");
    pane.show_home (); yield wait_pane (pane);
    var home_artist = artist_card (pane.home); assert (home_artist != null);
    yield wait_menu (home_artist, "Follow");
    assert (home_artist.activate_action_variant ("creator.follow", null));
    for (int i = 0; i < 30; i++) yield delay ();
    pane.show_following (); yield wait_pane (pane);
    var saved_artist = artist_card (pane.library_pane); assert (saved_artist != null);
    yield wait_menu (saved_artist, "Unfollow");
    yield capture (window, "artist-following-actions");

    var video_pane = new BrowsePane ("video", provider, service); window.content = video_pane;
    video_pane.show_item (channel); yield wait_pane (video_pane);
    var subscribe = find_type (video_pane.navigation.visible_page, typeof (CreatorFollowButton)) as CreatorFollowButton;
    assert (subscribe != null); yield wait_button (subscribe, "Subscribe");
    subscribe.clicked (); yield wait_button (subscribe, "Unsubscribe");
    yield capture (window, "channel-detail-subscribe-icons");
    yield service.set_creator_followed (channel, false); yield wait_button (subscribe, "Subscribe");

    // Invalid persisted metadata fails atomically and restores the original label.
    var invalid = new MediaItem ("UCinvalid", "artist", "Invalid fixture"); invalid.artwork_uri = "https://private.invalid/fixture";
    var rollback = new CreatorFollowButton (service, invalid); window.content = rollback;
    yield wait_button (rollback, "Follow"); rollback.clicked ();
    yield wait_button (rollback, "Follow"); assert (!rollback.active);
    yield library.run ((r) => { assert (!r.catalog.is_followed (invalid.id, "artist")); });
    pane.cancel (); video_pane.cancel (); window.destroy ();
    yield service.close (); yield recommendations.close (); yield library.close ();
    foreach (string suffix in new string[] {"", "-wal", "-shm"}) FileUtils.unlink (path + suffix);
    DirUtils.remove (folder);
}

int main (string[] args) {
    ArtworkCache.network_enabled = false; HoverPreviews.get_default ().network_enabled = false;
    int result = 0;
    var app = new Adw.Application ("com.vysp3r.Anthology.CreatorFollowTest", ApplicationFlags.NON_UNIQUE);
    app.activate.connect (() => {
        app.hold ();
        exercise.begin (app, (source, async_result) => {
            try { exercise.end (async_result); }
            catch (Error e) { stderr.printf ("Creator follow fixture failed (code=%d).\n", e.code); result = 1; }
            app.release (); app.quit ();
        });
    });
    app.run (args); return result;
}
