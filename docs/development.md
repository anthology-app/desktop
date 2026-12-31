# Development

Anthology uses Vala, GTK4, libadwaita, libmpv, and a local SQLite library. Python handles YouTube Music and invokes the app-managed yt-dlp nightly for extraction; Deno runs the YouTube.js browsing helper. Development builds locate helpers in the source checkout, while native packages use private installed helpers.

## Dependencies

| Component | Minimum or pinned version |
| --- | --- |
| Vala | 0.56 |
| Meson / Ninja | Meson 1.2 or newer; tested tools are also pinned in the Python lockfile |
| GLib/GIO | 2.74 |
| JSON-GLib | 1.6 |
| SQLite | 3.35 |
| GTK4 | 4.12 |
| libadwaita | 1.5 |
| libsoup | 3.0 |
| GnuTLS / libsecret / libqrencode | 3.7 / 0.20 / 4.1 |
| libmpv client API | 2.5, supplied by mpv 0.41 or newer |
| libepoxy | 1.5 |
| Python | 3.11 or newer for the music helper and yt-dlp; packaged binary wheels target CPython 3.14 |
| Deno | 2.9.8 or newer within 2.x |
| YouTube.js | 18.3.0, locked with its npm dependencies in `deno.lock` |
| ytmusicapi | 1.12.3 |
| yt-dlp / EJS | Reviewed nightly with bundled EJS, downloaded during optional welcome setup or first extraction on native builds, bundled in [Flatpak builds](flatpak.md) |

A C compiler, pkg-config, gettext, desktop-file-utils, FFmpeg, GnuPG, and D-Bus are also required. Offline desktop tests use `dbus-run-session`.

