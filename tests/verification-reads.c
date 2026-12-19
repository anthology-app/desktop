#include <sys/stat.h>
#include <unistd.h>
#include <glib.h>

static dev_t watched_device;
static ino_t watched_inode;
static gint reads;

void anthology_test_watch_reads(const char *path) {
    struct stat info;
    g_assert_cmpint(stat(path, &info), ==, 0);
    watched_device = info.st_dev; watched_inode = info.st_ino;
    g_atomic_int_set(&reads, 0);
}

int anthology_test_read_count(void) { return g_atomic_int_get(&reads); }

ssize_t __real_read(int fd, void *buffer, size_t length);
ssize_t __wrap_read(int fd, void *buffer, size_t length) {
    struct stat info;
    if (!fstat(fd, &info) && info.st_dev == watched_device && info.st_ino == watched_inode)
        g_atomic_int_inc(&reads);
    return __real_read(fd, buffer, length);
}
