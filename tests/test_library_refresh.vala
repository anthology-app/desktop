using Anthology;

private LibraryResult result (string id, int position = 0, int total = 0) {
    var row = new LibraryResult (new MediaItem (id, "video", "Fixture " + id));
    row.position = position; row.total = total;
    return row;
}

private void retain_loaded_rows () {
    var model = new ListStore (typeof (LibraryResult));
    LibraryResult[] desired = {};
    for (int i = 0; i < 325; i++) desired += result ("%011d".printf (i));
    VirtualMediaView.reconcile_model (model, desired);
    var selected = model.get_item (157);
    int changes = 0;
    model.items_changed.connect (() => { changes++; });
    LibraryResult[] refreshed = {};
    for (int i = 0; i < 325; i++) refreshed += result ("%011d".printf (i));
    VirtualMediaView.reconcile_model (model, refreshed);
    assert (model.get_n_items () == 325 && model.get_item (157) == selected && changes == 0);
    // A new history item retains every already-loaded page and row object.
    refreshed = {result ("new-history")};
    foreach (var row in desired) refreshed += result (row.item.id);
    VirtualMediaView.reconcile_model (model, refreshed);
    assert (model.get_n_items () == 326 && model.get_item (158) == selected && changes == 1);
    changes = 0;
    VirtualMediaView.reconcile_model (model, desired);
    assert (model.get_n_items () == 325 && model.get_item (157) == selected && changes == 1);
}

private void reconcile_occurrences () {
    var model = new ListStore (typeof (LibraryResult));
    var first = result ("aaaaaaaaaaa", 0, 3);
    var middle = result ("bbbbbbbbbbb", 1, 3);
    var last = result ("ccccccccccc", 2, 3);
    VirtualMediaView.reconcile_model (model, {first, middle, last});
    int position_changes = 0;
    last.position_changed.connect ((position, total) => { assert (position == 1 && total == 2); position_changes++; });
    VirtualMediaView.reconcile_model (model, {result ("aaaaaaaaaaa", 0, 2), result ("ccccccccccc", 1, 2)});
    assert (model.get_n_items () == 2 && model.get_item (0) == first && model.get_item (1) == last);
    assert (last.position == 1 && last.total == 2 && position_changes == 1);
    // Changed display content replaces only its row, and later rows retain identity.
    var edited = result ("aaaaaaaaaaa"); edited.item.title = "Updated fixture";
    VirtualMediaView.reconcile_model (model, {edited, result ("ccccccccccc", 1, 2)});
    assert (model.get_item (0) == edited && model.get_item (1) == last);
    VirtualMediaView.reconcile_model (model, {});
    assert (model.get_n_items () == 0);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/library-refresh/retain-loaded-pages", retain_loaded_rows);
    Test.add_func ("/library-refresh/reconcile-occurrences", reconcile_occurrences);
    return Test.run ();
}
