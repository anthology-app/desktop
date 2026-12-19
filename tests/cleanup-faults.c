#define _GNU_SOURCE
#include <gio/gio.h>
#include <sys/stat.h>
#include <errno.h>

/* Link wrappers are confined to the cleanup regression executable. */
static gint sync_failure;
static GCancellable *rename_cancel;

void cleanup_fail_directory_sync(void) { g_atomic_int_set(&sync_failure, 1); }
void cleanup_cancel_after_rename(GCancellable *cancel) { g_set_object(&rename_cancel, cancel); }

int __real_fsync(int fd);
int __wrap_fsync(int fd) {
    struct stat info;
    if (!fstat(fd, &info) && S_ISDIR(info.st_mode) && g_atomic_int_compare_and_exchange(&sync_failure, 1, 0)) {
        errno = EIO;
        return -1;
    }
    return __real_fsync(fd);
}

int __real_renameat2(int a, const char *from, int b, const char *to, unsigned int flags);
int __wrap_renameat2(int a, const char *from, int b, const char *to, unsigned int flags) {
    int result = __real_renameat2(a, from, b, to, flags);
    if (!result && rename_cancel) {
        g_cancellable_cancel(rename_cancel);
        g_clear_object(&rename_cancel);
    }
    return result;
}
