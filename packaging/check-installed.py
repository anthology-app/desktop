#!/usr/bin/env python3
"""Offline helper checks from an empty cwd/HOME with no developer environment."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile


def check(command, managed_extractor=False):
    with tempfile.TemporaryDirectory(prefix="anthology-installed-") as directory:
        environment = {"PATH": "/usr/local/bin:/usr/bin", "HOME": directory, "XDG_CACHE_HOME": directory,
                       "LANG": "C.UTF-8", "DENO_NO_UPDATE_CHECK": "1"}
        request = {"version": 1, "id": "installed-check", "operation": "capabilities", "params": {}}
        child = subprocess.run(command, input=json.dumps(request) + "\n", text=True,
                               capture_output=True, cwd=directory, env=environment, timeout=30, check=True)
        result = json.loads(child.stdout)
        assert result["id"] == request["id"] and result["version"] == 1
        assert result["ok"], "Installed helper failed: " + result.get("error", {}).get("code", "protocol")
        assert result["result"]["account_free"]
        if managed_extractor:
            assert result["result"]["extractor_pending"] is True
            assert not (Path(directory) / ".local/share/anthology/tools").exists()
        # Deno may create local analysis caches, but must never fetch providers.
        assert not list(Path(directory).rglob("node_modules")), "Helper bootstrapped npm dependencies"
        for npm in Path(directory).rglob("npm"):
            assert not list(npm.iterdir()), "Helper populated an npm cache"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path("/"))
    parser.add_argument("--video", type=Path)
    args = parser.parse_args()
    if args.video:
        check([str(args.video.resolve())])
    else:
        root = args.root.resolve() / "usr/lib/anthology"
        for helper in ("anthology-video", "anthology-music"):
            check([str(root / helper)], managed_extractor=helper == "anthology-music")
    print("Installed helper capabilities pass offline")
