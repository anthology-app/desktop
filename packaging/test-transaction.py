#!/usr/bin/env python3
"""Signed install/Syu/remove in an isolated pacman root, with a throwaway key."""
import argparse
import io
import os
from pathlib import Path
import re
import sqlite3
import shutil
import subprocess
import sys
import tarfile
import tempfile

from publish import publish


def run(*args, **kwargs):
    return subprocess.run([str(a) for a in args], check=True, **kwargs)


def transaction(initial, upgrade, seed):
    arch = os.uname().machine
    for directory in (initial, upgrade):
        package = next(directory.glob("anthology-*.pkg.tar.zst"))
        info = subprocess.check_output(["bsdtar", "-xOf", package, ".PKGINFO"], text=True)
        assert f"arch = {arch}" in info.splitlines(), "Unexpected package architecture"
        assert not re.search(r"^(?:opt)?depend = yt-dlp(?:-nightly|-ejs)?(?:[<>=:]|$)", info, re.MULTILINE), \
            "The package must use Anthology's managed extractor"
    with tempfile.TemporaryDirectory(prefix="anthology-pacman-") as directory:
        temporary = Path(directory)
        root = temporary / "root"
        for path in ("var/lib/pacman", "var/cache/pacman/pkg", "var/log", "etc/pacman.d/hooks", "home/check"):
            (root / path).mkdir(parents=True, exist_ok=True)
        keyring = temporary / "gnupg"
        keyring.mkdir(mode=0o700)
        os.environ["GNUPGHOME"] = str(keyring)
        # Never reuse this automatically generated test key for releases.
        run("gpg", "--batch", "--passphrase", "", "--quick-generate-key",
            "Anthology disposable package test", "ed25519", "sign", "1d", stdout=subprocess.DEVNULL)
        keys = subprocess.check_output(["gpg", "--batch", "--with-colons", "--list-secret-keys"], text=True)
        fingerprint = next(line.split(":")[9] for line in keys.splitlines() if line.startswith("fpr:"))
        host = temporary / "repository"
        publish(host, sorted(initial.glob("*.pkg.tar.zst")), fingerprint)
        configuration = temporary / "pacman.conf"
        configuration.write_text(f"""[options]
RootDir = {root}
DBPath = {root}/var/lib/pacman
CacheDir = {root}/var/cache/pacman/pkg
LogFile = {root}/var/log/pacman.log
HookDir = {root}/etc/pacman.d/hooks
GPGDir = {keyring}
Architecture = {arch}
SigLevel = Required
LocalFileSigLevel = Required
[anthology]
Server = file://{host}/current
""")

        def pacman(*args, success=True):
            command = ["pacman", "--config", str(configuration)]
            if args[0] not in {'-Q', '-T'}:
                command += ['--noconfirm', '--noscriptlet']
            result = subprocess.run(command + list(args))
            assert (result.returncode == 0) == success, "Unexpected pacman result"

        def fixture_package(name, version, provides=(), executable=None):
            path = temporary / f'{name}-{version}-{arch}.pkg.tar'
            metadata = (f'pkgname = {name}\npkgver = {version}\n'
                        f'pkgdesc = Disposable transaction fixture\narch = {arch}\n')
            metadata += ''.join(f'provides = {item}\n' for item in provides)
            with tarfile.open(path, 'w') as archive:
                content = metadata.encode()
                info = tarfile.TarInfo('.PKGINFO')
                info.size = len(content)
                archive.addfile(info, io.BytesIO(content))
                if executable:
                    for name in ['usr/', 'usr/bin/']:
                        info = tarfile.TarInfo(name)
                        info.type = tarfile.DIRTYPE
                        info.mode = 0o755
                        archive.addfile(info)
                    content = executable.encode()
                    info = tarfile.TarInfo('usr/bin/yt-dlp')
                    info.mode = 0o755
                    info.size = len(content)
                    archive.addfile(info, io.BytesIO(content))
            run('gpg', '--batch', '--detach-sign', str(path))
            return path

        # Supply system dependency metadata without installing a system extractor.
        installed = subprocess.check_output(['pacman', '-Q'], text=True).splitlines()
        providers = [name + '=' + version for name, version in (line.split() for line in installed)
                     if name not in {'anthology', 'yt-dlp', 'yt-dlp-nightly', 'yt-dlp-ejs'}]
        # Arch Linux ARM can provide Deno via the upstream binary recipe.
        for name, version in (line.split() for line in installed):
            if name == 'deno-bin':
                providers.append('deno=' + version)
        system = fixture_package('anthology-test-system', '1-1', providers)
        pacman('-U', str(system))
        pacman('-Syy', 'anthology')
        assert not (root / 'usr/bin/yt-dlp').exists()
        stable = fixture_package('yt-dlp', '2026.10.26-1', executable='#!/bin/sh\necho 2026.10.26\n')
        pacman('-U', str(stable))
        library = root / "usr/bin/anthology-library"
        database = root / "home/check/library.sqlite3"
        run(seed, database)
        with sqlite3.connect(database) as db:
            assert db.execute("PRAGMA user_version").fetchone()[0] == 1
        run(library, "status", database)
        with sqlite3.connect(database) as db:
            assert db.execute("PRAGMA user_version").fetchone()[0] == 22
            assert db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='pending_download_deletions'").fetchone()
            assert db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='refresh_checks'").fetchone()
            assert db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='subscription_cursors'").fetchone()
            assert db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='media_contexts'").fetchone()
            assert db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='search_queries'").fetchone()
            assert db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='mcp_mutations'").fetchone()
            assert db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='sidebar_pins'").fetchone()
            columns = {row[1] for row in db.execute("PRAGMA table_info(media)")}
            assert {"music_byline", "video_byline"} <= columns
            assert "failure" in {row[1] for row in db.execute("PRAGMA table_info(download_jobs)")}
            assert {"autoplay_origin", "autoplay_replay", "download_job"} <= {
                row[1] for row in db.execute("PRAGMA table_info(queue_entries)")
            }
            assert db.execute("SELECT name FROM sqlite_master WHERE type='index' AND name='download_job_page'").fetchone()
            assert db.execute("SELECT id FROM likes").fetchall() == [("package-like",)]
            assert db.execute("SELECT enabled,share_history,share_resume FROM sync_meta").fetchone() == (0, 0, 0)
            assert db.execute("SELECT count(*) FROM sync_ops WHERE entity='likes'").fetchone()[0] == 1
        active = (host / "current").readlink()
        invalid = temporary / "invalid"
        invalid.mkdir()
        original = next(initial.glob("anthology-[0-9]*.pkg.tar.zst"))
        replacement = invalid / original.name
        shutil.copy2(original, replacement)
        with replacement.open("ab") as output:
            output.write(b"changed-version-bytes")
        try:
            publish(host, [replacement], fingerprint)
            raise AssertionError("Publisher accepted a changed immutable package")
        except ValueError:
            pass
        try:
            publish(host, [original], "F" * 40)
            raise AssertionError("Publisher accepted an unavailable signing key")
        except subprocess.CalledProcessError:
            pass
        assert (host / "current").readlink() == active
        publish(host, sorted(upgrade.glob("*.pkg.tar.zst")), fingerprint)
        pacman("-Syu")
        result = subprocess.check_output(["pacman", "--config", str(configuration), "-Q", "anthology"], text=True)
        expected = subprocess.check_output(["pacman", "-Qp", str(next(upgrade.glob("anthology-[0-9]*.pkg.tar.zst")))], text=True)
        assert result.strip() == expected.strip(), "pacman -Syu did not install the upgrade"
        pacman('-T', 'yt-dlp=2026.10.26-1')
        run(library, "status", database)
        with sqlite3.connect(database) as db:
            assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
            assert db.execute("SELECT id FROM likes").fetchall() == [("package-like",)]
        # A corrupted repository must never replace installed package state.
        with (host / "current/anthology.db.tar.gz").open("ab") as output:
            output.write(b"tampered")
        pacman("-Syy", success=False)
        pacman("-R", "anthology")
        pacman("-T", "yt-dlp=2026.10.26-1")
        assert database.exists() and not library.exists()
        with sqlite3.connect(database) as db:
            assert db.execute("SELECT id FROM likes").fetchall() == [("package-like",)]
        run("gpgconf", "--kill", "gpg-agent")
    print("Signed install, upgrade, migration, tamper rejection and data-preserving uninstall pass")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("initial", type=Path)
    parser.add_argument("upgrade", type=Path)
    parser.add_argument("--seed", type=Path, required=True)
    args = parser.parse_args()
    if os.geteuid() != 0:
        os.execvp("fakeroot", ["fakeroot", sys.executable, __file__, *sys.argv[1:]])
    transaction(args.initial.resolve(), args.upgrade.resolve(), args.seed.resolve())
