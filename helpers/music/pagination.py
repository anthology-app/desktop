"""Stateless, bounded adapters for the pinned ytmusicapi parsers.

A continuation carries only a provider token and an offset within one page.
It never contains responses, user activity, authentication, or resolved URLs.
"""
import json
import base64
import zlib
from urllib.parse import quote
from errors import Failure
from normalize import item, artwork


MAX_CURSOR_PAYLOAD = 512 * 1024
# Base64 can hold a full payload even when zlib adds overhead.
MAX_CURSOR_LENGTH = 700_000
LARGE_CURSOR_OPERATIONS = {"music_playlist", "music_search"}


def cursor_limit(operation):
    return MAX_CURSOR_LENGTH if operation in LARGE_CURSOR_OPERATIONS else 16_000


def find(node, key):
    if isinstance(node, dict):
        if key in node:
            yield node[key]
        for value in node.values():
            yield from find(value, key)
    elif isinstance(node, list):
        for value in node:
            yield from find(value, key)


def playlist_rows(contents, parser):
    rows = []
    for content in contents:
        if "continuationItemRenderer" in content:
            continue
        parsed = parser([content])
        if parsed:
            rows.extend(parsed)
        else:
            renderer = content.get("musicResponsiveListItemRenderer", {})
            unavailable = renderer.get("musicItemRendererDisplayPolicy") == "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT"
            texts = list(find(renderer, "text"))
            if unavailable or any(text in {"Song deleted", "[Deleted video]", "[Private video]", "Video unavailable"} for text in texts):
                rows.append({"isAvailable": False, "title": "Unavailable item"})
            else:
                rows.append({})  # Unknown row must prevent snapshot application.
    return rows


def continuation_state(operation, value, params, category=None):
    source = {"complete": True, "total": None, "count": 0}
    state = {"token": None, "slots": [], "source": source}
    continuation = params.get("continuation")
    if continuation is not None:
        try:
            if not isinstance(continuation, str) or len(continuation) > cursor_limit(operation):
                raise ValueError()
            decompressor = zlib.decompressobj()
            payload = decompressor.decompress(base64.b64decode(continuation, validate=True), MAX_CURSOR_PAYLOAD + 1)
            if len(payload) > MAX_CURSOR_PAYLOAD or not decompressor.eof:
                raise ValueError()
            state = json.loads(payload)
            if not isinstance(state, dict):
                raise ValueError()
            source = state.setdefault("source", source)
            if state["operation"] != operation or state["value"] != value or state["filter"] != category or \
                    not isinstance(source, dict) or type(source["complete"]) is not bool or \
                    type(source["count"]) is not int or source["count"] < 0 or \
                    (source["total"] is not None and (type(source["total"]) is not int or source["total"] < 0)) or \
                    not isinstance(state["slots"], list) or len(state["slots"]) > 500 or \
                    not (state["token"] is None or isinstance(state["token"], str) and len(state["token"]) <= 12000):
                raise ValueError()
        except (ValueError, KeyError, TypeError, zlib.error):
            raise Failure("invalid_request") from None
    return state


