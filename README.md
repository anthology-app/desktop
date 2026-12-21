<p align="center">
  <img src="data/icons/hicolor/scalable/apps/com.vysp3r.Anthology.svg" alt="" width="80" height="80">
</p>

<h1 align="center">Anthology</h1>

<p align="center">A privacy-focused YouTube and YouTube Music client for Linux.</p>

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
    <td><img src="docs/screenshots/video-home.png" alt="Spring playing in the floating mini-player over Continue Watching and Watch Again" width="100%"></td>
    <td><img src="docs/screenshots/music-home.png" alt="Music Home with Quick Picks, recently played albums, and a mini-player for Tycho’s A Walk" width="100%"></td>
  </tr>
  <tr><th>Video playback</th><th>Music player</th></tr>
  <tr>
    <td><img src="docs/screenshots/video-player.png" alt="Spring by Blender Studio with playback controls, vote counts, a queue, and suggestions" width="100%"></td>
    <td><img src="docs/screenshots/music-player.png" alt="Tycho’s A Walk in the expanded player with the Up Next queue" width="100%"></td>
  </tr>
</table>

<sub>Demo profile with public videos from <a href="https://www.youtube.com/@BlenderStudio">Blender Studio</a> and music from <a href="https://music.youtube.com/">YouTube Music</a>. Playback history and queues are staged.</sub>

## Features

Watch YouTube and listen to YouTube Music without a Google account. Anthology keeps your library and history on your device by default, with no telemetry or browser cookie imports.

### Video and music

- Search YouTube, YouTube Music, or your local library. Paste a link to open it directly.
- Watch videos and live streams in Theater Mode, fullscreen, or a floating mini-player.
- Adjust video quality and playback speed, turn on subtitles, jump to chapters, and read comments.
- Start a radio station from a song, shuffle your Favorites Mix, or find new music with Discovery Mix.
- Manage separate video and music queues, choose what plays next, and resume where you left off.

### Library and offline playback

- Subscribe to channels, follow artists, and pin creators and playlists to the sidebar.
- Create and reorder your own playlists or save a public playlist and refresh it on demand.
- Download videos, audio, or entire playlists. Cache songs automatically as you listen.
- Back up and restore your library or [sync with Android](https://github.com/anthology-app/desktop/wiki/Sync-with-Android) over a local network or VPN.

### Desktop and privacy

- Use [keyboard shortcuts](https://github.com/anthology-app/desktop/wiki/Desktop-Controls#keyboard-shortcuts), desktop media controls, and light or dark themes.
- Keep playback and downloads running in the system tray on supported desktops.
- Pause or clear search and playback history independently. Live YouTube suggestions are off by default.
- Configure an HTTP proxy or use your system’s network settings.
- Open **Playback Statistics** to check the active decoder, video resolution, buffering and dropped frames. The player tries direct GPU decoding when compatible and can fall back to copy-based or software decoding.
- Connect a client to the optional [local MCP server](docs/development.md#local-mcp-server). Access starts read-only. Allow playback control, library changes, downloads and history separately.

### Optional community services

These services are off by default. See [what each service receives](https://github.com/anthology-app/desktop/wiki/Settings-and-Local-Data#optional-community-services) before enabling it.

- **SponsorBlock** marks segments on the timeline. Choose automatic skipping, a manual prompt or neither for each category. You can undo a skip or jump to a highlight.
- **DeArrow** offers community titles and thumbnails. Choose **Show Original Metadata** in a video’s menu to switch back temporarily.
- **Return YouTube Dislike** shows estimated dislike counts.

## License

[GPL-3.0-only](LICENSE). See the [asset attribution](docs/ATTRIBUTION.md) and [third-party dependencies](docs/DEPENDENCIES.md).
