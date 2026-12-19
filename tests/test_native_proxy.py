"""Offline libmpv HTTPS CONNECT routing and fail-closed proxy fixtures."""
import base64
import ctypes
import ctypes.util
import http.server
import json
import os
from pathlib import Path
import secrets
import select
import socket
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from urllib.parse import quote

BRIDGE_PROBE = None


class MpvEvent(ctypes.Structure):
    _fields_ = [("event_id", ctypes.c_int), ("error", ctypes.c_int),
                ("reply_userdata", ctypes.c_uint64), ("data", ctypes.c_void_p)]


class MpvEndFile(ctypes.Structure):
    _fields_ = [("reason", ctypes.c_int), ("error", ctypes.c_int),
                ("playlist_entry_id", ctypes.c_int64), ("playlist_insert_id", ctypes.c_int64),
                ("playlist_insert_num_entries", ctypes.c_int)]


class NativeProxyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory(prefix="anthology-native-proxy-")
        cls.root = Path(cls.temporary.name)
        cls.proxy_environment = {key: value for key, value in os.environ.items()
                                 if key.lower() in {"http_proxy", "https_proxy", "all_proxy", "no_proxy"}}
        for key in cls.proxy_environment:
            del os.environ[key]
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                        "-keyout", str(cls.root / "key.pem"), "-out", str(cls.root / "cert.pem"),
                        "-days", "1", "-subj", "/CN=localhost", "-addext", "subjectAltName=IP:127.0.0.1"], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                        "sine=frequency=440:duration=1", "-c:a", "pcm_s16le", str(cls.root / "audio.wav")], check=True)
        cls.media = (cls.root / "audio.wav").read_bytes()
        cls.origin_requests = []
        cls.proxy_requests = []
        cls.deny = False
        cls.expected_auth = None
        cls.target = socket.socket(); cls.target.bind(("127.0.0.1", 0))
        cls.redirect_target = socket.socket(); cls.redirect_target.bind(("127.0.0.1", 0))
        cls.target_port = cls.target.getsockname()[1]
        cls.redirect_port = cls.redirect_target.getsockname()[1]
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                        "sine=frequency=440:duration=1", "-c:a", "aac", "-f", "hls", "-hls_time", "0.2",
                        "-hls_list_size", "0", "-hls_segment_filename", str(cls.root / "segment%d.ts"),
                        str(cls.root / "manifest.m3u8")], check=True)
        cls.resources = {"/audio.wav": (cls.media, "audio/wav")}
        manifest = (cls.root / "manifest.m3u8").read_text()
        for segment in cls.root.glob("segment*.ts"):
            cls.resources["/" + segment.name] = (segment.read_bytes(), "video/mp2t")
            manifest = manifest.replace(segment.name, f"https://127.0.0.1:{cls.redirect_port}/{segment.name}")
        cls.resources["/manifest.m3u8"] = (manifest.encode(), "application/vnd.apple.mpegurl")

        class Origin(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                cls.origin_requests.append({"path": self.path, "range": self.headers.get("Range"),
                                            "header": self.headers.get("X-Anthology-Fixture"),
                                            "proxy_auth": self.headers.get("Proxy-Authorization") is not None})
                if self.path == "/redirect":
                    self.send_response(302)
                    self.send_header("Location", f"https://127.0.0.1:{cls.redirect_port}/audio.wav")
                    self.send_header("Content-Length", "0"); self.end_headers(); return
                if self.path not in cls.resources:
                    self.send_error(404); return
                payload, mime = cls.resources[self.path]
                first, last = 0, len(payload) - 1
                if self.headers.get("Range"):
                    start, end = self.headers["Range"].removeprefix("bytes=").split("-", 1)
                    first = int(start); last = min(int(end) if end else last, last)
                self.send_response(206 if self.headers.get("Range") else 200)
                self.send_header("Content-Type", mime)
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("Content-Length", str(max(0, last - first + 1)))
                if self.headers.get("Range"):
                    self.send_header("Content-Range", f"bytes {first}-{last}/{len(payload)}")
                self.end_headers()
                try:
                    self.wfile.write(payload[first:last + 1])
                except (ConnectionError, OSError):
                    pass

        cls.origin = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Origin)
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(cls.root / "cert.pem", cls.root / "key.pem")
        cls.origin.socket = tls.wrap_socket(cls.origin.socket, server_side=True)
        threading.Thread(target=cls.origin.serve_forever, daemon=True).start()
        direct_manifest = manifest.replace(f"127.0.0.1:{cls.redirect_port}",
                                           f"127.0.0.1:{cls.origin.server_address[1]}")
        cls.resources["/direct.m3u8"] = (direct_manifest.encode(), "application/vnd.apple.mpegurl")

        class Proxy(socketserver.StreamRequestHandler):
            def handle(self):
                try:
                    method, target, _ = self.rfile.readline(8192).decode("ascii").strip().split(" ", 2)
                    headers = {}
                    while True:
                        line = self.rfile.readline(8192)
                        if line in (b"\r\n", b"\n", b""):
                            break
                        name, value = line.decode("latin1").split(":", 1)
                        headers[name.lower()] = value.strip()
                    authorized = cls.expected_auth is None or headers.get("proxy-authorization") == cls.expected_auth
                    cls.proxy_requests.append({"method": method, "target": target, "authorized": authorized})
                    if not authorized:
                        self.wfile.write(b'HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm="fixture"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
                        return
                    if method != "CONNECT" or cls.deny:
                        self.wfile.write(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
                        return
                    upstream = socket.create_connection(cls.origin.server_address, timeout=3)
                    self.wfile.write(b"HTTP/1.1 200 Connection established\r\n\r\n"); self.wfile.flush()
                    with upstream:
                        while True:
                            ready, _, _ = select.select([self.connection, upstream], [], [], 3)
                            if not ready:
                                break
                            for source in ready:
                                data = source.recv(65536)
                                if not data:
                                    return
                                (upstream if source is self.connection else self.connection).sendall(data)
                except (ConnectionError, OSError, ValueError):
                    pass

        class ProxyServer(socketserver.ThreadingTCPServer):
            allow_reuse_address = True
            daemon_threads = True

        cls.proxy = ProxyServer(("127.0.0.1", 0), Proxy)
        threading.Thread(target=cls.proxy.serve_forever, daemon=True).start()
        cls.proxy_url = f"http://127.0.0.1:{cls.proxy.server_address[1]}"
        cls.origin_url = f"https://127.0.0.1:{cls.origin.server_address[1]}/audio.wav"
        cls.target_url = f"https://127.0.0.1:{cls.target_port}/audio.wav"
        cls.mpv = ctypes.CDLL(ctypes.util.find_library("mpv"))
        cls.mpv.mpv_create.restype = ctypes.c_void_p
        cls.mpv.mpv_set_option_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
        cls.mpv.mpv_set_property_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
        cls.mpv.mpv_initialize.argtypes = [ctypes.c_void_p]
        cls.mpv.mpv_command.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_char_p)]
        cls.mpv.mpv_wait_event.argtypes = [ctypes.c_void_p, ctypes.c_double]
        cls.mpv.mpv_wait_event.restype = ctypes.POINTER(MpvEvent)
        cls.mpv.mpv_terminate_destroy.argtypes = [ctypes.c_void_p]

    @classmethod
    def tearDownClass(cls):
        cls.proxy.shutdown(); cls.proxy.server_close()
        cls.origin.shutdown(); cls.origin.server_close()
        cls.target.close(); cls.redirect_target.close()
        os.environ.update(cls.proxy_environment)
        cls.temporary.cleanup()

    def setUp(self):
        self.origin_requests.clear(); self.proxy_requests.clear()
        type(self).deny = False; type(self).expected_auth = None

    def play(self, url, proxy=None, mode="property"):
        player = self.mpv.mpv_create(); self.assertTrue(player)
        try:
            for key, value in {"config": "no", "load-scripts": "no", "ytdl": "no", "vo": "null", "ao": "null",
                               "audio-display": "no", "cache": "no", "network-timeout": "2", "tls-verify": "yes",
                               "tls-ca-file": str(self.root / "cert.pem"),
                               "terminal": "no", "end": "0.08", "http-header-fields": "X-Anthology-Fixture: active"}.items():
                self.assertEqual(self.mpv.mpv_set_option_string(player, key.encode(), value.encode()), 0, key)
            if mode == "lavf":
                # This case tests FFmpeg's dictionary specifically.
                status = self.mpv.mpv_set_option_string(player, b"curl-enabled", b"no")
                self.assertIn(status, (0, -5))
            if proxy is not None and mode == "option":
                self.assertEqual(self.mpv.mpv_set_option_string(player, b"http-proxy", proxy.encode()), 0)
            self.assertEqual(self.mpv.mpv_initialize(player), 0)
            if proxy is not None and mode == "property":
                self.assertEqual(self.mpv.mpv_set_property_string(player, b"http-proxy", proxy.encode()), 0)
            if proxy is not None and mode == "lavf":
                self.assertEqual(self.mpv.mpv_set_property_string(player, b"stream-lavf-o", ("http_proxy=" + proxy).encode()), 0)
            command = (ctypes.c_char_p * 3)(b"loadfile", url.encode(), None)
            self.assertEqual(self.mpv.mpv_command(player, command), 0)
            loaded, restarted, error, ended = False, False, 0, False
            deadline = time.monotonic() + 6
            while time.monotonic() < deadline:
                event = self.mpv.mpv_wait_event(player, 0.1).contents
                if event.event_id == 8:
                    loaded = True
                elif event.event_id == 21:
                    restarted = True
                elif event.event_id == 7:
                    error = ctypes.cast(event.data, ctypes.POINTER(MpvEndFile)).contents.error
                    ended = True; break
            self.assertTrue(ended, "Native playback did not finish within fixture deadline")
            return loaded, restarted, error
        finally:
            self.mpv.mpv_terminate_destroy(player)

    def test_origin_control_and_blocked_direct_target(self):
        self.assertEqual(self.play(self.origin_url), (True, True, 0))
        self.assertGreater(len(self.origin_requests), 0)
        self.origin_requests.clear()
        loaded, _, error = self.play(self.target_url)
        self.assertFalse(loaded); self.assertLess(error, 0)
        self.assertEqual(self.origin_requests, [])

    def test_https_connect_for_native_option_and_runtime_property(self):
        for mode in ("option", "property", "lavf"):
            with self.subTest(mode=mode):
                self.origin_requests.clear(); self.proxy_requests.clear()
                self.assertEqual(self.play(self.target_url, self.proxy_url, mode), (True, True, 0))
                self.assertTrue(self.proxy_requests)
                self.assertTrue(all(request["method"] == "CONNECT" and request["target"] == f"127.0.0.1:{self.target_port}"
                                    for request in self.proxy_requests))
                self.assertTrue(self.origin_requests)
                self.assertTrue(all(request["header"] == "active" and not request["proxy_auth"] for request in self.origin_requests))

    def test_redirects_and_range_headers_stay_inside_the_proxy(self):
        self.assertEqual(self.play(self.target_url.replace("/audio.wav", "/redirect"), self.proxy_url), (True, True, 0))
        targets = {request["target"] for request in self.proxy_requests}
        self.assertEqual(targets, {f"127.0.0.1:{self.target_port}", f"127.0.0.1:{self.redirect_port}"})
        self.assertTrue(any(request["path"] == "/redirect" for request in self.origin_requests))
        self.assertTrue(any(request["path"] == "/audio.wav" and request["range"] == "bytes=0-" for request in self.origin_requests))
        self.assertTrue(all(request["header"] == "active" for request in self.origin_requests))

    def test_nested_hls_segments_keep_proxy_and_headers(self):
        manifest = self.target_url.replace("/audio.wav", "/manifest.m3u8")
        self.assertEqual(self.play(manifest, self.proxy_url), (True, True, 0))
        self.assertEqual({request["target"] for request in self.proxy_requests},
                         {f"127.0.0.1:{self.target_port}", f"127.0.0.1:{self.redirect_port}"})
        self.assertTrue(any(request["path"].endswith(".ts") for request in self.origin_requests))
        self.assertTrue(all(request["header"] == "active" and not request["proxy_auth"]
                            for request in self.origin_requests))

    def test_proxy_failure_never_falls_back_to_reachable_origin(self):
        type(self).deny = True
        loaded, _, error = self.play(self.origin_url, self.proxy_url)
        self.assertFalse(loaded); self.assertLess(error, 0)
        self.assertTrue(self.proxy_requests); self.assertEqual(self.origin_requests, [])
        self.proxy_requests.clear()
        unavailable = f"http://127.0.0.1:{self.target_port}"
        loaded, _, error = self.play(self.origin_url, unavailable)
        self.assertFalse(loaded); self.assertLess(error, 0)
        self.assertEqual(self.origin_requests, [])

    def test_authenticated_proxy_credentials_are_not_origin_headers(self):
        user, password = "synthetic-user", secrets.token_urlsafe(16)
        type(self).expected_auth = "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode()
        endpoint = self.proxy_url.replace("http://", f"http://{quote(user, safe='')}:{quote(password, safe='')}@")
        self.assertEqual(self.play(self.target_url, endpoint), (True, True, 0))
        self.assertTrue(any(request["authorized"] for request in self.proxy_requests))
        self.assertTrue(all(not request["proxy_auth"] for request in self.origin_requests))

    def bridge(self, url, proxy, bypass="", capture=True, trusted=True, driver="auto"):
        if BRIDGE_PROBE is None:
            self.skipTest("Native bridge probe was not supplied")
        environment = dict(os.environ, XDG_CACHE_HOME=str(self.root / "cache"))
        for key in ("http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY", "ALL_PROXY", "all_proxy"):
            environment[key] = self.proxy_url
        environment["NO_PROXY"] = environment["no_proxy"] = bypass
        ca_file = str(self.root / "cert.pem") if trusted else ""
        command = [BRIDGE_PROBE, url, proxy, ca_file, driver] + ([] if capture else ["--uncaptured"])
        child = subprocess.run(command, env=environment, capture_output=True, text=True, timeout=10)
        self.assertEqual(child.returncode, 0)
        result = json.loads(child.stdout)
        if not result["supported"]:
            self.skipTest(f"{driver} transport is unavailable")
        self.assertTrue(result["preserved"], "Proxy changes must preserve bounded HTTP range options")
        return result

    def test_native_bridge_direct_and_custom_ignore_unexpected_environment(self):
        # Direct must override inherited proxy values. Custom must ignore an
        # inherited '*' bypass rather than connect to the origin directly.
        result = self.bridge(self.origin_url, "", bypass="unrelated.invalid")
        self.assertGreaterEqual(result["configured"], 0)
        self.assertTrue(result["loaded"] and result["restarted"] and result["ended"])
        self.assertEqual(self.proxy_requests, [])
        self.origin_requests.clear()
        result = self.bridge(self.target_url, self.proxy_url, bypass="*")
        self.assertGreaterEqual(result["configured"], 0)
        self.assertTrue(result["loaded"] and result["restarted"] and result["ended"])
        self.assertTrue(self.proxy_requests and self.origin_requests)
    def test_native_bridge_without_environment_setup_fails_closed(self):
        for route in ("", self.proxy_url):
            with self.subTest(route="proxy" if route else "direct"):
                result = self.bridge(self.origin_url, route, bypass="*", capture=False)
                self.assertLess(result["configured"], 0)
                self.assertFalse(result["loaded"])
                self.assertEqual(self.origin_requests, [])
                self.assertEqual(self.proxy_requests, [])

    def test_native_bridge_tls_trust_ffmpeg(self):
        self.check_tls_trust("ffmpeg")

    def test_native_bridge_tls_trust_curl(self):
        self.check_tls_trust("curl")

    def check_tls_trust(self, driver):
        result = self.bridge(self.origin_url, "", trusted=False, driver=driver)
        self.assertGreaterEqual(result["configured"], 0)
        self.assertTrue(result["failed"])
        self.assertFalse(result["loaded"])
        self.assertEqual(self.origin_requests, [])
        result = self.bridge(self.origin_url, "", driver=driver)
        self.assertTrue(result["loaded"] and result["restarted"] and result["ended"])
        self.assertTrue(self.origin_requests)

    def test_native_bridge_nested_hls_ffmpeg(self):
        self.check_bridge_nested_hls("ffmpeg")

    def test_native_bridge_nested_hls_curl(self):
        self.check_bridge_nested_hls("curl")

    def test_native_bridge_proxy_error_does_not_contact_direct_origin(self):
        type(self).deny = True
        result = self.bridge(self.origin_url, self.proxy_url)
        self.assertGreaterEqual(result["configured"], 0)
        self.assertFalse(result["loaded"])
        self.assertTrue(result["failed"] and self.proxy_requests)
        self.assertEqual(self.origin_requests, [])

    def check_bridge_nested_hls(self, driver):
        result = self.bridge(self.target_url.replace("/audio.wav", "/manifest.m3u8"), self.proxy_url,
                             bypass="*", driver=driver)
        self.assertGreaterEqual(result["configured"], 0)
        self.assertTrue(result["loaded"] and result["restarted"] and result["ended"])
        self.assertEqual({request["target"] for request in self.proxy_requests},
                         {f"127.0.0.1:{self.target_port}", f"127.0.0.1:{self.redirect_port}"})
        self.assertTrue(any(request["path"].endswith(".ts") for request in self.origin_requests))
        self.origin_requests.clear(); self.proxy_requests.clear()
        result = self.bridge(self.origin_url.replace("/audio.wav", "/direct.m3u8"), "", driver=driver)
        self.assertGreaterEqual(result["configured"], 0)
        self.assertTrue(result["loaded"] and result["restarted"] and result["ended"])
        self.assertEqual(self.proxy_requests, [])
        self.assertTrue(any(request["path"].endswith(".ts") for request in self.origin_requests))


if __name__ == "__main__":
    if len(sys.argv) > 1 and Path(sys.argv[1]).is_file():
        BRIDGE_PROBE = str(Path(sys.argv.pop(1)).resolve())
    unittest.main()
