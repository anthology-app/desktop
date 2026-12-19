"""Verify reviewed nightly checksums using yt-dlp's release signing key."""
import base64
import json
from pathlib import Path
import re
import subprocess
import tempfile

URL = "https://raw.githubusercontent.com/anthology-app/desktop/extractor-updates/yt-dlp.json"
PUBLIC_KEY = Path(__file__).resolve().with_name("yt-dlp-signing-key.gpg")
MAX_BYTES = 8192
VERSION = r"[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]{6}"


def verify_manifest(raw):
    if len(raw) > MAX_BYTES:
        raise ValueError("Extractor manifest is too large")
    manifest = json.loads(raw)
    version = manifest["version"]
    if not re.fullmatch(VERSION, version):
        raise ValueError("Invalid nightly version")
    checksums = base64.b64decode(manifest["checksums"], validate=True)
    signature = base64.b64decode(manifest["signature"], validate=True)
    lines = re.findall(rb"^([0-9a-f]{64})  yt-dlp$", checksums, re.MULTILINE)
    if len(lines) != 1:
        raise ValueError("Missing official zipapp checksum")
    with tempfile.TemporaryDirectory(prefix="anthology-extractor-signature-") as directory:
        sums = Path(directory) / "SHA2-256SUMS"
        sig = sums.with_suffix(".sig")
        sums.write_bytes(checksums)
        sig.write_bytes(signature)
        subprocess.run(["gpgv", "--homedir", directory, "--keyring", str(PUBLIC_KEY), str(sig), str(sums)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=5)
    return {"version": version, "sha256": lines[0].decode("ascii")}


def read_manifest(path):
    with path.open("rb") as manifest:
        return manifest.read(MAX_BYTES + 1)
