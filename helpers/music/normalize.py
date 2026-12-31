"""Small provider-independent records; never persist provider response objects."""

from urllib.parse import urlsplit
import re
import unicodedata


def artwork(rows):
    candidates = []
    for row in rows or []:
        if not isinstance(row, dict) or not isinstance(row.get("url"), str):
            continue
        url = row["url"]
        if url.startswith("//"):
            url = "https:" + url
        try:
            uri = urlsplit(url)
            if (uri.scheme != "https" or uri.username or uri.password or (uri.port is not None and uri.port != 443) or
                    not any(uri.hostname == host or (uri.hostname or "").endswith("." + host)
                            for host in ("ytimg.com", "ggpht.com", "googleusercontent.com"))):
                continue
        except ValueError:
            continue
        width = row.get("width", 0)
        candidates.append((width if isinstance(width, (int, float)) else 0, url))
    candidates.sort()
    return next((url for width, url in candidates if width >= 480), candidates[-1][1] if candidates else None)


def item(raw, kind=None, *, artists=None):
    kind = kind or {"song": "song", "video": "video", "artist": "artist",
                    "album": "album", "playlist": "playlist"}.get(raw.get("resultType"), "song")
    identity = raw.get("videoId") or raw.get("browseId") or raw.get("playlistId")
    unavailable = raw.get("isAvailable") is False or raw.get("title") in {"[Deleted video]", "[Private video]"}
    if not identity and unavailable:
        identity = "unavailable"
    if not identity:
        return None
    if kind == "playlist" and identity.startswith("VL"):
        identity = identity[2:]
    if raw.get("videoType") == "MUSIC_VIDEO_TYPE_SHORTS" or raw.get("isShort") is True:
        return None
    result = {"id": identity, "unavailable": unavailable, "upstream_id": raw.get("setVideoId"), "kind": kind, "title": raw.get("title") or raw.get("artist") or "Untitled",
            "duration_seconds": raw.get("duration_seconds"),
            "view_count_text": str(raw["views"]) if raw.get("views") is not None else None,
            "published_text": str(raw["year"]) if raw.get("year") else None,
            # Watch/radio rows use singular `thumbnail`; search uses `thumbnails`.
            "artwork_uri": artwork(raw.get("thumbnails")) or artwork(raw.get("thumbnail")),
            "creators": [{"id": a.get("id"), "name": a.get("name", ""), "artwork_uri": artwork(a.get("thumbnails"))} for a in (raw.get("artists") or artists or [])],
            "is_live": False, "shorts_status": "unknown"}
    album = raw.get("album")
    if isinstance(album, dict) and isinstance(album.get("id"), str) and isinstance(album.get("name"), str):
        result["album_id"] = album["id"][:256]
        result["album_title"] = album["name"][:4096]
    return result


def matching_recordings(seed, rows):
    """Conservative alternatives: official recordings with the same credits/version."""
    def title(row):
        value = unicodedata.normalize("NFKC", row.get("title") or "").casefold()
        value = re.sub(r"\s*[\[(](?:official\s+)?(?:audio|music\s+video|video|lyric\s+video|visuali[sz]er)[\])]\s*$", "", value)
        return " ".join(re.findall(r"\w+", value))

    def duration(row):
        value = row.get("duration_seconds")
        if type(value) in (int, float) and 0 < value <= 86400:
            return value
        value = row.get("length") or row.get("duration")
        if isinstance(value, str) and re.fullmatch(r"\d{1,2}:\d{2}(?::\d{2})?", value):
            seconds = 0
            for part in value.split(":"):
                seconds = seconds * 60 + int(part)
            return seconds if seconds > 0 else None
        return None

    def artists(row):
        credits = row.get("artists") or []
        if not isinstance(credits, list) or not 1 <= len(credits) <= 8 or any(
                not isinstance(artist, dict) or not isinstance(artist.get("id"), str)
                or not re.fullmatch(r"UC[A-Za-z0-9_-]{1,254}", artist["id"]) for artist in credits):
            return set()
        return {artist["id"] for artist in credits}

    identity = seed.get("videoId")
    names, seconds, credits = title(seed), duration(seed), artists(seed)
    if not isinstance(identity, str) or not re.fullmatch(r"[A-Za-z0-9_-]{11}", identity) or not names or seconds is None or not credits:
        return {"items": [], "continuation": None, "complete": True}
    source = item(dict(seed, duration_seconds=seconds), "song")
    result = {"metadata": source, "items": [], "continuation": None, "complete": True}
    seen = {identity}
    for row in rows[:10]:
        candidate = row.get("videoId")
        length = duration(row)
        if not isinstance(candidate, str) or not re.fullmatch(r"[A-Za-z0-9_-]{11}", candidate) or candidate in seen:
            continue
        seen.add(candidate)
        if (row.get("videoType") not in {"MUSIC_VIDEO_TYPE_OMV", "MUSIC_VIDEO_TYPE_ATV"}
                or row.get("isAvailable") is False or row.get("isLive") is True
                or title(row) != names or artists(row) != credits or length is None
                or abs(length - seconds) > min(3, seconds * 0.02)):
            continue
        if type(seed.get("isExplicit")) is bool and type(row.get("isExplicit")) is bool and seed["isExplicit"] != row["isExplicit"]:
            continue
        result["items"].append(item(dict(row, duration_seconds=length), "song"))
        if len(result["items"]) == 2:
            break
    return result


