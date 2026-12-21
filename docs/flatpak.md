# Flatpak development builds

Desktop CI builds and checks Anthology on native x86_64 and aarch64 runners. The bundles are available as GitHub Actions artifacts for seven days. GitHub Releases carries the Arch packages only.

## Build and test

Use a Git checkout on either architecture. Install Flatpak and add Flathub for your user, then run these commands from the repository root.

```bash
flatpak remote-add --user --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo
flatpak install --user flathub org.flatpak.Builder org.gnome.Platform//51 org.gnome.Sdk//51
bash packaging/flatpak/build.sh
flatpak install --user "build-flatpak/com.vysp3r.Anthology-$(flatpak --default-arch).flatpak"
flatpak run com.vysp3r.Anthology
```

The script stages tracked working tree files, including local edits. Add new source files to Git before building. Builder downloads checksummed dependencies and compiles without network access. It caches dependencies in `build-flatpak/`. Pass `--disable-download` to reuse a complete cache. The script tests both helpers and starts the CLI in the GNOME Platform runtime with networking disabled.

The build enables libmpv VA-API support for both Wayland and X11. The GNOME SDK needs the pinned libXpresent module to build X11 support. No new sandbox permissions are required. Verify **Playback Statistics** on each available display backend with a known supported clip. A successful build alone does not establish which decoder ran.

Test playback, keyboard navigation, file selection, downloads, and desktop controls on a real desktop. The sandbox has network, audio, graphics, Wayland, fallback X11 and tray access. It uses file chooser portals and has no general home directory grant. Data lives under `~/.var/app/com.vysp3r.Anthology/`, separate from the Arch installation. Remove the test build with `flatpak uninstall --user com.vysp3r.Anthology` to keep this data.

## Wayland copy decoding

