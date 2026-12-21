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

## Update dependencies

Keep the manifest in `packaging/flatpak/` aligned with `deno.lock`, the Python wheel sources and the [reviewed nightly](../helpers/music/yt-dlp-nightly.json). Update both Deno architectures together. Flatpak ships the verified yt-dlp zipapp and its EJS solver. It updates through the package and skips the native background updater. After changing pins, rebuild and run the offline tests.

## Before Flathub submission

Replace the local `source` directory entry with a pinned public release archive and its SHA-256. Check app ID ownership, dependency redistribution and the sandbox permissions. Verify the screenshots, run the [Flathub checks](https://docs.flathub.org/docs/for-app-authors/submission/) on both architectures and test a clean installation.
