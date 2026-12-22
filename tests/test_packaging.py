import base64
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("prepare", ROOT / "packaging/prepare.py")
prepare = importlib.util.module_from_spec(spec)
spec.loader.exec_module(prepare)


class PackagingTests(unittest.TestCase):
    def test_flatpak_wayland_copy_decoder_inputs(self):
        manifest = json.loads((ROOT / "packaging/flatpak/com.vysp3r.Anthology.json").read_text())
        args = manifest["finish-args"]
        self.assertTrue({"--device=dri", "--socket=wayland", "--socket=fallback-x11"}.issubset(args))
        self.assertNotIn("--socket=x11", args)
        self.assertNotIn("--device=all", args)
        mpv = next(module for module in manifest["modules"] if module["name"] == "mpv")
        self.assertIn("-Dvaapi-wayland=enabled", mpv["config-opts"])
        self.assertIn("-Dvaapi-x11=enabled", mpv["config-opts"])
        # The pinned mpv lacks a standalone Wayland display for vaapi-copy.
        patch = "packaging/flatpak/mpv-vaapi-copy-wayland.patch"
        self.assertIn({"type": "patch", "path": "source/" + patch}, mpv["sources"])
        self.assertTrue((ROOT / patch).is_file())

    def test_installed_documentation_links(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["bash", "packaging/install-docs.sh", directory], cwd=ROOT, check=True)
            for page in root.rglob("*.md"):
                for url in re.findall(r'(?:\]\(|(?:src|href)=")([^")\s]+)', page.read_text()):
                    if "://" in url or url.startswith("#"):
                        continue
                    target = (page.parent / url.split("#")[0]).resolve()
                    self.assertTrue(target.is_relative_to(root) and target.exists(), f"{page}: {url}")

    def test_flatpak_sources_match_reviewed_pins(self):
        manifest = json.loads((ROOT / "packaging/flatpak/com.vysp3r.Anthology.json").read_text())
        modules = {module["name"]: module["sources"] for module in manifest["modules"]}
        music = {source["url"]: source["sha256"] for source in modules["music-dependencies"]}
        pin = json.loads((ROOT / "helpers/music/yt-dlp-nightly.json").read_text())
        url = "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/" + pin["version"] + "/yt-dlp"
        self.assertEqual(music[url], pin["sha256"])
        for wheel in json.loads((ROOT / "packaging/python-sources.json").read_text()):
            self.assertEqual(music[wheel["url"]], wheel["sha256"])
        js = {s["dest"]: s["sha512"] for s in modules["anthology"] if "sha512" in s}
        lock = json.loads((ROOT / "deno.lock").read_text())
        expected = {"node_modules/" + spec.rsplit("@", 1)[0]: base64.b64decode(row["integrity"].removeprefix("sha512-")).hex()
                    for spec, row in lock["npm"].items()}
        self.assertEqual(js, expected)
        self.assertEqual({arch for source in modules["deno"] for arch in source.get("only-arches", [])},
                         {"x86_64", "aarch64"})

    def test_every_runtime_pin_has_an_immutable_source(self):
        pins = dict(line.strip().split("==") for line in (ROOT / "helpers/requirements.lock").read_text().splitlines() if line.strip())
        pins.pop("meson")
        pins.pop("ninja")
        sources = json.loads((ROOT / "packaging/python-sources.json").read_text())
        self.assertEqual({r["name"]: r["version"] for r in sources}, pins)
        for row in sources:
            self.assertTrue(row["filename"].endswith("-none-any.whl"))
            self.assertTrue(row["url"].startswith("https://files.pythonhosted.org/packages/"))
            self.assertTrue(row["url"].endswith("/" + row["filename"]))
            self.assertRegex(row["sha256"], r"^[a-f0-9]{64}$")

    @unittest.skipUnless((ROOT / ".git").exists(), "Source archive already prepared; Git checkout required")
    def test_repeatable_package_inputs_and_private_paths(self):
        # Source tarballs must be identical for the same checkout and omit
        # developer runtimes, caches, databases and Git authentication state.
        with tempfile.TemporaryDirectory() as directory:
            first = Path(directory) / "first"
            second = Path(directory) / "second"
            version = prepare.prepare(first, worktree=True)
            prepare.prepare(second, worktree=True)
            self.assertEqual({p.name for p in first.iterdir()}, {"anthology"})
            tar_name = f"anthology-{version}.tar.gz"
            self.assertEqual((first / "anthology" / tar_name).read_bytes(),
                             (second / "anthology" / tar_name).read_bytes())
            for folder in first.iterdir():
                recipe = (folder / "PKGBUILD").read_text()
                self.assertNotRegex(recipe, r"@[A-Z_]+@")
                subprocess.run(["bash", "-n", str(folder / "PKGBUILD")], check=True)
            with tarfile.open(first / "anthology" / tar_name) as archive:
                names = archive.getnames()
            for name in names:
                parts = Path(name).parts[1:]
                self.assertFalse(any(p in {".git", ".venv", ".tools", ".cache", "node_modules", "__pycache__"} for p in parts))
                self.assertFalse(parts[0].startswith("build"))
            recipe = (first / "anthology/PKGBUILD").read_text()
            self.assertIn(hashlib.sha256((first / "anthology" / tar_name).read_bytes()).hexdigest(), recipe)
            self.assertIn("arch=('x86_64' 'aarch64')", recipe)
            self.assertIn("'deno>=2.9.8'", recipe)
            self.assertNotIn("'yt-dlp-nightly>=", recipe)
            self.assertNotIn("'yt-dlp-ejs=", recipe)
            self.assertIn("helpers/music/yt-dlp-nightly.json", recipe)
            self.assertIn(f"anthology-{version}/helpers/music/yt-dlp-nightly.json", names)
            self.assertNotIn("anthology-deno", recipe)
            self.assertNotIn("anthology-yt-dlp", recipe)
            self.assertNotIn("denort", recipe)

    def test_installed_music_reports_managed_extractor_without_network(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            shutil.copytree(ROOT / "helpers/music", root / "music",
                            ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
            metadata = root / "python/ytmusicapi-1.12.3.dist-info"
            metadata.mkdir(parents=True)
            (metadata / "METADATA").write_text("Name: ytmusicapi\nVersion: 1.12.3\n")
            launcher = root / "anthology-music"
            shutil.copyfile(ROOT / "packaging/anthology-music", launcher)
            launcher.chmod(0o755)
            binaries = root / "bin"
            binaries.mkdir()
            for name, version in [("deno", "deno 2.10.0 (stable)"), ("yt-dlp", "ignored-system-extractor")]:
                executable = binaries / name
                executable.write_text("#!/bin/sh\n"
                                      "test -z \"${PYTHONPATH:-}${PYTHONHOME:-}\" || exit 1\n"
                                      f"printf '%s\\n' '{version}'\n")
                executable.chmod(0o755)
            environment = dict(os.environ, PATH=str(binaries) + ":/usr/bin",
                               PYTHONPATH="/private/provider/modules", PYTHONHOME="/invalid", XDG_DATA_HOME=str(root / "data"))
            request = {"version": 1, "id": "external-tools", "operation": "capabilities", "params": {}}
            result = subprocess.run([str(launcher)], input=json.dumps(request) + "\n", text=True,
                                    capture_output=True, env=environment, cwd=root, check=True, timeout=10)
            response = json.loads(result.stdout)
            self.assertTrue(response["ok"], response)
            pin = json.loads((root / "music/yt-dlp-nightly.json").read_text())
            self.assertEqual(response["result"]["versions"]["yt-dlp"], pin["version"])
            self.assertTrue(response["result"]["extractor_pending"])
            self.assertFalse((root / "data").exists())
            self.assertEqual(result.stderr, "")


if __name__ == "__main__":
    unittest.main()
