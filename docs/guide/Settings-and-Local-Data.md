# Settings and Local Data

Preferences groups settings into **General**, **Playback**, **Storage**, and **Privacy**, with **Sync** available when configured. Use the search field in Preferences to find a control.

## Navigation and playback

**General** contains **Close to tray** (off by default) and **Video previews on hover** (on by default). Hover a video thumbnail or focus its play button for 200 ms to see silent storyboard frames when available. Leaving the card, hiding it, or turning previews off cancels the preview. Previews respect reduced-motion settings and do not change playback or history. YouTube supplies the images; decoded sheets use a separate 16 MiB memory cache with no preview URLs saved to disk.

Use the header sidebar button or F9 to switch between compact icons and a labeled desktop sidebar. New profiles use labels, and your choice is saved locally. Narrow windows use full-page navigation; choosing a destination returns to content. The expanded music player follows native theme colors.

Opening Preferences starts an offline dependency check. **General → Troubleshooting** shows the Video and Music helper status. Anthology reuses a completed report until it exits. Restart Anthology after changing dependencies to check them again. Closing Preferences cancels an unfinished check. Playback errors can open these details directly.

**Playback → Hardware decoding** is enabled by default. Anthology tries compatible VA-API/NVDEC copy decoders and falls back to software. Turn it off if your graphics driver causes playback problems. This preference is saved locally.

**Playback → Playback memory** independently controls remembering the last video/song and remembering both queues. Both default to on. Disabling queue memory retains only the selected item when last-item memory is enabled; disabling both starts empty next time. Current playback continues, and restored items do not autoplay. Autoplay is off by default and remembered separately for Video and Music.

**Playback → Music playback → Songs to preload** accepts 0–5 songs (default 1). Zero turns preloading off. With caching enabled, upcoming songs use the same cache blocks as foreground playback, one song at a time, up to 20 MiB per preload. With caching disabled, preloads use private temporary files under `$XDG_CACHE_HOME/anthology/preloads`; quitting releases them. Changing the queue releases unused preloads. Completed persistent cache entries remain until cleared or evicted.

Streamed, non-live videos can buffer up to five minutes ahead in private temporary disk storage. Anthology switches to a smaller memory buffer on metered connections, when disk space runs low, or when the disk buffer approaches its 512 MiB target. Usage can go above the target briefly. Disk space is released when playback stops, another item starts, or the app exits. Music, local downloads, and live streams use a smaller playback buffer.

**Playback → Music playback → Normalize music volume** is off by default. Enable it for more consistent song volume, including cached songs and downloads. Videos and live streams keep their original volume; normalization can add a short delay.

## Network

**Preferences → Network → Proxy mode** offers **System settings**, **Direct connection**, and **Custom HTTP proxy**. Custom addresses use `http://host:port`; HTTPS and SOCKS proxy addresses and automatic proxy scripts are unsupported. Optional authentication is stored in the desktop keyring. Internet browsing, playback, artwork, community services, and downloads use the selected routing; Android sync stays on your LAN/VPN.

Choose **Apply** to save the route. Restart ongoing downloads to use the new route. **Test connection** sends a bounded request to YouTube only when selected. Proxy settings and credentials stay on this device and are excluded from sync and portable backups.

## Downloads

**Storage** starts with separate Music and Video download folders, maximum video quality, and saved-file verification, followed by caches and library backup. Video defaults to a 1080p cap; audio uses the best available format without unnecessary transcoding. Changing a folder copies and verifies managed downloads before retiring originals, including across filesystems. Existing destination files and edited downloads are preserved; interrupted moves may leave an extra copy.

New audio downloads default to `$XDG_DATA_HOME/anthology/downloads/music`; video downloads default to `$XDG_DATA_HOME/anthology/downloads/videos`. These normally live under `~/.local/share/anthology`. Existing downloads retain their recorded paths until moved through Preferences.

## Caches

**Storage → Music cache → Cache music while playing** defaults to on. **Maximum cached songs** defaults to 250 and accepts 0–10,000 songs. **Storage → Artwork and metadata → Maximum cached images** defaults to 256 and accepts 0–10,000 images. Both caches remove older unused entries first. Zero disables persistent caching for that cache. Internal byte ceilings also bound storage, so fewer items may fit than the configured count. Audio currently in use can temporarily exceed the song count until released. Older saved MiB preferences seed the new item-count controls on upgrade.

