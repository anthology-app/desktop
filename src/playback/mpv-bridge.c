#define _GNU_SOURCE
#include "mpv-bridge.h"
#include <dirent.h>
#include <unistd.h>
#include <mpv/client.h>
#include <libavformat/avio.h>
#include <libavutil/opt.h>
#include <mpv/stream_cb.h>
#include <mpv/render_gl.h>
#include <epoxy/gl.h>
#include <epoxy/egl.h>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/wayland/gdkwayland.h>
#endif
#ifdef GDK_WINDOWING_X11
#include <gdk/x11/gdkx.h>
#include <epoxy/glx.h>
#endif
#include <glib/gstdio.h>
#include <stdint.h>
#include <stdlib.h>

#define NORMALIZATION_REQUEST_BASE (UINT64_C(1) << 63)
#define SEEK_REQUEST_BASE (UINT64_C(1) << 62)
#define LOAD_REQUEST_BASE (UINT64_C(1) << 61)
#define VIDEO_PROBE_BASE (UINT64_C(1) << 60)
#define DECODER_PROBE_BASE (UINT64_C(1) << 59)

typedef struct {
    gatomicrefcount refs;
    AnthologyPlayerWakeup function;
    void *data;
    GDestroyNotify destroy;
} WakeClosure;

static void wake_closure_unref(WakeClosure *closure) {
    if (closure && g_atomic_ref_count_dec(&closure->refs)) {
        if (closure->destroy) closure->destroy(closure->data);
        g_free(closure);
    }
}

struct AnthologyPlayer {
    mpv_handle *handle;
    mpv_render_context *render;
    gint update;
    GHashTable *numbers;
    uint64_t seek_generation;
    uint64_t load_generation;
    uint64_t decoder_probe;
    gboolean replacing;
    gboolean awaiting_start;
    gboolean split_audio;
    gboolean prefer_lavf;
    gboolean monitor_split;
    uint64_t stream_probe;
    double next_stream_probe;
    unsigned missing_audio;
    gboolean seek_pending;
    gboolean seek_accepted;
    gboolean seek_started;
    double seek_target;
    gboolean subtitle_text;
    const char *renderer;
    const char *hwdec;
    char *decoder;
    char *video_codec;
    char *audio_codec;
    char *video_cache_directory;
    gboolean video_cache_active;
    gboolean network_route_set;
    gboolean normalizing;
    gboolean normalization_used;
    gboolean normalization_pending;
    gboolean normalization_reported;
    uint64_t normalization_generation;
    uint64_t normalization_chain_error;
    int normalization_events;
    AnthologyPlaybackFailure failure;
    AnthologyPlaybackFailure transport_error;
    mpv_event *pending_event;
    AnthologyStreamOpen stream_open;
    void *stream_data;
    GDestroyNotify stream_destroy;
    GMutex wake_lock;
    GMainContext *context;
    GSource *wake_source;
    WakeClosure *wakeup;
};

// One source for the lifetime of a registered callback. The ready time is
// either disabled or immediate, so idle playback never schedules a timer.
static gboolean dispatch(GSource *source, GSourceFunc callback, gpointer data) {
    (void) callback;
    AnthologyPlayer *player = data;
    g_mutex_lock(&player->wake_lock);
    g_source_set_ready_time(source, -1);
    WakeClosure *closure = player->wakeup;
    if (closure) g_atomic_ref_count_inc(&closure->refs);
    g_mutex_unlock(&player->wake_lock);
    // A callback may unregister itself or close/free the player synchronously.
    // Keep its target alive and never access player again after invoking it.
    if (closure) closure->function(closure->data);
    wake_closure_unref(closure);
    return G_SOURCE_CONTINUE;
}

// mpv may call from decoder/render threads. Coalesce work onto the owning context.
static void wake(void *data) {
    AnthologyPlayer *player = data;
    g_mutex_lock(&player->wake_lock);
    if (player->wake_source) g_source_set_ready_time(player->wake_source, 0);
    g_mutex_unlock(&player->wake_lock);
}

void anthology_player_set_wakeup(AnthologyPlayer *player, AnthologyPlayerWakeup callback, void *data, GDestroyNotify destroy) {
    WakeClosure *next = NULL;
    if (callback) {
        next = g_new0(WakeClosure, 1); g_atomic_ref_count_init(&next->refs);
        next->function = callback; next->data = data; next->destroy = destroy;
    }
    g_mutex_lock(&player->wake_lock);
    WakeClosure *previous = player->wakeup;
    player->wakeup = next;
    if (player->wake_source) {
        g_source_destroy(player->wake_source);
        g_clear_pointer(&player->wake_source, g_source_unref);
    }
    if (callback) {
        static GSourceFuncs funcs = {.dispatch = dispatch};
        player->wake_source = g_source_new(&funcs, sizeof(GSource));
        g_source_set_callback(player->wake_source, NULL, player, NULL);
        g_source_set_priority(player->wake_source, G_PRIORITY_HIGH_IDLE);
        g_source_set_ready_time(player->wake_source, 0);
        g_source_attach(player->wake_source, player->context);
    }
    g_mutex_unlock(&player->wake_lock);
    wake_closure_unref(previous);
}

// libmpv invokes these on its own threads. GIO cancellation interrupts network reads.
typedef struct {
    GInputStream *input;
    GCancellable *cancel;
} AnthologyStream;

