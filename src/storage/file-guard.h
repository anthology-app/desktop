#pragma once
#include <gio/gio.h>
char *anthology_file_fingerprint(const char *path, GError **error);
gboolean anthology_file_publish(const char *source, const char *target, GError **error);
gboolean anthology_file_remove(const char *path, const char *fingerprint, GError **error);
char *anthology_directory_identity(const char *path, GError **error);
gboolean anthology_clear_staging(const char *path, const char *identity, GError **error);
char *anthology_file_copy_verified(const char *source, const char *target, const char *fingerprint, GError **error);
int anthology_preload_open(const char *root, char **path, GError **error);
void anthology_preload_close(const char *path, int lock_fd);

char *anthology_file_fingerprint_cancellable(const char *path, GCancellable *cancel, GError **error);
gboolean anthology_file_verify_cached(const char *path, const char *fingerprint, GCancellable *cancel, GError **error);
int anthology_file_open_verified(const char *path, const char *fingerprint, GCancellable *cancel, GError **error);
char *anthology_file_copy_verified_cancellable(const char *source, const char *target, const char *fingerprint, GCancellable *cancel, GError **error);
gboolean anthology_file_remove_cancellable(const char *path, const char *fingerprint, GCancellable *cancel, GError **error);
gboolean anthology_file_remove_pending(const char *path, const char *quarantine, const char *fingerprint, GCancellable *cancel, GError **error);
gboolean anthology_clear_staging_cancellable(const char *path, const char *identity, GCancellable *cancel, GError **error);
