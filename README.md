<p align="center">
  <img src="data/icons/hicolor/scalable/apps/com.vysp3r.Anthology.svg" alt="" width="80" height="80">
</p>

<h1 align="center">Anthology</h1>

<p align="center">Watch YouTube and listen to YouTube Music in one native Linux app. No account required.</p>

<p align="center">
  <a href="https://github.com/anthology-app/desktop/wiki/Installation">Installation</a> ·
  <a href="https://github.com/anthology-app/desktop/wiki/Home">User guide</a> ·
  <a href="docs/README.md">Developer docs</a> ·
  <a href="https://github.com/anthology-app/desktop/issues">Issue tracker</a> ·
  <a href="LICENSE">GPL-3.0-only</a>
</p>

<table>
  <tr><th width="50%">Video Home</th><th width="50%">Music Home</th></tr>
  <tr>
    <td><img src="assets/screenshots/video-home.png" alt="Spring playing in the floating mini-player over Continue Watching and Watch Again" width="100%"></td>
    <td><img src="assets/screenshots/music-home.png" alt="Music Home with Quick Picks, recently played albums, and a mini-player for Tycho’s A Walk" width="100%"></td>
  </tr>
  <tr><th>Video playback</th><th>Music player</th></tr>
  <tr>
    <td><img src="assets/screenshots/video-player.png" alt="Spring by Blender Studio with playback controls, vote counts, a queue, and suggestions" width="100%"></td>
    <td><img src="assets/screenshots/music-player.png" alt="Tycho’s A Walk in the expanded player with the Up Next queue" width="100%"></td>
  </tr>
</table>

<sub>Demo profile with public videos from <a href="https://www.youtube.com/@BlenderStudio">Blender Studio</a> and music from <a href="https://music.youtube.com/">YouTube Music</a>. Playback history and queues are staged. The video player shows likes and estimated dislikes from the optional <a href="https://returnyoutubedislike.com/">Return YouTube Dislike</a> integration.</sub>

## Features

- Browse channels, follow artists, and keep video and music subscriptions separate.
- Queue videos and songs, resume playback, and control audio from your desktop.
- Save playlists, download videos, and cache music for offline listening.
- Back up your library or sync it with paired Android devices over a LAN or VPN.
- Use keyboard shortcuts, a compact player, and light or dark themes.

Your library and history stay on your device by default. Anthology has no telemetry
and does not import browser cookies. See [privacy and local data](https://github.com/anthology-app/desktop/wiki/Settings-and-Local-Data)
for network settings, optional services, and storage controls.

## Installation

Get the Arch Linux package from [GitHub Releases](https://github.com/anthology-app/desktop/releases)
or [build from source](docs/development.md). Follow the [installation guide](https://github.com/anthology-app/desktop/wiki/Installation)
to verify the download and install it with pacman.

## Development

Anthology uses Vala, GTK 4, and libadwaita. See the [source layout](docs/implementation-plan.md), [Flatpak builds](docs/flatpak.md),
[packaging guide](docs/packaging.md), and [release checklist](docs/releasing.md).
OpenAI Codex has assisted with implementation, documentation, and testing.

## License

[GNU GPL version 3 only](LICENSE). Bundled dependencies retain their upstream licenses and notices. The player shows the [Spring thumbnail](https://www.youtube.com/watch?v=WhWc3b3KhnY) by Blender Animation Studio ([CC BY 4.0](https://studio.blender.org/projects/spring/pages/about/)). Other thumbnails and album covers belong to their respective creators.