static int64_t stream_read(void *cookie, char *buffer, uint64_t length) {
    AnthologyStream *stream = cookie;
    return g_input_stream_read(stream->input, buffer, MIN(length, G_MAXSSIZE), stream->cancel, NULL);
}
static int64_t stream_seek(void *cookie, int64_t offset) {
    AnthologyStream *stream = cookie;
    return g_seekable_seek(G_SEEKABLE(stream->input), offset, G_SEEK_SET, stream->cancel, NULL) ? offset : MPV_ERROR_GENERIC;
}
static int64_t stream_size(void *cookie) {
    AnthologyStream *stream = cookie;
    GSeekable *seekable = G_SEEKABLE(stream->input);
    goffset previous = g_seekable_tell(seekable);
    if (!g_seekable_seek(seekable, 0, G_SEEK_END, stream->cancel, NULL)) return MPV_ERROR_UNSUPPORTED;
    goffset size = g_seekable_tell(seekable);
    if (!g_seekable_seek(seekable, previous, G_SEEK_SET, stream->cancel, NULL)) return MPV_ERROR_GENERIC;
    return size;
}
static void stream_cancel(void *cookie) {
    AnthologyStream *stream = cookie;
    g_cancellable_cancel(stream->cancel);
}
static void stream_close(void *cookie) {
    AnthologyStream *stream = cookie;
    g_input_stream_close(stream->input, NULL, NULL);
    g_object_unref(stream->input);
    g_object_unref(stream->cancel);
    g_free(stream);
}
static int stream_open(void *data, char *uri, mpv_stream_cb_info *info) {
    AnthologyPlayer *player = data;
    GInputStream *input = player->stream_open(uri, player->stream_data);
    if (!input) return MPV_ERROR_LOADING_FAILED;
    if (!G_IS_SEEKABLE(input)) { g_object_unref(input); return MPV_ERROR_LOADING_FAILED; }
    AnthologyStream *stream = g_new0(AnthologyStream, 1);
    stream->input = input;
    stream->cancel = g_cancellable_new();
    *info = (mpv_stream_cb_info) {.cookie = stream, .read_fn = stream_read,
        .seek_fn = stream_seek, .size_fn = stream_size, .cancel_fn = stream_cancel, .close_fn = stream_close};
    return 0;
}
int anthology_player_register_stream(AnthologyPlayer *player, AnthologyStreamOpen callback, void *data, GDestroyNotify destroy) {
    if (player->stream_open) { if (destroy) destroy(data); return MPV_ERROR_INVALID_PARAMETER; }
    player->stream_open = callback; player->stream_data = data; player->stream_destroy = destroy;
    return mpv_stream_cb_add_ro(player->handle, "anthology", player, stream_open);
}

static void *get_proc(void *context, const char *name) {
#ifdef GDK_WINDOWING_X11
    if (context) return (void *) glXGetProcAddressARB((const GLubyte *) name);
#else
    (void) context;
#endif
    return (void *) eglGetProcAddress(name);
}

static void update(void *data) {
    AnthologyPlayer *player = data;
    if (g_atomic_int_compare_and_exchange(&player->update, 0, 1)) wake(player);
}

static AnthologyPlayer *create_player(const char *audio_output, gboolean sample) {
    AnthologyPlayer *player = g_new0(AnthologyPlayer, 1);
    g_mutex_init(&player->wake_lock);
    player->context = g_main_context_ref_thread_default();
    player->numbers = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
    player->handle = mpv_create();
    if (!player->handle) { anthology_player_free(player); return NULL; }
    const char *options[][2] = {
        {"config", "no"}, {"load-scripts", "no"}, {"ytdl", "no"},
        {"terminal", "no"}, {"msg-level", "all=no"}, {"input-default-bindings", "no"},
        {"input-vo-keyboard", "no"}, {"idle", "yes"}, {"vo", sample ? "null" : "libmpv"},
        {"keep-open", "no"}, {"network-timeout", "15"}, {"cookies", "no"}, {"tls-verify", "yes"},
        {"cache", "yes"}, {"cache-pause-initial", "no"}, {"cache-secs", "20"}, {"demuxer-max-bytes", "32MiB"}, {"demuxer-max-back-bytes", "8MiB"},
        {"audio-display", "no"}, {"sub-auto", "no"}, {"resume-playback", "no"},
        {"audio-client-name", "Anthology"}, {"title", "${media-title}"}, {"force-media-title", "Anthology"},
        // Bounded ranges avoid servers throttling a single open-ended request.
        {"stream-lavf-o", "request_size=4194304,multiple_requests=1,short_seek_size=1048576,"
                          "reconnect=1,reconnect_on_http_error=5xx,reconnect_delay_max=2,reconnect_max_retries=2"},
        {"demuxer-cache-unlink-files", "immediate"},
        {"demuxer-lavf-o", "live_start_index=-1"},
        // Until GTK provides a current context, only copy decoders are safe.
        // Keep mpv's in-stream decoder fallback and packet replay enabled.
        {"hwdec-software-fallback", "3"},
        {"save-position-on-quit", "no"}, {"hwdec", sample ? "no" : "vaapi-copy,nvdec-copy"},
        {"gapless-audio", "weak"}, {"prefetch-playlist", "yes"}
    };
    for (size_t i = 0; i < G_N_ELEMENTS(options); i++) {
        int status = mpv_set_option_string(player->handle, options[i][0], options[i][1]);
        // With Lua disabled (our Flatpak), the built-in ytdl hook and its
        // switch are both absent. Still require it to be off when present.
        if (status == MPV_ERROR_OPTION_NOT_FOUND && g_str_equal(options[i][0], "ytdl")) continue;
        if (status < 0) {
            anthology_player_free(player);
            return NULL;
        }
    }
    // mpv may select its curl stream driver before trying FFmpeg. Older
    // builds without that driver still honor the FFmpeg dictionary above.
    int curl_status = mpv_set_option_string(player->handle, "curl-max-request-size", "4MiB");
    if (curl_status < 0 && curl_status != MPV_ERROR_OPTION_NOT_FOUND) {
        anthology_player_free(player);
        return NULL;
    }
    // A failed curl range can look like a clean EOF on just one track.
    // Prefer FFmpeg for recordings only when it can bound HTTP requests.
    const AVClass *http = avio_protocol_get_class("http");
    player->prefer_lavf = curl_status >= 0 && http &&
        av_opt_find(&http, "request_size", NULL, 0, AV_OPT_SEARCH_FAKE_OBJ);
    if (!sample) {
        char *cache_dir = g_build_filename(g_get_user_cache_dir(), "anthology", "video", NULL);
        if (g_file_test("/proc/self/fd", G_FILE_TEST_IS_DIR) && g_mkdir_with_parents(cache_dir, 0700) == 0) {
            char *resolved = realpath(cache_dir, NULL);
            if (resolved && mpv_set_option_string(player->handle, "demuxer-cache-dir", resolved) >= 0)
                player->video_cache_directory = g_strdup(resolved);
            free(resolved);
        }
        g_free(cache_dir);
    }
    if (audio_output && mpv_set_option_string(player->handle, "ao", audio_output) < 0) {
        anthology_player_free(player); return NULL;
    }
    if (mpv_initialize(player->handle) < 0) {
        anthology_player_free(player);
        return NULL;
    }
    mpv_request_log_messages(player->handle, "warn");
    mpv_set_wakeup_callback(player->handle, wake, player);
    const char *numbers[] = {"time-pos", "duration", "speed", "volume", "sid", "audio-params/channel-count", "video-params/w", "video-params/h", "demuxer-cache-duration", "cache-buffering-state", "frame-drop-count", "decoder-frame-drop-count",
                             "container-fps", "video-bitrate", "audio-bitrate"};
    for (size_t i = 0; i < G_N_ELEMENTS(numbers); i++)
        mpv_observe_property(player->handle, 0, numbers[i], MPV_FORMAT_DOUBLE);
    mpv_observe_property(player->handle, 0, "seekable", MPV_FORMAT_FLAG);
    mpv_observe_property(player->handle, 0, "pause", MPV_FORMAT_FLAG);
    mpv_observe_property(player->handle, 0, "paused-for-cache", MPV_FORMAT_FLAG);
    mpv_observe_property(player->handle, 0, "sub-text", MPV_FORMAT_STRING);
    mpv_observe_property(player->handle, 0, "hwdec-current", MPV_FORMAT_STRING);
    mpv_observe_property(player->handle, 0, "video-format", MPV_FORMAT_STRING);
    mpv_observe_property(player->handle, 0, "audio-codec-name", MPV_FORMAT_STRING);
    return player;
}

