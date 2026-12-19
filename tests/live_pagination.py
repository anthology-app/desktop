"""Opt-in public pagination smoke check; never print or retain provider responses."""
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def call(mode, operation, value, page_limit=5, **options):
    argv = (["deno", "run", "--cached-only", "--frozen", "--allow-net", "--allow-env", "--allow-read", "--no-prompt",
             "helpers/video/main.js"] if mode == "video" else [sys.executable, "helpers/music/main.py"])
    request = {"version": 1, "id": "live-pagination", "operation": operation, "params": {"value": value, "limit": page_limit, **options}}
    process = subprocess.run(argv, cwd=ROOT, input=json.dumps(request) + "\n", text=True, capture_output=True, timeout=60)
    response = json.loads(process.stdout)
    if not response.get("ok"):
        raise RuntimeError(operation + ": " + response.get("error", {}).get("code", "process"))
    return response["result"]


def two_pages(mode, operation, value, **options):
    first = call(mode, operation, value, **options)
    assert first["items"], operation + ": empty first page"
    cursor = first["continuation"]
    assert cursor, operation + ": no next page"
    second = call(mode, operation, value, continuation=cursor, **options)
    assert second["items"], operation + ": empty second page"
    assert [x["id"] for x in first["items"]] != [x["id"] for x in second["items"]], operation + ": repeated page"
    print(operation + ": two bounded pages passed", flush=True)
    return first


def main():
    if sys.argv[1:] != ["--live"]:
        raise SystemExit("Pass --live to contact public services")
    two_pages("video", "video_search", "classical music", filter="video")
    channels = call("video", "video_search", "NASA", filter="channel")
    channel = next(x for x in channels["items"] if x["kind"] == "channel")
    two_pages("video", "channel", channel["id"])
    playlists = call("video", "video_search", "classical music", filter="playlist")
    playlist = next(x for x in playlists["items"] if x["kind"] == "playlist")
    two_pages("video", "video_playlist", playlist["id"])
    traverse("video", "video_playlist", playlist["id"], 6)
    snapshot = call("video", "video_playlist", "PLBCF2DAC6FFB574DE", page_limit=50)
    print("Public video snapshot: complete=" + str(snapshot["complete"]) + ", items=" + str(len(snapshot["items"])), flush=True)
    two_pages("music", "music_search", "Beethoven", filter="songs")
    playlists = call("music", "music_search", "classical music", filter="playlists")
    playlist = next(x for x in playlists["items"] if x["kind"] == "playlist")
    two_pages("music", "music_playlist", playlist["id"])
    snapshot = call("music", "music_playlist", playlist["id"], page_limit=50)
    print("Public music snapshot: complete=" + str(snapshot["complete"]) + ", items=" + str(len(snapshot["items"])), flush=True)
    large = None
    for candidate in playlists["items"]:
        if candidate["kind"] != "playlist":
            continue
        probe = call("music", "music_playlist", candidate["id"], page_limit=50)
        if probe["continuation"]:
            large = candidate
            break
    assert large is not None, "No public paginated music playlist in sample"
    traverse("music", "music_playlist", large["id"], 6)
    traverse("video", "video_search", "classical music", 3, filter="video")
    traverse("music", "music_search", "Beethoven", 3, filter="songs")


def traverse(mode, operation, value, pages, **options):
    cursor = None
    seen = set()
    for _ in range(pages):
        page = call(mode, operation, value, page_limit=50, **options, **({"continuation": cursor} if cursor else {}))
        cursor = page["continuation"]
        if cursor is None:
            break
        assert cursor not in seen, "repeated continuation"
        seen.add(cursor)
    assert len(seen) >= 1
    print(operation + ": provider traversal passed (pages=" + str(len(seen)) + ")", flush=True)



if __name__ == "__main__":
    main()
