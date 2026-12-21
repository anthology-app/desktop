#include "normalization-faults.h"
#include <mpv/client.h>
#include <stdint.h>
#include <string.h>

/* All faults are confined to the native fixture. Keep the real libmpv handle
 * and filter graph, replacing only selected asynchronous replies/operations. */
static mpv_handle *player;
static gboolean hold_enable, late_captured, late_released, latest_replied;
static gboolean fail_async_remove, fail_sync_remove;
static uint64_t held_id, latest_id, failed_remove_id;
static int deferred_stage, rewrites;
static int end_reasons[6];
static mpv_event event;
static int http_stage;
static gboolean http_next_file;

void anthology_test_late_http_error(gboolean next_file) {
    http_stage = 1;
    http_next_file = next_file;
}

void anthology_test_normalization_reset(void) {
    hold_enable = late_captured = late_released = latest_replied = FALSE;
    fail_async_remove = fail_sync_remove = FALSE;
    held_id = latest_id = failed_remove_id = 0;
    deferred_stage = rewrites = 0;
    memset(end_reasons, 0, sizeof(end_reasons));
}
void anthology_test_normalization_hold_enable(void) { hold_enable = TRUE; }
gboolean anthology_test_normalization_late_ready(void) { return late_captured && latest_replied; }
void anthology_test_normalization_release_failure(void) { g_assert(late_captured); late_released = TRUE; }
void anthology_test_normalization_fail_remove(void) { fail_async_remove = fail_sync_remove = TRUE; }
void anthology_test_normalization_deferred_failure(void) { deferred_stage = 1; }
int anthology_test_normalization_rewrites(void) { return rewrites; }

static gboolean normalization_command(const char **args, const char *operation) {
    return args && args[0] && args[1] && args[2] && !strcmp(args[0], "af") &&
        !strcmp(args[1], operation) && g_str_has_prefix(args[2], "@anthology-normalize");
}

mpv_handle *__real_mpv_create(void);
mpv_handle *__wrap_mpv_create(void) { return player = __real_mpv_create(); }

static int hook_error;
void anthology_test_ytdl_unavailable(gboolean missing) {
    hook_error = missing ? MPV_ERROR_OPTION_NOT_FOUND : MPV_ERROR_OPTION_ERROR;
}

int __real_mpv_set_option_string(mpv_handle *, const char *, const char *);
int __wrap_mpv_set_option_string(mpv_handle *handle, const char *name, const char *value) {
    if (hook_error && !strcmp(name, "ytdl")) {
        g_assert_cmpstr(value, ==, "no");
        int error = hook_error;
        hook_error = 0;
        return error;
    }
    return __real_mpv_set_option_string(handle, name, value);
}

int __real_mpv_command_async(mpv_handle*, uint64_t, const char**);
int __wrap_mpv_command_async(mpv_handle *handle, uint64_t id, const char **args) {
    if (normalization_command(args, "add")) {
        g_assert(id & (UINT64_C(1) << 63));
        latest_id = id; latest_replied = FALSE;
        if (hold_enable) { held_id = id; hold_enable = FALSE; }
    }
    if (normalization_command(args, "remove") && fail_async_remove) {
        fail_async_remove = FALSE; failed_remove_id = id;
        return 0; // Pretend it queued, leaving the real owned filter present.
    }
    return __real_mpv_command_async(handle, id, args);
}

int __real_mpv_command(mpv_handle*, const char**);
int __wrap_mpv_command(mpv_handle *handle, const char **args) {
    if (normalization_command(args, "remove") && fail_sync_remove) {
        fail_sync_remove = FALSE; return MPV_ERROR_COMMAND;
    }
    return __real_mpv_command(handle, args);
}

int __real_mpv_set_property(mpv_handle*, const char*, mpv_format, void*);
int __wrap_mpv_set_property(mpv_handle *handle, const char *name, mpv_format format, void *data) {
    if (!strcmp(name, "af") && format == MPV_FORMAT_NODE) rewrites++;
    return __real_mpv_set_property(handle, name, format, data);
}

