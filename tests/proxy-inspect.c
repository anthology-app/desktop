#include "proxy-inspect.h"
#include <mpv/client.h>

static mpv_handle *fixture_player;
mpv_handle *__real_mpv_create(void);
mpv_handle *__wrap_mpv_create(void) { fixture_player = __real_mpv_create(); return fixture_player; }

gboolean anthology_test_proxy_fixture_options(const char *ca_file, const char *driver) {
    if (!g_str_equal(driver, "auto")) {
        int available = 0;
        int status = mpv_get_property(fixture_player, "curl-enabled", MPV_FORMAT_FLAG, &available);
        gboolean curl = g_str_equal(driver, "curl");
        if (status < 0 ? curl : mpv_set_property_string(fixture_player, "curl-enabled", curl ? "yes" : "no") < 0)
            return FALSE;
    }
    return (!*ca_file || mpv_set_property_string(fixture_player, "tls-ca-file", ca_file) >= 0) &&
        mpv_set_property_string(fixture_player, "end", "0.08") >= 0;
}

char *anthology_test_proxy_protocol_option(const char *name) {
    mpv_node options = {0};
    if (mpv_get_property(fixture_player, "stream-lavf-o", MPV_FORMAT_NODE, &options) < 0) return NULL;
    char *result = NULL;
    if (options.format == MPV_FORMAT_NODE_MAP && options.u.list) {
        for (int i = 0; i < options.u.list->num; i++)
            if (g_str_equal(options.u.list->keys[i], name) && options.u.list->values[i].format == MPV_FORMAT_STRING)
                result = g_strdup(options.u.list->values[i].u.string);
    }
    mpv_free_node_contents(&options); return result;
}
