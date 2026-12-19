#define _GNU_SOURCE
#include "file-guard.h"
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <dirent.h>
#include <sys/file.h>

static gboolean fail(GError **error) {
    g_set_error_literal(error, G_IO_ERROR, g_io_error_from_errno(errno), "Local download file operation failed");
    return FALSE;
}

/* Resolve every parent through directory descriptors. Never traverse symlinks. */
static int parent_fd(const char *path, char **name, GError **error) {
    if (!g_path_is_absolute(path)) { errno = EINVAL; fail(error); return -1; }
    char **parts = g_strsplit(path, "/", -1);
    int fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    guint length = g_strv_length(parts);
    for (guint i = 1; fd >= 0 && i + 1 < length; i++) {
        if (!parts[i][0] || !strcmp(parts[i], ".")) continue;
        if (!strcmp(parts[i], "..")) { close(fd); fd = -1; errno = EINVAL; break; }
        int next = openat(fd, parts[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        int saved = errno;
        close(fd); fd = next; errno = saved;
    }
    *name = g_strdup(parts[length - 1]);
    g_strfreev(parts);
    if (fd < 0) fail(error);
    else if (!**name || !strcmp(*name, ".") || !strcmp(*name, "..")) {
        close(fd); fd = -1; errno = EINVAL; fail(error);
    }
    return fd;
}

static char *fingerprint_fd(int fd, GCancellable *cancel, GError **error) {
    struct stat before, after;
    if (fstat(fd, &before) || !S_ISREG(before.st_mode) || before.st_size <= 0 || before.st_nlink != 1) {
        errno = EINVAL; fail(error); return NULL;
    }
    GChecksum *sum = g_checksum_new(G_CHECKSUM_SHA256);
    char buffer[128 * 1024];
    ssize_t n;
    while ((n = read(fd, buffer, sizeof buffer)) > 0) {
        if (g_cancellable_set_error_if_cancelled(cancel, error)) { g_checksum_free(sum); return NULL; }
        g_checksum_update(sum, (guchar *)buffer, n);
    }
    if (g_cancellable_set_error_if_cancelled(cancel, error)) { g_checksum_free(sum); return NULL; }
    char *result = NULL;
    if (n < 0 || fstat(fd, &after)) fail(error);
    else if (before.st_size != after.st_size || before.st_mtim.tv_sec != after.st_mtim.tv_sec ||
             before.st_mtim.tv_nsec != after.st_mtim.tv_nsec || before.st_ctim.tv_sec != after.st_ctim.tv_sec ||
             before.st_ctim.tv_nsec != after.st_ctim.tv_nsec) {
        errno = EBUSY; fail(error);
    } else result = g_strdup_printf("%llu:%llu:%llu:%lld:%ld:%s",
        (unsigned long long)after.st_dev, (unsigned long long)after.st_ino,
        (unsigned long long)after.st_size, (long long)after.st_mtim.tv_sec, after.st_mtim.tv_nsec,
        g_checksum_get_string(sum));
    g_checksum_free(sum);
    return result;
}

char *anthology_file_fingerprint_cancellable(const char *path, GCancellable *cancel, GError **error) {
    if (g_cancellable_set_error_if_cancelled(cancel, error)) return NULL;
    char *name = NULL;
    int parent = parent_fd(path, &name, error);
    if (parent < 0) { g_free(name); return NULL; }
    int fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    char *result = NULL;
    if (fd < 0) fail(error);
    else { result = fingerprint_fd(fd, cancel, error); close(fd); }
    close(parent); g_free(name);
    return result;
}

char *anthology_file_fingerprint(const char *path, GError **error) {
    return anthology_file_fingerprint_cancellable(path, NULL, error);
}

typedef struct {
    struct stat info;
    char *fingerprint;
} VerifiedFile;

G_LOCK_DEFINE_STATIC(verified_files);
static GHashTable *verified_files;

static void verified_file_free(void *data) {
    VerifiedFile *file = data;
    g_free(file->fingerprint);
    g_free(file);
}

static gboolean same_file(const struct stat *a, const struct stat *b) {
    return S_ISREG(b->st_mode) && b->st_size > 0 && b->st_nlink == 1 &&
        a->st_dev == b->st_dev && a->st_ino == b->st_ino && a->st_size == b->st_size &&
        a->st_mode == b->st_mode && a->st_uid == b->st_uid && a->st_gid == b->st_gid &&
        a->st_mtim.tv_sec == b->st_mtim.tv_sec && a->st_mtim.tv_nsec == b->st_mtim.tv_nsec &&
        a->st_ctim.tv_sec == b->st_ctim.tv_sec && a->st_ctim.tv_nsec == b->st_ctim.tv_nsec;
}

/* Playback may reuse a successful full hash within this process. Every lookup
 * still resolves parents without symlinks and opens/fstats the file. ctime catches
 * same-size edits even when mtime is restored. Destructive operations always use
 * their independent full verification, never this cache. */
int anthology_file_open_verified(const char *path, const char *expected, GCancellable *cancel, GError **error) {
    if (g_cancellable_set_error_if_cancelled(cancel, error)) return -1;
    char *name = NULL;
    int parent = parent_fd(path, &name, error);
    if (parent < 0) { g_free(name); return -1; }
    int fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    int open_error = errno;
    close(parent); g_free(name);
    if (fd < 0) { errno = open_error; fail(error); return -1; }
    struct stat before, after;
    if (fstat(fd, &before)) { int saved = errno; close(fd); errno = saved; fail(error); return -1; }
    G_LOCK(verified_files);
    VerifiedFile *cached = verified_files ? g_hash_table_lookup(verified_files, path) : NULL;
    gboolean match = cached && !strcmp(cached->fingerprint, expected) && same_file(&cached->info, &before);
    G_UNLOCK(verified_files);
    if (match) {
        if (!g_cancellable_set_error_if_cancelled(cancel, error)) return fd;
        close(fd); return -1;
    }
    char *actual = fingerprint_fd(fd, cancel, error);
    gboolean intact = actual && !strcmp(actual, expected);
    if (intact && (fstat(fd, &after) || !same_file(&before, &after))) {
        errno = EBUSY; fail(error); intact = FALSE;
    }
    g_free(actual);
    G_LOCK(verified_files);
    if (!verified_files) verified_files = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, verified_file_free);
    g_hash_table_remove(verified_files, path);
    if (intact) {
        if (g_hash_table_size(verified_files) >= 128) g_hash_table_remove_all(verified_files);
        VerifiedFile *file = g_new(VerifiedFile, 1);
        file->info = after; file->fingerprint = g_strdup(expected);
        g_hash_table_insert(verified_files, g_strdup(path), file);
    }
    G_UNLOCK(verified_files);
    if (intact) {
        if (lseek(fd, 0, SEEK_SET) == 0) return fd;
        fail(error);
    }
    close(fd);
    return -1;
}

gboolean anthology_file_verify_cached(const char *path, const char *expected, GCancellable *cancel, GError **error) {
    int fd = anthology_file_open_verified(path, expected, cancel, error);
    if (fd < 0) return FALSE;
    close(fd);
    return TRUE;
}

/* Copy across filesystems without following links or replacing a destination.
 * Keep the source until the caller has committed the new ownership record. */
char *anthology_file_copy_verified_cancellable(const char *source, const char *target, const char *expected, GCancellable *cancel, GError **error) {
    if (g_cancellable_set_error_if_cancelled(cancel, error)) return NULL;
    char *from = NULL, *to = NULL, *result = NULL;
    int a = parent_fd(source, &from, error);
    if (a < 0) { g_free(from); return NULL; }
    int b = parent_fd(target, &to, error);
    if (b < 0) { close(a); g_free(from); g_free(to); return NULL; }
    int input = openat(a, from, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    char *before = input < 0 ? NULL : fingerprint_fd(input, cancel, error);
    char *uuid = g_uuid_string_random();
    char *temporary = g_strconcat(".anthology-migration-", uuid, NULL);
    g_free(uuid);
    int output = -1;
    if (input < 0) fail(error);
    else if (before && strcmp(before, expected)) { errno = EBUSY; fail(error); }
    else if (before) {
        output = openat(b, temporary, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (output < 0 || lseek(input, 0, SEEK_SET) < 0) fail(error);
        else {
            gboolean ok = TRUE;
            char buffer[128 * 1024];
            ssize_t count;
            while ((count = read(input, buffer, sizeof buffer)) != 0) {
                if (g_cancellable_set_error_if_cancelled(cancel, error)) { ok = FALSE; break; }
                if (count < 0) { if (errno == EINTR) continue; ok = fail(error); break; }
                ssize_t offset = 0;
                while (offset < count) {
                    ssize_t written = write(output, buffer + offset, count - offset);
                    if (written < 0 && errno == EINTR) continue;
                    if (written <= 0) { ok = fail(error); break; }
                    offset += written;
                }
                if (!ok) break;
            }
            if (ok && (fsync(output) || lseek(output, 0, SEEK_SET) < 0 || lseek(input, 0, SEEK_SET) < 0)) ok = fail(error);
            char *after = ok ? fingerprint_fd(input, cancel, error) : NULL;
            char *copied = after ? fingerprint_fd(output, cancel, error) : NULL;
            if (after && copied) {
                if (strcmp(before, after) || strcmp(strrchr(before, ':'), strrchr(copied, ':'))) {
                    errno = EBUSY; fail(error);
                } else if (renameat2(b, temporary, b, to, RENAME_NOREPLACE) || fsync(b)) fail(error);
                else result = g_strdup(copied);
            }
            g_free(after); g_free(copied);
        }
    }
    if (output >= 0) { close(output); unlinkat(b, temporary, 0); }
    if (input >= 0) close(input);
    close(a); close(b);
    g_free(before); g_free(from); g_free(to); g_free(temporary);
    return result;
}

char *anthology_file_copy_verified(const char *source, const char *target, const char *expected, GError **error) {
    return anthology_file_copy_verified_cancellable(source, target, expected, NULL, error);
}

gboolean anthology_file_publish(const char *source, const char *target, GError **error) {
    char *from = NULL, *to = NULL;
    int a = parent_fd(source, &from, error);
    if (a < 0) { g_free(from); return FALSE; }
    int b = parent_fd(target, &to, error);
    gboolean ok = FALSE;
    if (b >= 0) {
        int fd = openat(a, from, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
        struct stat info;
        if (fd < 0) fail(error);
        else if (fstat(fd, &info) || !S_ISREG(info.st_mode) || info.st_nlink != 1) { errno = EINVAL; fail(error); }
        else if (fsync(fd) || renameat2(a, from, b, to, RENAME_NOREPLACE)) fail(error);
        else if (fsync(b) || fsync(a)) fail(error);
        else ok = TRUE;
        if (fd >= 0) close(fd);
        close(b);
    }
    close(a); g_free(from); g_free(to);
    return ok;
}

gboolean anthology_file_remove_cancellable(const char *path, const char *expected, GCancellable *cancel, GError **error) {
    if (g_cancellable_set_error_if_cancelled(cancel, error)) return FALSE;
    char *name = NULL;
    int parent = parent_fd(path, &name, error);
    if (parent < 0) { g_free(name); return FALSE; }
    int fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    char *actual = fd < 0 ? NULL : fingerprint_fd(fd, cancel, error);
    gboolean ok = FALSE;
    if (fd < 0) fail(error);
    else close(fd);
    if (actual && !strcmp(actual, expected)) {
        char *uuid = g_uuid_string_random();
        char *quarantine = g_strconcat(".anthology-retired-", uuid, NULL);
        g_free(uuid);
        /* Quarantine first, then verify the exact object that would be deleted. */
        if (renameat2(parent, name, parent, quarantine, RENAME_NOREPLACE)) fail(error);
        else {
            fd = openat(parent, quarantine, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
            char *moved = fd < 0 ? NULL : fingerprint_fd(fd, cancel, NULL);
            if (fd >= 0) close(fd);
            if (moved && !strcmp(moved, expected)) {
                if (unlinkat(parent, quarantine, 0) || fsync(parent)) fail(error);
                else ok = TRUE;
            } else {
                /* If replaced concurrently, restore without overwriting anything. */
                renameat2(parent, quarantine, parent, name, RENAME_NOREPLACE);
            }
            g_free(moved);
        }
        g_free(quarantine);
    }
    g_free(actual); g_free(name); close(parent);
    return ok;
}

gboolean anthology_file_remove(const char *path, const char *expected, GError **error) {
    return anthology_file_remove_cancellable(path, expected, NULL, error);
}

/* A missing name is complete; a changed object is preserved; all other failures
 * stay retryable. In particular EBUSY during hashing is not a safety verdict. */
static char *deletion_fingerprint(int parent, const char *name, GCancellable *cancel,
                                  gboolean *missing, GError **error) {
    *missing = FALSE;
    int fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        if (errno == ENOENT) *missing = TRUE;
        else if (errno != ELOOP) fail(error);
        return NULL;
    }
    GError *local = NULL;
    char *result = fingerprint_fd(fd, cancel, &local);
    close(fd);
    if (local) {
        if (g_error_matches(local, G_IO_ERROR, G_IO_ERROR_INVALID_ARGUMENT)) g_clear_error(&local);
        else g_propagate_error(error, local);
    }
    return result;
}

/* Both names are reserved in SQLite until this operation and its directory sync
 * have completed. The quarantine name is durable BEFORE rename, so a crash or
 * cancellation after rename never strands an untracked hidden download. */
gboolean anthology_file_remove_pending(const char *path, const char *quarantine,
                                       const char *expected, GCancellable *cancel, GError **error) {
    if (g_cancellable_set_error_if_cancelled(cancel, error)) return FALSE;
    char *directory = g_path_get_dirname(path), *other = g_path_get_dirname(quarantine);
    if (strcmp(directory, other) || !strcmp(path, quarantine)) {
        g_free(directory); g_free(other); errno = EINVAL; return fail(error);
    }
    g_free(directory); g_free(other);
    char *name = NULL;
    GError *local = NULL;
    int parent = parent_fd(path, &name, &local);
    if (parent < 0) {
        gboolean missing = g_error_matches(local, G_IO_ERROR, G_IO_ERROR_NOT_FOUND);
        gboolean changed = g_error_matches(local, G_IO_ERROR, G_IO_ERROR_NOT_DIRECTORY) ||
                           g_error_matches(local, G_IO_ERROR, G_IO_ERROR_TOO_MANY_LINKS);
        g_free(name);
        if (missing || changed) { g_clear_error(&local); return missing; }
        g_propagate_error(error, local); return FALSE;
    }
    char *retired = g_path_get_basename(quarantine);
    gboolean absent = FALSE, ok = FALSE;
    char *actual = deletion_fingerprint(parent, retired, cancel, &absent, &local);
    if (local) goto done;
    if (!absent) {
        /* Resume a previous rename. Never remove an unrelated quarantine object. */
        if (!actual || strcmp(actual, expected)) goto done;
    } else {
        g_free(actual);
        actual = deletion_fingerprint(parent, name, cancel, &absent, &local);
        if (local) goto done;
        if (absent) { ok = TRUE; goto sync; }
        if (!actual || strcmp(actual, expected)) goto done;
        if (g_cancellable_set_error_if_cancelled(cancel, &local)) goto done;
        if (renameat2(parent, name, parent, retired, RENAME_NOREPLACE)) { fail(&local); goto done; }
        g_free(actual);
        actual = deletion_fingerprint(parent, retired, cancel, &absent, &local);
        if (local) goto done;
        if (!actual || strcmp(actual, expected)) {
            /* Restore a replacement when possible, without overwriting a new name.
             * A restore failure remains tracked, including permission/I/O failures. */
            if (renameat2(parent, retired, parent, name, RENAME_NOREPLACE) && errno != EEXIST && errno != ENOENT)
                fail(&local);
            goto sync;
        }
    }
    if (g_cancellable_set_error_if_cancelled(cancel, &local)) goto done;
    if (unlinkat(parent, retired, 0) && errno != ENOENT) { fail(&local); goto done; }
    ok = TRUE;
sync:
    /* Also sync an already missing file: an earlier unlink may have succeeded
     * while its fsync failed. Only then may the journal record be cleared. */
    if (fsync(parent)) { fail(&local); ok = FALSE; }
done:
    g_free(actual); g_free(retired); g_free(name); close(parent);
    if (local) g_propagate_error(error, local);
    return ok;
}

static char *directory_identity_fd(int fd, GError **error) {
    struct stat info;
    if (fstat(fd, &info) || !S_ISDIR(info.st_mode)) { errno = EINVAL; fail(error); return NULL; }
    return g_strdup_printf("%llu:%llu", (unsigned long long)info.st_dev, (unsigned long long)info.st_ino);
}
char *anthology_directory_identity(const char *path, GError **error) {
    char *name = NULL;
    int parent = parent_fd(path, &name, error);
    if (parent < 0) { g_free(name); return NULL; }
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    char *result = NULL;
    if (fd < 0) fail(error);
    else { result = directory_identity_fd(fd, error); close(fd); }
    close(parent); g_free(name); return result;
}
static gboolean empty_directory(int fd, GCancellable *cancel, GError **error) {
    DIR *dir = fdopendir(dup(fd));
    if (!dir) return fail(error);
    struct dirent *entry;
    gboolean ok = TRUE;
    while (ok && (entry = readdir(dir))) {
        if (g_cancellable_set_error_if_cancelled(cancel, error)) { ok = FALSE; break; }
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        struct stat info;
        if (fstatat(fd, entry->d_name, &info, AT_SYMLINK_NOFOLLOW)) { ok = fail(error); break; }
        if (S_ISDIR(info.st_mode)) {
            int child = openat(fd, entry->d_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (child < 0) { ok = fail(error); break; }
            ok = empty_directory(child, cancel, error); close(child);
            if (ok && unlinkat(fd, entry->d_name, AT_REMOVEDIR)) ok = fail(error);
        } else if (unlinkat(fd, entry->d_name, 0)) ok = fail(error);
    }
    closedir(dir); return ok;
}
gboolean anthology_clear_staging_cancellable(const char *path, const char *identity, GCancellable *cancel, GError **error) {
    if (g_cancellable_set_error_if_cancelled(cancel, error)) return FALSE;
    char *name = NULL;
    int parent = parent_fd(path, &name, error);
    if (parent < 0) { g_free(name); return FALSE; }
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    gboolean ok = FALSE;
    if (fd < 0 && errno == ENOENT) ok = TRUE;
    else if (fd < 0) fail(error);
    else {
        char *actual = directory_identity_fd(fd, error);
        if (actual && identity && !strcmp(actual, identity)) {
            ok = empty_directory(fd, cancel, error);
            if (ok && unlinkat(parent, name, AT_REMOVEDIR)) ok = fail(error);
        } else if (actual) { errno = EBUSY; fail(error); }
        g_free(actual); close(fd);
    }
    close(parent); g_free(name); return ok;
}

gboolean anthology_clear_staging(const char *path, const char *identity, GError **error) {
    return anthology_clear_staging_cancellable(path, identity, NULL, error);
}

static gboolean private_directory(int fd) {
    struct stat info;
    return fd >= 0 && !fstat(fd, &info) && S_ISDIR(info.st_mode) &&
        info.st_uid == geteuid() && (info.st_mode & 0777) == 0700;
}

/* Directory locks serialize startup; session locks survive until close/crash.
 * Only owned session UUID directories are candidates. Never follow symlinks. */
int anthology_preload_open(const char *root, char **path, GError **error) {
    *path = NULL;
    if (g_mkdir_with_parents(root, 0700)) { fail(error); return -1; }
    char *name = NULL;
    int parent = parent_fd(root, &name, error);
    if (parent < 0) { g_free(name); return -1; }
    int folder = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    close(parent); g_free(name);
    if (!private_directory(folder)) {
        if (folder >= 0) close(folder);
        errno = EACCES; fail(error); return -1;
    }
    if (flock(folder, LOCK_EX)) { close(folder); fail(error); return -1; }
    DIR *entries = fdopendir(dup(folder));
    if (!entries) { close(folder); fail(error); return -1; }
    struct dirent *entry;
    while ((entry = readdir(entries))) {
        if (!g_str_has_prefix(entry->d_name, "session-") || !g_uuid_string_is_valid(entry->d_name + 8)) continue;
        int child = openat(folder, entry->d_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (!private_directory(child)) { if (child >= 0) close(child); continue; }
        int lock = openat(child, ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0600);
        struct stat info;
        if (lock >= 0 && !fstat(lock, &info) && S_ISREG(info.st_mode) && info.st_uid == geteuid() &&
                info.st_nlink == 1 && !flock(lock, LOCK_EX | LOCK_NB)) {
            if (empty_directory(child, NULL, NULL)) unlinkat(folder, entry->d_name, AT_REMOVEDIR);
        }
        if (lock >= 0) close(lock);
        close(child);
    }
    closedir(entries);
    char *uuid = g_uuid_string_random();
    char *session = g_strconcat("session-", uuid, NULL);
    g_free(uuid);
    int lock = -1;
    if (mkdirat(folder, session, 0700)) fail(error);
    else {
        int child = openat(folder, session, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (child < 0) fail(error);
        else {
            lock = openat(child, ".lock", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
            if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB)) {
                if (lock >= 0) close(lock);
                lock = -1; fail(error);
                empty_directory(child, NULL, NULL); unlinkat(folder, session, AT_REMOVEDIR);
            }
            close(child);
        }
    }
    if (lock >= 0) *path = g_build_filename(root, session, NULL);
    g_free(session); close(folder);
    return lock;
}

void anthology_preload_close(const char *path, int lock_fd) {
    char *name = NULL;
    int parent = parent_fd(path, &name, NULL);
    if (parent >= 0) {
        int child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        struct stat held, current;
        if (private_directory(child) && !fstat(lock_fd, &held) &&
            !fstatat(child, ".lock", &current, AT_SYMLINK_NOFOLLOW) &&
            held.st_dev == current.st_dev && held.st_ino == current.st_ino) {
            if (empty_directory(child, NULL, NULL)) unlinkat(parent, name, AT_REMOVEDIR);
        }
        if (child >= 0) close(child);
        close(parent);
    }
    g_free(name); close(lock_fd);
}