AnthologyPlayer *anthology_player_new(const char *audio_output) {
    return create_player(audio_output, FALSE);
}

AnthologyPlayer *anthology_player_sample_new(void) {
    return create_player("null", TRUE);
}

int anthology_player_realize(AnthologyPlayer *player, GtkGLArea *area) {
    gtk_gl_area_make_current(area);
    if (gtk_gl_area_get_error(area)) return -1;
    GdkDisplay *display = gtk_widget_get_display(GTK_WIDGET(area));
    gboolean egl = eglGetCurrentContext() != EGL_NO_CONTEXT;
    mpv_opengl_init_params init = {.get_proc_address = get_proc};
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_OPENGL},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &init}, {0}, {0}
    };
    // GDK owns the display through our retained GL context. Don't open
    // another connection or assume the first DRM device drives this window.
    player->renderer = "OpenGL";
#ifdef GDK_WINDOWING_WAYLAND
    if (GDK_IS_WAYLAND_DISPLAY(display)) {
        params[2] = (mpv_render_param) {MPV_RENDER_PARAM_WL_DISPLAY, gdk_wayland_display_get_wl_display(display)};
        player->renderer = "OpenGL (Wayland)";
    }
#endif
#ifdef GDK_WINDOWING_X11
    G_GNUC_BEGIN_IGNORE_DEPRECATIONS
    if (GDK_IS_X11_DISPLAY(display)) {
        params[2] = (mpv_render_param) {MPV_RENDER_PARAM_X11_DISPLAY, gdk_x11_display_get_xdisplay(display)};
        player->renderer = egl ? "OpenGL (X11/EGL)" : "OpenGL (X11/GLX)";
        if (!egl) init.get_proc_address_ctx = player;
    }
    G_GNUC_END_IGNORE_DEPRECATIONS
#endif
    // Restrict direct CUDA interop to the actual NVIDIA GL device. VA-API
    // import needs EGL and a native display. mpv probes the codec/profile
    // and tries the ordered candidates before falling back to software.
    const char *vendor = (const char *) glGetString(GL_VENDOR);
    if (params[2].data && vendor && strstr(vendor, "NVIDIA"))
        player->hwdec = "nvdec,nvdec-copy,vaapi-copy";
    else if (params[2].data && egl)
        player->hwdec = "vaapi,vaapi-copy,nvdec-copy";
    int result = mpv_render_context_create(&player->render, player->handle, params);
    if (result >= 0) mpv_render_context_set_update_callback(player->render, update, player);
    return result;
}

void anthology_player_release_renderer(AnthologyPlayer *player, GdkGLContext *context) {
    gdk_gl_context_make_current(context);
    if (player->render) {
        mpv_render_context_set_update_callback(player->render, NULL, NULL);
        mpv_render_context_free(player->render);
    }
    player->render = NULL;
    gdk_gl_context_clear_current();
}

gboolean anthology_player_render(AnthologyPlayer *player, int width, int height) {
    if (!player->render || width <= 0 || height <= 0) return FALSE;
    GLint framebuffer;
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &framebuffer);
    mpv_opengl_fbo fbo = {.fbo = framebuffer, .w = width, .h = height};
    int flip = 1, block = 0;
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_OPENGL_FBO, &fbo}, {MPV_RENDER_PARAM_FLIP_Y, &flip},
        {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {0}
    };
    uint64_t update_flags = mpv_render_context_update(player->render);
    return mpv_render_context_render(player->render, params) >= 0 &&
        (update_flags & MPV_RENDER_UPDATE_FRAME) != 0;
}

gboolean anthology_player_needs_render(AnthologyPlayer *player) {
    return g_atomic_int_compare_and_exchange(&player->update, 1, 0);
}

static gboolean inherited_proxy_present(void) {
    const char *names[] = {"http_proxy", "https_proxy", "all_proxy", "no_proxy",
                           "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY"};
    for (size_t i = 0; i < G_N_ELEMENTS(names); i++) {
        const char *value = g_getenv(names[i]);
        if (value && *value) return TRUE;
    }
    return FALSE;
}

static gboolean http_source(const char *url) {
    return url && (g_ascii_strncasecmp(url, "https://", 8) == 0 || g_ascii_strncasecmp(url, "http://", 7) == 0);
}

static gboolean has_network_route(AnthologyPlayer *player) {
    return player->network_route_set && !inherited_proxy_present();
}

static void reset_stream_probe(AnthologyPlayer *player) {
    player->stream_probe++;
    player->missing_audio = 0;
    player->next_stream_probe = 0;
}

static uint64_t replace_file(AnthologyPlayer *player, gboolean split_audio) {
    player->seek_generation++;
    player->seek_pending = FALSE;
    player->monitor_split = FALSE;
    reset_stream_probe(player);
    player->split_audio = split_audio;
    player->decoder_probe++;
    g_clear_pointer(&player->decoder, g_free);
    player->replacing = TRUE;
    player->awaiting_start = FALSE;
    return LOAD_REQUEST_BASE | ++player->load_generation;
}

int anthology_player_command(AnthologyPlayer *player, const char **args) {
    if ((g_str_equal(args[0], "loadfile") || g_str_equal(args[0], "sub-add")) &&
        http_source(args[1]) && !has_network_route(player))
        return MPV_ERROR_OPTION_ERROR;
    uint64_t id = g_str_equal(args[0], "sub-add") ? 6 : 0;
    gboolean seek = g_str_equal(args[0], "seek");
    if (seek) {
        reset_stream_probe(player);
        id = SEEK_REQUEST_BASE | ++player->seek_generation;
    } else if (g_str_equal(args[0], "loadfile") && (!args[2] || g_str_equal(args[2], "replace"))) {
        id = replace_file(player, FALSE);
    }
    int status = mpv_command_async(player->handle, id, args);
    if (seek) {
        player->seek_pending = status >= 0;
        player->seek_accepted = FALSE;
        player->seek_started = FALSE;
        player->seek_target = g_ascii_strtod(args[1], NULL);
    } else if (g_str_equal(args[0], "stop")) {
        replace_file(player, FALSE);
    }
    return status;
}

