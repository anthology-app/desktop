import json
from pathlib import Path
import sys
import time

request = json.loads(sys.stdin.readline())
directory = Path(request["params"]["directory"])
(directory / "media.part").write_text("partial")
if sys.argv[1] == "cancel":
    time.sleep(60)
elif sys.argv[1] == "failure":
    sys.exit(1)
else:
    output = directory / "media.webm"
    output.write_text("fixture")
    path = "/tmp/escaped.webm" if sys.argv[1] == "escape" else str(output)
    print(json.dumps({"version": 1, "id": request["id"], "ok": True,
                      "result": {"path": path, "bytes": 7}}))
