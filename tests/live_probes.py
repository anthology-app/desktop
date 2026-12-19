"""Explicit live evidence runner. Reports status only; never saves provider payloads."""
import argparse
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def discover(kind):
    request = {"version": 1, "id": "public-discovery", "operation": "music_search",
               "params": {"value": "Beethoven", "limit": 20, "filter": kind}}
    process = subprocess.run([sys.executable, "helpers/music/main.py"], cwd=ROOT,
                             input=json.dumps(request) + "\n", capture_output=True, text=True, timeout=45)
    response = json.loads(process.stdout)
    if response.get("ok"):
        return next((item["id"] for item in response["result"]["items"] if item["kind"] == kind.rstrip("s")), None)
    return None


def discover_live():
    request = {"version": 1, "id": "public-live-discovery", "operation": "video_search",
               "params": {"value": "lofi hip hop radio", "limit": 20, "live_only": True}}
    process = subprocess.run(["deno", "run", "--cached-only", "--frozen", "--allow-net", "--allow-env",
                              "--allow-read", "--no-prompt", "helpers/video/main.js"], cwd=ROOT,
                             input=json.dumps(request) + "\n", capture_output=True, text=True, timeout=45)
    response = json.loads(process.stdout)
    if response.get("ok"):
        return next((item["id"] for item in response["result"]["items"] if item["is_live"]), None)
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--live", action="store_true", help="Allow requests to public YouTube services")
    parser.add_argument("probe", type=Path)
    args = parser.parse_args()
    if not args.live:
        parser.error("network access requires --live")
    probe = str(args.probe.resolve())
    cases = [("video", "capabilities", ""), ("music", "capabilities", ""),
             ("video", "video_search", "Beethoven"), ("music", "music_search", "Beethoven"),
             ("video", "related", "dQw4w9WgXcQ"),
             ("video", "video_playlist", "PLBCF2DAC6FFB574DE"),
             ("resolve", "resolve_video", "dQw4w9WgXcQ"),
             ("resolve", "resolve_music", "dQw4w9WgXcQ")]
    failures = 0
    try:
        live_id = discover_live()
    except (ValueError, subprocess.TimeoutExpired):
        live_id = None
    if live_id:
        cases.append(("resolve", "resolve_live", live_id))
    else:
        print("resolve resolve_live: public live discovery unavailable; awaiting validation", flush=True)
        failures += 1
    for kind, operation in [("artists", "artist"), ("albums", "album"), ("playlists", "music_playlist")]:
        try:
            identity = discover(kind)
        except (ValueError, subprocess.TimeoutExpired):
            identity = None
        if identity:
            cases.append(("music", operation, identity))
        else:
            print(f"music {operation}: discovery unavailable; awaiting validation", flush=True)
            failures += 1
    for provider, operation, value in cases:
        try:
            result = subprocess.run([probe, provider, operation, value], cwd=ROOT, timeout=50)
            failures += result.returncode != 0
        except subprocess.TimeoutExpired:
            print(f"{provider} {operation}: runner deadline exceeded", flush=True)
            failures += 1
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