static gboolean owned_normalization(const mpv_node *filter) {
    if (filter->format != MPV_FORMAT_NODE_MAP) return FALSE;
    for (int i = 0; i < filter->u.list->num; i++) {
        const mpv_node *value = &filter->u.list->values[i];
        if (!strcmp(filter->u.list->keys[i], "label") && value->format == MPV_FORMAT_STRING &&
            !strcmp(value->u.string, "anthology-normalize")) return TRUE;
    }
    return FALSE;
}

static int normalization_filters(AnthologyPlayer *player, mpv_node *filters, gboolean *present) {
    *present = FALSE;
    int status = mpv_get_property(player->handle, "af", MPV_FORMAT_NODE, filters);
    if (status < 0) return status;
    if (filters->format != MPV_FORMAT_NODE_ARRAY) {
        mpv_free_node_contents(filters);
        return MPV_ERROR_PROPERTY_FORMAT;
    }
    for (int i = 0; i < filters->u.list->num; i++)
        if (owned_normalization(&filters->u.list->values[i])) *present = TRUE;
    return 0;
}

gboolean anthology_player_normalization_active(AnthologyPlayer *player) {
    mpv_node filters;
    gboolean present;
    if (normalization_filters(player, &filters, &present) < 0) return FALSE;
    mpv_free_node_contents(&filters);
    return present;
}

/* Verify the result of removal instead of trusting a queued command. If an AF
 * command failed, retry only our label, then preserve every unrelated filter's
 * full node (including its parameters) when rewriting the option as a fallback. */
static int remove_normalization(AnthologyPlayer *player) {
    mpv_node filters;
    gboolean present;
    int status = normalization_filters(player, &filters, &present);
    if (status < 0) return status;
    mpv_free_node_contents(&filters);
    if (!present) return 0;
    const char *remove[] = {"af", "remove", "@anthology-normalize", NULL};
    mpv_command(player->handle, remove);
    status = normalization_filters(player, &filters, &present);
    if (status < 0) return status;
    if (!present) { mpv_free_node_contents(&filters); return 0; }
    mpv_node *values = g_new0(mpv_node, filters.u.list->num);
    int count = 0;
    for (int i = 0; i < filters.u.list->num; i++)
        if (!owned_normalization(&filters.u.list->values[i])) values[count++] = filters.u.list->values[i];
    mpv_node_list list = {.num = count, .values = values};
    mpv_node clean = {.format = MPV_FORMAT_NODE_ARRAY, .u.list = &list};
    status = mpv_set_property(player->handle, "af", MPV_FORMAT_NODE, &clean);
    g_free(values);
    mpv_free_node_contents(&filters);
    if (status < 0) return status;
    status = normalization_filters(player, &filters, &present);
    if (status < 0) return status;
    mpv_free_node_contents(&filters);
    return present ? MPV_ERROR_PROPERTY_ERROR : 0;
}

static uint64_t next_normalization_generation(AnthologyPlayer *player) {
    player->normalization_generation = (player->normalization_generation + 1) & ~NORMALIZATION_REQUEST_BASE;
    if (!player->normalization_generation) player->normalization_generation = 1;
    return NORMALIZATION_REQUEST_BASE | player->normalization_generation;
}

static int normalization_unavailable(AnthologyPlayer *player) {
    player->normalizing = FALSE;
    player->normalization_pending = FALSE;
    next_normalization_generation(player); // Invalidate every superseded reply.
    player->normalization_chain_error = 0;
    int state = player->normalization_reported ? 0 : 32;
    player->normalization_reported = TRUE;
    if (remove_normalization(player) < 0) state |= 2;
    return state;
}

int anthology_player_configure_normalization(AnthologyPlayer *player, gboolean enabled) {
    if (player->normalizing == enabled) {
        if (player->normalization_pending) return 0;
        if (enabled && anthology_player_normalization_active(player)) return 0;
        if (!enabled) {
            if (!player->normalization_used) return 0;
            int status = remove_normalization(player);
            if (status < 0) {
                player->normalization_events |= normalization_unavailable(player);
                wake(player);
            }
            return status;
        }
    }
    uint64_t request = next_normalization_generation(player);
    player->normalizing = enabled;
    player->normalization_pending = TRUE;
    player->normalization_used = TRUE;
    player->normalization_chain_error = 0;
    if (enabled) player->normalization_reported = FALSE;
    const char *filter = enabled ?
        "@anthology-normalize:lavfi=[loudnorm=I=-16:TP=-1.5:LRA=11:linear=false:dual_mono=true,aresample=48000]" :
        "@anthology-normalize";
    const char *args[] = {"af", enabled ? "add" : "remove", filter, NULL};
    int status = mpv_command_async(player->handle, request, args);
    if (status < 0) {
        player->normalization_pending = FALSE;
        if (!enabled && remove_normalization(player) >= 0) return 0;
        player->normalization_events |= normalization_unavailable(player);
        wake(player);
    }
    return status;
}

static int set_http_headers(AnthologyPlayer *player, const char **headers) {
    int length = headers ? g_strv_length((gchar **) headers) : 0;
    mpv_node *values = g_new0(mpv_node, length);
    for (int i = 0; i < length; i++) {
        values[i].format = MPV_FORMAT_STRING;
        values[i].u.string = (char *) headers[i];
    }
    mpv_node_list list = {.num = length, .values = values};
    mpv_node node = {.format = MPV_FORMAT_NODE_ARRAY, .u.list = &list};
    int status = mpv_set_property_async(player->handle, 1, "http-header-fields", MPV_FORMAT_NODE, &node);
    g_free(values);
    return status;
}

