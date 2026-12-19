<p align="center">
  <img src="data/icons/hicolor/scalable/apps/com.vysp3r.Anthology.svg" alt="" width="80" height="80">
</p>

<h1 align="center">Anthology</h1>

<p align="center">Watch YouTube and listen to YouTube Music in one native Linux app. No account required.</p>

<p align="center">
  <a href="docs/guide/Installation.md">Installation</a> ·
  <a href="docs/guide/Home.md">User guide</a> ·
  <a href="docs/development.md">Developer docs</a> ·
  <a href="https://github.com/anthology-app/desktop/issues">Issue tracker</a> ·
  <a href="LICENSE">GPL-3.0-only</a>
</p>

<table>
  <tr><th colspan="2">Video playback</th></tr>
  <tr>
    <td colspan="2"><img src="assets/screenshots/playback.png" alt="Video player with the queue and suggestions beside a mountain landscape" width="100%"></td>
  </tr>
  <tr><th width="50%">Music</th><th width="50%">Library</th></tr>
  <tr>
    <td><img src="assets/screenshots/music.png" alt="Music home with quick picks, mixes, and recently played collections" width="100%"></td>
    <td><img src="assets/screenshots/library.png" alt="Liked videos with search and sorting controls in dark mode" width="100%"></td>
  </tr>
</table>

<sub>Screenshots use fictional titles and original demo artwork.</sub>

## Features

- Browse channels, follow artists, and keep video and music subscriptions separate.
- Queue videos and songs, resume playback, and control audio from your desktop.
- Save playlists, download videos, and cache music for offline listening.
- Back up your library or sync it with paired Android devices over a LAN or VPN.
- Use keyboard shortcuts, a compact player, and light or dark themes.

Your library and history stay on your device by default. Anthology has no telemetry
and does not import browser cookies. See [privacy and local data](docs/guide/Settings-and-Local-Data.md)
for network settings, optional services, and storage controls.

## Installation

Get the Arch Linux package from [GitHub Releases](https://github.com/anthology-app/desktop/releases)
or [build from source](docs/development.md). Follow the [installation guide](docs/guide/Installation.md)
to verify the download and install it with pacman.

## Development

Anthology uses Vala, GTK 4, and libadwaita. See the [source layout](docs/implementation-plan.md),
[packaging guide](docs/packaging.md), and [release checklist](docs/releasing.md).
OpenAI Codex has assisted with implementation, documentation, and testing.

## License

[GNU GPL version 3 only](LICENSE). Bundled dependencies retain their upstream licenses and notices.
