"""Exercise the benchmark's HTTP origin without libmpv, providers or a display."""

from http.client import HTTPConnection, IncompleteRead
from pathlib import Path
import tempfile
import threading
import unittest

from measure_playback_network import FixtureServer, failure_class


class FixtureTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.media = Path(directory.name) / "fixture.mp4"
        self.contents = bytes(range(256)) * 1024
        self.media.write_bytes(self.contents)
        self.server = FixtureServer(self.media, 32768, 0, 1)
        self.addCleanup(self.server.server_close)
        worker = threading.Thread(target=self.server.serve_forever, args=(0.01,))
        worker.start()
        self.addCleanup(worker.join)
        self.addCleanup(self.server.shutdown)

    def request(self, byte_range=None, method="GET"):
        connection = HTTPConnection(*self.server.server_address, timeout=3)
        try:
            headers = {"Range": byte_range} if byte_range else {}
            connection.request(method, "/fixture.mp4", headers=headers)
            response = connection.getresponse()
            return response.status, response.headers, response.read()
        finally:
            connection.close()

    def test_ranges(self):
        for header, first, last in [
            ("bytes=3-6", 3, 6), ("bytes=262142-", 262142, 262143),
            ("bytes=262140-999999", 262140, 262143), ("bytes=-5", 262139, 262143),
        ]:
            status, headers, data = self.request(header)
            self.assertEqual(status, 206)
            self.assertEqual(headers["Content-Range"], f"bytes {first}-{last}/262144")
            self.assertEqual(data, self.contents[first:last + 1])
        self.assertEqual(self.server.report()["range_requests"], 4)

    def test_invalid_ranges(self):
        for header in ["bytes=262144-", "bytes=-0", "bytes=3-2", "bytes=-",
                       "bytes=0-1,3-4", "bytes=" + "9" * 5000 + "-"]:
            status, headers, data = self.request(header)
            self.assertEqual(status, 416)
            self.assertEqual(headers["Content-Range"], "bytes */262144")
            self.assertFalse(data)
        report = self.server.report()
        self.assertEqual(report["requests"], 6)
        self.assertEqual(report["range_requests"], 6)
        self.assertTrue(all(row["range"] == "invalid" and row["status"] == 416 for row in report["trace"]))

    def test_shutdown_during_body_delay(self):
        self.server.delay_ms = 60000
        connection = HTTPConnection(*self.server.server_address, timeout=3)
        try:
            connection.request("GET", "/fixture.mp4")
            response = connection.getresponse()
            self.assertEqual(response.status, 200)
            self.server.shutdown()
            self.assertEqual(response.read(1), b"")
        finally:
            connection.close()

    def test_head_and_interruption(self):
        status, headers, data = self.request(method="HEAD")
        self.assertEqual(status, 200)
        self.assertEqual(int(headers["Content-Length"]), len(self.contents))
        self.assertFalse(data)
        self.assertEqual(self.request()[2], self.contents)
        self.assertEqual(self.server.report()["stalls"], 1)

    def test_http_failures_then_restoration(self):
        for fault in ("403", "416", "429", "500", "503"):
            self.server.fault = fault
            status, headers, body = self.request("bytes=0-")
            self.assertEqual(status, int(fault))
            self.assertEqual(headers["Content-Length"], "0")
            self.assertFalse(body)
        self.server.fault_count = 5
        self.assertEqual(self.request("bytes=0-")[2], self.contents)
        self.assertEqual(self.server.report()["injections"], 5)

    def test_invalid_and_ignored_ranges(self):
        self.server.fault = "invalid-range"
        status, headers, data = self.request("bytes=4-5")
        self.assertEqual((status, headers["Content-Range"], data), (206, "bytes invalid", self.contents[4:6]))
        self.server.fault = "ignore-range"
        status, headers, data = self.request("bytes=4-5")
        self.assertEqual((status, headers["Content-Range"], data), (200, None, self.contents))
        self.assertNotIn("Accept-Ranges", headers)

    def test_truncated_response_and_resumed_range(self):
        self.server.fault = "truncate"
        self.server.fault_count = 1
        with self.assertRaises(IncompleteRead) as error:
            self.request("bytes=0-")
        prefix = error.exception.partial
        self.assertEqual(len(prefix), 128 * 1024)
        self.assertEqual(prefix + self.request(f"bytes={len(prefix)}-")[2], self.contents)
        self.assertEqual(self.server.report()["bytes_sent"], len(self.contents))

    def test_only_nonzero_ranges_reset(self):
        self.server.fault = "range-reset"
        self.server.fault_count = 2
        self.assertEqual(self.request("bytes=0-")[2], self.contents)
        for start in (1, 2):
            with self.assertRaises(ConnectionResetError):
                self.request(f"bytes={start}-")
        self.server.next_rate = 16384
        self.assertEqual(self.request("bytes=3-")[2], self.contents[3:])
        self.assertEqual(self.server.report()["injections"], 2)
        self.assertEqual(self.server.report()["rate_changes"], 1)

    def test_diagnostics(self):
        self.assertEqual(failure_class(1, "Playback error (category=2)"), "playback-category-2")
        self.assertEqual(failure_class(1, "No restart after seek"), "no-restart")
        self.assertEqual(failure_class(-6, "No restart after seek"), "signal")


if __name__ == "__main__":
    unittest.main()
