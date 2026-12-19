namespace Anthology {
    internal class DownloadArtwork : Object {
        public string identity { get; private set; }
        private string path;
        private string fingerprint;
        private bool video;

        public DownloadArtwork (string id, string path, string fingerprint, string variant) {
            this.path = path; this.fingerprint = fingerprint; video = variant == "video";
            // Relocation changes the file identity prefix but keeps the content hash.
            identity = cache_identity (id, fingerprint);
        }

        public const string CACHE_PREFIX = "download-artwork:";

        public static string cache_identity (string id, string fingerprint) {
            int separator = fingerprint.last_index_of_char (':');
            return CACHE_PREFIX + id + ":" + fingerprint.substring (separator + 1);
        }

        public async Bytes extract (Cancellable cancel) throws Error {
            string? ffmpeg = Environment.find_program_in_path ("ffmpeg");
            if (ffmpeg == null) throw new IOError.NOT_SUPPORTED ("Thumbnail decoder unavailable");
            var task = new Cancellable ();
            ulong handler = cancel.connect (() => { task.cancel (); });
            uint deadline = Timeout.add_seconds (12, () => { task.cancel (); return Source.REMOVE; });
            try {
                try { return yield extract_frame (ffmpeg, "0:v:disp:attached_pic", task); }
                catch (Error e) {
                    task.set_error_if_cancelled ();
                    if (!video || !(e is IOError.INVALID_DATA)) throw e;
                }
                return yield extract_frame (ffmpeg, "0:V:0", task);
            } catch (IOError.CANCELLED error) {
                cancel.set_error_if_cancelled ();
                throw new IOError.TIMED_OUT ("Download artwork extraction timed out");
            } finally {
                var source = MainContext.default ().find_source_by_id (deadline);
                if (source != null) source.destroy ();
                if (handler != 0) cancel.disconnect (handler);
            }
        }

        private async Bytes extract_frame (string ffmpeg, string stream, Cancellable cancel) throws Error {
            int fd = yield Storage.FileSafety.open_verified_async (path, fingerprint, cancel);
            var launcher = new SubprocessLauncher (SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_SILENCE);
            launcher.take_fd (fd, 3);
            cancel.set_error_if_cancelled ();
            // Decode only the verified descriptor. Block external references and
            // playlist demuxers even if the downloaded bytes claim to be media.
            var process = launcher.spawnv ({ffmpeg, "-nostdin", "-v", "error",
                "-max_alloc", "67108864", "-filter_threads", "1", "-threads", "1", "-max_pixels", "33554432",
                "-protocol_whitelist", "fd", "-format_whitelist", "mov,matroska,webm,mp3,ogg,flac,wav,aac",
                "-fd", "3", "-i", "fd:", "-map", stream, "-frames:v", "1", "-map_metadata", "-1",
                "-vf", "scale=w='min(512,iw)':h='min(512,ih)':force_original_aspect_ratio=decrease",
                "-c:v", "mjpeg", "-threads", "1", "-f", "image2pipe", "pipe:1"});
            Bytes bytes;
            try {
                bytes = yield ArtworkCache.read_bounded (process.get_stdout_pipe (), ArtworkCache.MAX_IMAGE_BYTES, cancel);
                yield process.wait_check_async (cancel);
            } catch (Error e) {
                process.force_exit ();
                try { yield process.wait_async (null); } catch (Error ignored) {}
                cancel.set_error_if_cancelled ();
                throw new IOError.INVALID_DATA ("Downloaded media has no usable artwork");
            }
            if (!(yield Storage.FileSafety.verify_playback_async (path, fingerprint, cancel)))
                throw new IOError.INVALID_DATA ("Downloaded file changed while reading artwork");
            return bytes;
        }
    }
}
