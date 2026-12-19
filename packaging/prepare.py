#!/usr/bin/env python3
"""Create checksummed makepkg inputs from a clean Git tree (or a dev worktree)."""
import argparse
import gzip
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parents[1]


def prepare(output, worktree=False):
    output = output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    if not worktree and subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT):
        raise SystemExit("Release inputs require a clean Git tree; use --worktree for local development")
    version = re.search(r"version: '([^']+)'", (ROOT / "meson.build").read_text())[1]
    epoch = int(subprocess.check_output(["git", "log", "-1", "--format=%ct"], cwd=ROOT))
    if worktree:
        # Excludes .git, ignored dependencies, caches, builds, and private data.
        names = subprocess.check_output(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"], cwd=ROOT).decode().split("\0")
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode="w") as archive:
            for name in sorted(set(names) - {""}):
                path = ROOT / name
                if not path.is_file():
                    continue
                info = archive.gettarinfo(str(path), arcname=f"anthology-{version}/{name}")
                info.uid = info.gid = 0
                info.uname = info.gname = "root"
                info.mtime = epoch
                with path.open("rb") as content:
                    archive.addfile(info, content)
        payload = stream.getvalue()
    else:
        payload = subprocess.check_output(["git", "archive", "--format=tar", f"--prefix=anthology-{version}/", "HEAD"], cwd=ROOT)
    source = gzip.compress(payload, mtime=epoch)
    rows = json.loads((ROOT / "packaging/python-sources.json").read_text())
    target = output / "anthology"
    target.mkdir(exist_ok=True)
    text = (ROOT / "packaging/arch/anthology/PKGBUILD.in").read_text()
    values = {"VERSION": version, "SOURCE_SHA256": hashlib.sha256(source).hexdigest(),
              "WHEEL_FILES": " ".join("'" + r["filename"] + "'" for r in rows),
              "WHEEL_SOURCES": "\n        ".join("'" + r["url"] + "'" for r in rows),
              "WHEEL_HASHES": "\n            ".join("'" + r["sha256"] + "'" for r in rows)}
    for name, value in values.items():
        text = text.replace(f"@{name}@", value)
    if re.search(r"@[A-Z_]+@", text):
        raise SystemExit("Unresolved package template variable")
    (target / "PKGBUILD").write_text(text)
    (target / f"anthology-{version}.tar.gz").write_bytes(source)
    return version


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--worktree", action="store_true")
    args = parser.parse_args()
    print("Prepared Anthology " + prepare(args.output, args.worktree))