Music playback and caching share HTTP range transfers; seeking reuses verified audio blocks already on disk. Playback checks intact saved audio downloads first, then complete cached songs, before resolving a stream. Unchanged saved downloads reuse successful verification within the app session after checking file identity and modification times; explicit integrity checks still read the complete file. Complete cached songs appear under **Offline → Cached Songs** and can play offline, with Play and Shuffle actions. Unsupported streams and cache failures fall back to ordinary streaming.

Audio blocks and basic song metadata live in `$XDG_CACHE_HOME/anthology/music`, normally `~/.cache/anthology/music`. Stream URLs and request headers stay in memory. **Cached music storage** shows usage and complete-song count. **Clear music cache** removes automatic audio; in-use entries leave the collection immediately and their files disappear once playback releases them. Saved downloads remain separate. Turning caching off stops new writes while complete cached songs remain playable; setting capacity to zero also evicts unused cached audio. Incomplete/corrupt songs are never advertised as offline, and startup discards interrupted partial entries. A second instance holding the cache lock causes ordinary streaming for that session.

Public thumbnails and covers load asynchronously without cookies. Artwork lives in `$XDG_CACHE_HOME/anthology/artwork`, normally `~/.cache/anthology/artwork`. A separate decoded-image cache holds at most 64 images/32 MiB in memory. Images older than seven days remain visible while the app checks for updates. **Artwork storage** shows disk usage; **Clear artwork cache** removes downloaded images. A zero image capacity keeps artwork in memory only. With artwork disk caching enabled, Anthology loads the current cover for desktop media controls even while the window is hidden.

**Metadata cache entries** accepts 128–8192 entries and defaults to 512. Allowances cover Video Home, Music Home, followed channels, followed artists, and older subscription pages, with additional per-creator caps. Home suggestions expire after seven days; followed-feed references can remain cached for up to 90 days within the entry limit. Older pages use a bounded share of that limit, while pages already loaded remain available during browsing.

Subscription refresh times and older-page bookmarks stay local and are excluded from sync and portable backups. Successful refreshes stay fresh for 30 minutes across app restarts. Older-page bookmarks can resume only while their cached pages remain available; they expire after 24 hours and are discarded with an evicted page group. **Clear Browsing Cache** removes cached suggestions, followed feeds, older pages, and their bookmarks and refresh times. It preserves subscriptions, library records, history, downloads, and recommendation feedback. Earlier metadata can remain in the local sync journal for recovery.

## Library backup

Open **Storage → Back up or restore library** to export playlists, follows, likes, and portable preferences to a local JSON file. **Include playback history** is off by default; enable it to include watch/listening history and resume positions. Downloaded media, cache contents, and device-specific paths are excluded.

Restore validates the whole archive and adds missing records while preserving existing playlists, preferences, and positions. Repeating an import does not duplicate playlist occurrences. Cancelling or rejecting an invalid archive keeps the existing library intact. Archives are bounded to 16 MiB. Restart Anthology to apply newly imported preferences. Backups from 0.2.8 preserve the separate Video and Music media types. The portable archive does not replace a full application-data backup for package downgrades or downloaded-media preservation. Backups containing the DeArrow or expanded SponsorBlock preferences require Anthology 0.2.7 or newer to restore; older builds reject the unfamiliar preference keys without changing their library.

## Sync with Android

**Sync → Enable sync** connects paired Android devices over HTTPS on your local network or VPN. Sync, history sharing, and progress sharing are off by default. **Pair device** presents a QR code and a option to copy the pairing code; each code expires after five minutes and works once. **Advanced**, below **Sharing options**, shows a copyable computer address and network selection. **Use a different address** makes that same field editable; switching back restores the detected address and retains your custom value for later. If the preferred sync port is occupied, Anthology chooses an available port and remembers it across restarts. Desktop Anthology must stay running, including in tray mode.

