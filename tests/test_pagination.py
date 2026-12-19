import json
import base64
import zlib
from pathlib import Path
import random
import string
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "helpers/music"))
from errors import Failure
from pagination import fetch, MAX_CURSOR_LENGTH
from normalize import item


def track(index):
    return {"videoId": f"{index:011d}", "title": f"Fixture {index}", "setVideoId": f"entry-{index}"}


class Music:
    def __init__(self):
        self.calls = []
        self.rows = [track(i) for i in range(105)]

    def _send_request(self, operation, body, extra=None):
        self.calls.append((operation, body, extra))
        if "continuation" in body:
            return {"onResponseReceivedActions": [{"appendContinuationItemsAction": {
                "continuationItems": [track(105), track(106)]}}]}
        if extra:
            return {"continuationContents": {"musicShelfContinuation": {"contents": [track(105)]}}}
        return {"musicPlaylistShelfRenderer": {"contents": [*self.rows, {
            "continuationItemRenderer": {"continuationEndpoint": {"continuationCommand": {"token": "provider-next"}}}}]},
            "musicShelfRenderer": {"continuations": [{"nextContinuationData": {"continuation": "provider-next"}}]}}

    def get_playlist(self, value, limit):
        assert limit == 0
        self._send_request("browse", {"browseId": value})
        return {"title": "Fixture playlist", "tracks": self.rows, "trackCount": 107}

    def search(self, value, filter, limit):
        assert limit == 0
        self._send_request("search", {"query": value})
        return self.rows


class SinglePageMusic(Music):
    def __init__(self, rows, total):
        super().__init__()
        self.rows = rows
        self.total = total

    def _send_request(self, operation, body, extra=None):
        self.calls.append((operation, body, extra))
        return {"musicPlaylistShelfRenderer": {"contents": self.rows}}

    def get_playlist(self, value, limit):
        return dict(super().get_playlist(value, limit), trackCount=self.total)


