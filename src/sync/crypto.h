#pragma once
#include <gio/gio.h>

gchar *anthology_sync_new_identity (GError **error);
gchar *anthology_sync_fingerprint (const gchar *pem, GError **error);
gchar *anthology_sync_random_secret (GError **error);
gboolean anthology_sync_equal_secret (const gchar *a, const gchar *b);
