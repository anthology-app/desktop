#!/usr/bin/env python3
"""Sign and atomically publish a pacman snapshot on a dedicated HTTPS host."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import uuid


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def publish(host, packages, fingerprint):
    if len(fingerprint) != 40 or any(c not in "0123456789ABCDEF" for c in fingerprint):
        raise ValueError("Use a full uppercase signing-key fingerprint")
    packages = [p.resolve(strict=True) for p in packages]
    if not packages or any(not p.name.endswith(".pkg.tar.zst") for p in packages):
        raise ValueError("Expected native .pkg.tar.zst packages")
    host.mkdir(parents=True, exist_ok=True)
    snapshots = host / "snapshots"
    snapshots.mkdir(exist_ok=True)
    # Workflow concurrency and this lock protect database updates across writers.
    import fcntl
    with (host / ".publish.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        target = snapshots / uuid.uuid4().hex
        current = host / "current"
        timestamp = time.time()
        if current.is_symlink():
            # HTTP/file conditional requests often have one-second precision.
            # A rapid second publication must invalidate both DB and signature.
            timestamp = max(timestamp, (current / "anthology.db.tar.gz").stat().st_mtime + 1)
            shutil.copytree(current.resolve(strict=True), target, symlinks=True)
        elif current.exists():
            raise ValueError("current must be an atomically managed symlink")
        else:
            target.mkdir()

        def sign(path):
            # Passphrases never appear in argv, logs, files, or package artifacts.
            run("gpg", "--batch", "--yes", "--pinentry-mode", "loopback", "--passphrase-fd", "0",
                "--local-user", fingerprint, "--detach-sign", str(path),
                input=os.environ.get("PACMAN_SIGNING_PASSPHRASE", "").encode() + b"\n")
            run("gpg", "--batch", "--verify", str(path) + ".sig", str(path))

        try:
            for package in packages:
                destination = target / package.name
                if destination.exists() and destination.read_bytes() != package.read_bytes():
                    raise ValueError("Never replace an existing package version with different bytes")
                shutil.copy2(package, destination)
                sign(destination)
            run("repo-add", "--prevent-downgrade", str(target / "anthology.db.tar.gz"),
                *(str(target / p.name) for p in packages))
            for name in ("anthology.db.tar.gz", "anthology.files.tar.gz"):
                sign(target / name)
                alias = target / (name.split(".tar.gz")[0] + ".sig")
                alias.unlink(missing_ok=True)
                alias.symlink_to(name + ".sig")
                os.utime(target / name, (timestamp, timestamp))
                os.utime(target / (name + ".sig"), (timestamp, timestamp))
            public = subprocess.check_output(["gpg", "--batch", "--armor", "--export", fingerprint])
            (target / "repository.asc").write_bytes(public)
            checksums = "".join(hashlib.sha256(p.read_bytes()).hexdigest() + "  " + p.name + "\n"
                                for p in sorted(target.iterdir()) if p.is_file() and not p.is_symlink() and p.name != "SHA256SUMS")
            (target / "SHA256SUMS").write_text(checksums)
            # Publish complete verified data in one rename on the same filesystem.
            with tempfile.TemporaryDirectory(dir=host, prefix=".activate-") as temporary:
                link = Path(temporary) / "current"
                link.symlink_to(target.relative_to(host))
                os.replace(link, current)
        except BaseException:
            shutil.rmtree(target)
            raise
    print("Published signed pacman snapshot")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host", type=Path)
    parser.add_argument("fingerprint")
    parser.add_argument("packages", nargs="+", type=Path)
    args = parser.parse_args()
    publish(args.host.resolve(), args.packages, args.fingerprint)
