"""Run the playback benchmark against a throttled loopback MP4 server."""

import argparse
import http.server
import json
import os
from pathlib import Path
import re
import socket
import struct
import subprocess
import sys
import threading
import time

FAULTS = ("none", "403", "416", "429", "500", "503", "missing-headers",
          "invalid-range", "ignore-range", "reset", "truncate", "range-reset")
CHUNK = 32 * 1024
INTERRUPT_AT = 4 * CHUNK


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

    def __init__(self, media, kib_per_second, delay_ms, stall_ms=0, *,
                 fault="none", fault_count=0, header_delay_ms=0, next_rate=None):
        self.media = media.resolve()
        self.size = media.stat().st_size
        self.kib_per_second = kib_per_second
        self.delay_ms = delay_ms
        self.stall_ms = stall_ms
        self.header_delay_ms = header_delay_ms
        self.next_rate = next_rate
        self.fault = fault
        self.fault_count = fault_count
        self.injections = 0
        self.rate_changes = 0
        self.requests = 0
        self.trace = []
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

    def begin(self, requested, body):
        with self.lock:
            self.requests += 1
            if requested is not None:
                self.range_requests += 1
                self.last_range = requested
            entry = {"method": "GET" if body else "HEAD", "range": requested,
                     "status": None, "sent": 0}
            if len(self.trace) < 32:
                self.trace.append(entry)
            return entry

    def inject(self, entry, *choices):
        with self.lock:
            if self.fault not in choices or (self.fault_count and self.injections >= self.fault_count):
                return False
            entry["fault"] = self.fault
            self.injections += 1
            return True

    def report(self):
        with self.lock:
            return {
                "size": self.size,
                "kib_per_second": self.kib_per_second,
                "response_delay_ms": self.delay_ms,
                "header_delay_ms": self.header_delay_ms,
                "next_kib_per_second": self.next_rate,
                "rate_changes": self.rate_changes,
                "fault": self.fault,
                "fault_count": self.fault_count,
                "injections": self.injections,
                "requests": self.requests,
                "trace": self.trace,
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
            server.begin("invalid", body)["status"] = 416
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{server.size}")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        partial = request_range is not None
        entry = server.begin([start, end] if partial else None, body)
        try:
            self.respond(entry, start, end, partial, body)
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            entry["peer_closed"] = True  # Seek or stop during header or body delivery.

    def respond(self, entry, start, end, partial, body):
        server = self.server
        if server.stopping.wait(server.header_delay_ms / 1000):
            return
        if body and server.inject(entry, "missing-headers"):
            # Hold until the client's own network timeout or server shutdown.
            server.stopping.wait()
            return
        if body and server.inject(entry, "403", "416", "429", "500", "503"):
            entry["status"] = int(server.fault)
            self.send_response(entry["status"])
            if server.fault == "416":
                self.send_header("Content-Range", f"bytes */{server.size}")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if body and partial and server.inject(entry, "ignore-range"):
            partial = False
            start, end = 0, server.size - 1
        entry["status"] = 206 if partial else 200
        self.send_response(entry["status"])
        self.send_header("Content-Type", "video/mp4")
        if "fault" not in entry:
            self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if partial:
            invalid = body and server.inject(entry, "invalid-range")
            self.send_header("Content-Range", "bytes invalid" if invalid else f"bytes {start}-{end}/{server.size}")
        self.end_headers()
        if not body or server.stopping.wait(server.delay_ms / 1000):
            return
        remaining = end - start + 1
        with server.media.open("rb") as source:
            source.seek(start)
            deadline = time.monotonic()
            rate = server.kib_per_second
            while remaining and not server.stopping.is_set():
                data = source.read(min(CHUNK, remaining))
                if not data:
                    break
                self.wfile.write(data)
                entry["sent"] += len(data)
                with server.lock:
                    server.bytes_sent += len(data)
                remaining -= len(data)
                if not remaining:
                    break
                deadline += len(data) / (1024 * rate)
                if entry["sent"] == INTERRUPT_AT:
                    if server.inject(entry, "truncate"):
                        return  # Orderly FIN with an outstanding Content-Length.
                    if server.inject(entry, "reset") or (start > 0 and server.inject(entry, "range-reset")):
                        # Close with TCP RST instead of the normal HTTP shutdown.
                        self.connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
                        self.connection.close()
                        return
                    with server.lock:
                        if server.stall_ms:
                            server.stalls += 1
                        if server.next_rate:
                            rate = server.next_rate
                            server.rate_changes += 1
                    deadline += server.stall_ms / 1000
                server.stopping.wait(max(0, deadline - time.monotonic()))


def failure_class(returncode, diagnostics):
    if returncode < 0:
        return "signal"
    category = re.search(r"Playback error \(category=(\d+)\)", diagnostics)
    if category:
        return "playback-category-" + category[1]
    for marker, classification in [
        ("No EOF within", "playback-deadline"),
        ("No seek issued", "no-seek"),
        ("No restart after seek", "no-restart"),
        ("No unbuffered progress", "no-progress"),
        ("Premature EOF", "early-eof"),
    ]:
        if marker in diagnostics:
            return classification
    return "benchmark-error"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("benchmark", type=Path)
    parser.add_argument("media", type=Path)
    parser.add_argument("--kib-per-second", type=int, default=256)
    parser.add_argument("--response-delay-ms", type=int, default=450)
    parser.add_argument("--stall-ms", type=int, default=0,
                        help="interrupt each response after 128 KiB and then resume")
    parser.add_argument("--header-delay-ms", type=int, default=0)
    parser.add_argument("--next-kib-per-second", type=int, help="new rate after 128 KiB per response")
    parser.add_argument("--fault", choices=FAULTS, default="none")
    parser.add_argument("--fault-count", type=int, default=0,
                        help="limit injections across the whole pair, zero means persistent")
    args = parser.parse_args()
    if (args.kib_per_second < 1 or args.response_delay_ms < 0 or args.stall_ms < 0
            or args.header_delay_ms < 0 or args.fault_count < 0
            or (args.next_kib_per_second is not None and args.next_kib_per_second < 1)
            or not args.media.is_file() or not args.media.stat().st_size):
        parser.error("provide a nonempty MP4, positive transfer rate and nonnegative delays")

    with FixtureServer(args.media, args.kib_per_second, args.response_delay_ms, args.stall_ms,
                       fault=args.fault, fault_count=args.fault_count, header_delay_ms=args.header_delay_ms,
                       next_rate=args.next_kib_per_second) as server:
        worker = threading.Thread(target=server.serve_forever, args=(0.05,))
        worker.start()
        report = {}
        try:
            # Allow two 120-second playback deadlines plus GTK startup and shutdown.
            result = subprocess.run(
                [os.fspath(args.benchmark.resolve()), "--loopback-port", str(server.server_port)],
                capture_output=True, text=True, timeout=270,
            )
            sys.stderr.write(result.stderr)
            if result.returncode:
                outcome = failure_class(result.returncode, result.stderr)
                report["exit_code"] = result.returncode
            else:
                report = json.loads(result.stdout)
                outcome = "completed"
        except subprocess.TimeoutExpired as error:
            if error.stderr:
                sys.stderr.buffer.write(error.stderr)
            outcome = "process-deadline"
        except (OSError, ValueError) as error:
            outcome = type(error).__name__
        finally:
            server.shutdown()
            worker.join()
    if outcome == "completed":
        if args.fault != "none" and server.injections < max(1, args.fault_count):
            outcome = "fault-not-exercised"
        elif args.next_kib_per_second and not server.rate_changes:
            outcome = "rate-change-not-exercised"
    report["outcome"] = outcome
    report["fixture"] = server.report()
    print(json.dumps(report, indent=2))
    if outcome != "completed":
        print(f"Benchmark failed ({outcome}), fixture {json.dumps(report['fixture'])}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
