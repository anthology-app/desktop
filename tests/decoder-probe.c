#include <glib.h>
#include <mpv/client.h>
#include <string.h>

// Keep real rendering and restart events. Deliver a stale probe result
// immediately after a newer software decoder notification.
static uint64_t pending;
static int stage;

int __real_mpv_get_property_async(mpv_handle *, uint64_t, const char *, mpv_format);
int __wrap_mpv_get_property_async(mpv_handle *handle, uint64_t id, const char *name, mpv_format format) {
    if (!stage && !strcmp(name, "hwdec-current")) {
        g_assert_cmpint(format, ==, MPV_FORMAT_STRING);
        pending = id;
        stage = 1;
        return 0;
    }
    return __real_mpv_get_property_async(handle, id, name, format);
}

mpv_event *__real_mpv_wait_event(mpv_handle *, double);
mpv_event *__wrap_mpv_wait_event(mpv_handle *handle, double timeout) {
    static char *active;
    static mpv_event_property property = {.name = "hwdec-current", .format = MPV_FORMAT_STRING, .data = &active};
    static mpv_event event;
    if (stage == 1 || stage == 2) {
        active = stage == 1 ? "no" : "vaapi";
        event = (mpv_event) {.event_id = stage == 1 ? MPV_EVENT_PROPERTY_CHANGE : MPV_EVENT_GET_PROPERTY_REPLY,
                             .reply_userdata = stage == 1 ? 0 : pending, .data = &property};
        stage++;
        return &event;
    }
    return __real_mpv_wait_event(handle, timeout);
}

gboolean anthology_test_decoder_probed(void) { return stage == 3; }