def page(rows, *, kind=None, complete=False, artists=None):
    items = [entry for raw in rows if (entry := item(raw, kind, artists=artists))]
    return {"items": items, "continuation": None, "complete": complete and len(items) == len(rows)}


def streams(raw):
    formats = raw.get("requested_formats") or [raw]
    entries = []
    for fmt in formats:
        url = fmt.get("url")
        if not isinstance(url, str) or not url.startswith("https://"):
            continue
        entries.append({"url": url, "format_id": fmt.get("format_id"),
                        "audio_codec": fmt.get("acodec") or "unknown", "video_codec": fmt.get("vcodec") or "unknown",
                        "headers": fmt.get("http_headers") or raw.get("http_headers") or {}})
    if len(entries) != len(formats) or not entries or all(entry["audio_codec"] == "none" for entry in entries):
        raise ValueError("Incomplete playback streams")
    result = media_details(raw, playback=True)
    result["streams"] = entries
    result["subtitles"] = subtitle_tracks(raw)
    return result


def subtitle_tracks(raw):
    subtitles = []
    languages = set()
    extensions = ("vtt", "srt", "ass", "ttml")
    for automatic, tracks in [(False, raw.get("subtitles") or {}), (True, raw.get("automatic_captions") or {})]:
        for language, formats in tracks.items():
            if len(subtitles) >= 64:
                break
            if not re.fullmatch(r"[A-Za-z0-9_-]{1,32}", language) or language in languages:
                continue
            if language.lower().replace("_", "-").split("-", 1)[0] not in ("en", "fr"):
                continue
            # The player needs one supported track per language. YouTube can
            # supply megabytes of duplicate encodings and translated captions.
            track = next((track for extension in extensions for track in formats
                          if track.get("ext") == extension and str(track.get("url", "")).startswith("https://")), None)
            if track is not None:
                subtitles.append({"language": language, "url": track["url"],
                                  "format": track["ext"], "automatic": automatic})
                languages.add(language)
    return subtitles


def media_details(raw, playback=False):
    result = {"id": raw["id"], "kind": "live" if raw.get("is_live") else "video",
              "is_live": bool(raw.get("is_live")), "duration_seconds": raw.get("duration")}
    if isinstance(raw.get("title"), str) and raw["title"] and re.fullmatch(r"[A-Za-z0-9_-]{11}", raw["id"]):
        name = raw.get("channel") or raw.get("uploader") or raw.get("artist")
        creator_id = raw.get("channel_id")
        if not isinstance(creator_id, str) or not re.fullmatch(r"UC[A-Za-z0-9_-]{1,254}", creator_id):
            creator_id = None
        candidates = list(raw.get("thumbnails") or [])
        if raw.get("thumbnail"):
            candidates.append({"url": raw["thumbnail"]})
        result["item"] = {"id": raw["id"], "kind": result["kind"], "title": raw["title"][:4096],
                          "creators": [{"id": creator_id, "name": str(name)[:4096]}] if name else [],
                          "duration_seconds": raw.get("duration"), "is_live": result["is_live"],
                          "shorts_status": "unknown", "artwork_uri": artwork(candidates),
                          "view_count_text": f'{raw["view_count"]:,} views' if type(raw.get("view_count")) is int and raw["view_count"] >= 0 else None,
                          "like_count_text": str(raw["like_count"]) if type(raw.get("like_count")) is int and raw["like_count"] >= 0 else None,
                          "published_text": None,
                          "description": raw["description"][:32768] if isinstance(raw.get("description"), str) else None}
        date = raw.get("release_date") or raw.get("upload_date")
        if isinstance(date, str) and re.fullmatch(r"\d{8}", date):
            result["item"]["published_text"] = f"{date[:4]}-{date[4:6]}-{date[6:]}"
    if not playback and "item" not in result:
        raise ValueError("Missing public media metadata")
    chapter_rows = raw.get("chapters")
    result["chapters"] = [
        {"title": row["title"][:512], "start_seconds": row["start_time"], "end_seconds": row["end_time"]}
        for row in (chapter_rows[:200] if isinstance(chapter_rows, list) else [])
        if isinstance(row, dict) and isinstance(row.get("title"), str)
        and type(row.get("start_time")) in (int, float)
        and type(row.get("end_time")) in (int, float)
        and 0 <= row["start_time"] < row["end_time"] <= 604800
    ]
    return result


def storyboard(raw):
    """One bounded public sprite sheet; expiring URLs remain transient."""
    identity = raw.get("id")
    fmt = (raw.get("requested_formats") or [raw])[0]
    columns, rows = fmt.get("columns"), fmt.get("rows")
    fragments = fmt.get("fragments") or []
    if (not isinstance(identity, str) or not re.fullmatch(r"[A-Za-z0-9_-]{11}", identity)
            or fmt.get("protocol") != "mhtml" or raw.get("is_live")
            or type(columns) is not int or type(rows) is not int
            or not 1 <= columns <= 20 or not 1 <= rows <= 20
            or not isinstance(fragments, list) or not fragments):
        raise ValueError("Storyboard unavailable")
    # Pick a full sheet near the first third, avoiding sparse final sheets.
    index = min(len(fragments) // 3, max(0, len(fragments) - 2))
    fragment = fragments[index]
    uri = artwork([{"url": fragment.get("url")}]) if isinstance(fragment, dict) else None
    if uri is None:
        raise ValueError("Invalid storyboard image")
    return {"id": identity, "uri": uri, "columns": columns, "rows": rows, "frames": columns * rows}
