namespace Anthology {
    // Development experiment only: one short public clip, no persistent job state.
    public class DownloadJob : Object {
        public signal void progress (Json.Object event);
        private string[] command;

        public DownloadJob (string[]? helper_command = null) {
            command = helper_command ?? new string[] {"python3", "helpers/music/main.py", "--managed-extractor"};
        }

        private async void remove_staging (File directory) throws Error {
            var entries = yield directory.enumerate_children_async (FileAttribute.STANDARD_NAME + "," +
                FileAttribute.STANDARD_TYPE, FileQueryInfoFlags.NOFOLLOW_SYMLINKS, Priority.DEFAULT, null);
            while (true) {
                var batch = yield entries.next_files_async (32, Priority.DEFAULT, null);
                if (batch == null) break;
                foreach (var info in batch) {
                    var file = directory.get_child (info.get_name ());
                    if (info.get_file_type () == FileType.DIRECTORY) yield remove_staging (file);
                    else yield file.delete_async (Priority.DEFAULT, null);
                }
            }
            yield entries.close_async (Priority.DEFAULT, null);
            yield directory.delete_async (Priority.DEFAULT, null);
        }

        public async void run (string operation, string identity, string destination, int seconds,
                               Cancellable cancel) throws Error {
            if (!(operation in new string[] {"download_video", "download_music"}) || seconds < 1 || seconds > 30)
                throw new HelperError.INVALID_REQUEST ("Choose a video or music clip of 1–30 seconds");
            var parent = File.new_for_commandline_arg (destination);
            if (!parent.is_native ()) throw new HelperError.INVALID_REQUEST ("Choose a local download folder");
            var staging = parent.get_child (".anthology-" + Uuid.string_random ());
            yield staging.make_directory_async (Priority.DEFAULT, cancel);
            Error? failure = null;
            try {
                var options = new Json.Object ();
                options.set_string_member ("directory", staging.get_path ());
                options.set_int_member ("seconds", seconds);
                var helper = new HelperClient ();
                helper.progress.connect ((event) => { progress (event); });
                var result = yield helper.call (command, operation, identity, 180000, cancel, options);
                var source = File.new_for_path (result.get_string_member ("path"));
                if (source.get_parent () == null || !source.get_parent ().equal (staging))
                    throw new HelperError.PROTOCOL ("Download escaped its staging folder");
                string name = source.get_basename ();
                string extension = name.last_index_of_char ('.') >= 0 ? name.substring (name.last_index_of_char ('.')) : ".media";
                var target = parent.get_child ("anthology-" + Uuid.string_random () + extension);
                yield source.move_async (target, FileCopyFlags.NONE, Priority.DEFAULT, cancel, null);
            } catch (Error e) { failure = e; }
            // The helper group has been stopped and reaped before staging is touched.
            yield remove_staging (staging);
            if (failure != null) throw failure;
        }
    }
}
