import json
import os
import subprocess
import sys
import time

mode = sys.argv[1]
request = json.loads(sys.stdin.readline())
response = {"version": 1, "id": request["id"], "ok": True, "result": {"items": [], "continuation": None, "complete": True}}
if mode.startswith("progress"):
    event = {"version": 1, "id": request["id"], "event": "progress", "stage": "downloading",
             "downloaded_bytes": 10, "total_bytes": 20}
    response["result"] = {"path": "/tmp/fixture-media.webm", "bytes": 20}
    if mode == "progress_wrong_id":
        event["id"] = "wrong"
    elif mode == "progress_negative":
        event["downloaded_bytes"] = -1
    elif mode == "progress_private":
        event["url"] = "PRIVATE_URL_MUST_NOT_ESCAPE"
    elif mode == "progress_bad_stage":
        event["stage"] = "PRIVATE_URL_MUST_NOT_ESCAPE"
    elif mode == "progress_bad_result":
        response["result"]["path"] = "relative.webm"
    if mode == "progress_after_terminal":
        print(json.dumps(response))
    # Fragment the event deliberately; callers must frame across read boundaries.
    data = json.dumps(event) + "\n"
    sys.stdout.write(data[:23])
    sys.stdout.flush()
    time.sleep(0.02)
    sys.stdout.write(data[23:])
    sys.stdout.flush()
    if mode == "progress_cancel":
        child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
        with open(request["params"]["value"], "w") as file:
            file.write(str(child.pid))
        time.sleep(60)
    elif mode != "progress_no_terminal":
        print(json.dumps(response))
elif mode == "extractor_setup":
    assert request["operation"] in {"provision_extractor", "refresh_extractor"}
    response["result"] = {"dependency_stamp": "a" * 64} if request["operation"] == "provision_extractor" else {}
    print(json.dumps(response))
elif mode == "invalid":
    print("not json")
elif mode == "early":
    sys.exit(7)
elif mode == "empty":
    pass
elif mode == "invalid_utf8":
    sys.stdout.buffer.write(b"\xff")
elif mode == "nul":
    sys.stdout.buffer.write(json.dumps(response).encode() + b"\0")
elif mode == "bad_items":
    response["result"]["items"] = [3]
    print(json.dumps(response))
elif mode == "wrong_id":
    response["id"] = "wrong"
    print(json.dumps(response))
elif mode == "wrong_version":
    response["version"] = 2
    print(json.dumps(response))
elif mode == "bad_result":
    response["result"] = []
    print(json.dumps(response))
elif mode == "provider":
    response.update(ok=False, error={"code": "provider", "message": "PRIVATE_URL_MUST_NOT_ESCAPE"})
    print(json.dumps(response))
elif mode == "flood":
    sys.stdout.write("x" * (4 * 1024 * 1024 + 1))
elif mode == "multi":
    print(json.dumps(response))
    print(json.dumps(response))
elif mode in {"timeout", "cancel", "orphan"}:
    child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
    with open(request["params"]["value"], "w") as file:
        file.write(str(child.pid))
    if mode == "orphan":
        # Close the inherited protocol descriptors, leaving a stray child.
        child.terminate()
        child.wait()
        child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"], stdout=subprocess.DEVNULL)
        with open(request["params"]["value"], "w") as file:
            file.write(str(child.pid))
        print(json.dumps(response))
    else:
        time.sleep(60)
else:
    print(json.dumps(response))