int anthology_player_load(AnthologyPlayer *player, const char *url, const char *audio, const char **headers, double start, gboolean recording) {
    if ((http_source(url) || http_source(audio)) && !has_network_route(player))
        return MPV_ERROR_OPTION_ERROR;
    // A failed asynchronous disable must not carry optional processing into
    // a subsequent video or unprocessed song load.
    if (player->normalization_used && !player->normalizing) {
        int status = remove_normalization(player);
        if (status < 0) {
            player->normalization_events |= normalization_unavailable(player);
            wake(player);
            return status;
        }
    }
    int status = set_http_headers(player, headers);
    if (status < 0) return status;
    gboolean use_lavf = recording && player->prefer_lavf && http_source(url);
    if (!audio && start <= 0 && !use_lavf) {
        const char *command[] = {"loadfile", url, "replace", NULL};
        return anthology_player_command(player, command);
    }

    // Bind audio and the resume offset to this entry. Separate asynchronous property
    // writes can race with a load, and a global setting survives the entry.
    char offset[G_ASCII_DTOSTR_BUF_SIZE];
    char *keys[3];
    mpv_node values[3];
    mpv_node_list options = {.keys = keys, .values = values};
    if (use_lavf) {
        keys[options.num] = "curl-enabled";
        values[options.num++] = (mpv_node){.format = MPV_FORMAT_STRING, .u.string = "no"};
    }
    if (audio) {
        keys[options.num] = "audio-files-append";
        values[options.num++] = (mpv_node){.format = MPV_FORMAT_STRING, .u.string = (char *) audio};
    }
    if (start > 0) {
        keys[options.num] = "start";
        values[options.num++] = (mpv_node){.format = MPV_FORMAT_STRING,
                                         .u.string = g_ascii_dtostr(offset, sizeof offset, start)};
    }
    mpv_node args[] = {
        {.format = MPV_FORMAT_STRING, .u.string = "loadfile"},
        {.format = MPV_FORMAT_STRING, .u.string = (char *) url},
        {.format = MPV_FORMAT_STRING, .u.string = "replace"},
        {.format = MPV_FORMAT_INT64, .u.int64 = -1},
        {.format = MPV_FORMAT_NODE_MAP, .u.list = &options},
    };
    mpv_node_list command = {.num = G_N_ELEMENTS(args), .values = args};
    mpv_node node = {.format = MPV_FORMAT_NODE_ARRAY, .u.list = &command};
    return mpv_command_node_async(player->handle, replace_file(player, audio != NULL), &node);
}

int anthology_player_configure_proxy(AnthologyPlayer *player, const char *uri) {
    if (!player || !player->handle) return MPV_ERROR_UNINITIALIZED;
    player->network_route_set = FALSE;
    const char *route = uri ? uri : "";
    // Both transports can consult inherited variables even after options
    // have been applied. NULL clears the route for local playback.
    if (uri && (inherited_proxy_present() || (*route && !g_str_has_prefix(route, "http://"))))
        return MPV_ERROR_OPTION_ERROR;

    mpv_node previous = {0};
    int status = mpv_get_property(player->handle, "stream-lavf-o", MPV_FORMAT_NODE, &previous);
    if (status < 0) return status;
    if (previous.format != MPV_FORMAT_NODE_MAP || !previous.u.list) {
        mpv_free_node_contents(&previous); return MPV_ERROR_PROPERTY_FORMAT;
    }
    int capacity = previous.u.list->num + 1;
    mpv_node *values = g_new0(mpv_node, capacity);
    char **keys = g_new0(char *, capacity);
    int count = 0;
    for (int i = 0; i < previous.u.list->num; i++) {
        if (g_str_equal(previous.u.list->keys[i], "http_proxy")) continue;
        keys[count] = previous.u.list->keys[i]; values[count++] = previous.u.list->values[i];
    }
    keys[count] = "http_proxy";
    values[count].format = MPV_FORMAT_STRING; values[count++].u.string = (char *)route;
    mpv_node_list list = {.num = count, .values = values, .keys = keys};
    mpv_node next = {.format = MPV_FORMAT_NODE_MAP, .u.list = &list};
    // Acknowledge the route on both drivers before enqueueing a network load.
    status = mpv_set_property(player->handle, "stream-lavf-o", MPV_FORMAT_NODE, &next);
    if (status >= 0) status = mpv_set_property_string(player->handle, "http-proxy", route);
    g_free(keys); g_free(values); mpv_free_node_contents(&previous);
    player->network_route_set = status >= 0 && uri != NULL;
    return status;
}

int anthology_player_configure_video_cache(AnthologyPlayer *player, gboolean enabled) {
    // Disk packets let video read five minutes ahead without retaining the
    // media bytes in RAM. mpv still bounds packet metadata and unlinks its
    // temporary files immediately, including when the process crashes.
    int disk = enabled && player->video_cache_directory != NULL;
    player->video_cache_active = FALSE;
    int status = mpv_set_property_async(player->handle, 0, "cache-on-disk", MPV_FORMAT_FLAG, &disk);
    if (status < 0) return status;
    double seconds = disk ? 300 : 20;
    status = mpv_set_property_async(player->handle, 0, "cache-secs", MPV_FORMAT_DOUBLE, &seconds);
    if (status < 0) return status;
    int64_t bytes = (disk ? 64 : 32) * 1024 * 1024;
    status = mpv_set_property_async(player->handle, 0, "demuxer-max-bytes", MPV_FORMAT_INT64, &bytes);
    player->video_cache_active = status >= 0 && disk;
    return status;
}

const char *anthology_player_video_cache_directory(AnthologyPlayer *player) {
    return player->video_cache_directory;
}

int64_t anthology_video_cache_bytes(const char *directory) {
    DIR *descriptors = opendir("/proc/self/fd");
    if (!descriptors) return -1;
    int fd = dirfd(descriptors);
    int64_t bytes = 0;
    size_t prefix_length = strlen(directory);
    // Only read the directory prefix and its trailing separator. This runs
    // four times per second and includes every descriptor owned by GTK/mpv.
    char *prefix = g_malloc(prefix_length + 1);
    struct dirent *entry;
    while ((entry = readdir(descriptors))) {
        if (entry->d_name[0] == '.') continue;
        ssize_t length = readlinkat(fd, entry->d_name, prefix, prefix_length + 1);
        if (length != (ssize_t) prefix_length + 1 || prefix[prefix_length] != '/' ||
            memcmp(prefix, directory, prefix_length) != 0) continue;
        // Both the main demuxer and separate audio use unlinked files.
        struct stat info;
        if (fstatat(fd, entry->d_name, &info, 0) == 0 && S_ISREG(info.st_mode))
            bytes += info.st_size;
    }
    g_free(prefix);
    closedir(descriptors);
    return bytes;
}

gboolean anthology_player_check_video_cache_budget(AnthologyPlayer *player, int64_t bytes, int64_t budget) {
    if (!player->video_cache_active) return FALSE;
    if (bytes >= 0 && bytes < budget) return TRUE;
    // Existing packets remain seekable until unload. Only new packets go to
    // the smaller memory buffer after the limit has been reached.
    anthology_player_configure_video_cache(player, FALSE);
    return FALSE;
}

