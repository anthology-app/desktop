#include <gtk/gtk.h>
#include <qrencode.h>

GdkTexture *anthology_sync_qr_texture (const char *text) {
    QRcode *code = QRcode_encodeString8bit (text, 0, QR_ECLEVEL_M);
    if (!code) return NULL;
    const int scale = 4, border = 4;
    int side = (code->width + 2 * border) * scale;
    gsize size = (gsize) side * side * 4;
    guint8 *pixels = g_malloc (size);
    for (int y = 0; y < side; y++) for (int x = 0; x < side; x++) {
        int qx = x / scale - border, qy = y / scale - border;
        gboolean black = qx >= 0 && qy >= 0 && qx < code->width && qy < code->width && (code->data[qy * code->width + qx] & 1);
        gsize at = ((gsize) y * side + x) * 4;
        pixels[at] = pixels[at + 1] = pixels[at + 2] = black ? 0 : 255;
        pixels[at + 3] = 255;
    }
    QRcode_free (code);
    GBytes *bytes = g_bytes_new_take (pixels, size);
    GdkTexture *texture = GDK_TEXTURE (gdk_memory_texture_new (side, side, GDK_MEMORY_R8G8B8A8, bytes, side * 4));
    g_bytes_unref (bytes);
    return texture;
}
