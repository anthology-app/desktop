"""Full downloads and optional bounded development clips. The Vala caller owns the staging directory."""
import errno
import json
import math
import os
from pathlib import Path
import re
import selectors
import shutil
import subprocess

import extractor as nightly
from errors import Failure
from network import proxy_value, clear_proxy_environment, extractor_arguments, extractor_environment


def counter(value):
    # Unknown totals are zero. Never forward filenames, URLs or provider text.
    return int(value) if type(value) in (int, float) and math.isfinite(value) and 0 <= value <= 2**53 else 0


def failure_code(diagnostics):
    text = diagnostics.decode(errors="replace").lower()
    if any(part in text for part in ("permission denied", "operation not permitted", "read-only file system")):
        return "permission"
    if any(part in text for part in ("no space left", "disk quota exceeded", "input/output error", "file too large")):
        return "storage"
    if re.search(r"\bhttp(?: error| status(?: code)?)?[: ]+4\d\d\b", text):
        return "provider"
    if "timed out" in text or "timeout" in text:
        return "timeout"
    if any(part in text for part in ("temporary failure in name resolution", "name or service not known",
                                     "connection refused", "connection reset", "remote end closed",
                                     "network is unreachable", "incomplete read", "connection aborted",
                                     "unable to download fragment", "connection broken")) or re.search(
            r"\bhttp(?: error| status(?: code)?)?[: ]+5\d\d\b", text):
        return "network"
    return "provider"


def download(operation, identity, params, emit):
    proxy = proxy_value(params)
    clear_proxy_environment(proxy)
    directory = params.get("directory")
    seconds = params.get("seconds")
    height = params.get("height", 1080)
    if (not re.fullmatch(r"[A-Za-z0-9_-]{11}", identity)
            or not isinstance(directory, str) or not Path(directory).is_absolute()
            or not Path(directory).is_dir() or Path(directory).is_symlink()
            or (seconds is not None and (type(seconds) is not int or not 1 <= seconds <= 30))
            or type(height) is not int or height not in (144, 240, 360, 480, 720, 1080, 1440, 2160, 4320)):
        raise Failure("invalid_request")
    if not shutil.which("ffmpeg"):
        raise Failure("missing_dependency")
    # Only a caller-created empty staging directory may be written by the helper.
    try:
        if any(Path(directory).iterdir()):
            raise Failure("invalid_request")
    except OSError as error:
        if error.errno in (errno.EACCES, errno.EPERM, errno.EROFS):
            raise Failure("permission") from None
        raise Failure("storage") from None
    selector = "bestaudio/best" if operation == "download_music" else f"bestvideo[height<={height}]+bestaudio/best[height<={height}]"
    argv = ["--ignore-config", "--no-plugin-dirs",
            "--no-cache-dir", "--no-playlist", "--no-warnings", "--no-remote-components",
            "--js-runtimes", "deno", "--socket-timeout", "15", "--retries", "0",
            "--extractor-retries", "0", "--fragment-retries", "0", "--abort-on-unavailable-fragments", "--newline",
            "--progress", "--progress-delta", "5", "--progress-template", "download:PROGRESS:%(progress)j",
            "--print", "after_move:FILE:%(filepath)j", "--no-simulate", "--no-overwrites",
            "--format", selector, "--match-filters", "!is_live & !is_upcoming",
            "--embed-metadata", "--embed-thumbnail", "--no-embed-info-json",
            "--output", str(Path(directory) / "media.%(ext)s")]
    argv += extractor_arguments(proxy)
    if seconds is not None:
        argv += ["--download-sections", "*0-" + str(seconds)]
    if operation == "download_music":
        argv += ["--extract-audio", "--audio-format", "best"]
    argv += ["--", "https://www.youtube.com/watch?v=" + identity]
    pending = bytearray()
    diagnostics = bytearray()
    output_bytes = 0
    completed = None
    import time
    last_progress = 0.0
    emit({"stage": "downloading", "downloaded_bytes": 0, "total_bytes": 0})
    with nightly.spawn(nightly.proxy_for_asset(params, proxy), argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                       env=extractor_environment(proxy)) as child:
        try:
            with selectors.DefaultSelector() as poll:
                poll.register(child.stdout, selectors.EVENT_READ, "stdout")
                poll.register(child.stderr, selectors.EVENT_READ, "stderr")
                while poll.get_map():
                    for key, _ in poll.select(timeout=1):
                        chunk = os.read(key.fileobj.fileno(), 8192)
                        if not chunk:
                            poll.unregister(key.fileobj)
                            continue
                        if key.data == "stderr":
                            diagnostics.extend(chunk)
                            if len(diagnostics) > 1024 * 1024:
                                raise Failure("provider")
                            continue
                        output_bytes += len(chunk)
                        if output_bytes > 4 * 1024 * 1024:
                            raise Failure("provider")
                        pending.extend(chunk)
                        while b"\n" in pending:
                            line, _, rest = pending.partition(b"\n")
                            pending = bytearray(rest)
                            if len(line) > 65536:
                                raise Failure("provider")
                            if line.startswith(b"PROGRESS:"):
                                progress = json.loads(line[9:])
                                now = time.monotonic ()
                                if now - last_progress < 5 and progress.get("status") != "finished":
                                    continue
                                last_progress = now
                                emit({"stage": "processing" if progress.get("status") == "finished" else "downloading",
                                      "downloaded_bytes": counter(progress.get("downloaded_bytes")),
                                      "total_bytes": counter(progress.get("total_bytes") or progress.get("total_bytes_estimate"))})
                            elif line.startswith(b"FILE:"):
                                completed = json.loads(line[5:])
                        if len(pending) > 65536:
                            raise Failure("provider")
            status = child.wait()
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
    if status:
        raise Failure(failure_code(diagnostics))
    if not isinstance(completed, str):
        raise Failure("provider")
    path = Path(completed)
    if path.is_symlink() or path.parent.resolve() != Path(directory).resolve() or not path.is_file() or path.stat().st_size <= 0:
        raise Failure("provider")
    return {"path": str(path), "bytes": path.stat().st_size}
