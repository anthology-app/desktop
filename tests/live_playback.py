"""Opt-in Phase 2 checks. Opens development windows and plays public media."""
import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

from live_probes import discover_live

ROOT = Path(__file__).resolve().parents[1]
PUBLIC_ID = "dQw4w9WgXcQ"


def descendants(parent):
    rows = {}
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        try:
            fields = (entry / "stat").read_text().rsplit(")", 1)[1].split()
            rows[int(entry.name)] = (int(fields[1]), fields[0])
        except (OSError, ValueError, IndexError):
            continue
    children = {parent}
    while True:
        found = {pid for pid, (ppid, _) in rows.items() if ppid in children}
        if found <= children:
            break
        children |= found
    return children - {parent}


def alive(pid):
    try:
        return Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0] not in {"Z", "X"}
    except FileNotFoundError:
        return False


def cancellation(download, directory):
    process = subprocess.Popen([str(download), "download_video", PUBLIC_ID, directory, "30"], cwd=ROOT,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    owned = set()
    try:
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline and process.poll() is None:
            owned |= descendants(process.pid)
            if len(owned) >= 2:
                break
            time.sleep(0.05)
        if len(owned) < 2:
            raise RuntimeError("download extraction did not start")
        process.send_signal(signal.SIGTERM)
        process.communicate(timeout=10)
        if process.returncode == 0 or any(alive(pid) for pid in owned) or list(Path(directory).iterdir()):
            raise RuntimeError("download cancellation left work or files active")
        print("Live download cancellation: helpers stopped; staging removed", flush=True)
    finally:
        if process.poll() is None:
            process.send_signal(signal.SIGTERM)
            process.communicate(timeout=10)


def inspect(download, operation, directory):
    subprocess.run([str(download), operation, PUBLIC_ID, directory, "5"], cwd=ROOT, check=True, timeout=190)
    files = list(Path(directory).iterdir())
    if len(files) != 1 or not files[0].is_file():
        raise RuntimeError("download did not finalize one ordinary file")
    result = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=codec_type:format=duration",
                             "-of", "json", str(files[0])], capture_output=True, text=True, check=True, timeout=15)
    media = json.loads(result.stdout)
    kinds = {stream["codec_type"] for stream in media["streams"]}
    if "audio" not in kinds or (operation == "download_video") != ("video" in kinds):
        raise RuntimeError("download has incorrect tracks")
    if not 0 < float(media["format"]["duration"]) <= 30:
        raise RuntimeError("download has invalid duration")
    print(f"{operation}: ffprobe verified ordinary media tracks and duration", flush=True)
    files[0].unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--live", action="store_true")
    parser.add_argument("binary_directory", type=Path)
    args = parser.parse_args()
    if not args.live:
        parser.error("network and desktop access require --live")
    binary = args.binary_directory.resolve()
    player = binary / "anthology-playback-probe"
    download = binary / "anthology-download-probe"
    identity = discover_live()
    if not identity:
        raise RuntimeError("public livestream discovery failed")
    env = dict(os.environ, GDK_BACKEND="wayland")
    for mode, media, check in [("video", PUBLIC_ID, "--check-local-subtitle"),
                               ("music", PUBLIC_ID, "--check"), ("live", identity, "--check"),
                               ("video", PUBLIC_ID, "--check-shutdown")]:
        subprocess.run([str(player), mode, media, check], cwd=ROOT, env=env, check=True, timeout=105)
    with tempfile.TemporaryDirectory(prefix="anthology-phase2-") as directory:
        inspect(download, "download_video", directory)
        inspect(download, "download_music", directory)
        cancellation(download, directory)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RuntimeError, subprocess.SubprocessError, OSError, ValueError) as error:
        # CalledProcessError and timeouts contain argv; never print them or stream URLs.
        print(f"Phase 2 live checks failed ({type(error).__name__}); see safe probe output above.", file=sys.stderr)
        sys.exit(1)
