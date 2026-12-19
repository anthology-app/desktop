#!/usr/bin/env python3
"""Build a feed entry from a reviewed upstream zipapp and its signed checksums."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "helpers/music"))
from extractor import VERSION_ARGS, argv
from extractor_feed import verify_manifest

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("version")
parser.add_argument("assets", type=Path, help="directory containing yt-dlp and SHA2-256SUMS[.sig]")
parser.add_argument("output", type=Path)
args = parser.parse_args()

manifest = {"version": args.version}
for field, name in [("checksums", "SHA2-256SUMS"), ("signature", "SHA2-256SUMS.sig")]:
    manifest[field] = base64.b64encode((args.assets / name).read_bytes()).decode("ascii")
raw = (json.dumps(manifest, indent=2) + "\n").encode()
pin = verify_manifest(raw)
binary = args.assets.resolve() / "yt-dlp"
with binary.open("rb") as source:
    if hashlib.file_digest(source, "sha256").hexdigest() != pin["sha256"]:
        raise SystemExit("The zipapp does not match the signed checksum")
actual = subprocess.check_output(argv(binary) + VERSION_ARGS, text=True, timeout=5).strip()
if actual != pin["version"]:
    raise SystemExit("The zipapp does not report the requested nightly version")
with zipfile.ZipFile(binary) as archive:
    if "yt_dlp_ejs/yt/solver/core.min.js" not in archive.namelist():
        raise SystemExit("The zipapp does not include the EJS solver")
args.output.write_bytes(raw)
print(f"Verified upstream signature and zipapp for {actual}")
