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

## Update dependencies

Keep the manifest in `packaging/flatpak/` aligned with `deno.lock`, the Python wheel sources and the [reviewed nightly](../helpers/music/yt-dlp-nightly.json). Update both Deno architectures together. Flatpak ships the verified yt-dlp zipapp and its EJS solver. It updates through the package and skips the native background updater. After changing pins, rebuild and run the offline tests.

## Before Flathub submission

Replace the local `source` directory entry with a pinned public release archive and its SHA-256. Check app ID ownership, dependency redistribution and the sandbox permissions. Verify the screenshots, run the [Flathub checks](https://docs.flathub.org/docs/for-app-authors/submission/) on both architectures and test a clean installation.
