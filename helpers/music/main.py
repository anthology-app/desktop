#!/usr/bin/env python3
"""One bounded JSONL request per process. Diagnostics never include provider text."""
import functools
import hashlib
import importlib.metadata
import json
import os
import re
import selectors
import shutil
import subprocess
import sys
import tempfile

import extractor as nightly
from normalize import item, page, streams, media_details, artwork, storyboard, matching_recordings
from errors import Failure
from downloads import download
from pagination import fetch, continuation_state, buffered_page, MAX_CURSOR_LENGTH, LARGE_CURSOR_OPERATIONS
from network import (RateLimit, check_rate_limit, proxy_value, clear_proxy_environment,
                     configure_session, extractor_arguments, extractor_environment)

MAX_BYTES = 4 * 1024 * 1024
MAX_REQUEST_BYTES = 64 * 1024
MAX_EXTRACTOR_BYTES = 16 * 1024 * 1024
PINS = {"ytmusicapi": "1.12.3"}
OPERATIONS = {"capabilities", "provision_extractor", "refresh_extractor", "media_details", "video_preview", "music_search", "search_suggestions", "music_alternatives", "related", "artist", "album", "music_playlist", "resolve_video", "resolve_music", "resolve_live", "download_video", "download_music"}


def dependency_stamp():
    """A session hint becomes invalid when either executable is replaced."""
    parts = [sys.executable, sys.version, str(PINS)]
    for package, expected in PINS.items():
        if importlib.metadata.version(package) != expected:
            raise Failure("missing_dependency")
        parts.append(expected)
    dependencies = [shutil.which("deno")]
    dependencies.append(nightly.MANIFEST if nightly.managed() else shutil.which("yt-dlp"))
    for path in dependencies:
        if path is None:
            raise Failure("missing_dependency")
        stat = os.stat(path)
        parts.append(str((path, stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns)))
    return hashlib.sha256("\n".join(parts).encode()).hexdigest()


def versions():
    found = {}
    for package, expected in PINS.items():
        try:
            found[package] = importlib.metadata.version(package)
        except importlib.metadata.PackageNotFoundError:
            raise Failure("missing_dependency") from None
        if found[package] != expected:
            raise Failure("missing_dependency")
    if not shutil.which("deno") or (not nightly.managed() and not shutil.which("yt-dlp")):
        raise Failure("missing_dependency")
    runtime = subprocess.run(["deno", "--version"], capture_output=True, text=True, timeout=5)
    deno = re.match(r"deno (\d+)\.(\d+)\.(\d+) \(", runtime.stdout)
    if runtime.returncode or not deno or not (2, 9, 8) <= tuple(map(int, deno.groups())) < (3, 0, 0):
        raise Failure("missing_dependency")
    found["deno"] = ".".join(deno.groups())
    if nightly.managed():
        found["yt-dlp"] = nightly.pins()["version"]
        return found
    # Inspect the executable we actually launch, including standalone installs.
    # The timestamp distinguishes nightlies from stable date-only versions.
    extractor = subprocess.run(["yt-dlp", "--ignore-config", "--no-plugin-dirs", "--version"],
                               capture_output=True, text=True, timeout=5)
    timestamp = re.fullmatch(r"(\d{4})\.(\d{1,2})\.(\d{1,2})\.(\d{6})(?:\.?dev\d*)?", extractor.stdout.strip())
    if extractor.returncode or not timestamp or tuple(map(int, timestamp.groups())) < (2026, 10, 29, 232701):
        raise Failure("missing_dependency")
    found["yt-dlp"] = extractor.stdout.strip()
    return found


