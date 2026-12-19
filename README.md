# Anthology

<p align="center">
  <img src="data/icons/hicolor/scalable/apps/com.vysp3r.Anthology.svg" alt="Anthology icon" width="128">
</p>

<p align="center">
  Watch YouTube and listen to YouTube Music in one native Linux app. No account required.
</p>

<p align="center">
  <a href="LICENSE">
    <img alt="License: GPL-3.0-only" src="https://img.shields.io/badge/License-GPL--3.0--only-blue?style=flat-square">
  </a>
  <img alt="Built with GTK4 and libadwaita" src="https://img.shields.io/badge/GTK4-libadwaita-3584e4?style=flat-square">
  <img alt="Written in Vala" src="https://img.shields.io/badge/Language-Vala-9141ac?style=flat-square">
</p>

<p align="center">
  <a href="https://github.com/anthology-app/desktop/releases">Releases</a>
  ·
  <a href="https://github.com/anthology-app/desktop/issues">Issue tracker</a>
  ·
  <a href="docs/guide/Home.md">User guide</a>
  ·
  <a href="docs/development.md">Development</a>
</p>

Your library stays on your device by default: subscriptions, follows, playlists, likes, history, and downloaded media. Optional encrypted sync connects your Android devices to the running desktop app over a LAN or VPN. Anthology has no telemetry, Google login, or cookie import. Browsing, playback, downloads, and optional community features contact their respective services. With artwork caching enabled, Anthology loads the current cover for desktop media controls even while the window is hidden.

## Features

- Separate Video and Music browsing, with artist, album, and channel pages.
- Local subscriptions, follows, likes, playlists, history, search, and recommendations.
- Background playback, editable queues, radio, Autoplay, shuffle, repeat, and resume positions.
- Video quality, subtitles, hardware decoding, theater mode, and optional SponsorBlock and dislike estimates.
- Offline music caching and individual or playlist downloads, with artwork for cached songs and downloaded media.
- Portable library backup and optional encrypted Desktop–Android sync.
- Public link sharing, including video timestamps.
- Adaptive GTK/libadwaita interface, light/dark appearance, keyboard controls, MPRIS, and tray integration.

## Installation

Download the x86_64 Arch Linux or CachyOS package and `SHA256SUMS` from [GitHub Releases](https://github.com/anthology-app/desktop/releases) when available. Follow the [installation guide](docs/guide/Installation.md) to verify and install the package or [build from source](docs/development.md).

Launch **Anthology** from your application menu or run `anthology`. The welcome guide offers to download yt-dlp. You can close the guide at any time and let Anthology download it when playback or a download first needs it. Anthology gets later yt-dlp updates in the background. Press **F1** for help with setup, playback, and shortcuts. [Native packaging](docs/packaging.md)

## Documentation

- [User guide](docs/guide/User-Guide.md): navigation, playback, queues, libraries, and downloads.
- [Settings and local data](docs/guide/Settings-and-Local-Data.md): privacy, caches, storage, and preferences.
- [Troubleshooting](docs/guide/Troubleshooting.md).
- [Sync with Android](docs/sync.md): pairing, privacy controls, host availability, and recovery.
- [Development guide](docs/development.md): source builds, dependencies, tests, and translations.
- [Implementation reference](docs/implementation-plan.md): source layout, design contracts, and remaining validation.
- [Native packaging](docs/packaging.md) and [release maintenance](docs/releasing.md).

## Development

Follow the [development guide](docs/development.md) to install dependencies, build, and run tests. Report bugs and feature requests in the [issue tracker](https://github.com/anthology-app/desktop/issues). Code, testing, and translation contributions are welcome.

## AI-assisted development

OpenAI Codex has assisted with implementation, documentation, and testing. Project direction and release decisions remain with the maintainer.

## License

[GNU GPL version 3](LICENSE) (`GPL-3.0-only`). Bundled dependencies retain their upstream licenses and notices.
