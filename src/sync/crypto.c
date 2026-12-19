#include "crypto.h"
#include <gnutls/gnutls.h>
#include <gnutls/x509.h>
#include <gnutls/crypto.h>
#include <string.h>
#include <time.h>

static gboolean initialized (GError **error) {
    static gsize ready;
    if (g_once_init_enter (&ready)) {
        int result = gnutls_global_init ();
        g_once_init_leave (&ready, result == GNUTLS_E_SUCCESS ? 1 : 2);
    }
    if (ready == 1) return TRUE;
    g_set_error_literal (error, G_IO_ERROR, G_IO_ERROR_FAILED, "TLS could not be initialized");
    return FALSE;
}

gchar *anthology_sync_random_secret (GError **error) {
    unsigned char bytes[32];
    if (!initialized (error)) return NULL;
    if (gnutls_rnd (GNUTLS_RND_RANDOM, bytes, sizeof bytes) < 0) {
        g_set_error_literal (error, G_IO_ERROR, G_IO_ERROR_FAILED, "Secure randomness is unavailable");
        return NULL;
    }
    gchar *hex = g_malloc (65);
    for (guint i = 0; i < sizeof bytes; i++) g_snprintf (hex + 2 * i, 3, "%02x", bytes[i]);
    gnutls_memset (bytes, 0, sizeof bytes);
    return hex;
}

gboolean anthology_sync_equal_secret (const gchar *a, const gchar *b) {
    if (!a || !b || strlen (a) != 64 || strlen (b) != 64) return FALSE;
    return gnutls_memcmp (a, b, 64) == 0;
}

gchar *anthology_sync_new_identity (GError **error) {
    gnutls_x509_privkey_t key = NULL;
    gnutls_x509_crt_t cert = NULL;
    gnutls_datum_t key_pem = {0}, cert_pem = {0};
    unsigned char serial[16];
    gchar *result = NULL;
    int rc = GNUTLS_E_INTERNAL_ERROR;
    if (!initialized (error)) return NULL;
#define CHECK(call) do { rc = (call); if (rc < 0) goto done; } while (0)
    CHECK (gnutls_x509_privkey_init (&key));
    CHECK (gnutls_x509_privkey_generate (key, GNUTLS_PK_ECDSA, GNUTLS_CURVE_TO_BITS (GNUTLS_ECC_CURVE_SECP256R1), 0));
    CHECK (gnutls_x509_crt_init (&cert));
    CHECK (gnutls_x509_crt_set_version (cert, 3));
    CHECK (gnutls_rnd (GNUTLS_RND_RANDOM, serial, sizeof serial));
    serial[0] &= 0x7f;
    serial[0] |= 1;
    CHECK (gnutls_x509_crt_set_serial (cert, serial, sizeof serial));
    CHECK (gnutls_x509_crt_set_dn_by_oid (cert, GNUTLS_OID_X520_COMMON_NAME, 0, "Anthology Sync", 14));
    CHECK (gnutls_x509_crt_set_key (cert, key));
    CHECK (gnutls_x509_crt_set_activation_time (cert, time (NULL) - 86400));
    CHECK (gnutls_x509_crt_set_expiration_time (cert, time (NULL) + (time_t) 10 * 365 * 86400));
    CHECK (gnutls_x509_crt_set_basic_constraints (cert, 0, -1));
    CHECK (gnutls_x509_crt_set_key_usage (cert, GNUTLS_KEY_DIGITAL_SIGNATURE));
    CHECK (gnutls_x509_crt_set_key_purpose_oid (cert, GNUTLS_KP_TLS_WWW_SERVER, 0));
    CHECK (gnutls_x509_crt_sign2 (cert, cert, key, GNUTLS_DIG_SHA256, 0));
    CHECK (gnutls_x509_crt_export2 (cert, GNUTLS_X509_FMT_PEM, &cert_pem));
    CHECK (gnutls_x509_privkey_export2_pkcs8 (key, GNUTLS_X509_FMT_PEM, NULL, GNUTLS_PKCS_PLAIN, &key_pem));
    result = g_strdup_printf ("%.*s%.*s", cert_pem.size, cert_pem.data, key_pem.size, key_pem.data);
done:
    if (!result) g_set_error_literal (error, G_IO_ERROR, G_IO_ERROR_FAILED, "Could not create the sync certificate");
    if (key_pem.data) { gnutls_memset (key_pem.data, 0, key_pem.size); gnutls_free (key_pem.data); }
    if (cert_pem.data) gnutls_free (cert_pem.data);
    if (cert) gnutls_x509_crt_deinit (cert);
    if (key) gnutls_x509_privkey_deinit (key);
    return result;
#undef CHECK
}

gchar *anthology_sync_fingerprint (const gchar *pem, GError **error) {
    gnutls_x509_crt_t cert = NULL;
    unsigned char digest[32];
    size_t size = sizeof digest;
    gchar *result = NULL;
    if (!initialized (error)) return NULL;
    if (gnutls_x509_crt_init (&cert) < 0) goto done;
    gnutls_datum_t input = {(unsigned char *) pem, strlen (pem)};
    if (gnutls_x509_crt_import (cert, &input, GNUTLS_X509_FMT_PEM) < 0) goto done;
    if (gnutls_x509_crt_get_fingerprint (cert, GNUTLS_DIG_SHA256, digest, &size) < 0) goto done;
    result = g_malloc (65);
    for (guint i = 0; i < size; i++) g_snprintf (result + 2 * i, 3, "%02x", digest[i]);
done:
    if (cert) gnutls_x509_crt_deinit (cert);
    if (!result) g_set_error_literal (error, G_IO_ERROR, G_IO_ERROR_INVALID_DATA, "The sync certificate is invalid");
    return result;
}
