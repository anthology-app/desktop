"""Run the playback benchmark against a throttled loopback MP4 server."""

import argparse
import http.server
import json
import os
from pathlib import Path
import re
import subprocess
import threading
import time


class FixtureServer(http.server.ThreadingHTTPServer):
    def __init__(self, media, kib_per_second, delay_ms):
        self.media = media
        self.size = media.stat().st_size
        self.kib_per_second = kib_per_second
        self.delay_ms = delay_ms
        self.range_requests = 0
        self.lock = threading.Lock()
        super().__init__(("127.0.0.1", 0), FixtureHandler)


class FixtureHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_GET(self):
        self.send_fixture(body=True)

    def do_HEAD(self):
        self.send_fixture(body=False)

    def send_fixture(self, *, body):
        if self.path != "/fixture.mp4":
            self.send_error(404)
            return
        start, end = 0, self.server.size - 1
        request_range = self.headers.get("Range")
        if request_range is not None:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", request_range)
            if match is None:
                self.send_error(416)
                return
            start = int(match[1])
            if match[2]:
                end = min(end, int(match[2]))
            if start > end:
                self.send_error(416)
                return
            with self.server.lock:
                self.server.range_requests += 1
        self.send_response(206 if request_range is not None else 200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if request_range is not None:
            self.send_header("Content-Range", f"bytes {start}-{end}/{self.server.size}")
        self.end_headers()
        if not body:
            return
        remaining = end - start + 1
        time.sleep(self.server.delay_ms / 1000)
        with self.server.media.open("rb") as source:
            source.seek(start)
            try:
                while remaining:
                    data = source.read(min(32 * 1024, remaining))
                    if not data:
                        break
                    self.wfile.write(data)
                    remaining -= len(data)
                    if remaining:
                        time.sleep(len(data) / (1024 * self.server.kib_per_second))
            except (BrokenPipeError, ConnectionResetError):
                pass  # The decoder closed this range to issue a seek or stop.


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("benchmark", type=Path)
    parser.add_argument("media", type=Path)
    parser.add_argument("--kib-per-second", type=int, default=256)
    parser.add_argument("--response-delay-ms", type=int, default=450)
    args = parser.parse_args()
    if args.kib_per_second < 1 or args.response_delay_ms < 0 or not args.media.is_file():
        parser.error("provide a local MP4 file, positive transfer rate and nonnegative response delay")

    with FixtureServer(args.media, args.kib_per_second, args.response_delay_ms) as server:
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            result = subprocess.run(
                [os.fspath(args.benchmark.resolve()), "--loopback-port", str(server.server_port)],
                stdout=subprocess.PIPE, text=True, timeout=250, check=True,
            )
            report = json.loads(result.stdout)
            report["fixture"] = {
                "kib_per_second": args.kib_per_second,
                "response_delay_ms": args.response_delay_ms,
                "range_requests": server.range_requests,
            }
            print(json.dumps(report, indent=2))
        finally:
            server.shutdown()
            worker.join()


if __name__ == "__main__":
    main()
