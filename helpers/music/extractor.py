"""Provision Anthology's reviewed yt-dlp zipapp on first use."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from urllib.parse import urljoin, urlsplit

from errors import Failure
import extractor_feed as feed
from network import configure_session, proxy_value

MANIFEST = Path(__file__).with_name("yt-dlp-nightly.json")
RELEASES = "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download"
MAX_BYTES = 8 * 1024 * 1024
CHUNK_BYTES = 64 * 1024
VERSION_ARGS = ["--ignore-config", "--no-plugin-dirs", "--version"]
FEED_INTERVAL = 6 * 60 * 60
CURRENT_FEED = "reviewed-nightly.json"
PREVIOUS_FEED = "previous-nightly.json"
UNAVAILABLE_PROXY = object()


def managed():
    return "--managed-extractor" in sys.argv[1:]


def pins():
    try:
        current = json.loads(MANIFEST.read_text())
        previous = current.get("previous")
        for pin in [current] if previous is None else [current, previous]:
            if (not re.fullmatch(r"[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]{6}", pin["version"])
                    or not re.fullmatch(r"[0-9a-f]{64}", pin["sha256"])):
                raise ValueError("Invalid extractor pin")
        if previous and previous["version"] >= current["version"]:
            raise ValueError("Invalid previous extractor version")
        return current
    except (AttributeError, KeyError, OSError, TypeError, ValueError):
        raise Failure("missing_dependency") from None


def directory():
    data_home = Path(os.environ.get("XDG_DATA_HOME", ""))
    if not data_home.is_absolute():
        data_home = Path.home() / ".local/share"
    return data_home / "anthology/tools"


def path_for(pin):
    return directory() / ("yt-dlp-" + pin["version"])


def verified(pin):
    path = path_for(pin)
    try:
        if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_BYTES:
            return False
        with path.open("rb") as binary:
            return hashlib.file_digest(binary, "sha256").hexdigest() == pin["sha256"]
    except FileNotFoundError:
        return False


def argv(path):
    return [sys.executable, "-I", str(path)]


def proxy_for_asset(params, fallback=None):
    if "extractor_proxy" not in params:
        return fallback
    if params["extractor_proxy"] is None:
        return UNAVAILABLE_PROXY
    return proxy_value(params, "extractor_proxy")


def provision(asset_proxy, feed_proxy):
    import requests

    if feed_proxy is not None:
        try:
            refresh(feed_proxy, asset_proxy, allow_first_install=True)
        except (AttributeError, KeyError, TypeError, ValueError, OSError,
                subprocess.SubprocessError, requests.RequestException, Failure):
            pass  # An unavailable or invalid feed leaves the packaged pin usable.
    command(asset_proxy)


def cached_feed(name):
    try:
        raw = feed.read_manifest(directory() / name)
        return feed.verify_manifest(raw), raw
    except (AttributeError, KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError):
        return None, None


def installed_pins(bundled, current, previous):
    candidates = (current, previous, bundled, bundled.get("previous"))
    seen = set()
    for pin in sorted(filter(None, candidates), key=lambda pin: pin["version"], reverse=True):
        if pin["version"] not in seen and verified(pin):
            seen.add(pin["version"])
            yield pin


def available(bundled):
    current, _ = cached_feed(CURRENT_FEED)
    previous, _ = cached_feed(PREVIOUS_FEED)
    return next(installed_pins(bundled, current, previous), None)


def require_https_redirect(response, **_kwargs):
    if response.is_redirect and urlsplit(urljoin(response.url, response.headers["Location"])).scheme != "https":
        raise Failure("network")
    return response


def install(pin, proxy):
    import requests

    if proxy is UNAVAILABLE_PROXY:
        raise Failure("network")
    target = path_for(pin)
    stage = target.with_suffix(target.suffix + ".part")
    stage.unlink(missing_ok=True)
    try:
        digest = hashlib.sha256()
        size = 0
        with requests.Session() as session, stage.open("xb") as output:
            configure_session(session, proxy)
            session.hooks["response"].append(require_https_redirect)
            with session.get(f"{RELEASES}/{pin['version']}/yt-dlp", stream=True, timeout=(8, 8)) as response:
                response.raise_for_status()
                for chunk in response.iter_content(CHUNK_BYTES):
                    size += len(chunk)
                    if size > MAX_BYTES:
                        raise Failure("provider")
                    digest.update(chunk)
                    output.write(chunk)
        if digest.hexdigest() != pin["sha256"]:
            raise Failure("provider")
        check = subprocess.run(argv(stage) + VERSION_ARGS, capture_output=True, text=True, timeout=5)
        if check.returncode or check.stdout.strip() != pin["version"]:
            raise Failure("missing_dependency")
        stage.chmod(0o700)
        stage.replace(target)
    except requests.Timeout:
        raise Failure("timeout") from None
    except requests.RequestException:
        raise Failure("network") from None
    finally:
        stage.unlink(missing_ok=True)


def command(proxy):
    if not managed():
        return ["yt-dlp"]
    current = pins()
    try:
        installed = available(current)
        if installed and installed["version"] >= current["version"]:
            return argv(path_for(installed))
        directory().mkdir(mode=0o700, parents=True, exist_ok=True)
        with (directory() / ".yt-dlp.lock").open("ab") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            if not verified(current):
                try:
                    install(current, proxy)
                except (Failure, OSError, subprocess.TimeoutExpired):
                    if installed:
                        return argv(path_for(installed))
                    raise
        return argv(path_for(current))
    except PermissionError:
        raise Failure("permission") from None
    except OSError:
        raise Failure("storage") from None


def spawn(proxy, arguments, **options):
    if not managed():
        return subprocess.Popen(["yt-dlp", *arguments], **options)
    while True:
        executable = command(proxy)
        path = Path(executable[-1])
        try:
            binary = path.open("rb")
        except FileNotFoundError:
            continue  # An update may have pruned this version since selection.
        with binary:
            fcntl.flock(binary, fcntl.LOCK_SH)
            try:
                if not os.path.samestat(os.fstat(binary.fileno()), path.stat()):
                    continue
            except FileNotFoundError:
                continue
            # yt-dlp holds the lock for its lifetime, including if the helper is cancelled.
            return subprocess.Popen(executable + arguments, pass_fds=(binary.fileno(),), **options)


def prune_old_binaries(bundled, current, previous):
    root = directory()
    try:
        # The caller holds the feed lock. Also exclude concurrent bootstrap installs.
        with (root / ".yt-dlp.lock").open("ab") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            versions = installed_pins(bundled, current, previous)
            active = next(versions, None)
            if active is None:
                return
            fallback = next(versions, None)
            for path in root.glob("yt-dlp-*"):
                version = path.name.removeprefix("yt-dlp-")
                if (not re.fullmatch(feed.VERSION, version) or version >= active["version"]
                        or (fallback and version == fallback["version"])):
                    continue
                try:
                    if path.is_symlink() or not path.is_file():
                        continue
                    with path.open("rb") as binary:
                        fcntl.flock(binary, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        path.unlink()
                except OSError:
                    continue  # A running extractor or failed removal can be retried later.
    except OSError:
        pass  # Cache cleanup never prevents a download or a feed check.


def fetch_feed(proxy):
    import requests

    with requests.Session() as session:
        configure_session(session, proxy)
        session.hooks["response"].append(require_https_redirect)
        with session.get(feed.URL, stream=True, timeout=(5, 5)) as response:
            response.raise_for_status()
            raw = bytearray()
            for chunk in response.iter_content(feed.MAX_BYTES):
                raw.extend(chunk)
                if len(raw) > feed.MAX_BYTES:
                    raise Failure("provider")
            return bytes(raw)


def save_feed(name, raw):
    target = directory() / name
    stage = target.with_suffix(".part")
    stage.unlink(missing_ok=True)
    try:
        with stage.open("xb") as output:
            output.write(raw)
        stage.replace(target)
    finally:
        stage.unlink(missing_ok=True)


def refresh(feed_proxy, asset_proxy, allow_first_install=False):
    if not managed():
        raise Failure("invalid_request")
    root = directory()
    # First launch and browsing never fetch the feed. Wait until a user action
    # provisions the packaged extractor before checking for an update.
    bundled = pins()
    if allow_first_install:
        root.mkdir(mode=0o700, parents=True, exist_ok=True)
    if not root.is_dir():
        return
    with (root / ".yt-dlp-feed.lock").open("ab") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        current, current_raw = cached_feed(CURRENT_FEED)
        previous, _ = cached_feed(PREVIOUS_FEED)
        prune_old_binaries(bundled, current, previous)
        checked = root / ".yt-dlp-feed-checked"
        try:
            elapsed = time.time() - checked.stat().st_mtime
        except FileNotFoundError:
            elapsed = FEED_INTERVAL
        if 0 <= elapsed < FEED_INTERVAL:
            return
        checked.touch()
        raw = fetch_feed(feed_proxy)
        candidate = feed.verify_manifest(raw)
        floor = max(pin["version"] for pin in (bundled, current, previous) if pin)
        if candidate["version"] <= bundled["version"] or candidate["version"] < floor:
            return
        if candidate == current and verified(candidate):
            return
        # No playback waits on the feed lock. Switch only once the zipapp has
        # passed checksum and version checks, leaving the prior file usable.
        install(candidate, asset_proxy)
        if current and current != candidate and verified(current):
            save_feed(PREVIOUS_FEED, current_raw)
            previous = current
        save_feed(CURRENT_FEED, raw)
        prune_old_binaries(bundled, candidate, previous)
