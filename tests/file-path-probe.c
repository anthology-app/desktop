#include <gio/gio.h>

// The default VFS can synchronously translate these paths even when the
// subsequent GFile operation is asynchronous. No GVfs installation is needed.
GFile *__real_g_file_new_for_path(const char *);
GFile *__wrap_g_file_new_for_path(const char *path) {
    g_assert(!g_main_context_is_owner(g_main_context_default()));
    return __real_g_file_new_for_path(path);
}

char *__real_g_file_get_path(GFile *);
char *__wrap_g_file_get_path(GFile *file) {
    GCancellable *cancel = g_object_get_data(G_OBJECT(file), "cancel-during-lookup");
    if (cancel) {
        g_assert(!g_main_context_is_owner(g_main_context_default()));
        g_cancellable_cancel(cancel);
    }
    return __real_g_file_get_path(file);
}

// Never launch a real file manager from the fixture.
static gint launches;
int anthology_test_folder_launches(void) { return g_atomic_int_get(&launches); }

gboolean __wrap_g_app_info_launch_default_for_uri(const char *uri, GAppLaunchContext *context, GError **error) {
    g_assert(!g_main_context_is_owner(g_main_context_default()));
    g_assert(g_str_has_prefix(uri, "file:///"));
    g_atomic_int_inc(&launches);
    return TRUE;
}

void __wrap_g_app_info_launch_default_for_uri_async(const char *uri, GAppLaunchContext *context,
                                                   GCancellable *cancel, GAsyncReadyCallback callback, gpointer data) {
    g_error("Async URI dispatch can resolve mounts on the caller's context");
}