def fetch(music, operation, value, params, limit):
    from ytmusicapi.parsers.playlists import parse_playlist_items
    from ytmusicapi.parsers.search import parse_search_results, get_search_params
    from ytmusicapi.continuations import get_continuation_token

    category = params.get("filter")
    if category not in {None, "songs", "videos", "artists", "albums", "playlists"}:
        raise Failure("invalid_request")
    state = continuation_state(operation, value, params, category)
    source = state["source"]
    if state["slots"]:
        return buffered_page(state["slots"], state["token"], operation, value, category, limit, source)
    title = None
    cover = None
    total = None
    playlist = None
    token = state["token"]
    if token:
        if operation == "music_search":
            body = {"query": value, "params": get_search_params(category, None, False)}
            raw = music._send_request("search", body, "&continuation=" + quote(token, safe=""))
            shelf = next(find(raw, "musicShelfContinuation"), None)
            if shelf is None:
                raise Failure("provider")
            rows = parse_search_results(shelf.get("contents", []), category[:-1] if category else None)
            next_token = next(find(shelf.get("continuations", []), "continuation"), None)
        else:
            raw = music._send_request("browse", {"continuation": token})
            actions = next(find(raw, "appendContinuationItemsAction"), None)
            if actions is None:
                raise Failure("provider")
            contents = actions.get("continuationItems", [])
            rows = playlist_rows(contents, parse_playlist_items)
            next_token = get_continuation_token(contents) if contents else None
    else:
        # limit=0 suppresses the library's eager continuation loop. Capture the
        # actual first response to recover the cursor without another request.
        responses = []
        send = music._send_request
        def capture(*args, **kwargs):
            response = send(*args, **kwargs)
            responses.append(response)
            return response
        music._send_request = capture
        try:
            if operation == "music_search":
                rows = music.search(value, filter=category, limit=0)
                shelves = list(find(responses, "musicShelfRenderer"))
                next_token = next(find(shelves, "continuation"), None) if category else None
            else:
                playlist = music.get_playlist(value, limit=0)
                rows = playlist.get("tracks", [])
                title, total = playlist.get("title"), playlist.get("trackCount")
                if total is not None and (type(total) is not int or total < 0):
                    raise Failure("provider")
                source["total"] = total
                cover = artwork(playlist.get("thumbnails"))
                shelves = list(find(responses, "musicPlaylistShelfRenderer"))
                next_token = next((get_continuation_token(s.get("contents", [])) for s in shelves if s.get("contents")), None)
                if shelves:
                    rows = playlist_rows(shelves[0].get("contents", []), parse_playlist_items)
        finally:
            music._send_request = send
    slots = [{"item": item(row), "safe": item(row) is not None or row.get("isShort") is True or row.get("videoType") == "MUSIC_VIDEO_TYPE_SHORTS"} for row in rows]
    # Carry the source count across both provider pages and locally buffered pages.
    if operation == "music_playlist":
        source["count"] += len(rows)
        if not next_token and source["total"] is not None and source["count"] < source["total"]:
            source["complete"] = False
    elif category is None:
        source["complete"] = False
    result = buffered_page(slots, next_token, operation, value, category, limit, source)
    if operation == "music_playlist" and type(total) is int and not value.startswith(("OLA", "VLOLA")):
        result["total_items"] = total
    if title:
        result["title"] = title
    if playlist:
        author = playlist.get("author")
        name = author.get("name") if isinstance(author, dict) else None
        if isinstance(name, str) and name.strip():
            result["metadata"] = item({"playlistId": value, "title": title or "Untitled"}, "playlist")
            result["metadata"]["byline"] = name.strip()[:1024]
        description = playlist.get("description")
        if isinstance(description, str) and description.strip():
            result["description"] = description.strip()[:4096]
    if cover:
        result["artwork_uri"] = cover
        for track in result["items"]:
            track["artwork_uri"] = track.get("artwork_uri") or cover
    return result


def buffered_page(slots, next_token, operation, value, category, limit, source=None):
    if len(slots) > 500 or any(not isinstance(slot, dict) or type(slot.get("safe")) is not bool or
                              not (slot.get("item") is None or isinstance(slot["item"], dict)) for slot in slots):
        raise Failure("provider")
    selected, tail = slots[:limit], slots[limit:]
    cursor = None
    if tail or next_token:
        data = {"operation": operation, "value": value, "filter": category, "token": next_token, "slots": tail}
        if source is not None:
            data["source"] = source
        payload = json.dumps(data, separators=(",", ":")).encode()
        if len(payload) > MAX_CURSOR_PAYLOAD:
            raise Failure("provider")
        cursor = base64.b64encode(zlib.compress(payload)).decode()
        if len(cursor) > cursor_limit(operation):
            raise Failure("provider")
    safe = all(slot["safe"] for slot in selected)
    return {"items": [slot["item"] for slot in selected if slot["item"] is not None], "continuation": cursor,
            "snapshot_safe": safe, "source_count": len(selected),
            "complete": cursor is None and safe and (source is None or source["complete"])}
