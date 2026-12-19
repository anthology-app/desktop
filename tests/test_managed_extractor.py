import hashlib
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import requests

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "helpers/music"))
import extractor
from errors import Failure


def fixture(version, wait_for_input=False):
    data = BytesIO()
    with ZipFile(data, "w") as binary:
        script = f"print({version!r}, flush=True)\n"
        if wait_for_input:
            script += "input()\n"
        binary.writestr("__main__.py", script)
    body = data.getvalue()
    return {"version": version, "sha256": hashlib.sha256(body).hexdigest()}, body


class ManagedExtractorTests(unittest.TestCase):
    def setUp(self):
        directory = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, XDG_DATA_HOME=directory))
        self.enterContext(patch.object(extractor, "managed", return_value=True))
        self.current, self.binary = fixture("2026.11.24.232653")
        self.previous, self.previous_binary = fixture("2026.11.20.232656")
        self.current["previous"] = self.previous
        self.enterContext(patch.object(extractor, "pins", return_value=self.current))

    def test_concurrent_first_use_downloads_only_once_and_caches(self):
        proxy = "http://proxy.example:3128"
        with patch.object(requests.Session, "get", autospec=True) as get:
            response = get.return_value.__enter__.return_value
            response.iter_content.return_value = [self.binary[:32], self.binary[32:]]
            with ThreadPoolExecutor(max_workers=2) as workers:
                commands = list(workers.map(extractor.command, [proxy, proxy]))
            get.assert_called_once()
            session, url = get.call_args.args
            self.assertEqual(session.proxies, {"http": proxy, "https": proxy})
            self.assertFalse(session.trust_env)
            self.assertTrue(url.endswith("/2026.11.24.232653/yt-dlp"))
        expected = extractor.argv(extractor.path_for(self.current))
        self.assertEqual(commands, [expected, expected])
        self.assertEqual(extractor.command(""), expected)
        self.assertEqual(extractor.path_for(self.current).read_bytes(), self.binary)

    def test_corrupt_payload_never_activates_and_uses_verified_previous_pin(self):
        target = extractor.path_for(self.current)
        target.parent.mkdir(parents=True)
        target.write_bytes(b"corrupt cache")
        previous = extractor.path_for(self.previous)
        previous.write_bytes(self.previous_binary)
        with patch.object(requests.Session, "get") as get:
            response = get.return_value.__enter__.return_value
            response.iter_content.return_value = [b"untrusted download"]
            self.assertEqual(extractor.command(""), extractor.argv(previous))
            self.assertEqual(target.read_bytes(), b"corrupt cache")
            self.assertFalse(list(target.parent.glob("*.part")))
            previous.write_bytes(b"corrupt rollback")
            with self.assertRaisesRegex(Failure, "provider"):
                extractor.command("")

    def test_interrupted_stage_is_replaced_and_network_failures_are_retryable(self):
        target = extractor.path_for(self.current)
        target.parent.mkdir(parents=True)
        partial = target.with_suffix(target.suffix + ".part")
        partial.write_bytes(b"abandoned download")
        with patch.object(requests.Session, "get", side_effect=requests.ConnectionError("sensitive")):
            with self.assertRaisesRegex(Failure, "^network$"):
                extractor.command("")
        self.assertFalse(target.exists())
        self.assertFalse(partial.exists())
        with patch.object(requests.Session, "get") as get:
            get.return_value.__enter__.return_value.iter_content.return_value = [self.binary]
            self.assertEqual(extractor.command(""), extractor.argv(target))

    def test_redirect_cannot_downgrade_https(self):
        response = requests.Response()
        response.url = "https://example.invalid/start"
        response.status_code = 302
        response.headers["Location"] = "http://example.invalid/asset"
        with self.assertRaisesRegex(Failure, "^network$"):
            extractor.require_https_redirect(response)

    def test_feed_only_switches_after_verification_and_never_downgrades(self):
        target = extractor.path_for(self.current)
        target.parent.mkdir(parents=True)
        target.write_bytes(self.binary)
        newer, payload = fixture("2026.11.25.120000")
        with patch.object(extractor, "fetch_feed", return_value=b"new feed"), \
                patch.object(extractor.feed, "verify_manifest", return_value=newer), \
                patch.object(requests.Session, "get") as get:
            response = get.return_value.__enter__.return_value
            response.iter_content.return_value = [b"corrupt"]
            with self.assertRaisesRegex(Failure, "provider"):
                extractor.refresh("", "")
            self.assertEqual(extractor.command(""), extractor.argv(target))
            extractor.refresh("", "")
            get.assert_called_once()
            (target.parent / ".yt-dlp-feed-checked").unlink()
            response.iter_content.return_value = [payload]
            extractor.refresh("", "")
            newer_argv = extractor.argv(extractor.path_for(newer))
            self.assertEqual(extractor.command(extractor.UNAVAILABLE_PROXY), newer_argv)
        (target.parent / ".yt-dlp-feed-checked").unlink()
        with patch.object(extractor, "fetch_feed", return_value=b"older feed"), \
                patch.object(extractor.feed, "verify_manifest", side_effect=lambda raw: newer if raw == b"new feed" else self.current), \
                patch.object(extractor, "install") as install:
            extractor.refresh("", "")
            install.assert_not_called()
            self.assertEqual(extractor.command(""), newer_argv)

    def test_unavailable_asset_route_preserves_verified_cache(self):
        proxy = extractor.proxy_for_asset({"extractor_proxy": None}, "")
        with patch.object(requests.Session, "get") as get:
            with self.assertRaisesRegex(Failure, "^network$"):
                extractor.command(proxy)
            get.assert_not_called()
        target = extractor.path_for(self.current)
        target.write_bytes(self.binary)
        self.assertEqual(extractor.command(proxy), extractor.argv(target))

    def test_updates_keep_one_fallback_and_defer_pruning_a_running_extractor(self):
        running, payload = fixture(self.current["version"], wait_for_input=True)
        self.current["sha256"] = running["sha256"]
        original = extractor.path_for(self.current)
        original.parent.mkdir(parents=True)
        original.write_bytes(payload)
        oldest = extractor.path_for(self.previous)
        oldest.write_bytes(self.previous_binary)
        unrelated = original.parent / "yt-dlp-notes.txt"
        unrelated.touch()
        first, first_binary = fixture("2026.11.25.120000")
        second, second_binary = fixture("2026.11.26.120000")
        feeds = {b"first": first, b"second": second}
        checked = original.parent / ".yt-dlp-feed-checked"

        with patch.object(extractor.feed, "verify_manifest", side_effect=feeds.__getitem__), \
                patch.object(extractor, "fetch_feed", side_effect=[b"first", b"second"]) as fetch, \
                patch.object(requests.Session, "get") as get:
            child = extractor.spawn("", [], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
            try:
                response = get.return_value.__enter__.return_value
                response.iter_content.return_value = [first_binary]
                extractor.refresh("", "")
                self.assertTrue(original.exists())
                self.assertFalse(oldest.exists())
                checked.unlink()
                response.iter_content.return_value = [second_binary]
                extractor.refresh("", "")
                self.assertTrue(original.exists())
                self.assertTrue(extractor.path_for(first).exists())
                self.assertEqual(extractor.command(""), extractor.argv(extractor.path_for(second)))
            finally:
                child.communicate("\n", timeout=5)
            extractor.refresh("", "")
            self.assertEqual(fetch.call_count, 2)
            self.assertFalse(original.exists())
            self.assertTrue(extractor.path_for(first).exists())
            self.assertTrue(unrelated.exists())


if __name__ == "__main__":
    unittest.main()