Queues, downloads, download ownership, device paths, and hardware/interface preferences stay local. Incoming progress changes saved library state without interrupting active playback. Use **Disconnect** to revoke a device, or turn sync off to stop accepting connections while retaining local data. See [Sync with Android](Sync-with-Android.md) for privacy, address changes, and recovery.

## Search

The search field shows recent searches when empty and matches liked items and saved playlist titles as you type. Up to 50 submitted searches are kept separately for Video and Music. Use the removal button beside a recent search or **Privacy → Search → Clear search history** to clear both sections. Search history stays on this device and is excluded from sync and portable backups.

**Live search suggestions** is off by default. Enabling it sends partial queries to YouTube after a brief pause with at least two characters. Local matches remain first and available if the provider fails. Pasted links do not request suggestions. **Your Library** queries stay on this device even when live suggestions are enabled.

## Privacy and history

**Privacy → Plays → Pause Playback History** stops recording new plays and positions. **Privacy → Search → Pause Search History** controls new searches separately. Both keep existing entries. **Clear Playback History** removes watch and listening history, saved positions, and queue progress from the library. When sharing is enabled, paired devices clear shared copies at their next sync. Earlier playback activity remains in the local sync journal for recovery, even with sync off.

**Privacy → Local data → Reset recommendations** clears recommendation feedback and cached suggestions for both sections.

**Privacy → Community services** contains SponsorBlock, Return YouTube Dislike, and independent **DeArrow titles** and **DeArrow thumbnails** switches. All community services and additional SponsorBlock options are off by default. They submit no votes or watch telemetry, and unavailable services do not prevent playback.

With **SponsorBlock** enabled, sponsors are skipped automatically. Expand **SponsorBlock categories** to also skip self-promotion, subscribe/like reminders, intros, outros, previews/recaps, hooks/teasers, filler/tangents, or non-music sections in music videos. Filler can remove substantial parts of a video. **Highlight jump button** offers a manual **Jump to highlight** action on the watch page when the community has marked a highlight. Category changes take effect on the current video. SponsorBlock sends a partial video hash to `sponsor.ajay.app`.

**DeArrow titles** replaces video titles with trusted community alternatives. **DeArrow thumbnails** uses community-selected video frames. If the community selects the original, no trusted alternative exists, or a service fails, Anthology keeps the original. The original title remains available in the replacement title's tooltip. Replacements affect display only; saved metadata, queues, and backups retain the originals. Title lookups send a partial video hash to `sponsor.ajay.app`; thumbnail generation sends the video ID and timestamp to `dearrow-thumb.ajay.app`. Requests start for visible cards. Turning the switches off cancels pending requests and restores originals. **Clear artwork cache** removes downloaded replacement images along with other cached artwork.

Cached DeArrow titles appear before a view is shown and remain stable while scrolling. A new lookup reserves the title space until a replacement or the original is ready. The video player shows the current thumbnail during extraction and initial buffering, including cached DeArrow artwork when enabled, and replaces it with video once playback starts.

**Return YouTube Dislike** sends the current video ID to `returnyoutubedislikeapi.com` to show estimated dislike counts.

Clearing history, resetting recommendations, and clearing each cache require confirmation. **About Anthology** in the main menu shows the version, project links, dependency credits, and community-service credits.

## Library and maintenance

The local library is typically at `~/.local/share/anthology/library.sqlite3`. It stores follows, playlists, likes, history, queues, preferences, and download ownership. Anthology 0.2.25 upgrades the desktop library on first launch and preserves saved data and existing Android pairing. Returning to Anthology 0.2.24 or earlier requires restoring a full application-data backup made before upgrading. Quit Anthology before backing up or restoring the data directory. Package removal preserves user data and downloaded files.

Anthology keeps its managed yt-dlp copies in `$XDG_DATA_HOME/anthology/tools`, normally `~/.local/share/anthology/tools`. Background checks keep the active verified copy and one fallback when available, then remove older copies after they are no longer in use.

Quit Anthology before running local maintenance commands:

```bash
anthology-library status
anthology-library pause-history
anthology-library resume-history
anthology-library clear-history
anthology-library clear-cache
```

The command-line pause and resume commands apply to both playback and search history. The clear-cache command clears browsing metadata. Music and artwork have their own controls in Preferences.
