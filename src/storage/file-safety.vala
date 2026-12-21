namespace Anthology.Storage {
    // Expensive filesystem operations run on task workers, independently of SQLite.
    public delegate void FileOperation () throws Error;

    private class FileWork : Object {
        public FileOperation operation;
        public FileWork (owned FileOperation operation) { this.operation = (owned) operation; }
    }

    public class FileSafety : Object {
        // These paths are also used directly by POSIX, SQLite or mpv. Keep their
        // filesystem identity without a synchronous GVfs LookupMountByFusePath.
        public static File local_file (string path) {
            return Vfs.get_local ().get_file_for_path (path);
        }

        // A chooser may return a GVfs file whose FUSE path requires a D-Bus call.
        public static async string? path_async (File file, Cancellable cancel) throws Error {
            string? path = null;
            yield run (() => { path = file.get_path (); }, cancel);
            cancel.set_error_if_cancelled ();
            return path;
        }

        public static async void run (owned FileOperation operation, Cancellable? cancel = null) throws Error {
            var context = new FileWork ((owned) operation);
            var task = new Task (context, cancel, (source, result) => { run.callback (); });
            // Completion reflects whether the operation finished, including publication.
            task.set_check_cancellable (false);
            task.run_in_thread ((work, source, data, token) => {
                try {
                    if (token != null) token.set_error_if_cancelled ();
                    ((FileWork) source).operation ();
                    work.return_boolean (true);
                } catch (Error e) { work.return_error (e); }
            });
            yield;
            task.propagate_boolean ();
        }
        [CCode (cname = "anthology_file_fingerprint_cancellable", cheader_filename = "file-guard.h")]
        private static extern string fingerprint_cancellable (string path, Cancellable? cancel) throws Error;
        [CCode (cname = "anthology_file_verify_cached", cheader_filename = "file-guard.h")]
        private static extern bool verify_cached (string path, string fingerprint, Cancellable? cancel) throws Error;
        [CCode (cname = "anthology_file_open_verified", cheader_filename = "file-guard.h")]
        private static extern int open_verified (string path, string fingerprint, Cancellable? cancel) throws Error;
        [CCode (cname = "anthology_file_copy_verified_cancellable", cheader_filename = "file-guard.h")]
        private static extern string copy_cancellable (string source, string target, string fingerprint, Cancellable? cancel) throws Error;
        [CCode (cname = "anthology_file_remove_cancellable", cheader_filename = "file-guard.h")]
        private static extern bool remove_cancellable (string path, string fingerprint, Cancellable? cancel) throws Error;
        [CCode (cname = "anthology_file_remove_pending", cheader_filename = "file-guard.h")]
        private static extern bool remove_pending (string path, string quarantine, string fingerprint, Cancellable? cancel) throws Error;
        [CCode (cname = "anthology_clear_staging_cancellable", cheader_filename = "file-guard.h")]
        private static extern bool staging_cancellable (string path, string? identity, Cancellable? cancel) throws Error;
        public static async string fingerprint_async (string path, Cancellable? cancel = null) throws Error {
            string result = "";
            yield run (() => { result = fingerprint_cancellable (path, cancel); }, cancel);
            return result;
        }
        public static async bool verify_playback_async (string path, string fingerprint, Cancellable? cancel = null) throws Error {
            bool result = false;
            yield run (() => { result = verify_cached (path, fingerprint, cancel); }, cancel);
            return result;
        }
        public static async int open_verified_async (string path, string fingerprint, Cancellable cancel) throws Error {
            int fd = -1;
            yield run (() => { fd = open_verified (path, fingerprint, cancel); }, cancel);
            if (fd < 0) throw new IOError.INVALID_DATA ("Downloaded file changed");
            return fd;
        }
        public static async string copy_async (string source, string target, string fingerprint, Cancellable? cancel = null) throws Error {
            string result = "";
            yield run (() => { result = copy_cancellable (source, target, fingerprint, cancel); }, cancel);
            return result;
        }
        public static async bool remove_async (string path, string fingerprint, Cancellable? cancel = null) throws Error {
            bool result = false;
            yield run (() => { result = remove_cancellable (path, fingerprint, cancel); }, cancel);
            return result;
        }
        // False is a terminal safety refusal (the changed file stays on disk).
        // Errors, including cancellation, leave the durable intention retryable.
        public static async bool remove_pending_async (PendingDeletion deletion, Cancellable? cancel = null) throws Error {
            bool result = false;
            yield run (() => { result = remove_pending (deletion.path, deletion.quarantine, deletion.fingerprint, cancel); }, cancel);
            return result;
        }
        public static async void clear_staging_async (string path, string? identity, Cancellable? cancel = null) throws Error {
            yield run (() => { staging_cancellable (path, identity, cancel); }, cancel);
        }

        [CCode (cname = "anthology_directory_identity", cheader_filename = "file-guard.h")]
        public static extern string directory_identity (string path) throws Error;
        [CCode (cname = "anthology_clear_staging", cheader_filename = "file-guard.h")]
        public static extern bool clear_staging (string path, string? identity) throws Error;
        [CCode (cname = "anthology_file_fingerprint", cheader_filename = "file-guard.h")]
        public static extern string fingerprint (string path) throws Error;
        [CCode (cname = "anthology_file_publish", cheader_filename = "file-guard.h")]
        public static extern bool publish (string source, string target) throws Error;
        [CCode (cname = "anthology_file_copy_verified", cheader_filename = "file-guard.h")]
        public static extern string copy_verified (string source, string target, string fingerprint) throws Error;
        [CCode (cname = "anthology_file_remove", cheader_filename = "file-guard.h")]
        public static extern bool remove (string path, string fingerprint) throws Error;
        [CCode (cname = "anthology_preload_open", cheader_filename = "file-guard.h")]
        public static extern int preload_open (string root, out string path) throws Error;
        [CCode (cname = "anthology_preload_close", cheader_filename = "file-guard.h")]
        public static extern void preload_close (string path, int lock_fd);
    }
}