On Arch Linux ARM (aarch64), [install Deno separately](https://github.com/anthology-app/desktop/wiki/Installation#deno-on-arch-linux-arm) if unavailable and omit `deno` from the following command.

On an up-to-date Arch Linux system, install the native build dependencies with the following command.

```bash
sudo pacman -Syu --needed base-devel git vala meson ninja pkgconf glib2 json-glib sqlite \
  python deno gtk4 libadwaita libsoup3 gnutls libsecret qrencode mpv libepoxy ffmpeg python-mutagen gettext desktop-file-utils gnupg dbus
```

## Setup and launch

From the repository root:

```bash
python -m venv .venv
. .venv/bin/activate
export DENO_DIR="$PWD/.cache/deno"
python -m pip install -r helpers/requirements.lock
deno install --frozen --entrypoint helpers/video/main.js
meson setup build
meson compile -C build
meson test -C build --no-suite ui --print-errorlogs
GDK_BACKEND=wayland build/src/anthology
```

Setup needs network access. Routine tests use fixtures and controlled subprocesses. Development helper commands use `--cached-only --frozen`, and yt-dlp uses its bundled EJS scripts with remote components disabled. Keep the virtual environment active and system Deno on PATH. Set `XDG_DATA_HOME` to a temporary directory for an isolated library and tools directory. Direct invocations of `helpers/music/main.py` can pass `--managed-extractor` to use the app-managed nightly, as the app and native probes do.

Meson remembers the Python interpreter selected at setup. If an existing build was configured before activating `.venv`, use a fresh build directory from the activated environment; activating it later does not replace the cached interpreter. Missing `ytmusicapi` during tests can indicate this mismatch.

Core, UI, and storage code compile into shared internal static libraries; the application and fixture executables link the same objects. Use a fresh build directory when changing the Python environment.

Opening Preferences automatically checks playback dependencies. **General → Troubleshooting** shows the Video and Music helper rows, including the cached or reviewed yt-dlp version. The offline report stays in memory until Anthology exits. Closing Preferences cancels an unfinished check and reopening it retries.

Choose **Run Check** under **Public Playback Check** to resolve and play a short public YouTube sample silently through the current proxy configuration. It can download yt-dlp on first use. **Cancel** stops the check. The result distinguishes dependency, provider, and stream failures using redacted diagnostics.

For a backend-only build:

```bash
meson setup build-backend -Dnative_app=false -Dplayback_experiment=false
meson compile -C build-backend
meson test -C build-backend --print-errorlogs
```

Plain `meson install` does not bundle helper dependencies. Follow [native packaging](packaging.md) to build an installed application with `-Dinstalled_helpers=true` and package-owned helper assets.

## Local MCP server

See the [MCP tools, resources and access guide](mcp.md) for the full interface. In Anthology, open **Preferences → Privacy → MCP Server** and turn on **Enable MCP Server**. The switch defaults to off and is saved on this computer. Anthology must be running while the client uses it. Turning off the switch disconnects clients immediately. Reconnect the client after enabling the server again.

Use **Copy Connection Command** to get the command for your build. **Help** explains how to add it as a local stdio server in an MCP client.

From the OpenCode workspace where you want Anthology available, run the following commands. For a development build, replace `anthology` with the absolute path to `build/src/anthology`. [OpenCode MCP documentation](https://opencode.ai/docs/mcp-servers/)

```bash
opencode mcp add anthology -- anthology --mcp
opencode mcp list
```

New and existing servers without a saved access choice start in **Read Only**. All clients share one device-local policy. Changing it closes existing sessions and cancels their pending requests. Reconnect and refresh discovery after changing permissions. This policy and the enable switch are excluded from portable backups.

| Access | Effect |
| --- | --- |
| Read Only | Public search, browsing and metadata, local likes, playlists and follows, playback state, queues and enabled community information |
| Playback Control | Adds transport, queue changes, radio, chapters, captions and quality selection |
| Full Access | Adds library edits, download management and history |
| Custom | Expand Permissions to grant each of the four capabilities independently |

With Full Access, the client can search YouTube and YouTube Music, browse public collections and creators, control playback and radio, edit queues and playlists, manage likes and follows, read viewing and listening history, and manage downloads. Requests run through the desktop app's existing providers and library. Searches from MCP are excluded from search history. Downloads use the configured folders. `list_downloads` reads directly from the library and returns `next_offset` while more jobs remain, regardless of which rows the desktop has loaded.

For requests such as “play French rap,” use `play_personalized`. Anthology looks for a relevant liked, saved, or repeatedly played song. If it checks YouTube Music search, it also requires local taste evidence before choosing a result. A weak match returns `needs_seed`. Ask for a favorite artist or song and pass an approved song as `seed_id`. Once a song starts, related picks load in the background. `recommend_music` previews picks with reasons, and `music_feedback` dismisses a song or hides a specific artist. Pausing playback history excludes history from this ranking. Ranking uses the local library, and remote related lookups receive one public seed ID.

`search_library` finds titles and artist credits across local playlists, liked tracks, playback history and downloads. `edit_queue_bulk` and `edit_playlist_bulk` accept up to 50 ordered track IDs and return occurrence IDs. Reuse the same `request_id` UUID with identical arguments when retrying. Anthology keeps up to 2,048 receipts on this device for 24 hours. `search`, `browse`, and playlist entry pages return an opaque `next_cursor` when more results are available.

`media_details` accepts a public YouTube link or ID and returns metadata and chapter timestamps with jump links.

Clients that support MCP resource subscriptions can listen for changes to `anthology://playback`, `anthology://queue/music`, `anthology://queue/video`, `anthology://library/music`, `anthology://library/video`, `anthology://playlist/{playlist_id}` or, with download permission, `anthology://downloads`. Use a playlist UUID from the library. Resource reads return a current snapshot or the first page of each collection. Use the existing list tools to page through the rest.

Any MCP client running as your desktop user can connect while the switch is on. The connection uses stdio and a same-user Unix socket. Clients can send tool results, including library and history results, to their model providers. App preferences and device pairing stay in Anthology.

## Tests

Routine tests use recorded fixtures, generated media, and temporary libraries. Meson's default test setup uses `GIO_USE_VFS=local` so disposable files do not send metadata requests to the desktop GVfs daemon. Set it explicitly for direct runs of individual test binaries. They need no public network access, but artwork decoding, the private D-Bus session, and local HTTP/HTTPS fixtures require subprocess and loopback socket access. Test registration and timeouts live in [`tests/meson.build`](https://github.com/anthology-app/desktop/blob/main/tests/meson.build).

Run `ANTHOLOGY_MCP_BENCHMARK=1 build/tests/test-mcp build/src/anthology` to measure end-to-end MCP latency. The fixture reads a 10,000-entry playlist and searches its local titles while a simulated cold provider request is pending, then measures warm responses through the shared provider cache.

The same fixture measures concurrent sync, playlist refresh, download reconciliation, and playback checkpoints with `ANTHOLOGY_LIBRARY_TIMINGS=1`. [Library contention measurements](storage-measurement.md)

### Desktop fixtures

Use Sway and `wtype` to run desktop checks without taking keyboard focus from the active desktop. A separate build keeps ordinary offline runs windowless.

```bash
meson setup build-ui -Dui_tests=true
meson compile -C build-ui
bash packaging/ci/wayland.sh meson test -C build-ui --suite ui --print-errorlogs
bash packaging/ci/wayland.sh env ANTHOLOGY_UI_CHECK=motion build-ui/tests/test-application
```

The wrapper creates a private runtime directory, virtual keyboard, 2800 × 1440 headless output and session bus. By default it uses software GL. See [private GPU measurements](gpu.md#paired-follow-up-with-independent-processes) for opt-in hardware checks. Running these fixtures directly on a desktop presents windows and changes focus.

The suite checks keyboard focus, navigation, startup locales, narrow/wide light/dark layouts, and video rendering through resize, fullscreen and reparenting. The private suite defaults to `GTK_A11Y=none`. Accessibility checks need a separate registry and `GTK_A11Y=atspi` inside the private session.

Other useful values include `sidebar`, `loading`, `user-flows`, `music-layout`, and `video-layout`; the full list is in `tests/meson.build`. Set `ANTHOLOGY_UI_SCREENSHOTS` to an existing temporary directory to capture synthetic fixture views, then attach relevant images to the pull request or release.

With UI tests enabled, `meson test -C build --print-errorlogs` runs both offline and desktop checks. Use `--no-suite ui` for routine checks without application windows.

### Live checks

These commands contact public services:

```bash
python tests/live_probes.py --live build/src/anthology-probe
python tests/live_pagination.py --live
GDK_BACKEND=wayland build/tests/test-application-live --live
build/tests/test-library-live --live
build/tests/test-downloads-live --live
```

An isolated Music fallback check accepts a public song ID and plays a three-second sample with audio and video output disabled:

```bash
build/tests/test-music-fallback --live PUBLIC_SONG_ID
```

The application check uses temporary state for browsing, playback, and restart/resume; the download check inspects full public samples with FFprobe. Public content and provider changes can cause failures. Register these checks with `meson configure build -Dlive_probes=true`, run `meson test -C build --suite live --print-errorlogs`, then restore `-Dlive_probes=false` for routine development.

## Loading and refreshes

Followed Artists and Subscriptions show the local creator strip before loading songs or uploads. A category switch retains one model per nonempty library category, up to 500 results and 1,000 creators per model. The pane restores the filter, sort and scroll position while it checks the latest data. A targeted change can discard a saved model. Playlists fetch 100 matching playable entries at a time. Filtering, Play and Shuffle still cover the whole playlist. Queues and playlists share a limit of 100,000 entries.

Undo keeps a temporary copy of the removed track’s metadata and artist credits while the playlist is open. The restored occurrence gets a fresh UUID because sync permanently retires deleted occurrence IDs. Other copies of the same track retain their identities.

The desktop stores up to 32 normalized first pages for artists, albums, channels and public playlists in the local library, each limited to 128 KiB. Public playlist pages expire after five minutes and other detail pages after 30 minutes. Reading a page does not extend its lifetime. Clear the metadata cache to delete the snapshots. They are excluded from backup and sync. Searches, comments, related items, subsequent page requests and playback resolutions are excluded from this persistent cache.

Subscriptions open from the local metadata cache and merge new uploads by video ID, ordered by publication time. Successful checks stay fresh for 30 minutes across app restarts. Refreshes keep existing content visible, prioritize the selected library mode, and publish each channel independently. Unsubscribing removes the channel's feed references and refresh state; an in-flight response can only commit against the same follow occurrence.

Video subscriptions refresh through the YouTube browsing provider. Each refresh requests the latest channel page and merges uploads into the local cache, retaining older saved entries. Manual refresh invalidates the cached provider response so the next request checks for new uploads.

Saving a YouTube playlist schedules that playlist immediately. Its first import shows a loading indicator and updates the open page when the complete snapshot arrives. Actual failures offer Try Again; refreshing an existing playlist keeps its saved items playable.

Local playlist covers combine up to four distinct song covers, ranked by play count in the playlist's Video or Music section. Ties and unplayed songs use playlist order. A single cover fills the artwork; empty playlists use a placeholder. The same selection appears in the library, playlist details, and Home, and updates when playback history changes.

Native schema 14 keeps the media type separately for Video and Music, so a channel refresh cannot change a saved song into video playback. Existing song metadata in the local sync journal repairs the Music type during migration when available. The per-section interpretation stays device-local and portable backups preserve it; protocol 1 is unchanged.

Both queue views use virtualized lists. Transport state changes retain model objects and bound controls, including keyboard focus.

In-memory playback queues can outlive catalog rows removed by browsing-cache cleanup. Playback restores missing metadata by canonical media ID before saving positions or persisting those entries, preserving queue occurrence IDs and history/startup preferences. Healthy position checkpoints inspect only the current track.

The watch page shows **Chapters** when chapter data is available. If a video opens without playback metadata, such as a downloaded video, the watch page requests public chapter data in the background. Scroll the chapter list horizontally and activate an entry to seek.

Search keeps up to 50 submitted queries per section on this device. An empty field shows recent searches; typed input also matches liked and saved playlist titles. Local results rank case-insensitive exact matches before prefixes and other substrings, then use search frequency and recency. Up to eight suggestions show their source; individual recent searches can be removed there, and Preferences → Privacy → Search clears both sections. Search history is excluded from sync and portable backups. Pausing history stops new plays, searches, and progress checkpoints while retaining previous history/progress and explicit watch-state edits.

The search field stays editable on the results page. Choose **Your Library** to search likes, history, playlists, playlist entries, and downloads using the same local search as MCP. The library scope sends no query to a provider and does not add it to public search suggestions.

Live YouTube suggestions are off by default. Enabling them sends partial queries after about 350 ms of settled input, with at least two characters. Local matches appear first; the eight-row list reserves up to three slots for unique provider suggestions, then fills unused space from either source. Empty or failed provider results preserve the local matches. Editing or leaving search cancels obsolete requests, and pasted links are excluded. Schema 15 adds only the device-local search table.

The main menu’s Help dialog (F1) covers playback setup, browsing, downloads, privacy, Android sync, MCP clients, and keyboard shortcuts. The welcome screen offers **Set Up Playback** and **Do This Later**. The first playback or download that needs yt-dlp sets it up after a skip. Open **Take the Tour** in Help to revisit the guide. The Wayland fixtures cover Help in light and dark layouts and exercise skipping, cancellation, and retry in playback setup.

**Offline** is available in Video and Music. **Downloads** lists saved audio and video files and supports filtering the whole collection by job state. **Cached Songs** lists temporary copies that may be removed by the cache when space is needed. A stream that has yet to save its first audio block uses no cache slot.

**Download Playlist** checks existing copies and retries missing or failed jobs, including jobs shared with other playlists. Changing the format or quality keeps the previous copy of each track until the replacement succeeds. This can require temporary space for both copies. Shared and individually saved files keep their own owners.

Music videos in the Music section prefer an eligible video download and can play a saved audio-only copy when no suitable video is available. Explicit selections in Downloads still use the selected file. If a folder move is interrupted, the next folder change includes files already moved by Anthology.

Library destinations without a saved view show placeholders until local results arrive. Placeholders pulse while visible and stay still when system animations are disabled. Playlist imports show track placeholders after 180 ms if the list is empty. Refreshes keep existing rows visible. Library and Downloads show a delayed progress indicator for slower reads and paging.

Refresh notifications received during a read are reconciled after it finishes, so per-channel updates cannot repeatedly cancel the initial Subscriptions load. Cached relative publication labels are recalculated from the saved publication time when items load.

Music playback tries an alternate recording only after YouTube explicitly requires age confirmation. It searches at most ten video results and tries at most two official recordings with the same artist IDs, normalized title, and duration within two percent or three seconds, whichever is smaller. Different versions and known clean/explicit mismatches are excluded. Discovery and alternative extraction share a 20-second deadline and cancel with the playback selection. Video playback and downloads retain their requested recording.

Successful alternative IDs remain in the local metadata cache for 24 hours; exhausted lookups remain for one hour. Explicit Retry refreshes an exhausted lookup, and clearing the metadata cache removes both kinds of entry. Stream URLs stay in memory. Playback history, queue entries, covers, and song titles retain the original song identity. An alternative that becomes unavailable triggers a fresh lookup within the same two-candidate bound.

Unchanged downloaded files reuse a successful full verification within the current process after checking their device, inode, size, permissions, mtime, and ctime. Explicit integrity checks, publication, relocation, and deletion still perform full hashes.

The schema-13 upgrade clears existing Video subscription and Home metadata once: old RSS entries cannot distinguish Shorts from regular uploads. Channel refresh checks and older-page bookmarks reset so filtered provider pages rebuild the cache immediately. Subscriptions, saved playlists, likes, history, queues, downloads, and Music caches remain intact. Browsing filters explicit Shorts endpoints, renderer types, and thumbnail badges; duration and title text do not determine whether a video is a Short.

Music cache startup checks manifests and audio file sizes. Cached Songs lists complete entries from the in-memory block inventory and checks files in the background. Audio blocks are verified before playback consumes them; successful hashes remain valid only while the file identity, size, permissions, and nanosecond modification/change times remain unchanged. Missing or corrupt blocks invalidate their cached song.

Artwork writes update a local usage and access-order index and evict excess entries immediately. A single maintenance pass after a burst of writes reconciles the directory; explicit cache maintenance still scans it.

Video hover previews begin after a 200 ms dwell on a visible card or keyboard focus, with warm decoded sheets shown immediately. The Deno helper reads public storyboard metadata through YouTube.js without yt-dlp or playback extraction. Identical requests share work; leaving, disabling previews, or disabling animations stops the preview. Sheets remain in a bounded memory cache, and unavailable previews leave the thumbnail visible. Preferences → General → Video browsing controls this feature.

Home shares the subscription refresh schedule. Browsing requests share two slots, with at least 250 ms between starts. Automatic refresh and live suggestions use at most one slot. Explicit requests are served first, and an explicit request for an already queued background result promotes the shared work. Each priority uses FIFO ordering. Slot release and cancellation wake queued requests directly, and a single timer enforces request spacing. Identical requests share work and return independent results. Cached responses are limited to 64 entries and 4 MiB. Channel and artist metadata stays warm for 30 minutes, while searches, related items, top comments, and playlist pages use five minutes. Failures receive exponential cooldowns. Stream extraction has its own playback path. Local recommendation ranking hydrates candidates and their creator signals in two bounded database queries.

Feed entries remain eligible for up to 90 days within the configured metadata count limit; fair per-creator trimming prevents one refreshed channel from evicting every other channel. Clear metadata cache also clears persisted refresh checks. Refresh state and cached provider responses are device-local and excluded from sync and portable backups.

Video subscriptions also load older uploads on demand. Cached rows appear first. A downward scroll near the end, or the keyboard-accessible **Load older uploads** button, requests at most two channel pages through the shared browsing budget. Channels with the newest loaded date boundary continue first. Requests use at most 50 entries per page (fewer with a small cache budget), deduplicate by video ID, and preserve the visible card's position as results merge. Filters and alternate sorts operate on loaded uploads; they do not trigger automatic archive scans. An empty or duplicate-only batch stops automatic paging until the user explicitly continues. Leaving the page, changing filters/categories, unsubscribing, and shutdown cancel pending older loads.

Older pages reserve up to one quarter of the configured metadata entry limit, with the other cache groups sharing the remainder while that space is in use. Only complete retained page prefixes advance a durable channel bookmark. Whole-group eviction, invalid/expired bookmarks, and unsubscribe remove the associated prefix together, so reopening never resumes beyond an evicted gap. Bookmarks expire after 24 hours and remain device-local. During browsing, up to 2,000 loaded owner/video rows stay available even if their disk references are evicted; a channel also has a 100-page safety bound per visit. Expired provider cursors restart once within the two-request batch limit. Repeated or incomplete continuations stop that channel for the visit without recording a complete archive. Clearing metadata cache also clears these prefixes and bookmarks.

Desktop lifecycle checks are separate:

```bash
dbus-run-session -- python tests/live_desktop.py --no-host
python tests/live_desktop.py --live
```

The no-host check is offline. The live check requires Hyprland/Quickshell, uses public samples and temporary state, and controls Anthology. Close an existing Anthology instance first. Physical input, screen readers, suspend/resume, audio-device changes, and real network outages require hands-on validation; see [remaining validation](implementation-plan.md#remaining-validation).

## Provider probes

Run from the repository root with the development environment active:

```bash
build/src/anthology-probe video capabilities
build/src/anthology-probe music capabilities
build/src/anthology-probe video video_search 'Beethoven'
build/src/anthology-probe video related dQw4w9WgXcQ
build/src/anthology-probe video video_playlist PLBCF2DAC6FFB574DE
build/src/anthology-probe music music_search 'Beethoven'
build/src/anthology-probe music artist PUBLIC_ARTIST_BROWSE_ID
build/src/anthology-probe music album PUBLIC_ALBUM_BROWSE_ID
build/src/anthology-probe music music_playlist PUBLIC_PLAYLIST_ID
build/src/anthology-probe resolve resolve_video dQw4w9WgXcQ
build/src/anthology-probe resolve resolve_music dQw4w9WgXcQ
build/src/anthology-probe resolve resolve_live CURRENT_PUBLIC_LIVE_VIDEO_ID
```

Replace uppercase placeholders with public service IDs. Capability checks are offline; browsing and resolution contact the providers. Commands print fixed summaries rather than provider responses or expiring stream URLs. Each request owns a child-process session, bounds protocol output to 4 MiB, and normally has a 45-second deadline. Cancellation stops owned helper groups and reaps the direct process.

The [helper protocol](helper-protocol.md) describes normalized results, errors, continuations, progress, and process ownership. Saved mirrors apply only complete, successful snapshots. Repeated cursors, hidden items, partial responses, and safety limits preserve existing data.

The application accepts canonical public links through the search field or command line:

```bash
build/src/anthology 'https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=30s'
meson test -C build 'YouTube links and timestamps' --print-errorlogs
```

Opening a supported link contacts the provider. Parser and startup fixtures reject unsupported links locally without network access.

## Playback and download harnesses

Build the optional GTK/libmpv experiment with:

```bash
meson configure build -Dplayback_experiment=true
meson compile -C build
GDK_BACKEND=wayland build/src/anthology-playback-probe video dQw4w9WgXcQ
GDK_BACKEND=wayland build/src/anthology-playback-probe music dQw4w9WgXcQ
```

The harness supports `--check`, `--check-local-subtitle`, and `--check-shutdown`. A synthetic subtitle proves rendering without claiming public captions are available. `python tests/live_playback.py --live build/src` runs the optional playback/download experiment.

The standalone download probe saves 1–30 second clips in an existing destination:

```bash
build/src/anthology-download-probe download_video dQw4w9WgXcQ /tmp 5
build/src/anthology-download-probe download_music dQw4w9WgXcQ /tmp 5
```

Production full downloads use the persistent manager. The development probe has no ownership database; abrupt termination can leave a private `.anthology-*` staging directory for explicit cleanup.

Set `ANTHOLOGY_PLAYBACK_TIMING=1` when launching the app to log time spent saving the previous position, selecting media in the library, checking local files and preloads, resolving through the helper, saving metadata, and opening the native player. The playback-ready stage records the backend restart signal. Video can also report the first new frame rendered to the GTK surface. The same opt-in trace reports buffering duration and seconds ahead, early endings, stalled playback, failure categories and automatic quality changes. It omits titles, media IDs and URLs.

When switching between Video and Music during active playback, Anthology resolves an uncached stream before saving the outgoing position and stopping the player. In a timing trace, `helper-resolution` can therefore precede `previous-position-saved`. Pressing Pause during extraction cancels the switch and pauses the current item. Video retains completed preloads for upcoming songs without starting new music downloads. On resume, mpv receives a file-specific start offset.

Preferences → Playback → Music playback offers **Normalize music volume**, off by default. Non-live songs, including cached and downloaded playback, use an optional libmpv loudness filter targeting −16 LUFS; videos and live streams do not use it. Normalization can add a short delay. An unavailable filter disables the setting and reports a fixed message while ordinary playback remains available.

Music Now Playing uses larger artwork and an accent sampled from its displayed cover, with artist and album navigation when metadata is available. Visible artwork reuses warm decoded textures immediately. Use **Cancel** while opening or reconnecting to stop the pending playback. Video controls stay visible during buffering and keyboard interaction. On narrow video windows, the timeline shows elapsed and total time above the transport controls.

Likes and follows show pending feedback while saving. Their completion toast offers Undo for the exact saved operation; a later local or synced change takes precedence. Toasts retain keyboard focus and display service titles as plain text.

Streamed, non-live video can read up to five minutes ahead when disk buffering is available on an unmetered connection. libmpv uses immediately unlinked temporary files and limits packet metadata to 64 MiB ahead and 8 MiB behind. Anthology samples the combined temporary file sizes for video and separate audio, allows up to a 512 MiB target, and reserves 1 GiB of free filesystem space. It starts switching to the 20-second memory buffer before reaching the target to allow for packets written between samples. Actual disk use can briefly exceed the target and existing temporary packets remain available until the media is closed. Metered connections, low disk space, unavailable temporary storage or filesystem measurements, Music, local downloads, and live streams use the smaller memory buffer. Streamed HTTP media uses ranges of up to 4 MiB in mpv's curl driver and in FFmpeg builds with range sizing support. For on-demand video, Anthology prefers FFmpeg when it supports bounded requests. This choice applies only to the current entry. FFmpeg can retry disconnected reads and HTTP 5xx responses with a two-second delay limit and up to two retries on builds supporting the retry count. HTTP 403 responses remain eligible for fresh extraction.

The seek bar fills ahead of the playhead using mpv's main demuxer cache duration. For separate video and audio streams this shows video availability. Audio can still run out independently.

Open **Playback Statistics** in the main menu to inspect cached libmpv properties while playing. The dialog refreshes once a second while visible. **Use Copy-Based Decoding** bypasses direct interop for this session. Disabling hardware decoding in Preferences still takes precedence. See the [GPU benchmark and compatibility notes](gpu.md). The existing yt-dlp height limit and combined-stream recovery remain in force. The GPU path uses the selected stream’s codec and libmpv’s runtime support.

GTK selects the display backend by default. The commands below explicitly select Wayland for a local decoding comparison with null audio. See the [reliability report](reliability.md) to compare fresh processes, test decoder switches, or select X11 for one invocation.

```bash
ffmpeg -hide_banner -loglevel error -nostdin -f lavfi -i testsrc2=size=1920x1080:rate=30 \
  -t 12 -an -c:v libx264 -threads 4 -preset fast -crf 20 -movflags +faststart -y /tmp/anthology-playback-benchmark.mp4
GDK_BACKEND=wayland build/tests/measure-playback --compare /tmp/anthology-playback-benchmark.mp4
GDK_BACKEND=wayland python tests/measure_playback_network.py build/tests/measure-playback \
  /tmp/anthology-playback-benchmark.mp4 --kib-per-second 256 --response-delay-ms 450
```

The benchmark reports time to the first rendered frame, time paused for buffering, CPU time, the active decoder, and renderer and decoder frame drops as JSON. The network run serves byte ranges over loopback and measures recovery after a seek to 70% of the clip. It records byte ranges, delivery rate, delay and optional stalls. The [controlled HTTP report](loopback-validation.md) distinguishes restart from advancing playback and lists the reproducible scenarios. Previous [measurement data](playback-measurement.json) is specific to one machine and run.

The audit ran the 1920 × 1080, 30 fps, 12-second fixture above on Weston with software GL rendering and null audio. The visible video surface was 960 × 501. The HTTP fixture served ten byte-range requests across both decoder runs at 256 KiB/s with a 450 ms delay before each response body. The server ran in a separate process. The original benchmark collected CPU time and drops for local files. Each row is one run.

| Source and revision | Decoder | CPU time (s) | First frame (ms) | Buffering (ms) | Seek recovery (ms) | Renderer / decoder drops |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Local file, `0898511` | Software | 63.78 | — | — | — | 14 / 0 |
| Local file, `0898511` | `vaapi-copy` | 62.42 | — | — | — | 0 / 0 |
| Local file, audit update | Software | 61.73 | 263 | 0 | — | 18 / 0 |
| Local file, audit update | `vaapi-copy` | 63.32 | 34 | 0 | — | 0 / 0 |
| Throttled loopback, audit update | Software | 20.51 | 3,119 | 9,780 | 3,112 | 0 / 0 |
| Throttled loopback, audit update | `vaapi-copy` | 20.48 | 1,760 | 11,056 | 1,892 | 0 / 0 |

For streamed recordings, an end more than five seconds before the expected duration triggers recovery at the last position. When video and audio use separate streams, the player also checks for a missing audio timestamp over four samples or video data ending while audio continues. These checks run at most once per second of advancing playback, reset on seeks, and skip the final three seconds. Video retries prefer a combined audio and video stream from yt-dlp’s default clients within the selected height limit. This can lower the resolution. If a combined stream is unavailable, the helper still checks split streams.

The ten-second playback checkpoint also checks for a stalled playhead. It allows at least 20 seconds without progress during playback and 45 seconds while opening media in mpv. Pausing suspends the playhead check. Three automatic retries are available per interruption, with the retry budget restored after three advancing checkpoints.

The video settings show the dimensions reported by libmpv next to the saved quality preference. Automatic starts on-demand remote video at up to 720p on metered connections. After eight seconds of continuous buffering, Automatic looks up a lower quality while mpv continues to fill the current buffer. If playback recovers, the user pauses or seeks, or the selection changes, Anthology cancels the lookup. If no lower format is available, the current stream stays open. A persistent stall with a usable replacement resumes at the latest position. Repeated stream failures can also lower quality. Both paths share a limit of three reductions per item. During recovery from a failed stream, an unavailable lower format triggers one retry at the previous cap. Manual quality choices, live streams and verified local files keep their existing quality policy.

## Optional community services

The [community validation guide](community-validation.md) describes the offline fixtures and the opt-in, read-only three-request check. Run only `build/tests/test-community-live --live` to avoid the unrelated provider and download probes.

Preferences → Privacy → Community services provides independent DeArrow title and thumbnail switches, Return YouTube Dislike, and SponsorBlock. SponsorBlock initially skips sponsors automatically and leaves additional categories and highlights off. Existing enabled categories retain automatic skipping. Choose **Ask to Skip** for a manual button or **Disabled** to omit a category entirely. The colored strip below the seek bar lists enabled categories and timestamps in the tooltip and accessible description. Automatic skips combine adjacent and overlapping ranges. Undo or seeking directly into an automatic range lets you watch it. Highlight jumps wrap after the last point. The next boundary determines the wakeup time, including when the outgoing video is still playing during a switch to Music. Filler skipping can remove substantial portions of a video and stays disabled by default. Category changes take effect on the current video.

DeArrow uses trusted community submissions and preserves originals when a submission selects the original, has a negative score without a moderator lock, or is missing. Titles remain plain text. Replacements affect presentation only; library records, queues, backups, and sync retain the provider metadata. Branding requests use a four-character video hash prefix, a separate two-slot request budget, and a bounded five-minute memory cache. Views apply cached branding before appearing; uncached titles reserve their label space for up to 400 ms before displaying the original. Choose **Show Original Metadata** in the video menu to view the original title and image temporarily. Resolved titles stay stable while scrolling and remapping the same view. Only visible artwork requests replacements. Thumbnail generation sends a video ID and timestamp to `dearrow-thumb.ajay.app`; unavailable replacement images fall back to the original artwork. Cached images use the existing removable artwork cache. Disabling the options cancels pending requests and restores originals.

DeArrow and Return YouTube Dislike each share pending requests by video ID. Each consumer can cancel independently. Losing the final consumer cancels the lookup. Each service starts at most two simultaneous lookups, spaced by 250 ms. Memory caches hold 128 branding results and 64 counts, evicting one old key at a time. Hits last five minutes, misses 45 seconds, and failures back off from 15 to 120 seconds. HTTP 429 and 503 responses also impose a host cooldown. The watch page labels dislike counts as estimates and offers the ratio when likes are available.

The video player shows the current thumbnail during extraction and initial buffering, including cached DeArrow artwork when enabled. It removes the thumbnail on libmpv's playback-restart signal, after file loading, and leaves the video visible during subsequent buffering. The overlay does not intercept player input.

Leaving the video watch page moves playback into a floating mini player at the bottom right, with play/pause, seeking, volume, expand, and close controls. Expanding preserves the video surface and playback position and returns keyboard focus to the video when it came from the mini player. Closing stops playback, including pending extraction. Video playback uses this overlay in both sections, while songs keep the bottom player bar. Both compact players share the current-item menu for Share, Like, Add to playlist, Download, details, and creator navigation when available. Songs also offer Start Radio. Click the song bar or press Ctrl+P to expand the player. Up Next (Ctrl+J) opens beside the player on wide windows and on its own page on narrow windows. Leaving the player closes Up Next. Video queues appear on the watch page. The menu follows the current queue occurrence without restarting playback.

The song bar and Now Playing show available public views and likes alongside the artist, using playback metadata without additional requests. The Like button reflects the local library. Add to Playlist and Download stay in More Song Options. At 550sp or less, the time moves under the title and Like remains available through the menu. The artist link and playback controls work independently of the bar.

At 550sp or less, bottom shortcuts open Home, Channels or Artists, Playlists, and Offline when available. The navigation panel still contains the Video and Music switcher, likes, history, and pinned items. Search, the player, and the queue use the full window without those shortcuts. Now Playing keeps Like, Add to Playlist and Song Options together as icon buttons even on narrow screens.

Selecting a song in Music starts it at the beginning, including when selecting the same queue entry again. Play after reopening uses the restored queue position when playback memory is enabled. Pausing and resuming, stream recovery and timestamped links preserve their requested positions.

Ordinary Video clicks start a fresh single-video session and retain the selected video's saved position. Only explicit enqueue actions and playlist playback build a queue. Playlist titles, order, and the current occurrence survive restart when queue memory is enabled. Play next inserts ahead of upcoming videos; Add to queue appends. Upcoming videos can be dragged into order or moved with the row menu, without changing the current occurrence. Music keeps its existing queue behavior.

The watch page shows an explicit queue or playlist above suggestions. Comments appears below Chapters when available. In stacked layouts, the queue and Up Next follow Comments. The queue has a maximum content height of 320 pixels and its own scrollbar, and scrolls to the current item when playback changes. Video queue rows use compact 16:9 thumbnails. Up Next and Suggestions use smaller thumbnails on narrow windows to give titles more room. When queued videos leave no recommendation to preview, the autoplay switch stays in the queue header.

Open **Comments** on a video watch page to request up to five comments with author names, posting times, public like counts, and pinned or creator labels. **Load more** appends another page on request, skips repeated comment IDs, and preserves earlier comments if loading fails. Comment text can be selected and expanded. Closing the section, hiding the page, or changing videos cancels the pending request. Comment responses remain in the bounded memory browsing cache. The section appears on non-live videos. Empty results and failures stay within the comments section, with a retry action for failures.

Video Up next holds one recommendation outside the persistent queue. Explicit queued videos play first, even with autoplay off. When they finish, enabled autoplay shows a five-second countdown with Play now and Cancel; Escape cancels it too. Disabling autoplay, selecting another item, stopping, sleeping, and shutdown cancel the countdown. A manually queued video takes precedence during the countdown. Generated video recommendations never become saved queue entries. Music autoplay continues using batches of up to ten songs.

Music autoplay starts a fresh run when a manually queued song takes over. It keeps manual queue entries and clears upcoming autoplay picks from earlier runs. Saved autoplay entries retain the identity of the queue occurrence that started their run. Refills prefer songs related to both the original and current song, and search from the current song for fresh picks.

Music autoplay prepares an eligible replay before the current song ends so playback can continue when a lookup is slow or fresh suggestions run out. It prefers the least recently played related song from the run, and can replay the current song when that is the only option. It skips up to five consecutive autoplay tracks that are confirmed unavailable. It also trims older played suggestions as it adds more, preserving manually queued occurrences.

Music radio starts from the chosen seed, refills from the current song, and stops extending the queue when there are no eligible related songs. Video autoplay uses the current item and up to two recently played videos, with local recommendations as a fallback. Each related request carries one public seed ID through the shared browsing budget. History, feedback, and ranking stay local. Up to 32 recent distinct IDs per section stay in memory even after a Video queue is replaced or history is paused. Music suppresses alternate uploads only when normalized titles, a shared artist identity, and close known durations agree. Live, remix, and other version markers remain distinct. The recent-play buffer is cleared when Anthology exits.

Anthology uses [SponsorBlock](https://sponsor.ajay.app/) and [DeArrow](https://dearrow.ajay.app/) data under [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/). Community integration is read-only and sends no votes or view reports. The [DeArrow API](https://wiki.sponsor.ajay.app/w/API_Docs/DeArrow) and [SponsorBlock API](https://wiki.sponsor.ajay.app/w/API_Docs) describe the upstream formats.

Browsing hides videos explicitly marked members-only, paid, private, deleted, age-restricted, unplayable, or upcoming. Recognized restrictions also remove stale discovery cache references when encountered again. Saved playlist placeholders remain stored for mirror reconciliation and are hidden from the displayed track list. Sparse public listings remain eligible: listing metadata cannot guarantee later extraction success or detect every regional restriction without resolving each video.

Run `ANTHOLOGY_UI_CHECK=community build/tests/test-application` for synthetic checks of filtering, title replacement, thumbnail fallback, category preferences, and highlight navigation in light and dark appearance.

## Proxy settings

Preferences → Network offers System settings, Direct connection, and Custom HTTP proxy. Custom endpoints use `http://host:port` and route HTTP and HTTPS destinations; HTTPS and SOCKS proxy endpoints are rejected. System mode preserves captured proxy environment routes and bypass rules, with the desktop resolver as fallback. Automatic/PAC desktop routes are rejected. Native HTTP requests resolve their destination individually; native playback selects the parent media route, which redirects and HLS child requests inherit. Split streams or captions requiring a conflicting route fail closed. Helpers select the primary YouTube URL's route for their subsequent requests. Arbitrary per-host PAC behavior is unsupported. LAN/VPN device sync remains local and bypasses these internet settings.

Proxy mode/address are device-local and excluded from sync and portable backups. Optional credentials use the desktop keyring; routine tests inject an in-memory secrets store. Missing credentials and unsupported platform proxy routes fail closed. Credentials travel to helpers only through their private request pipe; authenticated yt-dlp routing uses a per-child environment rather than command-line arguments. Explicit routing clears inherited proxy/bypass environment variables. Reused Soup sessions discard old connections when routing changes. Restart ongoing downloads after applying settings to use the new route; each running download keeps its existing process configuration.

Native playback explicitly verifies HTTPS certificates with the system trust setup. Entry points that use network playback call `NetworkProxy.capture_environment ()` before starting worker threads. The native bridge requires an acknowledged route for HTTP media and external HTTP captions. It rejects inherited HTTP proxy and bypass environment variables for both explicit direct and proxied playback. Loopback fixtures exercise TLS trust and child-stream routing with the installed FFmpeg and curl drivers.

Applying settings does not run a connectivity check. **Test connection** explicitly sends a bounded HTTPS HEAD request to YouTube, supports cancellation, and reports fixed diagnostic text without proxy addresses or credentials. Routine proxy tests use local loopback fixtures; the optional user action is the only preferences connection test that contacts a public service.

## Local data and translations

Set `XDG_DATA_HOME` to a temporary directory when testing library changes. The `build/src/anthology-library` maintenance tool accepts `status`, `pause-history`, `resume-history`, `clear-history`, or `clear-cache`, followed by an optional absolute database path whose parent directory already exists. The pause and resume commands affect both playback and search history; Preferences provides independent switches. Data compatibility and downgrade limits are documented in [library upgrades](packaging.md#library-upgrades); sync/schema changes must follow the [shared protocol specification](../shared/protocol-v1.md).

UI strings and desktop metadata use gettext. Follow the [GNOME writing style](https://developer.gnome.org/hig/guidelines/writing-style.html): use header capitalization for headings and short actions, sentence capitalization for field labels and descriptions, and ellipses for actions requiring another choice or confirmation. Keep descriptions brief, avoid repeating the control label, and separate longer explanations into short paragraphs or lists. Preserve privacy details and destructive-action consequences. Use gettext plurals for counts and keep formatting placeholders intact.

Add language codes to `po/LINGUAS`, supply corresponding `.po` files, and generate the template with:

```bash
meson compile -C build anthology-pot
```

Keep diagnostics, fixtures, screenshots, and commits free of private URLs, stream tokens, credentials, and personal library data.

See [implementation and source layout](implementation-plan.md), [helper protocol](helper-protocol.md), [icon assets](icon-design.md), [native packaging](packaging.md), and [release maintenance](releasing.md) for their respective contracts and workflows. User-facing controls and settings belong in the [user guide](https://github.com/anthology-app/desktop/wiki/Home).
