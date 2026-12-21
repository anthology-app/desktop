"""Run the playback benchmark against a throttled loopback MP4 server."""

import argparse
import http.server
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import threading
import time


def byte_range(header, size):
    if header is None:
        return 0, size - 1
    match = re.fullmatch(r"bytes=([0-9]{0,20})-([0-9]{0,20})", header)
    if not match or not any(match.groups()):
        raise ValueError
    start = int(match[1]) if match[1] else max(0, size - int(match[2]))
    end = min(size - 1, int(match[2])) if all(match.groups()) else size - 1
    if start > end:
        raise ValueError
    return start, end


class FixtureServer(http.server.ThreadingHTTPServer):
    daemon_threads = False  # Join request handlers before relinquishing the media file.

    def __init__(self, media, kib_per_second, delay_ms, stall_ms=0):
        self.media = media.resolve()
        self.size = media.stat().st_size
        self.kib_per_second = kib_per_second
        self.delay_ms = delay_ms
        self.stall_ms = stall_ms
        self.range_requests = 0
        self.stalls = 0
        self.bytes_sent = 0
        self.last_range = None
        self.lock = threading.Lock()
        self.stopping = threading.Event()
        super().__init__(("127.0.0.1", 0), FixtureHandler)

    def shutdown(self):
        self.stopping.set()
        super().shutdown()

    def report(self):
        with self.lock:
            return {
                "size": self.size,
                "kib_per_second": self.kib_per_second,
                "response_delay_ms": self.delay_ms,
                "stall_ms": self.stall_ms,
                "stalls": self.stalls,
                "range_requests": self.range_requests,
                "last_range": self.last_range,
                "bytes_sent": self.bytes_sent,
            }


class FixtureHandler(http.server.BaseHTTPRequestHandler):
    timeout = 5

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
        server = self.server
        request_range = self.headers.get("Range")
        try:
            start, end = byte_range(request_range, server.size)
        except ValueError:
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{server.size}")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if request_range is not None:
            with server.lock:
                server.range_requests += 1
                server.last_range = [start, end]
        self.send_response(206 if request_range is not None else 200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if request_range is not None:
            self.send_header("Content-Range", f"bytes {start}-{end}/{server.size}")
        self.end_headers()
        if not body or server.stopping.wait(server.delay_ms / 1000):
            return
        remaining = end - start + 1
        with server.media.open("rb") as source:
            source.seek(start)
            deadline = time.monotonic()
            sent = 0
            try:
                while remaining and not server.stopping.is_set():
                    data = source.read(min(32 * 1024, remaining))
                    if not data:
                        break
                    self.wfile.write(data)
                    sent += len(data)
                    with server.lock:
                        server.bytes_sent += len(data)
                    remaining -= len(data)
                    if remaining:
                        deadline += len(data) / (1024 * server.kib_per_second)
                        if sent == 128 * 1024 and server.stall_ms:
                            with server.lock:
                                server.stalls += 1
                            deadline += server.stall_ms / 1000
                        server.stopping.wait(max(0, deadline - time.monotonic()))
            except (BrokenPipeError, ConnectionResetError, TimeoutError):
                pass  # The decoder closed this range to issue a seek or stop.


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("benchmark", type=Path)
    parser.add_argument("media", type=Path)
    parser.add_argument("--kib-per-second", type=int, default=256)
    parser.add_argument("--response-delay-ms", type=int, default=450)
    parser.add_argument("--stall-ms", type=int, default=0,
                        help="interrupt each response after 128 KiB and then resume")
    args = parser.parse_args()
    if (args.kib_per_second < 1 or args.response_delay_ms < 0 or args.stall_ms < 0
            or not args.media.is_file() or not args.media.stat().st_size):
        parser.error("provide a nonempty MP4, positive transfer rate and nonnegative delays")

    with FixtureServer(args.media, args.kib_per_second, args.response_delay_ms, args.stall_ms) as server:
        worker = threading.Thread(target=server.serve_forever)
        worker.start()
        try:
            # Allow two 120-second playback deadlines plus GTK startup and shutdown.
            result = subprocess.run(
                [os.fspath(args.benchmark.resolve()), "--loopback-port", str(server.server_port)],
                stdout=subprocess.PIPE, text=True, timeout=270, check=True,
            )
            report = json.loads(result.stdout)
        except (subprocess.SubprocessError, OSError, ValueError) as error:
            status = error.returncode if isinstance(error, subprocess.CalledProcessError) else type(error).__name__
            print(f"Benchmark failed ({status}), fixture {json.dumps(server.report())}", file=sys.stderr)
            return 1
        finally:
            server.shutdown()
            worker.join()
    report["fixture"] = server.report()
    print(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
