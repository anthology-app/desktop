import json
import base64
from pathlib import Path
import subprocess
import sys
import zlib

root = Path(__file__).resolve().parents[1]
invalid = [b"bad json\n", b"{}\n{}\n", b"x" * 65537, b"[]\n", b"null\n", b"\xff\n"]
for params in [{"value": "not-a-video-id"}, {"value": "aaaaaaaaaaa", "continuation": "unexpected"}]:
    invalid.append((json.dumps({"version": 1, "id": "fixture", "operation": "comments", "params": params}) + "\n").encode())
for data in invalid:
    process = subprocess.run([sys.argv[1], "run", "--cached-only", "--frozen", "--no-prompt",
                              "helpers/video/main.js"], cwd=root, input=data, capture_output=True, timeout=5)
    assert process.returncode == 0
    response = json.loads(process.stdout)
    assert response["ok"] is False
    assert response["error"]["code"] == "invalid_request"
    assert not process.stderr
print(f"{len(invalid)} invalid request cases passed without network permissions")

# A buffered comment tail must use the comment response shape, honor its small
# page size, and remain readable without opening any provider connection.
comments = [{"id": f"comment-{index}", "author": "@fixture-viewer", "text": f"Public comment {index}",
             "published_text": "1 day ago", "like_count_text": "0", "pinned": False, "channel_owner": False}
            for index in range(8)]
cursor = base64.b64encode(zlib.compress(json.dumps({"operation": "comments", "identity": "aaaaaaaaaaa", "token": None,
    "slots": [{"item": comment, "safe": True} for comment in comments]}).encode())).decode()
loaded = []
for expected in (5, 3):
    request = {"version": 1, "id": "fixture", "operation": "comments",
               "params": {"value": "aaaaaaaaaaa", "continuation": cursor, "limit": 50}}
    process = subprocess.run([sys.argv[1], "run", "--cached-only", "--frozen", "--no-prompt", "helpers/video/main.js"],
                             cwd=root, input=(json.dumps(request) + "\n").encode(), capture_output=True, timeout=5)
    assert process.returncode == 0 and not process.stderr
    response = json.loads(process.stdout)
    assert response["ok"] is True
    result = response["result"]
    assert "items" not in result and len(result["comments"]) == expected
    loaded.extend(result["comments"])
    cursor = result["continuation"]
assert loaded == comments and cursor is None and result["complete"] is True
print("Buffered comment pages passed without network permissions")
