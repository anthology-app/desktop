# Implementation reference

Current features and installation are summarized in the [README](../README.md); user-facing controls and defaults belong in the [user guide](https://github.com/anthology-app/desktop/wiki/Home). This reference covers source responsibilities, contracts to preserve, and remaining validation.

## Source layout

| Location | Responsibility |
| --- | --- |
| `src/application.vala`, `src/ui/` | Application lifecycle, adaptive GTK/libadwaita UI, navigation, and visible models. |
| `src/playback/` | libmpv backend, queue coordination, resolution reuse, preloading, and shared music-byte caching. |
| `src/extraction/`, `helpers/` | Owned subprocesses and normalized provider protocol. Python uses ytmusicapi and the app-managed yt-dlp nightly. JavaScript uses locked YouTube.js through system Deno. |
| `src/storage/` | Asynchronous SQLite repositories, migrations, library backup, sync journal, and safe file operations. |
| `src/sync/`, `shared/` | Optional desktop HTTPS host, pairing, shared relational schema, generated SQL, and cross-platform protocol. |
| `src/downloads/`, `src/recommendations/`, `src/library-service.vala` | Download ownership, local ranking, saved collections, and background refresh. |
| `src/desktop/`, `src/community/` | MPRIS, tray and desktop lifecycle; optional SponsorBlock, DeArrow and Return YouTube Dislike integrations. |
| `data/`, `po/` | Resources, icons, desktop metadata, and translations. |
| `tests/`, `packaging/`, `.github/` | Fixtures, optional live checks, native packages, and release publication. |

Build and test commands are in [development](development.md). See [icon design](icon-design.md) for asset regeneration and [native packaging](packaging.md) for installed helpers and distribution.

## Contracts to preserve

### Providers and privacy

Helpers start lazily as owned subprocesses with bounded JSON Lines input/output, cancellation, and deadlines. Persist canonical identities and normalized public metadata; keep expiring stream URLs and headers in memory. Invoke yt-dlp with argument arrays, with user configuration, plugins, and remote challenge downloads disabled. See [helper protocol](helper-protocol.md) for exact bounds and failure categories.

Recommendation scores stay local. History is shared only when the user enables activity sharing through [sync](sync.md). Browsing, streaming, downloads, artwork, and optional community services contact their providers. Top comments are fetched when the viewer opens their section. The app has no telemetry, Google login, cookie import, or live chat. Shorts filtering relies on provider metadata. Ambiguous classifications remain a limitation.

### Library and files

SQLite work runs asynchronously on the library worker; expensive file verification and moves run separately. Playlist entry IDs identify occurrences, so duplicate media can be reordered independently. Mirrors apply only complete successful snapshots; failures and incomplete pagination preserve existing data. Background refresh retains unchanged models, focus, and scroll position.

Native schema 22 extends shared schema 9 with deferred publication of new browsing catalog records, per-section media types, device-local refresh checks, older-upload pagination checkpoints, a pending-deletion journal, local retry receipts for MCP batch edits, download failure categories, Music autoplay markers, device-local sidebar pins, per-device sync completion timestamps, and explicit download selections in local queues. Retire a managed file and record its deletion intention in the same transaction; filesystem workers verify fingerprints before removal. Startup retries interrupted work. Changed files, hard links, symlinks, shared downloads, and files without verified ownership are preserved. Cancellation can leave an extra file; it never authorizes removing an unverified replacement. Download relocation verifies copies before committing each new path and retiring the original.

Portable backup exports normalized library records and safe preferences, with optional history. It excludes media files, caches, device-specific paths, credentials, and sync host keys. Restore validates and merges records in one transaction. Sync/schema changes must follow the [shared protocol](../shared/protocol-v1.md); migration and downgrade limits belong in [library upgrades](packaging.md#library-upgrades).

### Playback and caches

The coordinator owns queue changes and cancellation. New selections supersede extraction; restored items never autoplay. Queue edits, repeat changes, sleep, and shutdown invalidate prepared transitions. libmpv wakeup/render callbacks return to GTK's main context with coalesced notifications. Preserve the user's locale except for `LC_NUMERIC=C`, which libmpv requires.

Music caching shares playback bytes through libmpv's read-only stream callbacks on its demux thread. HTTP ranges, representation length, and block checksums are validated. Cached blocks remain readable during another consumer's network transfer, and waiting readers can cancel independently. Partial entries are discarded on restart; active entries are pinned during eviction, and a private directory lock serializes cache ownership. Saved downloads take precedence. Artwork and music cache limits count items, with fixed byte ceilings; zero disables persistent caching. With artwork disk caching enabled, desktop controls load the current cover independently of window visibility.

### UI lifecycle

Keep network, extraction, and expensive file work off the GTK main thread. Cancel pending work on disposal and discard responses from superseded requests. Refreshes retain visible content until replacement arrives, and failures offer retry. Native animation settings govern motion; reduced-motion changes cancel pending hover previews. Menu actions share library state across cards and detail pages. Check keyboard access and narrow/wide light/dark layouts after UI changes.

Artist, release, and playlist headers group the title, metadata, and actions beside the artwork. Narrow headers stack the artwork and details and let actions wrap. Public playlist buttons read the saved-copy state from the local library and refresh it when the page remaps or the library changes. Watch starts with navigation hidden and restores the user's browsing layout on exit.

Page changes and revealers share 180 ms transitions. Shelf paging uses an interruptible 220 ms animation and settles immediately when system animations are disabled. Media context menus reuse the visible menu button for right-click, touch hold, and Shift+F10/Menu. The keyboard shortcut works on focused single-item rows. In browse rows with multiple cards, focus the card or one of its controls first. Editable text and links keep their native context menus. Unmapping or recycling a row closes its media menu.

## Remaining validation

- Hands-on application validation on a fresh Arch Linux VM, including installation and a signed full-system upgrade. Disposable Arch CI covers package installation and upgrade, migration, tamper rejection, and removal that preserves user data.
- Physical keyboard, screen-reader, touchscreen holds/edge swipes, suspend/resume, audio-device changes, and real network-outage checks. Fixture/lifecycle tests do not establish these hardware behaviors.
- Public-caption availability and hardware decoding on target systems. Provider checks are explicitly opt-in and can change as public services and content change.
- Resource measurements beyond the empty-library idle/shutdown probe; do not treat that probe as a playback or download benchmark.

For ongoing releases, update the docs and user guide, run applicable offline/UI checks, and record actual results using [release maintenance](releasing.md). Keep fixtures and artifacts free of credentials, private URLs, personal library data, and resolved stream tokens.
