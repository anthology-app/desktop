import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "helpers/music"))
import downloads
from errors import Failure


class DownloadTests(unittest.TestCase):
    def test_validation(self):
        for identity, params in [("$(false)", {}), ("aaaaaaaaaaa", {"directory": "relative"}),
                                 ("aaaaaaaaaaa", {"directory": "/tmp", "seconds": 0}),
                                 ("aaaaaaaaaaa", {"directory": "/tmp", "seconds": True}),
                                 ("aaaaaaaaaaa", {"directory": "/tmp", "height": True}),
                                 ("aaaaaaaaaaa", {"directory": "/tmp", "height": 0})]:
            with self.assertRaises(Failure) as failure:
                downloads.download("download_video", identity, params, lambda event: None)
            self.assertEqual(failure.exception.code, "invalid_request")

    def fake_process(self, body):
        real_popen = subprocess.Popen
        def launch(argv, **kwargs):
            return real_popen([sys.executable, "-c", body], **kwargs)
        return launch

    def test_progress_and_ordinary_file(self):
        with tempfile.TemporaryDirectory() as directory:
            target = str(Path(directory) / "media.webm")
            body = (f"from pathlib import Path; Path({target!r}).write_bytes(b'fixture'); "
                    "print('PROGRESS:{\"status\":\"downloading\",\"downloaded_bytes\":5,\"total_bytes\":7,\"filename\":\"PRIVATE\"}'); "
                    f"print('FILE:' + {json.dumps(target)!r})")
            events = []
            with patch.object(downloads.subprocess, "Popen", side_effect=self.fake_process(body)) as process:
                result = downloads.download("download_video", "aaaaaaaaaaa", {"directory": directory, "seconds": 10}, events.append)
            self.assertEqual(result, {"path": target, "bytes": 7})
            self.assertEqual(events[-1], {"stage": "downloading", "downloaded_bytes": 5, "total_bytes": 7})
            self.assertNotIn("PRIVATE", json.dumps(events))
            argv = process.call_args.args[0]
            self.assertIsInstance(argv, list)
            self.assertEqual(argv[0], "yt-dlp")
            self.assertIn("--no-remote-components", argv)
            self.assertIn("--ignore-config", argv)
            self.assertIn("--download-sections", argv)
            self.assertNotIn("shell", process.call_args.kwargs)

    def test_full_quality_and_metadata(self):
        for operation in ("download_music", "download_video"):
            with tempfile.TemporaryDirectory() as directory:
                target = str(Path(directory) / "media.webm")
                body = (f"from pathlib import Path; Path({target!r}).write_bytes(b'fixture'); "
                        f"print('FILE:' + {json.dumps(target)!r})")
                with patch.object(downloads.subprocess, "Popen", side_effect=self.fake_process(body)) as process:
                    downloads.download(operation, "aaaaaaaaaaa", {"directory": directory, "height": 720}, lambda event: None)
                argv = process.call_args.args[0]
                self.assertNotIn("--download-sections", argv)
                for flag in ("--embed-metadata", "--embed-thumbnail", "--no-embed-info-json", "--match-filters",
                             "--abort-on-unavailable-fragments"):
                    self.assertIn(flag, argv)
                if operation == "download_video":
                    self.assertIn("bestvideo[height<=720]+bestaudio/best[height<=720]", argv)
                else:
                    self.assertEqual(argv[argv.index("--audio-format") + 1], "best")

    def test_failure_and_untrusted_completion(self):
        for body in ["import sys; sys.stderr.write('PRIVATE'); sys.exit(1)",
                     "print('FILE:\"/etc/passwd\"')", "print('PROGRESS:invalid')",
                     "print('x' * 65537)"]:
            with tempfile.TemporaryDirectory() as directory:
                with patch.object(downloads.subprocess, "Popen", side_effect=self.fake_process(body)):
                    with self.assertRaises((Failure, ValueError)):
                        downloads.download("download_music", "aaaaaaaaaaa", {"directory": directory}, lambda event: None)

    def test_refuses_existing_data(self):
        with tempfile.TemporaryDirectory() as directory:
            Path(directory, "unrelated").write_text("keep")
            with self.assertRaises(Failure):
                downloads.download("download_video", "aaaaaaaaaaa", {"directory": directory}, lambda event: None)
            self.assertEqual(Path(directory, "unrelated").read_text(), "keep")

    def test_failure_categories_are_redacted(self):
        for diagnostic, code in (
            ("ERROR: Unable to download fragment at https://PRIVATE", "network"),
            ("ERROR: HTTP Error 503: Service unavailable", "network"),
            ("ERROR: Unable to download fragment. HTTP Error 403: Forbidden", "provider"),
            ("ERROR: Connection timed out", "timeout"),
            ("ERROR: Permission denied: /PRIVATE", "permission"),
            ("ERROR: No space left on device: /PRIVATE", "storage"),
            ("ERROR: Video unavailable: PRIVATE", "provider"),
        ):
            with self.subTest(diagnostic=diagnostic), tempfile.TemporaryDirectory() as directory:
                body = f"import sys; sys.stderr.write({diagnostic!r}); sys.exit(1)"
                with patch.object(downloads.subprocess, "Popen", side_effect=self.fake_process(body)):
                    with self.assertRaises(Failure) as raised:
                        downloads.download("download_video", "aaaaaaaaaaa", {"directory": directory}, lambda event: None)
                self.assertEqual(raised.exception.code, code)
                self.assertNotIn("PRIVATE", str(raised.exception))

    def test_counters_are_finite_and_nonnegative(self):
        for value in [None, True, -1, float("nan"), float("inf"), 2**54, "private"]:
            self.assertEqual(downloads.counter(value), 0)
        self.assertEqual(downloads.counter(42.5), 42)


if __name__ == "__main__":
    unittest.main()
