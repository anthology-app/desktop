import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "helpers/music"))
import main as helper
import downloads
import network


class ProxyHelperTests(unittest.TestCase):
    def test_validation_direct_and_both_destination_schemes(self):
        self.assertIsNone(network.proxy_value({}))
        self.assertEqual(network.proxy_value({"proxy": ""}), "")
        for value in ["https://proxy.invalid:443", "socks5://proxy.invalid:1080", "http://proxy.invalid:0", "http://proxy.invalid/path", "http://proxy.invalid?query", "http://proxy.invalid\n"]:
            with self.subTest(value=value), self.assertRaises(helper.Failure):
                network.proxy_value({"proxy": value})
        class Session:
            trust_env = True
            proxies = {}
        session = Session()
        proxy = "http://fixture-user:fixture-secret@127.0.0.1:3128"
        network.configure_session(session, proxy)
        self.assertFalse(session.trust_env)
        self.assertEqual(session.proxies, {"http": proxy, "https": proxy})
        network.configure_session(session, "")
        self.assertEqual(session.proxies, {})

    def test_extraction_auth_is_not_in_argv_and_direct_clears_environment(self):
        real_popen = subprocess.Popen
        payload = json.dumps({"id": "aaaaaaaaaaa", "url": "https://media.fixture.invalid/audio", "format_id": "251", "acodec": "opus", "vcodec": "none"})
        def launch(argv, **kwargs):
            return real_popen([sys.executable, "-c", "print(" + repr(payload) + ")"], **kwargs)
        auth = "http://fixture-user:fixture-secret@127.0.0.1:3128"
        with patch.dict(os.environ, {"HTTPS_PROXY": "http://inherited.invalid:9", "NO_PROXY": "*"}), patch.object(helper.subprocess, "Popen", side_effect=launch) as child:
            helper.resolve("resolve_music", "aaaaaaaaaaa", direct_audio=True, proxy=auth)
            argv, environment = child.call_args.args[0], child.call_args.kwargs["env"]
            self.assertNotIn("fixture-secret", " ".join(argv))
            self.assertNotIn("fixture-user", " ".join(argv))
            self.assertNotIn("--proxy", argv)
            self.assertEqual(environment["http_proxy"], auth)
            self.assertEqual(environment["https_proxy"], auth)
            self.assertNotIn("NO_PROXY", environment)
            helper.resolve("resolve_music", "aaaaaaaaaaa", direct_audio=True, proxy="")
            argv, environment = child.call_args.args[0], child.call_args.kwargs["env"]
            self.assertEqual(argv[argv.index("--proxy") + 1], "")
            self.assertTrue(all(name not in environment for name in network.PROXY_ENVIRONMENT))

    def test_download_auth_is_not_in_argv(self):
        real_popen = subprocess.Popen
        auth = "http://fixture-user:fixture-secret@127.0.0.1:3128"
        with tempfile.TemporaryDirectory() as directory:
            path = str(Path(directory) / "media.webm")
            body = f"from pathlib import Path; Path({path!r}).write_bytes(b'media'); print('FILE:' + {json.dumps(path)!r})"
            def launch(argv, **kwargs):
                return real_popen([sys.executable, "-c", body], **kwargs)
            with patch.object(downloads.subprocess, "Popen", side_effect=launch) as child, patch.object(downloads.shutil, "which", return_value="/fixture/ffmpeg"):
                downloads.download("download_music", "aaaaaaaaaaa", {"directory": directory, "proxy": auth}, lambda event: None)
                self.assertNotIn("fixture-secret", " ".join(child.call_args.args[0]))
                self.assertEqual(child.call_args.kwargs["env"]["https_proxy"], auth)

    def test_capabilities_never_resolves_or_validates_proxy(self):
        with patch.object(helper, "versions", return_value={}), patch.object(helper, "proxy_value", side_effect=AssertionError("Proxy lookup must stay lazy")):
            self.assertIn("operations", helper.dispatch({"version": 1, "id": "fixture", "operation": "capabilities", "params": {"proxy": "socks5://not-used"}}))


if __name__ == "__main__":
    unittest.main()