def resolve(operation, identity, height=1080, direct_audio=False, default_clients=False, proxy=None, extractor_proxy=None,
            prefer_combined=False):
    if not re.fullmatch(r"[A-Za-z0-9_-]{11}", identity):
        raise Failure("invalid_request")
    if type(height) is not int or height not in (0, 144, 240, 360, 480, 720, 1080, 1440, 2160, 4320):
        raise Failure("invalid_request")
    if type(direct_audio) is not bool or type(prefer_combined) is not bool:
        raise Failure("invalid_request")
    # Segmented audio can start after the first media segment. Preloading asks
    # for checked direct audio so it can save a complete reusable temporary file.
    segmented_audio = operation == "resolve_music" and not direct_audio
    bound = f"[height<={height}]" if height else ""
    if operation == "video_preview":
        selector = "sb1/sb0"
    elif operation == "resolve_music":
        selector = "bestaudio[protocol^=m3u8]" if segmented_audio else "bestaudio/best"
    else:
        selector = f"bestvideo{bound}+bestaudio/best{bound}"
    if operation == "resolve_video" and prefer_combined:
        # A single stream avoids a second failed audio or range request.
        selector = f"best{bound}/bestvideo{bound}+bestaudio"
    if operation == "resolve_live":
        selector = f"best[protocol^=m3u8]{bound}/bestvideo{bound}+bestaudio/best{bound}"
    argv = ["--ignore-config", "--no-plugin-dirs",
            "--no-cache-dir", "--no-playlist", "--skip-download", "--dump-single-json",
            "--no-check-formats" if segmented_audio or operation in ("video_preview", "media_details") else "--check-formats",
            "--no-warnings", "--socket-timeout", "15", "--retries", "0", "--extractor-retries", "0",
            "--no-remote-components", "--js-runtimes", "deno",
            "--", "https://www.youtube.com/watch?v=" + identity]
    argv[-2:-2] = extractor_arguments(proxy)
    if operation == "media_details":
        argv[-2:-2] = ["--ignore-no-formats-error", "--extractor-args", "youtube:skip=hls,dash"]
    else:
        argv[-2:-2] = ["--format", selector]
    # One player request supplies checked direct video and audio. Avoid fetching
    # manifests that this path does not use; keep webpage metadata and captions.
    # The default clients remain a fallback for recordings it cannot serve.
    # The default clients can offer combined formats missing from visionOS.
    direct_client = not default_clients and (
        (operation == "resolve_video" and not prefer_combined) or (operation == "resolve_music" and direct_audio))
    if direct_client:
        argv[-2:-2] = ["--extractor-args", "youtube:player_client=visionos;skip=hls,dash"]
    # Inherit the helper process group so Vala can kill extraction and JS children.
    output = bytearray()
    diagnostics = bytearray()
    asset_proxy = extractor_proxy if extractor_proxy is not None else proxy
    with tempfile.TemporaryDirectory(prefix="anthology-resolve-") as directory, \
            nightly.spawn(asset_proxy, argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          cwd=directory, env=extractor_environment(proxy)) as child:
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(child.stdout, selectors.EVENT_READ, output)
                selector.register(child.stderr, selectors.EVENT_READ, diagnostics)
                while selector.get_map():
                    for key, _ in selector.select(timeout=1):
                        chunk = os.read(key.fileobj.fileno(), 8192)
                        if not chunk:
                            selector.unregister(key.fileobj)
                            continue
                        key.data.extend(chunk)
                        if len(output) > MAX_EXTRACTOR_BYTES or len(diagnostics) > 131072:
                            raise Failure("provider")
            status = child.wait()
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
    if status:
        # Match categories in memory; never forward provider stderr or resolved URLs.
        text = diagnostics.decode(errors="replace").lower()
        if segmented_audio and "requested format is not available" in text:
            # Some recordings have no segmented audio. Keep the direct-stream
            # availability checks: untested YouTube URLs can return HTTP 403.
            return resolve(operation, identity, height, direct_audio=True, proxy=proxy, extractor_proxy=extractor_proxy)
        if "timed out" in text:
            raise Failure("timeout")
        if any(term in text for term in ["unable to download", "name resolution", "connection refused", "network is unreachable"]):
            raise Failure("network")
        if any(term in text for term in ["javascript runtime", "challenge solver", "ejs"]):
            raise Failure("missing_dependency")
        if any(term in text for term in ["confirm your age", "age-restricted", "age restricted"]):
            raise Failure("age_restricted")
        if direct_client:
            return resolve(operation, identity, height, direct_audio=direct_audio, default_clients=True, proxy=proxy,
                           extractor_proxy=extractor_proxy, prefer_combined=prefer_combined)
        if any(term in text for term in ["not available", "unavailable", "private video", "sign in", "removed"]):
            raise Failure("unavailable")
        raise Failure("provider")
    if operation == "video_preview":
        return storyboard(json.loads(output))
    if operation == "media_details":
        return media_details(json.loads(output))
    result = streams(json.loads(output))
    if operation == "resolve_live" and not result["is_live"]:
        raise Failure("unavailable")
    if operation == "resolve_music" and not result["is_live"]:
        result["kind"] = "song"
        if "item" in result:
            result["item"]["kind"] = "song"
    return result