class PaginationTests(unittest.TestCase):
    def test_playlist_page_tails_and_provider_continuation(self):
        music = Music()
        cursor = None
        ids = []
        with patch("ytmusicapi.parsers.playlists.parse_playlist_items", side_effect=lambda rows: rows):
            for _ in range(10):
                result = fetch(music, "music_playlist", "PLfixture", {"continuation": cursor} if cursor else {}, 20)
                self.assertTrue(result["snapshot_safe"])
                ids.extend(x["id"] for x in result["items"])
                cursor = result["continuation"]
                if cursor is None:
                    self.assertTrue(result["complete"])
                    break
        self.assertEqual(ids, [f"{index:011d}" for index in range(107)])
        self.assertEqual(len(music.calls), 2)
        self.assertEqual(music.calls[-1][1], {"continuation": "provider-next"})

    def test_filtered_search_continues_and_binds_category(self):
        music = Music()
        first = fetch(music, "music_search", "Fixture", {"filter": "songs"}, 50)
        self.assertEqual(len(first["items"]), 50)
        with self.assertRaises(Failure):
            fetch(music, "music_search", "Fixture", {"filter": "albums", "continuation": first["continuation"]}, 50)
        cursor = first["continuation"]
        with patch("ytmusicapi.parsers.search.parse_search_results", side_effect=lambda rows, category: rows):
            for _ in range(3):
                result = fetch(music, "music_search", "Fixture", {"filter": "songs", "continuation": cursor}, 50)
                cursor = result["continuation"]
                if cursor is None:
                    break
        self.assertEqual(result["items"][0]["id"], "00000000105")
        self.assertTrue(result["complete"])
        self.assertIn("continuation=provider-next", music.calls[-1][2])

    def test_incomplete_playlist_stays_incomplete_after_buffering(self):
        music = SinglePageMusic([track(i) for i in range(25)], 30)
        with patch("ytmusicapi.parsers.playlists.parse_playlist_items", side_effect=lambda rows: rows):
            first = fetch(music, "music_playlist", "OLAKfixture", {}, 20)
            last = fetch(music, "music_playlist", "OLAKfixture", {"continuation": first["continuation"]}, 20)
        self.assertNotIn("total_items", first)
        self.assertEqual(first["source_count"] + last["source_count"], 25)
        self.assertIsNone(last["continuation"])
        self.assertFalse(last["complete"])
        self.assertEqual(len(music.calls), 1)

    def test_missing_tracks_are_detected_across_provider_pages(self):
        music = Music()
        playlist = {"title": "Incomplete playlist", "tracks": music.rows, "trackCount": 108}
        get_playlist = music.get_playlist

        def report_total(value, limit):
            get_playlist(value, limit)
            return playlist

        cursor = None
        count = 0
        with patch.object(music, "get_playlist", side_effect=report_total), \
                patch("ytmusicapi.parsers.playlists.parse_playlist_items", side_effect=lambda rows: rows):
            for _ in range(10):
                result = fetch(music, "music_playlist", "OLAKfixture", {"continuation": cursor} if cursor else {}, 20)
                count += result["source_count"]
                cursor = result["continuation"]
                if cursor is None:
                    break
        self.assertIsNone(cursor)
        self.assertEqual(count, 107)
        self.assertFalse(result["complete"])
        self.assertEqual(len(music.calls), 2)

    def test_large_playlist_continuation_keeps_the_requested_page_size(self):
        rng = random.Random(24)

        def token(length):
            return "".join(rng.choices(string.ascii_letters + string.digits + "-_", k=length))

        rows = [{
            "videoId": token(11), "title": f"Example song {i}", "setVideoId": token(32),
            "artists": [{"id": "UC" + token(22), "name": f"Example artist {i}"}],
            "album": {"id": "MPRE" + token(14), "name": f"Example album {i}"},
            "thumbnails": [{"url": "https://lh3.googleusercontent.com/" + token(95) + "=w120-h120-l90-rj", "width": 120}],
        } for i in range(100)]
        music = SinglePageMusic(rows, len(rows))
        with patch("ytmusicapi.parsers.playlists.parse_playlist_items", side_effect=lambda rows: rows):
            result = fetch(music, "music_playlist", "PLfixture", {}, 20)
            self.assertGreater(len(result["continuation"]), 16000)
            ids = []
            for page in range(5):
                self.assertEqual(len(result["items"]), 20)
                ids.extend(row["id"] for row in result["items"])
                if page < 4:
                    result = fetch(music, "music_playlist", "PLfixture", {"continuation": result["continuation"]}, 20)
        self.assertEqual(ids, [row["videoId"] for row in rows])
        self.assertTrue(result["complete"])
        self.assertEqual(len(music.calls), 1)

    def test_incomplete_and_unavailable_are_conservative(self):
        music = Music()
        music.rows = [{"title": "Unrecognized row"}, {"title": "[Private video]", "isAvailable": False}]
        with patch("ytmusicapi.parsers.playlists.parse_playlist_items", side_effect=lambda rows: rows):
            result = fetch(music, "music_playlist", "PLfixture", {}, 20)
        self.assertFalse(result["snapshot_safe"])
        self.assertEqual(len(result["items"]), 1)
        self.assertTrue(result["items"][0]["unavailable"])
        self.assertEqual(result["items"][0]["id"], "unavailable")
        self.assertIsNone(item({"videoId": "aaaaaaaaaaa", "isShort": True}))
        self.assertEqual(item({"videoId": "aaaaaaaaaaa", "duration_seconds": 9})["id"], "aaaaaaaaaaa")

    def test_cursor_input_bounds(self):
        for cursor in [base64.b64encode(zlib.compress(b" " * (600 * 1024))).decode(), 7, "[]", "{}",
                       "x" * (MAX_CURSOR_LENGTH + 1), json.dumps({"operation": "music_playlist", "value": "PLfixture",
                                                               "filter": None, "token": None, "offset": -1})]:
            with self.assertRaises(Failure):
                fetch(Music(), "music_playlist", "PLfixture", {"continuation": cursor}, 20)


if __name__ == "__main__":
    unittest.main()
