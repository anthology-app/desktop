#include "performance-counters.h"
#include <sqlite3.h>
#include <unistd.h>

static gint audio_reads, hashes, sql_prepares, directory_scans, timers;
void anthology_test_reset_counters(void) {
    g_atomic_int_set(&audio_reads, 0); g_atomic_int_set(&hashes, 0);
    g_atomic_int_set(&sql_prepares, 0); g_atomic_int_set(&directory_scans, 0); g_atomic_int_set(&timers, 0);
}
int anthology_test_audio_reads(void) { return g_atomic_int_get(&audio_reads); }
int anthology_test_hashes(void) { return g_atomic_int_get(&hashes); }
int anthology_test_sql_prepares(void) { return g_atomic_int_get(&sql_prepares); }
int anthology_test_directory_scans(void) { return g_atomic_int_get(&directory_scans); }
int anthology_test_timers(void) { return g_atomic_int_get(&timers); }

gboolean __real_g_file_get_contents(const gchar*, gchar**, gsize*, GError**);
gboolean __wrap_g_file_get_contents(const gchar *path, gchar **data, gsize *length, GError **error) {
    if (g_str_has_suffix(path, ".audio")) g_atomic_int_inc(&audio_reads);
    return __real_g_file_get_contents(path, data, length, error);
}
ssize_t __real_read(int, void*, size_t);
static void count_audio_read(int fd) {
    char descriptor[64], path[4096];
    g_snprintf(descriptor, sizeof descriptor, "/proc/self/fd/%d", fd);
    ssize_t size = readlink(descriptor, path, sizeof path - 1);
    if (size >= 0) {
        path[size] = '\0';
        if (g_str_has_suffix(path, ".audio")) g_atomic_int_inc(&audio_reads);
    }
}
ssize_t __wrap_read(int fd, void *data, size_t length) {
    count_audio_read(fd);
    return __real_read(fd, data, length);
}
/* Fortified release builds route reads with a dynamic buffer through this ABI. */
ssize_t __real___read_chk(int, void*, size_t, size_t);
ssize_t __wrap___read_chk(int fd, void *data, size_t length, size_t capacity) {
    count_audio_read(fd);
    return __real___read_chk(fd, data, length, capacity);
}
gchar *__real_g_compute_checksum_for_data(GChecksumType, const guchar*, gsize);
gchar *__wrap_g_compute_checksum_for_data(GChecksumType type, const guchar *data, gsize length) {
    g_atomic_int_inc(&hashes);
    return __real_g_compute_checksum_for_data(type, data, length);
}
int __real_sqlite3_prepare_v2(sqlite3*, const char*, int, sqlite3_stmt**, const char**);
int __wrap_sqlite3_prepare_v2(sqlite3 *db, const char *sql, int length, sqlite3_stmt **stmt, const char **tail) {
    g_atomic_int_inc(&sql_prepares);
    return __real_sqlite3_prepare_v2(db, sql, length, stmt, tail);
}
void __real_g_file_enumerate_children_async(GFile*, const char*, GFileQueryInfoFlags, int, GCancellable*, GAsyncReadyCallback, void*);
void __wrap_g_file_enumerate_children_async(GFile *file, const char *attributes, GFileQueryInfoFlags flags,
                                           int priority, GCancellable *cancel, GAsyncReadyCallback callback, void *data) {
    g_atomic_int_inc(&directory_scans);
    __real_g_file_enumerate_children_async(file, attributes, flags, priority, cancel, callback, data);
}
guint __real_g_timeout_add_full(gint, guint, GSourceFunc, gpointer, GDestroyNotify);
guint __wrap_g_timeout_add_full(gint priority, guint interval, GSourceFunc callback, gpointer data, GDestroyNotify destroy) {
    g_atomic_int_inc(&timers);
    return __real_g_timeout_add_full(priority, interval, callback, data, destroy);
}
