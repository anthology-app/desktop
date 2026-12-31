import json
import io
import os
from pathlib import Path
import sys
import subprocess
import types
import tempfile
import unittest
from unittest.mock import patch, MagicMock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "helpers/music"))
import main as helper
from normalize import storyboard, page, streams, media_details, item, artwork, matching_recordings

FIXTURE = json.loads((Path(__file__).parent / "fixtures/music.json").read_text())


class MusicFallbackTests(unittest.TestCase):
    def setUp(self):
        self.seed = {"videoId": "aaaaaaaaaaa", "title": "Fixture Song", "length": "2:29",
                     "artists": [{"id": "UCfirst", "name": "First"}, {"id": "UCsecond", "name": "Second"}]}
        self.candidate = dict(self.seed, videoId="bbbbbbbbbbb", duration_seconds=149,
                              videoType="MUSIC_VIDEO_TYPE_OMV")

    def test_official_matching_recording_keeps_original_metadata(self):
        candidate = dict(self.candidate, title="Fixture Song (Official Audio)",
                         artists=list(reversed(self.seed["artists"])))
        result = matching_recordings(self.seed, [self.seed, candidate, candidate])
        self.assertEqual([entry["id"] for entry in result["items"]], ["bbbbbbbbbbb"])
        self.assertEqual(result["metadata"]["id"], "aaaaaaaaaaa")
        self.assertEqual(result["metadata"]["title"], "Fixture Song")
        self.assertEqual(result["metadata"]["duration_seconds"], 149)
        self.assertTrue(result["complete"])
        self.assertIsNone(result["continuation"])

    def test_different_versions_and_uncertain_matches_are_rejected(self):
        for changes in ({"title": "Fixture Song (Clean)"}, {"title": "Fixture Song (Remix)"},
                        {"title": "Fixture Song (Live)"}, {"title": "Fixture Song (Instrumental)"},
                        {"videoType": "MUSIC_VIDEO_TYPE_UGC"}, {"videoType": None},
                        {"duration_seconds": 153}, {"duration_seconds": None, "length": None},
                        {"artists": [{"id": "UCother", "name": "First"}]},
                        {"artists": self.seed["artists"][:1]}, {"artists": []},
                        {"isAvailable": False}, {"isLive": True}, {"videoId": "https://private.invalid"}):
            with self.subTest(changes=changes):
                self.assertEqual(matching_recordings(self.seed, [dict(self.candidate, **changes)])["items"], [])
        explicit = dict(self.seed, isExplicit=True)
        self.assertEqual(matching_recordings(explicit, [dict(self.candidate, isExplicit=False)])["items"], [])

    def test_missing_original_credits_or_duration_disables_search(self):
        for changes in ({"artists": []}, {"artists": [{"id": None, "name": "First"}]},
                        {"length": None}, {"title": ""}, {"videoId": "invalid"}):
            with self.subTest(changes=changes):
                result = matching_recordings(dict(self.seed, **changes), [self.candidate])
                self.assertEqual(result["items"], [])
                self.assertNotIn("metadata", result)

    def test_candidates_and_search_window_are_bounded(self):
        candidates = [dict(self.candidate, videoId=f"{index:011d}") for index in range(20)]
        self.assertEqual(len(matching_recordings(self.seed, candidates)["items"]), 2)
        rejected = [dict(self.candidate, videoId=f"{index:011d}", videoType="MUSIC_VIDEO_TYPE_UGC") for index in range(10)]
        self.assertEqual(matching_recordings(self.seed, rejected + [self.candidate])["items"], [])

    def test_lookup_uses_original_credits_and_never_plays_a_search_result_directly(self):
        music = MagicMock()
        music.get_watch_playlist.return_value = {"tracks": [self.seed]}
        music.search.return_value = [self.candidate]
        request = {"version": 1, "id": "fixture", "operation": "music_alternatives",
                   "params": {"value": self.seed["videoId"]}}
        with patch("ytmusicapi.YTMusic", return_value=music), patch.object(helper, "versions", return_value={}):
            result = helper.dispatch(request)
        music.get_watch_playlist.assert_called_once_with(videoId="aaaaaaaaaaa", limit=1, radio=False)
        music.search.assert_called_once_with("Fixture Song First Second", filter="videos", limit=10, ignore_spelling=True)
        self.assertEqual(result["items"][0]["id"], "bbbbbbbbbbb")
        self.assertNotIn("streams", result)
        music.reset_mock()
        music.get_watch_playlist.return_value = {"tracks": [dict(self.seed, videoId="ccccccccccc")]}
        with patch("ytmusicapi.YTMusic", return_value=music), patch.object(helper, "versions", return_value={}):
            self.assertEqual(helper.dispatch(request)["items"], [])
        music.search.assert_not_called()