static AnthologyPlaybackFailure classify_transport(const mpv_event_log_message *log) {
    // Match messages from the transport modules. Never retain provider text
    // or classify a URL merely because its path includes a status number.
    if (!g_str_has_prefix(log->prefix, "ffmpeg") && !g_str_has_prefix(log->prefix, "stream") &&
        !g_str_has_prefix(log->prefix, "curl") && !g_str_has_prefix(log->prefix, "lavf"))
        return ANTHOLOGY_PLAYBACK_FAILURE_UNKNOWN;
    if (strstr(log->text, "407 Proxy Authentication") || strstr(log->text, "Could not resolve proxy") ||
        strstr(log->text, "CONNECT tunnel failed"))
        return ANTHOLOGY_PLAYBACK_FAILURE_PROXY;
    const char *status = strstr(log->text, "HTTP error ");
    if (status) {
        int code = (int) g_ascii_strtoll(status + strlen("HTTP error "), NULL, 10);
        if (code == 401 || code == 403) return ANTHOLOGY_PLAYBACK_FAILURE_EXPIRED_STREAM;
        if (code == 404 || code == 410) return ANTHOLOGY_PLAYBACK_FAILURE_UNAVAILABLE;
        if (code == 407) return ANTHOLOGY_PLAYBACK_FAILURE_PROXY;
        if (code == 408 || code == 429 || (code >= 500 && code <= 599)) return ANTHOLOGY_PLAYBACK_FAILURE_NETWORK;
    }
    if (strstr(log->text, "certificate verification failed") ||
        strstr(log->text, "SSL certificate problem") || strstr(log->text, "Certificate verification failed"))
        return ANTHOLOGY_PLAYBACK_FAILURE_CERTIFICATE;
    if (strstr(log->text, "Could not resolve host") || strstr(log->text, "Failed to resolve hostname") ||
        strstr(log->text, "Couldn't resolve host name") ||
        strstr(log->text, "Connection refused") || strstr(log->text, "Connection reset") ||
        strstr(log->text, "Couldn't connect to server") || strstr(log->text, "Network is unreachable") ||
        strstr(log->text, "Connection timed out") || strstr(log->text, "Operation timed out") ||
        strstr(log->text, "Timeout was reached"))
        return ANTHOLOGY_PLAYBACK_FAILURE_NETWORK;
    return ANTHOLOGY_PLAYBACK_FAILURE_UNKNOWN;
}

static AnthologyPlaybackFailure classify_end_error(AnthologyPlayer *player, int error) {
    switch (error) {
    case MPV_ERROR_AO_INIT_FAILED: return ANTHOLOGY_PLAYBACK_FAILURE_AUDIO_OUTPUT;
    case MPV_ERROR_VO_INIT_FAILED: return ANTHOLOGY_PLAYBACK_FAILURE_VIDEO_OUTPUT;
    case MPV_ERROR_NOTHING_TO_PLAY:
    case MPV_ERROR_UNKNOWN_FORMAT:
    case MPV_ERROR_UNSUPPORTED: return ANTHOLOGY_PLAYBACK_FAILURE_INVALID_MEDIA;
    default: return player->transport_error;
    }
}

static void observe_log(AnthologyPlayer *player, const mpv_event_log_message *log) {
    // Keep classifications only. Provider messages can include URLs and headers.
    if (player->normalizing && log->log_level <= MPV_LOG_LEVEL_ERROR &&
        (strstr(log->text, "loudnorm") || strstr(log->prefix, "anthology-normalize")))
        player->normalization_chain_error = player->normalization_generation;
    AnthologyPlaybackFailure hint = classify_transport(log);
    if (hint != ANTHOLOGY_PLAYBACK_FAILURE_UNKNOWN)
        player->transport_error = hint;
}

// mpv can deliver END_FILE, IDLE, then the buffered HTTP error. Inspect
// only adjacent diagnostics already in the queue, never wait for more or
// attribute a subsequent file's log to this failure.
static void collect_load_error(AnthologyPlayer *player) {
    for (int i = 0; i < 64; i++) {
        mpv_event *event = mpv_wait_event(player->handle, 0);
        if (event->event_id == MPV_EVENT_NONE) break;
        if (event->event_id == MPV_EVENT_IDLE) continue;
        if (event->event_id != MPV_EVENT_LOG_MESSAGE) {
            // libmpv owns this event until the next mpv_wait_event call.
            player->pending_event = event;
            break;
        }
        observe_log(player, event->data);
    }
}

AnthologyPlaybackFailure anthology_player_failure(AnthologyPlayer *player) {
    return player->failure;
}

// The primary demuxer belongs to the video in a split load. Its EOF
// flag alone can mean the complete clip is already buffered.
static gboolean video_exhausted(mpv_event_property *property, double position) {
    if (!property || property->format != MPV_FORMAT_NODE || !property->data) return FALSE;
    const mpv_node *node = property->data;
    if (node->format != MPV_FORMAT_NODE_MAP) return FALSE;
    gboolean eof = FALSE;
    double end = -1;
    for (int i = 0; i < node->u.list->num; i++) {
        const char *key = node->u.list->keys[i];
        const mpv_node *value = &node->u.list->values[i];
        if (g_str_equal(key, "eof") && value->format == MPV_FORMAT_FLAG) eof = value->u.flag;
        if (g_str_equal(key, "cache-end") && value->format == MPV_FORMAT_DOUBLE) end = value->u.double_;
    }
    return eof && end >= 0 && position > end + 2;
}

static gboolean split_interrupted(AnthologyPlayer *player, mpv_event *event) {
    if (!player->monitor_split) return FALSE;
    if (event->reply_userdata == (VIDEO_PROBE_BASE | player->stream_probe))
        return event->error >= 0 && video_exhausted(event->data, anthology_player_number(player, "time-pos"));
    if (event->reply_userdata != player->stream_probe) return FALSE;
    // An exhausted external track still has an aid and channel count.
    // Its playback timestamp disappears while video keeps advancing.
    if (event->error >= 0) player->missing_audio = 0;
    return event->error == MPV_ERROR_PROPERTY_UNAVAILABLE && ++player->missing_audio >= 4;
}

// The observed set is fixed. Reuse the same slots for per-frame updates.
static void store_number(AnthologyPlayer *player, const char *name, double number) {
    double *slot = g_hash_table_lookup(player->numbers, name);
    if (!slot) {
        slot = g_new(double, 1);
        g_hash_table_insert(player->numbers, g_strdup(name), slot);
    }
    *slot = number;
}