mpv_event *__real_mpv_wait_event(mpv_handle*, double);
mpv_event *__wrap_mpv_wait_event(mpv_handle *handle, double timeout) {
    // mpv prioritizes file events over buffered log messages. A new file
    // between the two must end attribution to the previous load.
    if (http_stage) {
        static mpv_event_end_file end = {.reason = MPV_END_FILE_REASON_ERROR, .error = MPV_ERROR_LOADING_FAILED};
        static mpv_event_log_message log = {.prefix = "ffmpeg", .level = "warn",
            .text = "http: HTTP error 403 Forbidden", .log_level = MPV_LOG_LEVEL_WARN};
        switch (http_stage++) {
        case 1: event = (mpv_event) {.event_id = MPV_EVENT_END_FILE, .data = &end}; break;
        case 2: event = (mpv_event) {.event_id = http_next_file ? MPV_EVENT_START_FILE : MPV_EVENT_IDLE}; break;
        case 3: event = (mpv_event) {.event_id = MPV_EVENT_LOG_MESSAGE, .data = &log}; break;
        default:
            event = (mpv_event) {.event_id = MPV_EVENT_END_FILE, .data = &end};
            http_stage = 0;
        }
        return &event;
    }
    if (late_released) {
        late_released = late_captured = FALSE;
        event = (mpv_event) {.event_id = MPV_EVENT_COMMAND_REPLY, .error = MPV_ERROR_COMMAND, .reply_userdata = held_id};
        held_id = 0; return &event;
    }
    if (failed_remove_id) {
        event = (mpv_event) {.event_id = MPV_EVENT_COMMAND_REPLY, .error = MPV_ERROR_COMMAND, .reply_userdata = failed_remove_id};
        failed_remove_id = 0; return &event;
    }
    if (deferred_stage == 1) {
        static mpv_event_log_message log = {.prefix = "af/lavfi", .level = "error", .text = "Could not initialize loudnorm audio filter", .log_level = MPV_LOG_LEVEL_ERROR};
        event = (mpv_event) {.event_id = MPV_EVENT_LOG_MESSAGE, .data = &log};
        deferred_stage = 2; return &event;
    }
    if (deferred_stage == 2) {
        static mpv_event_end_file end = {.reason = MPV_END_FILE_REASON_ERROR, .error = MPV_ERROR_AO_INIT_FAILED};
        event = (mpv_event) {.event_id = MPV_EVENT_END_FILE, .data = &end};
        deferred_stage = 0; return &event;
    }
    while (TRUE) {
        mpv_event *reply = __real_mpv_wait_event(handle, timeout);
        if (reply->event_id == MPV_EVENT_COMMAND_REPLY && held_id && reply->reply_userdata == held_id) {
            late_captured = TRUE; continue;
        }
        if (reply->event_id == MPV_EVENT_COMMAND_REPLY && reply->reply_userdata == latest_id) latest_replied = TRUE;
        if (reply->event_id == MPV_EVENT_END_FILE && reply->data) {
            mpv_event_end_file *end = reply->data;
            if (end->reason >= 0 && end->reason < 6) end_reasons[end->reason]++;
        }
        return reply;
    }
}

char *anthology_test_normalization_diagnostics(void) {
    int paused = 0, eof = 0, idle = 0, core_idle = 0;
    double position = -1, duration = -1, playlist = -1;
    mpv_get_property(player, "pause", MPV_FORMAT_FLAG, &paused);
    mpv_get_property(player, "eof-reached", MPV_FORMAT_FLAG, &eof);
    mpv_get_property(player, "idle-active", MPV_FORMAT_FLAG, &idle);
    mpv_get_property(player, "core-idle", MPV_FORMAT_FLAG, &core_idle);
    mpv_get_property(player, "time-pos", MPV_FORMAT_DOUBLE, &position);
    mpv_get_property(player, "duration", MPV_FORMAT_DOUBLE, &duration);
    mpv_get_property(player, "playlist-pos", MPV_FORMAT_DOUBLE, &playlist);
    return g_strdup_printf("native end events: eof=%d stop=%d quit=%d error=%d redirect=%d; pause=%d eof-reached=%d idle=%d core-idle=%d position=%.3f duration=%.3f playlist=%.0f",
        end_reasons[MPV_END_FILE_REASON_EOF], end_reasons[MPV_END_FILE_REASON_STOP], end_reasons[MPV_END_FILE_REASON_QUIT],
        end_reasons[MPV_END_FILE_REASON_ERROR], end_reasons[MPV_END_FILE_REASON_REDIRECT], paused, eof, idle, core_idle, position, duration, playlist);
}

int anthology_test_normalization_filter_count(const char *label) {
    mpv_node filters;
    if (mpv_get_property(player, "af", MPV_FORMAT_NODE, &filters) < 0) return -1;
    int count = 0;
    if (filters.format == MPV_FORMAT_NODE_ARRAY) for (int i = 0; i < filters.u.list->num; i++) {
        mpv_node *filter = &filters.u.list->values[i];
        if (filter->format != MPV_FORMAT_NODE_MAP) continue;
        for (int j = 0; j < filter->u.list->num; j++) {
            mpv_node *value = &filter->u.list->values[j];
            if (!strcmp(filter->u.list->keys[j], "label") && value->format == MPV_FORMAT_STRING && !strcmp(value->u.string, label)) count++;
        }
    }
    mpv_free_node_contents(&filters);
    return count;
}
