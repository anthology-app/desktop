# Native packaging

Anthology distributes x86_64 and aarch64 Arch packages through [GitHub Releases](https://github.com/anthology-app/desktop/releases). See [installation](https://github.com/anthology-app/desktop/wiki/Installation), [release maintenance](releasing.md) and [GitHub Actions](https://github.com/anthology-app/desktop/actions).

## Package contents

The `anthology` package contains the GTK application, `anthology-library`, desktop metadata, the music helper and its private Python dependencies, and the locked YouTube.js browsing helper. Deno, Python, FFmpeg, Mutagen, and GnuPG remain system dependencies. Anthology manages yt-dlp itself, so a fresh pacman install needs only the Anthology package and its regular system dependencies.

Anthology downloads the reviewed official yt-dlp nightly zipapp from GitHub when the welcome guide's optional download is selected or an operation first needs extraction. The zipapp includes the matching EJS scripts and runs with system Python. Anthology checks the SHA-256 and reported version before activating it under `$XDG_DATA_HOME/anthology/tools`, normally `~/.local/share/anthology/tools`. User yt-dlp configuration, plugins, and remote challenge components stay disabled.

The welcome download prefers the latest reviewed version on the update branch. After an extraction request, Anthology can check the branch in the background at most once every six hours using its proxy settings. It uses the cached extractor while the check and any new download run. The app verifies the new version against upstream's signed checksum list and keeps one verified fallback. Background checks remove older copies once no running extractor uses them. Startup, browsing without extraction, and dependency checks leave the update feed idle.

The native launchers are installed under `/usr/lib/anthology`. The video launcher uses system Deno 2.9.8 or later within 2.x, with npm and remote module resolution disabled. Deno may create removable analysis caches under `$DENO_DIR` or `$XDG_CACHE_HOME/deno`. Private Python wheels are architecture independent and are installed under `/usr/lib/anthology/python`. A plain development `meson install` alone does not supply the packaged helper dependencies.

After upgrading to a release with app-managed extraction, you can remove a previously installed `yt-dlp-nightly` package if you no longer use its system command. Existing system yt-dlp installations can coexist with Anthology.

## Repeatable builds

Use an updated disposable Arch Linux x86_64 or Arch Linux ARM aarch64 environment with CPython 3.14. Never run `packaging/ci/build.sh` on a personal machine: it is a root-only container/VM provisioner. It creates its build user, installs the resulting packages, and runs a transaction check in a separate temporary root. The GitHub Actions workflow provisions its disposable Arch container before running it.

From a clean, committed checkout:

```sh
python packaging/prepare.py build-packages
```

This creates `anthology/PKGBUILD` and its application source archive. SHA-256 checks cover the source archive, private Python wheels, and supplementary dependency notices. npm integrity checks use `deno.lock`. `--worktree` allows local development inputs. Release CI requires a clean Git tree.

For a clean chroot, install `devtools`, create a base with [mkarchroot](https://man.archlinux.org/man/mkarchroot.1.en), and build with [makechrootpkg](https://man.archlinux.org/man/makechrootpkg.1.en):

```sh
anthology_chroot=/absolute/path/to/anthology-chroot
sudo mkarchroot "$anthology_chroot/root" base-devel
cd build-packages/anthology
makepkg --verifysource
makechrootpkg -c -r "$anthology_chroot"
```

Verify sources explicitly because makechrootpkg skips integrity checks by default. Dependency acquisition and JavaScript bundling need network access. Routine Meson tests use fixtures.

The package removes Python bytecode and local pip provenance files, and retains bundled dependency license notices. Anthology is licensed under `GPL-3.0-only`; the package installs `LICENSE` under `/usr/share/licenses/anthology`. Bundled dependencies retain their upstream licenses.

## GitHub Actions

`.github/workflows/packages.yml` runs Desktop CI on pull requests to main, main pushes, version tags and manual dispatches. The [Flatpak checks](flatpak.md) run separately on both architectures. Only Arch packages and their supporting files go to GitHub Releases. Disposable Arch containers run the offline suite, installed helper checks, temporary signed pacman transaction tests and Wayland UI tests. The test signing key is disposable. GitHub release assets are unsigned. A downstream pacman repository can sign the unchanged package and its databases with its own key. Verify that key separately before trusting the repository.

The x86_64 build uses the Arch base image. The native ARM64 job verifies the [Arch Linux ARM archive](https://archlinuxarm.org/about/downloads) against the pinned distribution key before importing it into Docker. If Deno is missing it builds [deno-bin](../packaging/arch/deno-bin/PKGBUILD) from the checksummed upstream runtime. Both builds test installation, upgrades and removal. The Wayland suite runs on x86_64.

Only a pushed version tag matching Meson can create a draft after both Arch jobs and the Wayland tests pass. The draft job alone has write access. It compares the build inputs across architectures, verifies both checksums and attaches the two packages, `SHA256SUMS`, original `PKGBUILD`, `SRCINFO` and matching source archive. A retry adds missing files to an existing draft and refuses to replace different bytes or modify a published release.

### Updating the reviewed nightly

Before creating or pushing an Anthology release, compare the [extractor update branch](https://github.com/anthology-app/desktop/tree/extractor-updates) and the [packaged fallback](../helpers/music/yt-dlp-nightly.json) with the [latest official nightly](https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/latest). A reviewed update can go live on the branch independently of an app release.

Download `yt-dlp`, `SHA2-256SUMS`, and `SHA2-256SUMS.sig` for the same nightly into an assets directory. Test playback with supported Deno and the bundled EJS, then generate `yt-dlp.json` in a checkout of `extractor-updates`:

```sh
python packaging/prepare-extractor-feed.py VERSION /path/to/assets /path/to/extractor-updates/yt-dlp.json
```

The script verifies the upstream signature, zipapp checksum, reported version, and presence of the EJS solver. Commit and push `yt-dlp.json` to `extractor-updates`. Clients trust the upstream key packaged in `helpers/music/yt-dlp-signing-key.gpg` with fingerprint `AC0CBBE6848D6A873464AF4E57CF65933B5A7581`. Review any upstream key change before shipping a replacement. When updating the packaged fallback for an app release, carry the preceding reviewed version and checksum into `previous`.

The public feed must remain readable without credentials. If it is unavailable, the app can still use the packaged manifest and verified cached versions.

## Library upgrades

The current native library schema is 22. It extends shared schema 9 with device-local download cleanup, refresh checks, failure backoff, feed validators, and bounded older-upload pagination checkpoints. Schema 13 rebuilds Video discovery caches through the provider's Shorts filter. Schema 14 preserves separate Music and Video media types for the same YouTube identity. Schema 15 adds bounded, device-local search history. Schema 16 defers journaling new browsing catalog identities until a portable reference requires them. Schema 17 stores bounded, device-local retry receipts for MCP batch edits. Schema 18 records local download failure categories and adds indexes for paged download lists. Schema 19 records which Music queue entries belong to an autoplay run. Schema 20 stores device-local sidebar pins. Schema 21 records when each paired device completes a sync. Earlier connection timestamps are kept. Schema 22 records the explicitly selected download for each saved queue entry. Android continues to use sync protocol 1.

New versions migrate libraries automatically and preserve saved data and existing pairing. Libraries that have not enabled sync retain its disabled default. Quit Anthology and back up the application data directory before testing package downgrades. Schema 16 and later require a desktop build that can publish cached catalog rows when they become eligible to sync. Package removal preserves user data. The disposable transaction check seeds a schema-1 library, verifies migration to the current schema and its local tables, and confirms saved likes survive with sync and activity sharing disabled.

Versions 0.2.31 through 0.2.33 use the same library format as 0.2.30. Switching between these versions requires no database conversion.

Version 0.2.30 upgrades the desktop library to schema 22 and preserves existing queues and Android pairing. Keep a full application-data backup from before upgrading if you may return to 0.2.29 or earlier.

Version 0.2.25 upgrades the desktop library to schema 20. Sidebar pins are stored on the device and are excluded from sync and portable backups. Keep a full application-data backup from before upgrading if you may return to 0.2.24 or earlier.

Version 0.2.18 upgrades the desktop library to schema 19. Older queue entries are kept as manual entries because earlier versions did not record which tracks autoplay added. Keep a full application-data backup from before upgrading if you may return to 0.2.17 or earlier.

Version 0.2.17 upgrades the desktop library to schema 18. Existing Android pairing continues to work. Keep a full application-data backup from before upgrading if you may return to 0.2.16 or earlier.

Version 0.2.15 upgrades the desktop library to schema 16. Existing Android pairing continues to work. Keep a full application-data backup from before upgrading if you may return to 0.2.14 or an earlier desktop version.

Version 0.2.14 introduces the device-local search history table. Existing libraries migrate automatically and Android pairing remains compatible. Version 0.2.13 and earlier cannot open an upgraded library; retain a full application-data backup from before upgrading if you may need to return to one of those versions.

Version 0.2.0 introduces schema 9 and optional Desktop–Android sync; see [pairing and recovery](sync.md). The portable backup tool in Preferences exports normalized library records and safe preferences, with optional history; it excludes downloads, device-specific paths, caches, credentials, and sync host keys. Restore merges missing records into the running library. Keep a separate full application-data and media backup when testing package downgrades.

Version 0.2.8 upgrades the native library to schema 14 while retaining sync protocol 1 and existing Android pairing. Builds through 0.2.7 cannot open the upgraded library. Portable backups preserve the independent Video and Music media types; retain a full application-data backup before testing a downgrade.

Released version 0.2.7 uses native schema 12 and sync protocol 1, so existing 0.2.6 libraries and Android pairing remain compatible. Portable backups containing the new DeArrow or SponsorBlock preferences require 0.2.7 or newer for restore; older builds reject the unfamiliar preference keys without changing their library.

## Installed validation tools

`python packaging/check-installed.py` exercises both installed helpers with an empty HOME/current directory and system executables from `/usr/local/bin:/usr/bin`. Deno analysis caches may be created, but npm dependencies must not be downloaded. `--root /staged/root` checks extracted package contents. The installed-layout `build/tests/check-installed` executable uses the app's real Vala provider; its arguments are `video|music capabilities` or, explicitly contacting the service, `video video_search Beethoven`.

`packaging/check-sandbox.sh STAGED_ROOT EXECUTABLE [ARGS...]` uses bubblewrap to expose system dependencies plus the staged `/usr`, an empty HOME, and desktop sockets while hiding the checkout and virtual environment. It is a validation environment, not a security boundary against the desktop session. Use the installed-layout `test-application-live --live` for public browsing/playback checks and the fixture UI executable for offline theme/focus checks. `dbus-run-session -- python packaging/measure.py /usr/bin/anthology --seconds 10` measures the empty-library application's CPU/RSS/threads and graceful shutdown; it does not benchmark playback, network workloads, or total desktop portal memory.
