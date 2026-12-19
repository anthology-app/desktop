# Installation

### Native packages

For x86_64 Arch Linux or CachyOS, download the Anthology `.pkg.tar.zst` and `SHA256SUMS` from the same [GitHub release](https://github.com/anthology-app/desktop/releases). If no package is available, [build from source](../development.md). While the project is private, sign in with an account that has repository access.

If you previously used the dedicated pacman repository, remove its `[anthology]` section from `/etc/pacman.conf`. Leave your installed app and local data in place.

Use a fresh directory containing only those two downloads. Update the system and verify the checksum before installing. Stop if verification fails.

```bash
sudo pacman -Syu
sha256sum --check SHA256SUMS && sudo pacman -U ./anthology-*.pkg.tar.zst
```

Repeat these steps for each new release. Pacman installs system dependencies. The checksum checks file integrity and does not provide a package signature.

Anthology 0.2.25 upgrades the desktop library on first launch and preserves saved data and existing Android pairing. Returning to Anthology 0.2.24 or earlier requires restoring a full application-data backup made before upgrading. Quit Anthology before backing up or restoring the data directory. For backup details, see [Settings and local data](Settings-and-Local-Data.md#library-and-maintenance).

Launch Anthology from your application menu or run:

```bash
anthology
```

The welcome screen offers **Set Up Playback** to download yt-dlp from GitHub. Choose **Do This Later** to let Anthology set it up when playback or a download first needs it. The app updates yt-dlp in the background. [Native packaging](../../docs/packaging.md)

### Build from source

A development build requires Vala, Meson, Ninja, GTK4, libadwaita, libmpv, Python, and the pinned helper dependencies. Follow the [development guide](../../docs/development.md) for dependency versions, setup, and local launch commands.

### Removal and local data

`sudo pacman -Rns anthology` removes the app while preserving your library, caches, and downloaded media. For optional manual cleanup, quit Anthology and review the application data and cache directories listed in [Settings and local data](Settings-and-Local-Data.md). The default downloads live inside the application data directory; deleting that directory also deletes those files. Back up anything you want to keep. Downloads in custom folders outside it remain.

## Downgrading from Desktop 0.2.30

Desktop 0.2.30 upgrades the local library and preserves existing Android pairing. If you may return to Desktop 0.2.29 or earlier, quit Anthology and back up its application data before upgrading. Restore that backup before opening the older version.
