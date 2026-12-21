#include <glib.h>

// GPollFunc takes an unsigned length. Vala's binding generates a signed one.
static GPollFunc original_poll;
static guint blocking_polls;

static gint count_polls(GPollFD *fds, guint count, gint timeout) {
    if (timeout != 0) blocking_polls++;
    return original_poll(fds, count, timeout);
}

void measurement_track_polls(gboolean enabled) {
    GMainContext *context = g_main_context_default();
    if (enabled) original_poll = g_main_context_get_poll_func(context);
    g_main_context_set_poll_func(context, enabled ? count_polls : original_poll);
}

guint measurement_poll_count(void) {
    return blocking_polls;
}