int anthology_player_poll(AnthologyPlayer *player) {
    int state = player->normalization_events;
    player->normalization_events = 0;
    for (int count = 0; count < 64; count++) {
        mpv_event *event = player->pending_event;
        player->pending_event = NULL;
        if (!event) event = mpv_wait_event(player->handle, 0);
        if (event->event_id == MPV_EVENT_NONE) return state;
        // A stopped file can still have queued load, EOF or failure events.
        // Only accept file events once the latest replacement has started.
        if (event->event_id == MPV_EVENT_COMMAND_REPLY && (event->reply_userdata & LOAD_REQUEST_BASE)) {
            if (event->reply_userdata != (LOAD_REQUEST_BASE | player->load_generation)) continue;
            if (event->error >= 0) player->awaiting_start = TRUE;
        }
        if (event->event_id == MPV_EVENT_START_FILE) {
            if (player->awaiting_start) player->replacing = player->awaiting_start = FALSE;
            player->transport_error = ANTHOLOGY_PLAYBACK_FAILURE_UNKNOWN;
        }
        if (player->replacing && (event->event_id == MPV_EVENT_FILE_LOADED ||
            event->event_id == MPV_EVENT_END_FILE || event->event_id == MPV_EVENT_SEEK ||
            event->event_id == MPV_EVENT_PLAYBACK_RESTART)) continue;

        if (event->event_id == MPV_EVENT_GET_PROPERTY_REPLY && split_interrupted(player, event)) {
            player->monitor_split = FALSE;
            player->failure = ANTHOLOGY_PLAYBACK_FAILURE_NETWORK;
            wake(player);
            return state | 2;
        }
        gboolean decoder_reply = event->event_id == MPV_EVENT_GET_PROPERTY_REPLY &&
            event->reply_userdata == (DECODER_PROBE_BASE | player->decoder_probe) && event->error >= 0;
        if (event->event_id == MPV_EVENT_PROPERTY_CHANGE || decoder_reply) {
            mpv_event_property *property = event->data;
            if (g_str_equal(property->name, "sub-text")) {
                player->subtitle_text = property->format == MPV_FORMAT_STRING && property->data &&
                    *(char **) property->data && **(char **) property->data;
            } else if (g_str_equal(property->name, "hwdec-current") ||
                       g_str_equal(property->name, "video-format") || g_str_equal(property->name, "audio-codec-name")) {
                char **slot = g_str_equal(property->name, "hwdec-current") ? &player->decoder :
                    g_str_equal(property->name, "video-format") ? &player->video_codec : &player->audio_codec;
                // Unavailable during teardown is distinct from a positive
                // "no" after an in-stream software fallback. Retain the last
                // observation for this file only.
                if (slot == &player->decoder) {
                    if (player->replacing || property->format != MPV_FORMAT_STRING ||
                        !property->data || !*(char **) property->data) continue;
                    player->decoder_probe++; // A newer observation supersedes a pending reply.
                }
                g_free(*slot);
                *slot = property->format == MPV_FORMAT_STRING && property->data ?
                    g_strdup(*(char **) property->data) : NULL;
            } else {
                double value = 0;
                if (property->format == MPV_FORMAT_DOUBLE && property->data) value = *(double *) property->data;
                if (property->format == MPV_FORMAT_FLAG && property->data) value = *(int *) property->data;
                // A queued "unavailable" notification from the old file can
                // follow FILE_LOADED without another change on the new file.
                if (property->format == MPV_FORMAT_NONE && !player->replacing &&
                    (g_str_equal(property->name, "audio-params/channel-count") ||
                     g_str_equal(property->name, "video-params/w") || g_str_equal(property->name, "video-params/h") ||
                     g_str_equal(property->name, "duration") || g_str_equal(property->name, "time-pos"))) {
                    int status = mpv_get_property(player->handle, property->name, MPV_FORMAT_DOUBLE, &value);
                    // Retain the last playhead and duration for EOF recovery.
                    if (status < 0 && (g_str_equal(property->name, "time-pos") || g_str_equal(property->name, "duration"))) {
                        continue;
                    }
                }
                store_number(player, property->name, value);
                if (player->monitor_split && !player->seek_pending && property->format == MPV_FORMAT_DOUBLE &&
                    g_str_equal(property->name, "time-pos") && value >= player->next_stream_probe &&
                    value + 3 < anthology_player_number(player, "duration")) {
                    player->next_stream_probe = value + 1;
                    mpv_get_property_async(player->handle, ++player->stream_probe, "audio-pts", MPV_FORMAT_DOUBLE);
                    if (anthology_player_number(player, "demuxer-cache-duration") <= 0)
                        mpv_get_property_async(player->handle, VIDEO_PROBE_BASE | player->stream_probe,
                                               "demuxer-cache-state", MPV_FORMAT_NODE);
                }
            }
        }
        if (event->event_id == MPV_EVENT_FILE_LOADED) {
            // mpv can open a video successfully even if its external audio failed.
            // The observed channel count can still belong to the previous file.
            if (player->split_audio) {
                player->split_audio = FALSE;
                int64_t aid = 0;
                if (mpv_get_property(player->handle, "aid", MPV_FORMAT_INT64, &aid) < 0 || aid <= 0) {
                    player->failure = player->transport_error;
                    if (player->failure == ANTHOLOGY_PLAYBACK_FAILURE_UNKNOWN ||
                        player->failure == ANTHOLOGY_PLAYBACK_FAILURE_UNAVAILABLE)
                        player->failure = ANTHOLOGY_PLAYBACK_FAILURE_NETWORK;
                    wake(player);
                    return state | 2;
                }
                player->monitor_split = TRUE;
            }
            // Property-change events can follow FILE_LOADED in the queue. Make
            // seekability available now so the first resume seek is not lost.
            const char *names[] = {"time-pos", "duration", "speed", "volume", "audio-params/channel-count", "video-params/w", "video-params/h"};
            for (size_t i = 0; i < G_N_ELEMENTS(names); i++) {
                double value = 0;
                mpv_get_property(player->handle, names[i], MPV_FORMAT_DOUBLE, &value);
                store_number(player, names[i], value);
            }
            const char *flags[] = {"seekable", "pause", "paused-for-cache"};
            for (size_t i = 0; i < G_N_ELEMENTS(flags); i++) {
                int flag = 0;
                mpv_get_property(player->handle, flags[i], MPV_FORMAT_FLAG, &flag);
                store_number(player, flags[i], flag);
            }
            state |= 1;
        }
        if (event->event_id == MPV_EVENT_SEEK && player->seek_pending && player->seek_accepted)
            player->seek_started = TRUE;
        if (event->event_id == MPV_EVENT_PLAYBACK_RESTART) {
            // Property notifications can be coalesced across replacement.
            // A synchronous read here can block GTK while mpv waits to draw.
            if (player->render)
                mpv_get_property_async(player->handle, DECODER_PROBE_BASE | ++player->decoder_probe,
                                       "hwdec-current", MPV_FORMAT_STRING);
            if (player->seek_pending && player->seek_started) {
                // The observed time-pos may still be queued behind this event.
                double value;
                if (mpv_get_property(player->handle, "time-pos", MPV_FORMAT_DOUBLE, &value) >= 0)
                    store_number(player, "time-pos", value);
                player->seek_pending = FALSE;
            }
            player->normalization_chain_error = 0;
            player->transport_error = ANTHOLOGY_PLAYBACK_FAILURE_UNKNOWN;
            state |= 8;
        }
        if (event->event_id == MPV_EVENT_LOG_MESSAGE) observe_log(player, event->data);
        if (event->event_id == MPV_EVENT_COMMAND_REPLY && (event->reply_userdata & NORMALIZATION_REQUEST_BASE)) {
            if (event->reply_userdata != (NORMALIZATION_REQUEST_BASE | player->normalization_generation)) continue;
            player->normalization_pending = FALSE;
            if (player->normalizing) {
                if (event->error < 0 || !anthology_player_normalization_active(player))
                    state |= normalization_unavailable(player);
            } else if (remove_normalization(player) < 0) state |= normalization_unavailable(player);
        } else if (event->event_id == MPV_EVENT_COMMAND_REPLY && (event->reply_userdata & SEEK_REQUEST_BASE)) {
            if (event->reply_userdata != (SEEK_REQUEST_BASE | player->seek_generation)) continue;
            player->seek_accepted = event->error >= 0;
            if (event->error < 0) {
                player->seek_pending = FALSE;
                player->failure = ANTHOLOGY_PLAYBACK_FAILURE_CONFIGURATION;
                state |= 2;
            }
        } else if ((event->event_id == MPV_EVENT_COMMAND_REPLY || event->event_id == MPV_EVENT_SET_PROPERTY_REPLY) && event->error < 0) {
            if (event->reply_userdata != 8) {
                g_printerr("libmpv request %llu: %s\n", (unsigned long long) event->reply_userdata, mpv_error_string(event->error));
                player->failure = ANTHOLOGY_PLAYBACK_FAILURE_CONFIGURATION;
                state |= event->reply_userdata == 6 ? 16 : 2;
            }
        }
        if (event->event_id == MPV_EVENT_END_FILE) {
            player->monitor_split = FALSE;
            mpv_event_end_file end = *(mpv_event_end_file *)event->data;
            // A failed range request may end playback before PLAYBACK_RESTART.
            // Keep the requested position available to the recovery handler.
            if (player->seek_pending && (end.reason == MPV_END_FILE_REASON_EOF ||
                                         end.reason == MPV_END_FILE_REASON_ERROR)) {
                store_number(player, "time-pos", player->seek_target);
            }
            player->seek_pending = FALSE;
            if (end.reason == MPV_END_FILE_REASON_ERROR) {
                if (end.error == MPV_ERROR_LOADING_FAILED) collect_load_error(player);
                player->failure = classify_end_error(player, end.error);
                // Some libavfilter failures surface only when audio starts,
                // after the add command succeeded. Disable once before the
                // coordinator's ordinary recovery retries the current item.
                if (player->normalizing && (end.error == MPV_ERROR_AO_INIT_FAILED ||
                    player->normalization_chain_error == player->normalization_generation)) {
                    state |= normalization_unavailable(player);
                    player->failure = ANTHOLOGY_PLAYBACK_FAILURE_NORMALIZATION;
                }
                g_printerr("libmpv media: %s (category=%d)\n", mpv_error_string(end.error), player->failure);
                state |= 2;
            }
            player->transport_error = ANTHOLOGY_PLAYBACK_FAILURE_UNKNOWN;
            if (end.reason == MPV_END_FILE_REASON_EOF) state |= 4;
        }
        // Preserve file-boundary ordering for a prepared playlist handoff.
        if (state & (1 | 2 | 4 | 8 | 16 | 32)) { wake(player); return state; }
    }
    wake(player); // Drain a full batch without waiting for another mpv notification.
    return state;
}

