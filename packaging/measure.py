#!/usr/bin/env python3
"""Measure an empty-library idle session on Linux; no playback or provider queries."""
import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time


def measure(executable, seconds):
    with tempfile.TemporaryDirectory(prefix="anthology-resource-") as directory:
        environment = dict(os.environ, XDG_DATA_HOME=directory, XDG_CACHE_HOME=directory,
                           XDG_CONFIG_HOME=directory)
        with tempfile.TemporaryFile() as log:
            child = subprocess.Popen([executable], env=environment, stdout=log, stderr=log)
            try:
                time.sleep(3)
                assert child.poll() is None, "Application exited during startup"

                def cpu():
                    fields = Path(f"/proc/{child.pid}/stat").read_text().rsplit(")", 1)[1].split()
                    return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")

                before = cpu()
                time.sleep(seconds)
                after = cpu()
                status = dict(line.split(":", 1) for line in Path(f"/proc/{child.pid}/status").read_text().splitlines())
                print(json.dumps({"sample_seconds": seconds, "idle_cpu_seconds": round(after - before, 3),
                                  "rss_kib": int(status["VmRSS"].split()[0]),
                                  "threads": int(status["Threads"])}, sort_keys=True))
            finally:
                child.send_signal(signal.SIGTERM)
                child.wait(timeout=10)
            assert child.returncode == 0, "Application shutdown failed"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--seconds", type=int, default=10)
    args = parser.parse_args()
    if args.seconds < 1 or args.seconds > 45:
        parser.error("Use a 1–45 second sample")
    measure(args.executable, args.seconds)
