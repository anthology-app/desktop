#include <gdk/gdk.h>

// Hold successful decodes just before returning, like a blocked loader cleanup.
static GMutex mutex;
static GCond released;
static gboolean hold;
static gint decoded, textures;

void anthology_test_hold_decodes(gboolean enabled) {
    g_mutex_lock(&mutex);
    hold = enabled;
    if (!hold) g_cond_broadcast(&released);
    g_mutex_unlock(&mutex);
}

int anthology_test_decodes(void) { return g_atomic_int_get(&decoded); }
int anthology_test_textures(void) { return textures; }

GdkPixbuf *__real_gdk_pixbuf_new_from_stream_at_scale(GInputStream *, int, int, gboolean, GCancellable *, GError **);
GdkPixbuf *__wrap_gdk_pixbuf_new_from_stream_at_scale(GInputStream *stream, int width, int height,
                                                     gboolean preserve, GCancellable *cancel, GError **error) {
    g_assert(!g_main_context_is_owner(g_main_context_default()));
    GdkPixbuf *result = __real_gdk_pixbuf_new_from_stream_at_scale(stream, width, height, preserve, cancel, error);
    if (result) {
        g_mutex_lock(&mutex);
        g_atomic_int_inc(&decoded);
        while (hold) g_cond_wait(&released, &mutex);
        g_mutex_unlock(&mutex);
    }
    return result;
}

GdkTexture *__real_gdk_texture_new_for_pixbuf(GdkPixbuf *);
GdkTexture *__wrap_gdk_texture_new_for_pixbuf(GdkPixbuf *pixbuf) {
    g_assert(g_main_context_is_owner(g_main_context_default()));
    textures++;
    return __real_gdk_texture_new_for_pixbuf(pixbuf);
}