def dispatch(request):
    if not isinstance(request, dict) or type(request.get("version")) is not int or request.get("version") != 1:
        raise Failure("invalid_request")
    if not isinstance(request.get("id"), str) or not 1 <= len(request["id"]) <= 128:
        raise Failure("invalid_request")
    operation = request.get("operation")
    params = request.get("params")
    if operation not in OPERATIONS or not isinstance(params, dict):
        raise Failure("invalid_request")
    value = params.get("value", "")
    limit = params.get("limit", 20)
    if not isinstance(value, str) or len(value) > 1024 or type(limit) is not int or not 1 <= limit <= 50:
        raise Failure("invalid_request")
    stamp = params.get("dependency_stamp")
    verified = isinstance(stamp, str) and len(stamp) == 64 and stamp == dependency_stamp()
    installed = {} if verified and operation != "capabilities" else versions()
    if operation == "capabilities":
        result = {"operations": sorted(OPERATIONS), "versions": installed, "account_free": True}
        if nightly.managed():
            active = nightly.available(nightly.pins())
            result["extractor_pending"] = active is None
            if active:
                installed["yt-dlp"] = active["version"]
        else:
            result["operations"] = sorted(OPERATIONS - {"provision_extractor", "refresh_extractor"})
        return result
    proxy = proxy_value(params)
    clear_proxy_environment(proxy)
    if operation in {"provision_extractor", "refresh_extractor"}:
        if not nightly.managed():
            raise Failure("invalid_request")
        if operation == "provision_extractor":
            nightly.provision(proxy, proxy_value(params, "feed_proxy"))
        else:
            nightly.refresh(proxy, nightly.proxy_for_asset(params, proxy))
        return {}
    if not value.strip():
        raise Failure("invalid_request")
    if operation.startswith("resolve_") or operation in ("video_preview", "media_details"):
        return resolve(operation, value, params.get("height", 1080), params.get("direct_audio", False), proxy=proxy,
                       extractor_proxy=nightly.proxy_for_asset(params), prefer_combined=params.get("prefer_combined", False))
    if operation.startswith("download_"):
        return download(operation, value, params, lambda event: print(json.dumps(
            dict(version=1, id=request["id"], event="progress", **event)), flush=True))
    if operation == "album" and params.get("continuation") is not None:
        state = continuation_state(operation, value, params)
        return buffered_page(state["slots"], None, operation, value, None, limit)
    from ytmusicapi import YTMusic
    import requests
    session = requests.Session()
    configure_session(session, proxy)
    session.hooks["response"].append(check_rate_limit)
    session.request = functools.partial(session.request, timeout=15)
    music = YTMusic(requests_session=session)
    if operation == "search_suggestions":
        if params.get("continuation") is not None or len(value) > 256 or len(value.strip()) < 2:
            raise Failure("invalid_request")
        suggestions = []
        seen = set()
        for text in music.get_search_suggestions(value)[:50]:
            if not isinstance(text, str):
                continue
            text = text.strip()
            key = text.casefold()
            if not text or len(text) > 256 or any(ord(char) < 32 or ord(char) == 127 for char in text) or key in seen:
                continue
            seen.add(key)
            suggestions.append(text)
            if len(suggestions) == min(limit, 8):
                break
        return {"suggestions": suggestions}
    if operation == "music_alternatives":
        if not re.fullmatch(r"[A-Za-z0-9_-]{11}", value):
            raise Failure("invalid_request")
        tracks = music.get_watch_playlist(videoId=value, limit=1, radio=False).get("tracks", [])
        seed = next((row for row in tracks[:10] if row.get("videoId") == value), None)
        if seed is None:
            return {"items": [], "continuation": None, "complete": True}
        # Validate sparse seed metadata before issuing the optional search.
        checked = matching_recordings(seed, [])
        if "metadata" not in checked:
            return checked
        query = seed["title"] + " " + " ".join(artist.get("name", "") for artist in seed.get("artists") or [])
        if len(query) > 1024:
            return checked
        return matching_recordings(seed, music.search(query, filter="videos", limit=10, ignore_spelling=True))
    if operation in {"music_search", "music_playlist"}:
        return fetch(music, operation, value, params, limit)
    if operation == "related":
        if not re.fullmatch(r"[A-Za-z0-9_-]{11}", value):
            raise Failure("invalid_request")
        raw = music.get_watch_playlist(videoId=value, limit=limit, radio=True)
        tracks = raw.get("tracks", [])
        result = page(tracks[:limit], kind="song")
        seed = next((row for row in tracks if row.get("videoId") == value), None)
        if seed:
            result["metadata"] = item(seed, "song")
        return result
    if operation == "artist":
        raw = music.get_artist(value)
        # Artist shelves can omit credits already supplied by their parent.
        artists = [{"id": value, "name": raw["name"]}] if raw.get("name") else None
        result = page((raw.get("songs") or {}).get("results", [])[:limit], artists=artists)
        result.update(id=value, kind="artist", title=raw.get("name", "Untitled"), artwork_uri=artwork(raw.get("thumbnails")))
        result["albums"] = page((raw.get("albums") or {}).get("results", [])[:limit], kind="album", artists=artists)["items"]
        result["singles"] = page((raw.get("singles") or {}).get("results", [])[:limit], kind="album", artists=artists)["items"]
        result["related_artists"] = page((raw.get("related") or {}).get("results", [])[:limit], kind="artist")["items"]
        for source, target, bound in [("description", "description", 4096), ("monthlyListeners", "monthly_listeners", 256)]:
            if isinstance(raw.get(source), str) and raw[source].strip():
                result[target] = raw[source].strip()[:bound]
        playlist = (raw.get("songs") or {}).get("browseId")
        if isinstance(playlist, str) and re.fullmatch(r"[A-Za-z0-9_-]{2,256}", playlist):
            result["songs_playlist"] = playlist.removeprefix("VL")
        return result
    if operation == "album":
        raw = music.get_album(value)
        tracks = raw.get("tracks", [])
        if len(tracks) > 500:
            raise Failure("provider")
        cover = artwork(raw.get("thumbnails"))
        entries = [item(track, artists=raw.get("artists")) for track in tracks]
        for entry in entries:
            if entry:
                entry["artwork_uri"] = entry["artwork_uri"] or cover
        result = buffered_page([{"item": entry, "safe": entry is not None} for entry in entries], None, operation, value, None, limit)
        result.update(id=value, kind="album", title=raw.get("title", "Untitled"), artwork_uri=artwork(raw.get("thumbnails")))
        metadata = item(dict(raw, browseId=value), "album")
        release_type = raw.get("type")
        if isinstance(release_type, str) and release_type.casefold() in {"single", "ep"}:
            result["release_type"] = release_type.casefold()
        durations = [track.get("duration_seconds") for track in raw.get("tracks", [])]
        if durations and all(type(duration) in (int, float) and duration >= 0 for duration in durations):
            metadata["duration_seconds"] = sum(durations)
        result["metadata"] = metadata
        result["total_items"] = len(raw.get("tracks", []))
        # Album track rows often omit the cover which their parent supplies.
        for track in result["items"]:
            track["artwork_uri"] = track.get("artwork_uri") or result["artwork_uri"]
        return result