[mpv 0.42 standalone VA-API](https://github.com/mpv-player/mpv/blob/v0.42.0/video/vaapi.c) could use X11 in this build but lacked a standalone Wayland connection. With the [fallback X11 permission](https://docs.flatpak.org/en/latest/sandbox-permissions.html) and only Wayland available, the AV1 switch probe observed direct VA-API followed by software when requesting copy mode. The original XWayland-only run passed. The packaged patch opens a separate [Wayland connection](https://wayland.freedesktop.org/docs/html/apb.html) for [libva](https://github.com/intel/libva/blob/master/va/wayland/va_wayland.h) and releases it with the decoder. It leaves the GTK display and sandbox permissions alone. Recheck the patch against upstream when changing mpv.

Two x86_64 builds from cached, checksum-pinned inputs with the same SOURCE_DATE_EPOCH and separate Builder state directories produced identical files and OSTree app and debug commits. Both passed offline CLI and helper checks. The staged Platform 51 runtime with the Mesa GL extension passed direct → copy → software → direct on the same physical AMD host under both Wayland and XWayland. These were separate socket tests, using a measurement binary compiled against the pre-cleanup SDK tree.

To reproduce, use the [generated AV1 clip](gpu.md#offline-comparison). Build the measurement target before Builder cleanup removes headers. In the example below, `dev` is a checkout of Builder's build-anthology stage, `app` is the finished build directory and `source` is its staged project tree. Use absolute paths.

```bash
bench=$(mktemp -d)
flatpak build --unshare=network --bind-mount=/run/source="$source" --bind-mount=/run/bench="$bench" "$dev" \
  sh -ec 'meson setup /run/bench /run/source --prefix=/app --libexecdir=lib -Dinstalled_helpers=true -Dflatpak=true --buildtype=release
          ninja -C /run/bench tests/measure-playback'
flatpak build --runtime --unshare=network --device=dri --socket=wayland --env=WAYLAND_DISPLAY="$WAYLAND_DISPLAY" \
  --bind-mount=/run/bench="$bench" --bind-mount=/run/av1.mp4="$dir/av1.mp4" "$app" \
  /run/bench/tests/measure-playback --verify-switch vaapi /run/av1.mp4
```

For a one-off X11 test replace the Wayland socket and environment arguments with `--socket=x11 --share=ipc --env=GDK_BACKEND=x11`. Running this on a Wayland desktop exercises XWayland.

### Standalone device review

The [upstream standalone display list](https://github.com/mpv-player/mpv/blob/master/video/vaapi.c) still contained DRM, Win32 and X11 at review time (file blob `d0e514949358f5d400a0c0977dff6c87be6c9cad`). The [bundled patch](https://github.com/anthology-app/desktop/blob/61cd3b1/packaging/flatpak/mpv-vaapi-copy-wayland.patch) adds a Wayland candidate ahead of that list. The x86_64 build enabled VA-API for Wayland and X11 and disabled the standalone DRM backend. The patch does not set a render node.

With `WAYLAND_DISPLAY` set and no inherited `WAYLAND_SOCKET`, the patch opens a new display. Connection failure or a null result from `vaGetDisplayWl` leaves the next candidate available. The latter also disconnects the new display immediately. If VA initialization itself fails, mpv calls `vaTerminate`, disconnects the native display and ends this device probe. On success, the AV device's final unref calls `free_device_ref`, which terminates VA before disconnecting the display. These failure paths were checked by inspection.

In an X11-only session the Wayland candidate is skipped. If both sockets are exposed, standalone probing can try Wayland even when GTK uses X11. The display chosen by libva can differ from GTK's render device. A successful decoder name alone does not establish device identity or cross-device DMA-BUF support.

### Independent build checks

The follow-up used a tracked source snapshot based on `10fdfd7` with the reliability changes, excluding unrelated local edits. The final video card width and search scroll fixes and later fixture and report edits were outside this snapshot. Both x86_64 builds used GNOME SDK and Platform 51, Builder 1.4.12 and separate empty build, state and export directories. All 23 applicable cached source files matched the manifest checksums. The Platform was staged in a disposable [Flatpak installation](https://docs.flatpak.org/en/latest/flatpak-command-reference.html#environment) under a temporary directory.

The two file trees matched. The Builder epoch option alone left different OSTree commit times despite identical content checksums. Re-exporting with the same `SOURCE_DATE_EPOCH` in the Builder environment produced identical application and debug commits. Rebuilding the application from the updated source in both independent caches confirmed the match. The rebuilt application commit was `dcc9ef947c4f29975dcdcdc19d534e30baf401728324dff63dc76b35dcf88edb` and the debug commit was `3d1423c3ad91a226c0b8af8cec83bfd9e384104f3ced4c8fbed9e5c3f1317dfd`.

Both rebuilt trees passed offline CLI and installed helper checks, desktop file validation and offline AppStream validation. AppStream noted the uppercase letters in the existing ID. Both exported the scalable, symbolic and 32×32 icons. The Platform resolved all shared libraries for both application executables, Deno and libmpv. Each staged app started with networking disabled, a disposable profile, a private session bus and an isolated headless Wayland display. Both saved the first-run welcome setting and exited successfully through the quit action.

Two bundles made from the matching clean exports with Flatpak 1.18.6 differed at one byte in the [static delta timestamp](https://github.com/ostreedev/ostree/blob/v2026.6/src/libostree/ostree-repo-static-delta-compilation.c#L1507-L1513). Each was 41,411,512 bytes. The timestamps differed by 42 seconds. The exported commits are reproducible under these conditions, but the bundle hashes differ.

For a repeat, stage the tracked files as in [the build wrapper](https://github.com/anthology-app/desktop/blob/61cd3b1/packaging/flatpak/build.sh). Put the manifest beside the staged `source` directory. Use absolute paths for `manifest`, `cache` (the populated Builder state directory) and an empty `work` directory. The command assumes the SDK, Platform and matching GL extension are available.

```bash
set -euo pipefail
export SOURCE_DATE_EPOCH=1797870899
for run in a b; do
  mkdir -p "$work/$run/state"
  cp -a "$cache/downloads" "$work/$run/state/"
  (
    cd "$work/$run"
    flatpak run --unshare=network --filesystem="$work" --filesystem="$(dirname "$manifest")":ro \
      --env=SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" \
      org.flatpak.Builder --disable-download --state-dir=state --repo=repo \
      --override-source-date-epoch="$SOURCE_DATE_EPOCH" app "$manifest"
    flatpak build --runtime --readonly --unshare=network app anthology --help
    flatpak build --runtime --readonly --unshare=network \
      --bind-mount=/run/check-installed.py="$(dirname "$manifest")/source/packaging/check-installed.py" \
      app python3 /run/check-installed.py --flatpak
    desktop-file-validate app/export/share/applications/com.vysp3r.Anthology.desktop
    ostree --repo=repo rev-parse app/com.vysp3r.Anthology/x86_64/master
    ostree --repo=repo rev-parse runtime/com.vysp3r.Anthology.Debug/x86_64/master
  )
done
diff -qr "$work/a/app/files" "$work/b/app/files"
```

The switch test used the [six-second AV1 clip](gpu.md#offline-comparison), the staged Platform and Mesa GL extension 26.2.8 with DRI, networking disabled and null audio. The display server ran on a private headless Sway output. XWayland ran inside that private compositor. Each row reports advancing playhead seconds after the indicated decoder was observed within one load.

| Exposed socket | Direct VA-API | VA-API copy | Software | Direct VA-API again |
| --- | ---: | ---: | ---: | ---: |
| Wayland only | 0.267 | 0.550 | 0.817 | 1.100 |
| X11 only via XWayland | 0.300 | 0.567 | 0.833 | 1.117 |

These are physical GPU checks with virtual outputs. The driver emitted a RADV conformance warning. Native Xorg, aarch64, multi-vendor offload and physical display transitions remain unverified. The application permissions are unchanged.

## Update dependencies

Keep the manifest in `packaging/flatpak/` aligned with `deno.lock`, the Python wheel sources and the [reviewed nightly](../helpers/music/yt-dlp-nightly.json). Update both Deno architectures together. Flatpak ships the verified yt-dlp zipapp and its EJS solver. It updates through the package and skips the native background updater. After changing pins, rebuild and run the offline tests.

## Before Flathub submission

Replace the local `source` directory entry with a pinned public release archive and its SHA-256. Check app ID ownership, dependency redistribution and the sandbox permissions. Verify the screenshots, run the [Flathub checks](https://docs.flathub.org/docs/for-app-authors/submission/) on both architectures and test a clean installation.