double anthology_player_number(AnthologyPlayer *player, const char *property) {
    // Checkpoints may run before mpv emits the updated playhead.
    if (player->seek_pending && g_str_equal(property, "time-pos")) return player->seek_target;
    double *value = g_hash_table_lookup(player->numbers, property);
    return value ? *value : 0;
}

gboolean anthology_player_flag(AnthologyPlayer *player, const char *property) {
    return anthology_player_number(player, property) != 0;
}

gboolean anthology_player_has_subtitle_text(AnthologyPlayer *player) {
    return player->subtitle_text;
}

const char *anthology_player_hwdec(AnthologyPlayer *player) { return player->hwdec ? player->hwdec : "vaapi-copy,nvdec-copy"; }
const char *anthology_player_renderer(AnthologyPlayer *player) { return player->renderer; }
const char *anthology_player_video_codec(AnthologyPlayer *player) { return player->video_codec; }
const char *anthology_player_audio_codec(AnthologyPlayer *player) { return player->audio_codec; }
const char *anthology_player_decoder(AnthologyPlayer *player) { return player->decoder ? player->decoder : "no"; }

void anthology_player_shutdown(AnthologyPlayer *player) {
    // Called on a worker after the GL context has been released on the GTK thread.
    if (player->handle) {
        mpv_set_wakeup_callback(player->handle, NULL, NULL);
        mpv_terminate_destroy(player->handle);
    }
    player->handle = NULL;
    if (player->stream_destroy) player->stream_destroy(player->stream_data);
    player->stream_destroy = NULL; player->stream_data = NULL;
}

void anthology_player_free(AnthologyPlayer *player) {
    if (!player) return;
    g_assert(player->render == NULL);
    anthology_player_set_wakeup(player, NULL, NULL, NULL);
    anthology_player_shutdown(player);
    g_hash_table_unref(player->numbers);
    g_free(player->video_cache_directory);
    g_free(player->decoder);
    g_free(player->audio_codec);
    g_free(player->video_codec);
    g_main_context_unref(player->context);
    g_mutex_clear(&player->wake_lock);
    g_free(player);
}