def main():
    request = {}
    try:
        request_limit = MAX_REQUEST_BYTES + MAX_CURSOR_LENGTH
        data = sys.stdin.buffer.readline(request_limit + 1)
        if len(data) > request_limit or not data.endswith(b"\n") or sys.stdin.buffer.read(1):
            raise Failure("invalid_request")
        request = json.loads(data)
        if len(data) > MAX_REQUEST_BYTES:
            params = request.get("params") if isinstance(request, dict) else None
            cursor = params.get("continuation") if isinstance(params, dict) else None
            operation = request.get("operation") if isinstance(request, dict) else None
            if not isinstance(cursor, str) or len(cursor) > MAX_CURSOR_LENGTH or \
                    len(data) - len(cursor) > MAX_REQUEST_BYTES or \
                    not isinstance(operation, str) or operation not in LARGE_CURSOR_OPERATIONS:
                raise Failure("invalid_request")
        # Only advertise the executables that were present before verification.
        # A replacement during a long request requires checking again next time.
        try:
            stamp_before = dependency_stamp()
        except (Failure, OSError, importlib.metadata.PackageNotFoundError):
            stamp_before = None
        result = dispatch(request)
        if stamp_before is not None and stamp_before == dependency_stamp():
            result["dependency_stamp"] = stamp_before
        response = {"version": 1, "id": request["id"], "ok": True, "result": result}
    except Exception as error:
        code = error.code if isinstance(error, Failure) else "provider"
        if type(error).__name__ in {"Timeout", "ReadTimeout", "ConnectTimeout", "TimeoutExpired"}:
            code = "timeout"
        if type(error).__name__ in {"ConnectionError", "SSLError", "ProxyError"}:
            code = "network"
        if isinstance(error, (ImportError, FileNotFoundError)):
            code = "missing_dependency"
        if isinstance(error, (json.JSONDecodeError, UnicodeError)):
            code = "invalid_request"
        response = {"version": 1, "id": request.get("id", "") if isinstance(request, dict) else "",
                    "ok": False, "error": {"code": code, "message": "Helper request failed",
                                           "retryable": code in {"network", "timeout", "provider", "rate_limited"}}}
        if isinstance(error, RateLimit):
            response["error"]["retry_after_seconds"] = error.seconds
    output = json.dumps(response, separators=(",", ":"))
    if len(output.encode()) + 1 > MAX_BYTES:
        output = json.dumps({"version": 1, "id": response["id"], "ok": False,
                             "error": {"code": "provider", "message": "Response too large", "retryable": False}})
    print(output)


if __name__ == "__main__":
    main()
