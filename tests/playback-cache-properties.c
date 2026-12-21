#include "playback-cache-properties.h"
#include <mpv/client.h>
#include <glib.h>
#include <libavformat/avio.h>
#include <libavutil/opt.h>

// Inspect the real bridge's player without adding test-only production APIs.
static mpv_handle *player;
mpv_handle *__real_mpv_create(void);
mpv_handle *__wrap_mpv_create(void) { return player = __real_mpv_create(); }

gboolean anthology_test_video_driver(const char *name) {
    if (g_str_equal(name, "auto")) return TRUE;
    int active;
    gboolean has_curl = mpv_get_property(player, "curl-enabled", MPV_FORMAT_FLAG, &active) >= 0;
    gboolean curl = g_str_equal(name, "curl");
    if (!has_curl) return !curl;
    return mpv_set_property_string(player, "curl-enabled", curl ? "yes" : "no") >= 0;
}

gboolean anthology_test_video_bounded_ranges(void) {
    int curl = 0;
    if (mpv_get_property(player, "curl-enabled", MPV_FORMAT_FLAG, &curl) >= 0 && curl) return TRUE;
    return anthology_test_lavf_ranges();
}

gboolean anthology_test_lavf_ranges(void) {
    const AVClass *http = avio_protocol_get_class("http");
    return http && av_opt_find(&http, "request_size", NULL, 0, AV_OPT_SEARCH_FAKE_OBJ) != NULL;
}

double anthology_test_player_number(const char *name) {
    const char *field = strchr(name, '/');
    if (field) {
        char *property = g_strndup(name, field - name);
        mpv_node node;
        int status = mpv_get_property(player, property, MPV_FORMAT_NODE, &node);
        g_free(property);
        if (status < 0) return 0;
        double result = 0;
        if (node.format == MPV_FORMAT_NODE_MAP) {
            for (int i = 0; i < node.u.list->num; i++) {
                if (!g_str_equal(node.u.list->keys[i], field + 1)) continue;
                mpv_node value = node.u.list->values[i];
                if (value.format == MPV_FORMAT_DOUBLE) result = value.u.double_;
                else if (value.format == MPV_FORMAT_INT64) result = value.u.int64;
                else if (value.format == MPV_FORMAT_FLAG) result = value.u.flag;
            }
        }
        mpv_free_node_contents(&node);
        return result;
    }
    double value = 0;
    mpv_get_property(player, name, MPV_FORMAT_DOUBLE, &value);
    return value;
}
int anthology_test_player_flag(const char *name) {
    if (strchr(name, '/')) return anthology_test_player_number(name) != 0;
    int value = 0;
    mpv_get_property(player, name, MPV_FORMAT_FLAG, &value);
    return value;
}
