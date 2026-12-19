# Troubleshooting

### Startup reports a non-C locale error

Upgrade to version 0.1.1 or newer for the locale startup fix.

If an older preview package reports `Non-C locale detected` and cannot open the player, launch it temporarily with:

```bash
LC_ALL=C.UTF-8 anthology
```

The startup fix sets only the numeric locale to `C` before GTK and libmpv initialize, preserving the other locale categories. It does not require resetting your library.

### Search or playback fails

Check your network connection and retry. Public content can be removed, restricted, or unavailable without an account, and upstream service changes can affect extraction. For a source build, confirm that the helper dependencies and system Deno meet the [development guide](../../docs/development.md). Include the operation and fixed diagnostic message when reporting an issue; omit private URLs and personal data.

Open **Preferences → General → Troubleshooting** to see the Video and Music helper status. Anthology checks dependencies offline when Preferences opens and reuses the report until it exits. Restart Anthology after updating dependencies. A certificate or proxy error points to the connection settings. Audio or video output errors point to the playback device or graphics support. Use **Retry Playback** after correcting the cause.

Choose **Run Check** under **Preferences → General → Troubleshooting → Public Playback Check** to resolve and play a short public YouTube sample silently through the current proxy settings. The check may download yt-dlp on first use. **Cancel** stops the check. The report distinguishes dependency, provider, and stream playback problems.

Anthology 0.2.21 and later download their yt-dlp executable from GitHub. If the first download fails, check GitHub access and Anthology’s proxy settings, then retry playback. Later extractor updates run in the background and keep a verified fallback when available.

Version 0.1.11 fixes a loading failure caused by videos with unusually large subtitle metadata. Upgrade if an earlier version fails to open an otherwise available video.

### Video disappears after resizing or fullscreen

Upgrade to Anthology 0.2.5 or newer. It preserves the video renderer across narrow/wide layout changes and fullscreen transitions, including paused frames.

### Video stutters with hardware decoding

Turn off **Preferences → Playback → Hardware decoding** and retry. Automatic mode uses compatible VA-API/NVDEC copy decoders with a software fallback, but driver behavior can vary. Include whether disabling hardware decoding helped when reporting the issue.

### Subtitles or seeking are unavailable

Subtitle access depends on the public service endpoints. Live streams do not offer seeking or remembered playback positions. Recordings support these controls when the media and backend provide them.

### Closing the window quits instead of hiding it

Enable **Close to tray** and confirm your desktop has an active StatusNotifierItem tray host. Anthology restores a hidden window if that host disappears.

### A download fails or a playlist does not refresh

Check the error on the download row. Correct the connection, storage, or permission issue and choose **Retry Download**. Failed, partial, private, or inconsistent playlist responses preserve the last saved snapshot. Recognized unavailable entries are handled conservatively to protect existing files.

### Cached songs are missing or playback is online

Only complete, verified songs appear in **Offline → Cached Songs**. Interrupted partial audio is discarded on restart. Check **Preferences → Storage → Music cache** for the enabled switch, song capacity, and usage. A zero capacity evicts unused automatic audio. Saved downloads are separate and take precedence. Unsupported streams or an unavailable cache fall back to ordinary streaming.

### Subscriptions look unchanged or older uploads stop loading

Subscriptions shows cached uploads immediately and checks for new ones in the background. Successful checks remain fresh for 30 minutes, including after restarting, so reopening the page may show the same saved content without another request. Use the heading's refresh control when needed. Channel listings can be temporarily unavailable; Anthology keeps saved uploads and retries through its shared browsing provider. After failed requests, wait before retrying; repeated clicks do not remove the cooldown.

Near the bottom of **Video → Subscriptions**, choose **Load older uploads** to continue. Automatic older loading pauses after a batch contains only already-loaded or empty results, and changing filters or leaving the page cancels a pending load. Use **Try again** after a loading error. Saved bookmarks can expire or be evicted with their cached pages, so a later visit may need to reload earlier pages. **Clear Browsing Cache** removes the cached feed and bookmarks while keeping your subscriptions and saved library content.

### An older package cannot open the library

Anthology 0.2.25 upgrades the desktop library on first launch and preserves saved data and existing Android pairing. Returning to Anthology 0.2.24 or earlier requires restoring a full application-data backup made before upgrading. Quit Anthology before backing up or restoring the data directory.

### Package updates

Check [GitHub Releases](https://github.com/anthology-app/desktop/releases) for a newer package. Follow [Installation](Installation.md) to upgrade or remove the previous pacman repository configuration.