class MusicTests(unittest.TestCase):
    def test_public_media_details_do_not_require_playable_formats(self):
        url = "https://www.youtube.com/api/timedtext?v=aaaaaaaaaaa"
        raw = {"id": "aaaaaaaaaaa", "title": "Fixture talk", "description": "About the fixture.",
               "chapters": [{"title": "Introduction", "start_time": 0, "end_time": 15},
                            {"title": "Invalid", "start_time": 30, "end_time": 20}],
               "subtitles": {"de": [{"ext": "vtt", "url": url}]},
               "automatic_captions": {"de": [{"ext": "vtt", "url": url}], "en": [{"ext": "srt", "url": url}]}}
        payload = json.dumps(raw)
        real_popen = subprocess.Popen

        def success(argv, **kwargs):
            return real_popen([sys.executable, "-c", "import sys; sys.stdout.write(" + repr(payload) + ")"], **kwargs)

        with patch.object(helper.subprocess, "Popen", side_effect=success) as process:
            result = helper.resolve("media_details", "aaaaaaaaaaa")
        argv = process.call_args.args[0]
        self.assertIn("--ignore-no-formats-error", argv)
        self.assertNotIn("--check-formats", argv)
        self.assertNotIn("--format", argv)
        self.assertEqual(result, media_details(raw))
        self.assertEqual(result["item"]["description"], "About the fixture.")
        self.assertEqual(result["chapters"], [{"title": "Introduction", "start_seconds": 0, "end_seconds": 15}])
        self.assertNotIn("subtitles", result)
        self.assertNotIn("streams", result)
        playback = streams(dict(raw, url="https://fixture.invalid/video"))
        self.assertEqual(playback["chapters"], result["chapters"])
        self.assertEqual([row["language"] for row in playback["subtitles"]], ["en"])

    def test_search_suggestions_are_detached_bounded_and_deduplicated(self):
        music = MagicMock()
        music.get_search_suggestions.return_value = [" Fixture ", "fixture", None, "", "bad\nquery", "x" * 257] + [f"next {i}" for i in range(20)]
        request = {"version": 1, "id": "fixture", "operation": "search_suggestions", "params": {"value": "fi"}}
        with patch("ytmusicapi.YTMusic", return_value=music), patch.object(helper, "versions", return_value={}):
            result = helper.dispatch(request)
        music.get_search_suggestions.assert_called_once_with("fi")
        self.assertEqual(result["suggestions"][0], "Fixture")
        self.assertEqual(len(result["suggestions"]), 8)
        self.assertEqual(set(result), {"suggestions"})
        for value in ("f", "x" * 257):
            request["params"]["value"] = value
            with patch("ytmusicapi.YTMusic", return_value=music), patch.object(helper, "versions", return_value={}):
                with self.assertRaises(helper.Failure):
                    helper.dispatch(request)

    def test_storyboard_normalization_and_bounds(self):
        raw = {"id": "aaaaaaaaaaa", "protocol": "mhtml", "columns": 5, "rows": 5,
               "fragments": [{"url": f"https://i.ytimg.com/sb/aaaaaaaaaaa/{i}.jpg"} for i in range(9)]}
        result = storyboard(raw)
        self.assertEqual(result["uri"], "https://i.ytimg.com/sb/aaaaaaaaaaa/3.jpg")
        self.assertEqual((result["columns"], result["rows"], result["frames"]), (5, 5, 25))
        for patch in ({"columns": 21}, {"rows": 0}, {"protocol": "https"}, {"is_live": True},
                      {"fragments": []}, {"fragments": [{"url": "https://example.invalid/private"}]}):
            with self.assertRaises(ValueError):
                storyboard(dict(raw, **patch))

    def test_watch_radio_artwork_uses_singular_thumbnail(self):
        cover = "https://lh3.googleusercontent.com/radio-cover"
        raw = dict(FIXTURE["search"][0], thumbnail=[{"url": cover, "width": 480}])
        self.assertEqual(item(raw)["artwork_uri"], cover)
        raw["thumbnails"] = []
        self.assertEqual(item(raw)["artwork_uri"], cover)
        raw["thumbnails"] = [{"url": "https://example.invalid/untrusted"}]
        self.assertEqual(item(raw)["artwork_uri"], cover)
        raw["thumbnail"] = [{"url": "file:///private"}]
        self.assertIsNone(item(raw)["artwork_uri"])

    def test_artwork_selects_public_display_size(self):
        thumbnails = [{"url": "https://lh3.googleusercontent.com/small", "width": 120},
                      {"url": "//lh3.googleusercontent.com/cover", "width": 480},
                      {"url": "https://lh3.googleusercontent.com/large", "width": 1280}]
        cover = "https://lh3.googleusercontent.com/cover"
        self.assertEqual(artwork(thumbnails), cover)
        self.assertEqual(item(dict(FIXTURE["search"][0], thumbnails=thumbnails))["artwork_uri"], cover)
        for url in ("file:///private", "http://i.ytimg.com/image", "https://example.invalid/image",
                    "https://user@i.ytimg.com/image", "https://i.ytimg.com:444/image",
                    "https://i.ytimg.com.evil.invalid/image"):
            self.assertIsNone(artwork([{"url": url}]))

    def test_resolved_video_display_statistics(self):
        raw = {"id": "aaaaaaaaaaa", "title": "Fixture", "url": "https://example.invalid/stream",
               "view_count": 1234567, "like_count": 15000000, "upload_date": "20261031", "release_date": "20261030"}
        metadata = streams(raw)["item"]
        self.assertEqual(metadata["view_count_text"], "1,234,567 views")
        self.assertEqual(metadata["published_text"], "2026-10-30")
        self.assertEqual(metadata["like_count_text"], "15000000")
        for invalid in (None, True, -1, "hidden"):
            self.assertIsNone(streams(dict(raw, like_count=invalid))["item"]["like_count_text"])
        raw.pop("view_count")
        raw["release_date"] = "invalid"
        self.assertIsNone(streams(raw)["item"]["view_count_text"])
        self.assertIsNone(streams(raw)["item"]["published_text"])

    def test_caption_languages_prefer_manual_supported_tracks(self):
        def track(extension, suffix):
            return {"ext": extension, "url": "https://example.invalid/" + suffix}
        raw = dict(FIXTURE["resolution"], subtitles={
            "en": [track("json3", "unsupported"), track("srt", "manual-srt"), track("vtt", "manual-vtt")],
            "fr": [track("vtt", "manual-fr")],
            "fr-CA": [{"ext": "vtt", "url": "http://example.invalid/insecure"}]},
            automatic_captions={"en": [track("vtt", "automatic-en")],
                                "fr-CA": [track("ttml", "automatic-fr-CA")],
                                "en-GB": [track("json3", "unsupported")],
                                "de": [track("vtt", "automatic-de")]})
        self.assertEqual(streams(raw)["subtitles"], [
            {"language": "en", "url": "https://example.invalid/manual-vtt", "format": "vtt", "automatic": False},
            {"language": "fr", "url": "https://example.invalid/manual-fr", "format": "vtt", "automatic": False},
            {"language": "fr-CA", "url": "https://example.invalid/automatic-fr-CA", "format": "ttml", "automatic": True}])

    def test_large_caption_metadata_fits_bounded_response(self):
        raw = dict(FIXTURE["resolution"], automatic_captions={
            language: [{"ext": extension, "url": "https://example.invalid/" + "x" * 8192}
                       for extension in ("json3", "srv1", "srv2", "srv3", "ttml", "vtt")]
            for language in ["en", "fr"] + [f"language-{i}" for i in range(118)]})
        payload = json.dumps(raw)
        self.assertGreater(len(payload), helper.MAX_BYTES)
        real_popen = subprocess.Popen
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "captions.json"
            fixture.write_text(payload)
            def response(argv, **kwargs):
                return real_popen([sys.executable, "-c",
                                   "import pathlib,sys; sys.stdout.write(pathlib.Path(sys.argv[1]).read_text())",
                                   str(fixture)], **kwargs)
            with patch.object(helper.subprocess, "Popen", side_effect=response):
                result = helper.resolve("resolve_video", "aaaaaaaaaaa")
        self.assertEqual(len(result["streams"]), 2)
        self.assertEqual([track["language"] for track in result["subtitles"]], ["en", "fr"])
        self.assertLess(len(json.dumps(result)), helper.MAX_BYTES)

    def test_extractor_output_remains_bounded(self):
        real_popen = subprocess.Popen
        def response(argv, **kwargs):
            return real_popen([sys.executable, "-c",
                               f"import sys; sys.stdout.write('x' * {helper.MAX_EXTRACTOR_BYTES + 1})"], **kwargs)
        with patch.object(helper.subprocess, "Popen", side_effect=response), self.assertRaises(helper.Failure) as error:
            helper.resolve("resolve_video", "aaaaaaaaaaa")
        self.assertEqual(error.exception.code, "provider")

    def test_resolved_description_is_plain_bounded_unicode(self):
        raw = {"id": "aaaaaaaaaaa", "title": "Fixture", "url": "https://example.invalid/stream",
               "description": "A public description\n<b>kept as plain text</b>"}
        self.assertEqual(streams(raw)["item"]["description"], raw["description"])
        raw["description"] = "é" * 32769
        self.assertEqual(streams(raw)["item"]["description"], "é" * 32768)
        for missing in (None, {}, 42):
            raw["description"] = missing
            self.assertIsNone(streams(raw)["item"]["description"])

    def test_normalized_identities(self):
        result = page(FIXTURE["search"])
        self.assertEqual([i["kind"] for i in result["items"]], ["song", "artist", "album", "playlist"])
        self.assertEqual(result["items"][0]["duration_seconds"], 12)
        self.assertFalse(result["complete"])
        self.assertIsNone(result["continuation"])

    def test_unlinked_artist_names(self):
        raw = dict(FIXTURE["search"][0], artists=[{"name": "Unlinked artist", "id": None}])
        self.assertEqual(item(raw)["creators"][0]["name"], "Unlinked artist")
        self.assertIsNone(item(raw)["creators"][0]["id"])
        raw["artists"] = None
        self.assertEqual(item(raw)["creators"], [])

    def test_artist_tracks_inherit_missing_artists(self):
        music = MagicMock()
        linked = {"id": "UCcollaborator", "name": "Collaborating artist"}
        rows = [dict(FIXTURE["search"][0], artists=artists) for artists in (None, [], [linked])]
        music.get_artist.return_value = {"name": "Fixture artist", "songs": {"results": rows},
                                        "albums": {"results": []}}
        provider = types.SimpleNamespace(YTMusic=MagicMock(return_value=music))
        transport = types.SimpleNamespace(Session=MagicMock())
        with patch.object(helper, "versions", return_value={}), patch.dict(sys.modules, {"ytmusicapi": provider, "requests": transport}):
            result = helper.dispatch({"version": 1, "id": "fixture", "operation": "artist",
                                      "params": {"value": "UCfixture"}})
        for track in result["items"][:2]:
            self.assertEqual(track["creators"], [{"id": "UCfixture", "name": "Fixture artist", "artwork_uri": None}])
        self.assertEqual(result["items"][2]["creators"][0]["id"], "UCcollaborator")
        self.assertIsNone(rows[0]["artists"])  # Do not mutate provider records.

    def test_split_streams_and_headers(self):
        result = streams(FIXTURE["resolution"])
        self.assertEqual(len(result["streams"]), 2)
        self.assertEqual(result["streams"][0]["headers"]["User-Agent"], "fixture")
        live = dict(FIXTURE["resolution"], is_live=True)
        self.assertEqual(streams(live)["kind"], "live")
        video, audio = FIXTURE["resolution"]["requested_formats"]
        for formats in ([video], [video, dict(audio, url="file:///invalid")]):
            with self.assertRaises(ValueError):
                streams(dict(FIXTURE["resolution"], requested_formats=formats))
        unknown = dict(FIXTURE["resolution"])
        unknown["requested_formats"] = [dict(unknown["requested_formats"][0], acodec=None)]
        self.assertEqual(streams(unknown)["streams"][0]["audio_codec"], "unknown")
        with self.assertRaises(ValueError):
            streams({"id": "fixture", "url": "file:///private"})

    def test_resolution_display_metadata_excludes_private_provider_fields(self):
        raw = dict(FIXTURE["resolution"], title="Fixture video", channel="Fixture creator", channel_id="UCfixture",
                   thumbnail="https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg", cookies="PRIVATE", webpage_url="PRIVATE")
        metadata = streams(raw)["item"]
        self.assertEqual(metadata["title"], "Fixture video")
        self.assertEqual(metadata["creators"], [{"id": "UCfixture", "name": "Fixture creator"}])
        self.assertEqual(metadata["artwork_uri"], "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg")
        self.assertNotIn("PRIVATE", json.dumps(metadata))
        self.assertNotIn("streams", metadata)

    def test_invalid_requests(self):
        for request in [None, {}, {"version": 2}, {"version": 1, "id": "x", "operation": "bogus", "params": {}}]:
            with self.assertRaises(helper.Failure) as error:
                helper.dispatch(request)
            self.assertEqual(error.exception.code, "invalid_request")

    def test_missing_or_mismatched_dependency(self):
        with patch.object(helper.importlib.metadata, "version", return_value="incorrect"):
            with self.assertRaises(helper.Failure) as error:
                helper.versions()
            self.assertEqual(error.exception.code, "missing_dependency")

    def test_session_dependency_checks_and_invalidation(self):
        request = {"version": 1, "id": "fixture", "operation": "resolve_music",
                   "params": {"value": "aaaaaaaaaaa"}}
        stamp = "a" * 64
        with patch.object(helper, "dependency_stamp", return_value=stamp), \
                patch.object(helper, "versions", return_value={}) as check, \
                patch.object(helper, "resolve", return_value={"streams": []}):
            helper.dispatch(request)
            self.assertEqual(check.call_count, 1)
            request["params"]["dependency_stamp"] = stamp
            helper.dispatch(request)
            self.assertEqual(check.call_count, 1)
            request["params"]["dependency_stamp"] = "b" * 64
            helper.dispatch(request)
            self.assertEqual(check.call_count, 2)
            request["params"]["dependency_stamp"] = 42
            helper.dispatch(request)
            self.assertEqual(check.call_count, 3)
            request["operation"] = "capabilities"
            request["params"]["dependency_stamp"] = stamp
            helper.dispatch(request)
            self.assertEqual(check.call_count, 4)

    def test_dependency_stamp_tracks_executable_replacement(self):
        with tempfile.TemporaryDirectory(prefix="anthology-dependency-fixture-") as directory:
            binary = Path(directory) / "extractor"
            binary.write_text("fixture executable")
            with patch.object(helper.shutil, "which", return_value=str(binary)), \
                    patch.object(helper.importlib.metadata, "version", side_effect=lambda name: helper.PINS[name]):
                first = helper.dependency_stamp()
                self.assertEqual(len(first), 64)
                self.assertEqual(helper.dependency_stamp(), first)
                binary.write_text("replacement fixture executable")
                self.assertNotEqual(helper.dependency_stamp(), first)
            with patch.object(helper.importlib.metadata, "version", return_value="wrong"):
                with self.assertRaises(helper.Failure):
                    helper.dependency_stamp()

    def test_dependency_stamp_is_not_advertised_after_replacement_during_request(self):
        for after, expected in [("a" * 64, True), ("b" * 64, False)]:
            output = io.StringIO()
            request = {"version": 1, "id": "fixture", "operation": "capabilities", "params": {}}
            with patch.object(helper, "dependency_stamp", side_effect=["a" * 64, after]), \
                    patch.object(helper, "dispatch", return_value={}), \
                    patch.object(helper.sys, "stdin", types.SimpleNamespace(buffer=io.BytesIO((json.dumps(request) + "\n").encode()))), \
                    patch.object(helper.sys, "stdout", output):
                helper.main()
            result = json.loads(output.getvalue())
            self.assertTrue(result["ok"])
            self.assertEqual("dependency_stamp" in result["result"], expected)

    def test_rich_artist_and_album_metadata(self):
        music = MagicMock()
        artists = [{"id": "UCfixture", "name": "Fixture artist"}]
        music.get_artist.return_value = {
            "name": "Fixture artist", "description": "é" * 5000, "monthlyListeners": "1.2M",
            "songs": {"browseId": "VLPLfixture", "results": [FIXTURE["search"][0]]},
            "albums": {"results": [{"browseId": "MPREalbum", "title": "Album", "year": "2025"}]},
            "singles": {"results": [{"browseId": "MPREsingle", "title": "Single", "year": "2026"}]},
            "related": {"results": [{"browseId": "UCrelated", "title": "Related artist"}]}}
        music.get_album.return_value = {"title": "Fixture album", "artists": artists, "year": "2026",
            "thumbnails": [{"url": "https://lh3.googleusercontent.com/album", "width": 480}],
            "tracks": [dict(FIXTURE["search"][0], videoId=f"{index:011d}", artists=None,
                            duration_seconds=60) for index in range(23)]}
        provider = types.SimpleNamespace(YTMusic=MagicMock(return_value=music))
        transport = types.SimpleNamespace(Session=MagicMock())
        with patch.object(helper, "versions", return_value={}), patch.dict(sys.modules, {"ytmusicapi": provider, "requests": transport}):
            def call(operation, **params):
                return helper.dispatch({"version": 1, "id": "fixture", "operation": operation,
                                        "params": {"value": "MPREfixture", **params}})
            artist = call("artist")
            self.assertEqual(artist["songs_playlist"], "PLfixture")
            self.assertEqual(artist["monthly_listeners"], "1.2M")
            self.assertEqual(len(artist["description"]), 4096)
            self.assertEqual(artist["albums"][0]["published_text"], "2025")
            self.assertEqual(artist["singles"][0]["published_text"], "2026")
            self.assertEqual(artist["related_artists"][0]["kind"], "artist")
            album = call("album")
            self.assertEqual(album["metadata"]["creators"][0]["name"], "Fixture artist")
            self.assertEqual(album["metadata"]["published_text"], "2026")
            self.assertEqual(album["metadata"]["duration_seconds"], 23 * 60)
            self.assertEqual(album["total_items"], 23)
            self.assertEqual(len(album["items"]), 20)
            self.assertFalse(album["complete"])
            tail = call("album", continuation=album["continuation"])
            self.assertEqual(len(tail["items"]), 3)
            self.assertTrue(tail["complete"])
            self.assertEqual(tail["items"][0]["creators"][0]["name"], "Fixture artist")
            self.assertEqual(tail["items"][0]["artwork_uri"], album["artwork_uri"])
            music.get_album.assert_called_once()
            with self.assertRaises(helper.Failure):
                helper.dispatch({"version": 1, "id": "fixture", "operation": "album",
                    "params": {"value": "MPREother", "continuation": album["continuation"]}})

    def test_separately_updated_nightly(self):
        for nightly, accepted in [("2026.10.29.232701", True),
                                  ("2026.10.29.232701dev", True),
                                  ("2026.11.01.120000.dev0", True),
                                  ("2026.10.28.120000dev", False),
                                  ("2026.11.01", False), ("unexpected", False)]:
            with patch.object(helper.importlib.metadata, "version", side_effect=helper.PINS.__getitem__), \
                    patch.object(helper.shutil, "which", return_value="/usr/bin/deno"), \
                    patch.object(helper.subprocess, "run", side_effect=[
                        types.SimpleNamespace(returncode=0, stdout="deno 2.9.8 (stable)"),
                        types.SimpleNamespace(returncode=0, stdout=nightly + "\n")]):
                if accepted:
                    self.assertEqual(helper.versions()["yt-dlp"], nightly)
                else:
                    with self.assertRaises(helper.Failure):
                        helper.versions()

    def test_system_runtime_compatibility(self):
        for runtime, accepted in [("2.9.8", True), ("2.9.9", True), ("2.10.0", True),
                                  ("2.9.7", False), ("2.8.9", False), ("3.0.0", False),
                                  ("2.10.0-rc.1", False), ("invalid", False)]:
            with self.subTest(runtime=runtime), \
                    patch.object(helper.importlib.metadata, "version", side_effect=helper.PINS.__getitem__), \
                    patch.object(helper.shutil, "which", return_value="/usr/bin/deno"), \
                    patch.object(helper.subprocess, "run", side_effect=[
                        types.SimpleNamespace(returncode=0, stdout=f"deno {runtime} (stable)"),
                        types.SimpleNamespace(returncode=0, stdout="2026.10.29.232701\n")]):
                if accepted:
                    self.assertEqual(helper.versions()["deno"], runtime)
                else:
                    with self.assertRaises(helper.Failure):
                        helper.versions()

    def test_missing_system_executables(self):
        for missing in ("deno", "yt-dlp"):
            with patch.object(helper.importlib.metadata, "version", side_effect=helper.PINS.__getitem__), \
                    patch.object(helper.shutil, "which", side_effect=lambda name: None if name == missing else "/usr/bin/" + name):
                with self.assertRaises(helper.Failure) as error:
                    helper.versions()
                self.assertEqual(error.exception.code, "missing_dependency")

    def test_system_version_probe_failure(self):
        for failed in ("deno", "yt-dlp"):
            def probe(argv, **kwargs):
                output = "deno 2.9.8 (stable)" if argv[0] == "deno" else "2026.10.29.232701"
                return types.SimpleNamespace(returncode=int(argv[0] == failed), stdout=output)
            with patch.object(helper.importlib.metadata, "version", side_effect=helper.PINS.__getitem__), \
                    patch.object(helper.shutil, "which", return_value="/usr/bin/tool"), \
                    patch.object(helper.subprocess, "run", side_effect=probe):
                with self.assertRaises(helper.Failure):
                    helper.versions()

    def test_resolution_rejects_urls_and_shell_input(self):
        for value in ["https://example.invalid/private", "$(false)", "--help", ""]:
            with self.assertRaises(helper.Failure):
                helper.resolve("resolve_video", value)

    def test_details_and_playlist_completeness(self):
        music = MagicMock()
        rows = [FIXTURE["search"][0], FIXTURE["search"][0]]
        music.get_album.return_value = {"title": "Fixture album", "type": "EP", "tracks": rows,
                                       "thumbnails": [{"url": "https://lh3.googleusercontent.com/album", "width": 480}]}
        music.get_playlist.return_value = {"title": "Fixture playlist", "tracks": rows, "trackCount": 2,
                                           "author": {"name": "Fixture curator"}, "description": "Public fixture playlist"}
        music.get_artist.return_value = {"name": "Fixture artist", "songs": {"results": rows},
                                        "albums": {"results": [FIXTURE["search"][2]]}}
        import ytmusicapi.parsers.playlists, ytmusicapi.parsers.search, ytmusicapi.continuations
        provider = types.SimpleNamespace(YTMusic=MagicMock(return_value=music))
        transport = types.SimpleNamespace(Session=MagicMock())
        with patch.object(helper, "versions", return_value={}), patch.dict(sys.modules, {"ytmusicapi": provider, "requests": transport}):
            def call(operation, limit=20):
                return helper.dispatch({"version": 1, "id": "fixture", "operation": operation,
                                        "params": {"value": "public-fixture-id", "limit": limit}})
            self.assertTrue(call("album")["complete"])
            self.assertEqual(call("album")["artwork_uri"], "https://lh3.googleusercontent.com/album")
            self.assertEqual(call("album")["items"][0]["artwork_uri"], "https://lh3.googleusercontent.com/album")
            self.assertEqual(call("album")["release_type"], "ep")
            self.assertEqual(len(call("music_playlist")["items"]), 2)  # Preserve repeated appearances.
            self.assertEqual(call("music_playlist")["metadata"]["byline"], "Fixture curator")
            self.assertEqual(call("music_playlist")["description"], "Public fixture playlist")
            self.assertTrue(call("music_playlist")["complete"])
            self.assertFalse(call("music_playlist", 1)["complete"])
            music.get_playlist.return_value["trackCount"] = 3
            self.assertFalse(call("music_playlist")["complete"])
            self.assertEqual(call("artist")["albums"][0]["kind"], "album")
            music.get_playlist.return_value = {"tracks": [{"title": "Unavailable"}], "trackCount": 1}
            self.assertFalse(call("music_playlist")["complete"])

    def test_related_candidates_are_bounded_and_account_free(self):
        music = MagicMock()
        music.get_watch_playlist.return_value = {"tracks": [
            dict(FIXTURE["search"][0], videoId="aaaaaaaaaaa", thumbnail=[{"url": "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg"}]),
            dict(FIXTURE["search"][0], videoId="bbbbbbbbbbb", isShort=True),
            dict(FIXTURE["search"][0], videoId="ccccccccccc"),
        ]}
        provider = types.SimpleNamespace(YTMusic=MagicMock(return_value=music))
        transport = types.SimpleNamespace(Session=MagicMock())
        with patch.object(helper, "versions", return_value={}), patch.dict(sys.modules, {"ytmusicapi": provider, "requests": transport}):
            result = helper.dispatch({"version": 1, "id": "fixture", "operation": "related",
                                      "params": {"value": "aaaaaaaaaaa", "limit": 2}})
            self.assertEqual([row["id"] for row in result["items"]], ["aaaaaaaaaaa"])
            self.assertEqual(result["items"][0]["artwork_uri"], "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg")
            music.get_watch_playlist.assert_called_once_with(videoId="aaaaaaaaaaa", limit=2, radio=True)
            self.assertNotIn("feedbackTokens", result["items"][0])
            with self.assertRaises(helper.Failure):
                helper.dispatch({"version": 1, "id": "fixture", "operation": "related", "params": {"value": "https://example.invalid/private"}})

    def test_real_helper_rejects_invalid_framing_without_dependencies(self):
        script = Path(__file__).resolve().parents[1] / "helpers/music/main.py"
        for data in [b"bad json\n", b"{}\n{}\n", b"x" * 65537, b"[]\n"]:
            process = subprocess.run([sys.executable, str(script)], input=data, capture_output=True, timeout=5)
            self.assertEqual(process.returncode, 0)
            response = json.loads(process.stdout)
            self.assertFalse(response["ok"])
            self.assertEqual(response["error"]["code"], "invalid_request")
            self.assertEqual(process.stderr, b"")

    def test_large_request_budget_is_only_for_music_pagination(self):
        cursor = "a" * (helper.MAX_REQUEST_BYTES + 1)
        for operation in ("music_playlist", "related"):
            request = {"version": 1, "id": "fixture", "operation": operation,
                       "params": {"value": "PLfixture", "continuation": cursor}}
            data = io.TextIOWrapper(io.BytesIO((json.dumps(request) + "\n").encode()))
            output = io.StringIO()
            with patch("sys.stdin", data), patch("sys.stdout", output), \
                    patch.object(helper, "dependency_stamp", return_value=None), \
                    patch.object(helper, "dispatch", return_value={}) as dispatch:
                helper.main()
            result = json.loads(output.getvalue())
            if operation == "music_playlist":
                dispatch.assert_called_once_with(request)
                self.assertTrue(result["ok"])
            else:
                dispatch.assert_not_called()
                self.assertEqual(result["error"]["code"], "invalid_request")

    def test_ytdlp_argv_and_failure(self):
        real_popen = subprocess.Popen
        payload = json.dumps(FIXTURE["resolution"])
        def success(argv, **kwargs):
            return real_popen([sys.executable, "-c", "import sys; sys.stdout.write(" + repr(payload) + ")"], **kwargs)
        with patch.object(helper.subprocess, "Popen", side_effect=success) as process:
            result = helper.resolve("resolve_video", "aaaaaaaaaaa")
            self.assertEqual(len(result["streams"]), 2)
            argv = process.call_args.args[0]
            self.assertIsInstance(argv, list)
            self.assertEqual(argv[0], "yt-dlp")
            self.assertIn("--ignore-config", argv)
            self.assertIn("--check-formats", argv)
            self.assertNotIn("--no-check-formats", argv)
            self.assertIn("--skip-download", argv)
            self.assertIn("--no-remote-components", argv)
            self.assertIn("youtube:player_client=visionos;skip=hls,dash", argv)
            self.assertNotIn("shell", process.call_args.kwargs)
        def failure(argv, **kwargs):
            return real_popen([sys.executable, "-c", "import sys; sys.stderr.write('Private video'); sys.exit(1)"], **kwargs)
        with patch.object(helper.subprocess, "Popen", side_effect=failure):
            with self.assertRaises(helper.Failure) as error:
                helper.resolve("resolve_video", "aaaaaaaaaaa")
            self.assertEqual(error.exception.code, "unavailable")

    def test_video_quality_is_a_bounded_format_filter(self):
        real_popen = subprocess.Popen
        def success(argv, **kwargs):
            raw = dict(FIXTURE["resolution"], is_live="protocol^=m3u8" in argv[argv.index("--format") + 1])
            payload = json.dumps(raw)
            return real_popen([sys.executable, "-c", "import sys; sys.stdout.write(" + repr(payload) + ")"], **kwargs)
        for height in (0, 144, 240, 360, 480, 720, 1080, 1440, 2160, 4320):
            bound = f"[height<={height}]" if height else ""
            for operation in ("resolve_video", "resolve_live"):
                with self.subTest(height=height, operation=operation), patch.object(helper.subprocess, "Popen", side_effect=success) as process:
                    helper.resolve(operation, "aaaaaaaaaaa", height)
                    argv = process.call_args.args[0]
                    selector = argv[argv.index("--format") + 1]
                    expected = f"bestvideo{bound}+bestaudio/best{bound}"
                    if operation == "resolve_live":
                        expected = f"best[protocol^=m3u8]{bound}/" + expected
                    self.assertEqual(selector, expected)
                    self.assertIn("--check-formats", argv)
                    self.assertNotIn("shell", process.call_args.kwargs)
        for height in (-1, 1, 1000, 9000, "720", True, None):
            with self.subTest(height=height), self.assertRaises(helper.Failure):
                helper.resolve("resolve_video", "aaaaaaaaaaa", height)

    def test_music_uses_segmented_streams_and_checked_preloads(self):
        real_popen = subprocess.Popen
        payload = json.dumps(FIXTURE["resolution"])
        def success(argv, **kwargs):
            return real_popen([sys.executable, "-c", "import sys; sys.stdout.write(" + repr(payload) + ")"], **kwargs)
        for direct in (False, True):
            with self.subTest(direct=direct), patch.object(helper.subprocess, "Popen", side_effect=success) as process:
                result = helper.resolve("resolve_music", "aaaaaaaaaaa", direct_audio=direct)
                self.assertEqual(result["kind"], "song")
                argv = process.call_args.args[0]
                self.assertEqual(argv[argv.index("--format") + 1], "bestaudio/best" if direct else "bestaudio[protocol^=m3u8]")
                self.assertIn("--check-formats" if direct else "--no-check-formats", argv)
                if direct:
                    self.assertIn("youtube:player_client=visionos;skip=hls,dash", argv)
                else:
                    self.assertNotIn("--extractor-args", argv)
                self.assertIn("--skip-download", argv)
        with patch.object(helper.subprocess, "Popen") as process:
            with self.assertRaises(helper.Failure):
                helper.resolve("resolve_music", "aaaaaaaaaaa", direct_audio="true")
            process.assert_not_called()

    def test_direct_stream_client_falls_back_to_default_clients(self):
        real_popen = subprocess.Popen
        for operation, direct, kind in (("resolve_music", True, "song"), ("resolve_video", False, "video")):
            for failure in ("Requested format is not available", "HTTP Error 403: Forbidden"):
                attempts = 0
                def response(argv, **kwargs):
                    nonlocal attempts
                    attempts += 1
                    command = ("import sys; sys.stderr.write(" + repr(failure) + "); sys.exit(1)" if attempts == 1 else
                               "import sys; sys.stdout.write(" + repr(json.dumps(FIXTURE["resolution"])) + ")")
                    return real_popen([sys.executable, "-c", command], **kwargs)
                with self.subTest(operation=operation, failure=failure), patch.object(helper.subprocess, "Popen", side_effect=response) as process:
                    result = helper.resolve(operation, "aaaaaaaaaaa", 720, direct_audio=direct)
                    self.assertEqual(result["kind"], kind)
                    self.assertEqual(attempts, 2)
                    self.assertIn("youtube:player_client=visionos;skip=hls,dash", process.call_args_list[0].args[0])
                    self.assertNotIn("--extractor-args", process.call_args_list[1].args[0])
                    for call in process.call_args_list:
                        self.assertIn("--check-formats", call.args[0])
                        if operation == "resolve_video":
                            self.assertEqual(call.args[0][call.args[0].index("--format") + 1],
                                             "bestvideo[height<=720]+bestaudio/best[height<=720]")

    def test_video_recovery_prefers_combined_stream_under_height_limit(self):
        real_popen = subprocess.Popen
        def response(argv, **kwargs):
            return real_popen([sys.executable, "-c", "print(" + repr(json.dumps(FIXTURE["resolution"])) + ")"], **kwargs)
        with patch.object(helper.subprocess, "Popen", side_effect=response) as process:
            helper.resolve("resolve_video", "aaaaaaaaaaa", 720, prefer_combined=True)
            argv = process.call_args.args[0]
            self.assertNotIn("--extractor-args", argv)
            self.assertEqual(argv[argv.index("--format") + 1], "best[height<=720]/bestvideo[height<=720]+bestaudio")
            self.assertIn("--check-formats", argv)

    def test_direct_stream_failures_are_bounded(self):
        real_popen = subprocess.Popen
        for diagnostic, code, attempts in (("Requested format is not available", "unavailable", 2),
                                           ("Sign in to confirm your age", "age_restricted", 1),
                                           ("Connection timed out", "timeout", 1),
                                           ("Network is unreachable", "network", 1),
                                           ("EJS challenge solver missing", "missing_dependency", 1)):
            def response(argv, **kwargs):
                return real_popen([sys.executable, "-c",
                                   "import sys; sys.stderr.write(" + repr(diagnostic) + "); sys.exit(1)"], **kwargs)
            with self.subTest(diagnostic=diagnostic), patch.object(helper.subprocess, "Popen", side_effect=response) as process:
                with self.assertRaises(helper.Failure) as error:
                    helper.resolve("resolve_video", "aaaaaaaaaaa")
                self.assertEqual(error.exception.code, code)
                self.assertEqual(process.call_count, attempts)

    def test_live_and_preview_keep_their_extractor_clients(self):
        real_popen = subprocess.Popen
        def response(argv, **kwargs):
            raw = dict(FIXTURE["resolution"], is_live=True)
            return real_popen([sys.executable, "-c", "import sys; sys.stdout.write(" + repr(json.dumps(raw)) + ")"], **kwargs)
        for operation in ("resolve_live", "video_preview"):
            with self.subTest(operation=operation), patch.object(helper.subprocess, "Popen", side_effect=response) as process, \
                    patch.object(helper, "storyboard", return_value={}):
                helper.resolve(operation, "aaaaaaaaaaa")
                self.assertEqual(process.call_count, 1)
                self.assertNotIn("--extractor-args", process.call_args.args[0])

    def test_missing_segmented_audio_falls_back_to_checked_direct_audio(self):
        real_popen = subprocess.Popen
        payload = json.dumps(FIXTURE["resolution"])
        attempts = 0
        def response(argv, **kwargs):
            nonlocal attempts
            attempts += 1
            command = "import sys; sys.stderr.write('Requested format is not available'); sys.exit(1)" if attempts == 1 else "import sys; sys.stdout.write(" + repr(payload) + ")"
            return real_popen([sys.executable, "-c", command], **kwargs)
        with patch.object(helper.subprocess, "Popen", side_effect=response) as process:
            self.assertEqual(helper.resolve("resolve_music", "aaaaaaaaaaa")["kind"], "song")
            self.assertEqual(process.call_count, 2)
            self.assertIn("--no-check-formats", process.call_args_list[0].args[0])
            self.assertIn("--check-formats", process.call_args_list[1].args[0])

    def test_resolution_options_are_forwarded_to_extraction(self):
        request = {"version": 1, "id": "fixture", "operation": "resolve_video",
                   "params": {"value": "aaaaaaaaaaa", "height": 720, "direct_audio": True}}
        with patch.object(helper, "versions", return_value={}), patch.object(helper, "resolve", return_value={}) as resolve:
            helper.dispatch(request)
            resolve.assert_called_once_with("resolve_video", "aaaaaaaaaaa", 720, True, proxy=None, extractor_proxy=None, prefer_combined=False)
            resolve.reset_mock()
            request["params"]["proxy"] = "http://127.0.0.1:3128"
            request["params"]["extractor_proxy"] = ""
            request["params"]["prefer_combined"] = True
            with patch.dict(os.environ, {"HTTPS_PROXY": "http://inherited.invalid:9"}):
                helper.dispatch(request)
            resolve.assert_called_once_with("resolve_video", "aaaaaaaaaaa", 720, True,
                                            proxy="http://127.0.0.1:3128", extractor_proxy="", prefer_combined=True)



if __name__ == "__main__":
    unittest.main()
