#pragma once
#include <gtk/gtk.h>
#include <gio/gio.h>
#include <stdint.h>
typedef GInputStream *(*AnthologyStreamOpen)(const char *uri, void *data);
typedef void (*AnthologyPlayerWakeup)(void *data);
typedef struct AnthologyPlayer AnthologyPlayer;
typedef enum {
    ANTHOLOGY_PLAYBACK_FAILURE_UNKNOWN,
    ANTHOLOGY_PLAYBACK_FAILURE_NETWORK,
    ANTHOLOGY_PLAYBACK_FAILURE_EXPIRED_STREAM,
    ANTHOLOGY_PLAYBACK_FAILURE_UNAVAILABLE,
    ANTHOLOGY_PLAYBACK_FAILURE_PROXY,
    ANTHOLOGY_PLAYBACK_FAILURE_CERTIFICATE,
    ANTHOLOGY_PLAYBACK_FAILURE_AUDIO_OUTPUT,
    ANTHOLOGY_PLAYBACK_FAILURE_VIDEO_OUTPUT,
    ANTHOLOGY_PLAYBACK_FAILURE_INVALID_MEDIA,
    ANTHOLOGY_PLAYBACK_FAILURE_CONFIGURATION,
    ANTHOLOGY_PLAYBACK_FAILURE_NORMALIZATION,
} AnthologyPlaybackFailure;
AnthologyPlayer *anthology_player_new(const char *audio_output);
AnthologyPlayer *anthology_player_sample_new(void);
void anthology_player_free(AnthologyPlayer *player);
int anthology_player_realize(AnthologyPlayer *player, GtkGLArea *area);
void anthology_player_release_renderer(AnthologyPlayer *player, GdkGLContext *context);
gboolean anthology_player_render(AnthologyPlayer *player, int width, int height);
gboolean anthology_player_needs_render(AnthologyPlayer *player);
int anthology_player_command(AnthologyPlayer *player, const char **args);
int anthology_player_load(AnthologyPlayer *player, const char *url, const char *audio, const char **headers, double start, gboolean recording);
int anthology_player_configure_video_cache(AnthologyPlayer *player, gboolean enabled);
const char *anthology_player_video_cache_directory(AnthologyPlayer *player);
int64_t anthology_video_cache_bytes(const char *directory);
gboolean anthology_player_check_video_cache_budget(AnthologyPlayer *player, int64_t bytes, int64_t budget);
int anthology_player_configure_proxy(AnthologyPlayer *player, const char *uri);
int anthology_player_configure_normalization(AnthologyPlayer *player, gboolean enabled);
gboolean anthology_player_normalization_active(AnthologyPlayer *player);
int anthology_player_poll(AnthologyPlayer *player);
AnthologyPlaybackFailure anthology_player_failure(AnthologyPlayer *player);
double anthology_player_number(AnthologyPlayer *player, const char *property);
gboolean anthology_player_flag(AnthologyPlayer *player, const char *property);
gboolean anthology_player_has_subtitle_text(AnthologyPlayer *player);
const char *anthology_player_hwdec(AnthologyPlayer *player);
const char *anthology_player_renderer(AnthologyPlayer *player);
const char *anthology_player_video_codec(AnthologyPlayer *player);
const char *anthology_player_audio_codec(AnthologyPlayer *player);
const char *anthology_player_decoder(AnthologyPlayer *player);
void anthology_player_shutdown(AnthologyPlayer *player);
void anthology_player_set_wakeup(AnthologyPlayer *player, AnthologyPlayerWakeup callback, void *data, GDestroyNotify destroy);

int anthology_player_register_stream(AnthologyPlayer *player, AnthologyStreamOpen callback, void *data, GDestroyNotify destroy);
