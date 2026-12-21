# Anthology MCP tools

Enable **Preferences → Privacy → MCP Server** in the desktop app and copy its connection command. See [development setup](development.md#local-mcp-server) for an OpenCode example. Anthology stays in charge of playback, storage, provider requests and downloads. The local stdio bridge uses a same-user Unix socket. There is no HTTP listener. Any process running as your user can connect while enabled. Your MCP client may share results with its model provider.

## Access

The server starts disabled. **Read Only** is the initial permission preset, including when upgrading an enabled server without a stored preset. It exposes current playback and queues, likes, follows, playlists, public lookups and optional community metadata. Public searches and lookups can contact providers. MCP searches never enter search history.

**Playback Control** adds playback and queue operations. **Full Access** enables all four permissions. For **Custom**, choose individual permissions. The server filters discovery and checks each call, resource read and subscription. Changing access disconnects all clients and cancels outstanding requests. Reconnect and refresh discovery. Changes already committed to storage and playback commands already accepted by Anthology can persist.

| Permission | Additional access |
| --- | --- |
| Control Playback | Control playback, queues, Music radio, chapter navigation, subtitles and quality. Quality and subtitle choices persist like desktop changes. |
| Edit Library | Manage saved content, likes, follows and recommendation feedback. |
| Manage Downloads | Read downloads and manage jobs and files under configured directories. Editing the membership of a downloaded playlist or deleting it also requires this permission. |
| Access History | Read viewing and listening history and use personalized recommendations. Explicit watch-state edits also need Edit Library. Starting personalized playback also needs Control Playback. |

## Discovery and calls

Use `tools/list` after connecting for the available schemas. Successful calls return JSON in both `structuredContent` and the text content. Check `isError` before consuming results. Errors such as invalid parameters, expired selections and permission denials explain how to proceed. JSON-RPC protocol errors use the outer `error` member.

| Tools | Use |
| --- | --- |
| `search`, `browse`, `media_details` | Search public content, page through collections and creators, or read public metadata with chapter links from an ID or link. |
| `now_playing`, `playback_details`, `community_metadata` | Inspect the current playback, media controls and optional community data. |
| `control_playback` | Play, pause, stop, seek, skip, adjust volume and speed, select shuffle and repeat, start or stop radio and use chapter, subtitle, quality or highlight actions. |
| `list_queue`, `edit_queue`, `edit_queue_bulk` | Page through a queue, insert, play, move or remove occurrences, or append up to 50 items. |
| `library`, `search_library` | Read local collections and search local titles and credits. The all-sources query excludes history and downloads unless allowed. |
| `edit_playlist`, `edit_playlist_bulk` | Manage local playlists or save and refresh public mirrors. Playing, shuffling or enqueuing a playlist requires playback permission. Bulk operations create or append to a local playlist. |
| `set_like`, `set_follow`, `edit_watch_state` | Change likes, follows or explicit watch and resume state. |
| `play_personalized`, `recommend_music`, `music_feedback` | Start personalized Music playback, preview recommendations with reasons, dismiss songs or hide artists. Ask for a seed if a call returns `needs_seed`. |
| `list_downloads`, `edit_downloads` | Inspect jobs and progress, start jobs, cancel, retry or remove. Removal can delete files Anthology owns. |

Use `limit` from 1 to 50, default 20. Prefer `next_cursor` for public search, browse and playlist entries. Pass it as `cursor` with the same filters, omitting `offset` and `continuation`. Otherwise use `next_offset` as `offset`. Refresh the listing after edits. Queue and playlist occurrences have independent `entry_id` values even when media IDs repeat. Both bulk tools accept a UUID `request_id`. Reuse the same UUID and identical arguments for a retry. Receipts are device-local and retained for up to 24 hours or 2,048 receipts. Other edits may be non-idempotent, so check state before retrying.

## Current playback

`now_playing` reports the selected `item`, `entry_id`, `mode`, `loaded` and transport state. While a switch resolves, the outgoing media retains its state and the destination appears in `pending`. Pause during this interval cancels the switch and pauses the outgoing item. Stop cancels playback. Wait for `busy` to clear before playing, skipping or seeking. Use `recovering`, `retry_count` and `buffering` for recovery status.

`requested_height` is the saved video preference, with zero meaning automatic. `current_height` and `statistics` reflect available decoder and renderer measurements. Rates are in bits per second and positions in seconds. The upcoming list previews up to five queued occurrences. In shuffle mode it only shows entries already planned by the player. A separate Video suggestion may be present.

Use `playback_details` with `kind` set to `chapters`, `subtitles`, `segments` or `statistics`. Read the returned `entry_id` and include it on media-specific `control_playback` calls so a late command cannot affect a later occurrence.

| Action | Parameters and behavior |
| --- | --- |
| `chapter` | Use the returned zero-based chapter `index` to seek. |
| `subtitle` | Select a listed `index` or pass zero to turn captions off. Track URLs stay private. |
| `quality` | Pass a supported `height` from the schema, or zero for automatic. |
| `highlight` | Jump to the next available SponsorBlock highlight, wrapping to the first one. |

SponsorBlock segment reads reuse the current player's validated segments, with `action` indicating automatic, manual or highlight. No separate SponsorBlock request runs for MCP. `community_metadata` accepts `source` of `original`, `dearrow`, `dislikes` or `all` (default). It always separates original provider metadata from optional DeArrow titles and thumbnail timestamps. Original thumbnails use a canonical public URL. Only enabled services may run for the current non-live video. Estimates appear as `estimated_dislikes` when available. Missing fields do not imply a count of zero.

## Resources and limits

All resources support `resources/read`, `resources/subscribe` and `resources/unsubscribe`. After `notifications/resources/updated`, read again for fresh data. Notifications coalesce changes over 250 ms. Subscribing again to the same URI keeps the existing subscription and preserves any pending update. Position, frame counters and bitrate are snapshots on demand.

- `anthology://playback` mirrors `now_playing`.
- `anthology://queue/music` and `anthology://queue/video` return the first page of the queue.
- `anthology://library/music` and `anthology://library/video` return the first pages of playlists, likes and follows in one local snapshot.
- `anthology://playlist/{playlist_id}` takes the local UUID from `library`. Discover this template via `resources/templates/list`. General library refreshes may invalidate several subscribed playlists.
- `anthology://downloads` returns the first page of jobs with Manage Downloads enabled.

Each of up to 16 sessions can have eight outstanding calls and 12 subscriptions. Use distinct JSON-RPC request IDs. Send `notifications/cancelled` with the original `requestId` to cancel a pending call. Ordinary requests are limited to 32 KiB. A separate bounded allowance applies to Music pagination tokens.

## Offline validation

Run the registered test and the optional synthetic benchmark from the repository root. Both use a temporary library, local Unix sockets and simulated providers. No desktop instance is required.

```sh
meson test -C build 'local MCP stdio, tool calls and server lifecycle' --print-errorlogs
ANTHOLOGY_MCP_BENCHMARK=1 build/tests/test-mcp build/src/anthology
```

The fixture starts three stdio clients. Two issue the same request ID in separate sessions. Terminating one bridge cancels only its own lookup. Changing permissions then closes both surviving clients, including a download subscriber with an outstanding lookup. After reconnection, history-only and download-only items disappear from the same all-sources search and from the nested library snapshot. The fixture also checks a 10,000-entry queue, cancelled playback switches, stale chapter selections and repeated subscriptions. It checks serialized responses for synthetic provider diagnostics, stream and caption URLs and the temporary state path. The response builders have no fields for proxy credentials or pairing secrets. This covers application-generated data. A user-provided playlist title or public description is still shared verbatim.

### 10,000-track measurements

Three x86_64 development runs used fresh libraries on the same host. Values below are medians and ranges of the per-run statistic in milliseconds. The [earlier measurements](storage-measurement.md#mcp-playback-and-permission-changes) used different host loads. These figures describe observed variation, without attributing a speed change to the subscription fix.

| Operation | Samples per run | Median (range), ms |
| --- | ---: | ---: |
| Playlist page p95 | 35 | 0.54 (0.53–0.69) |
| ASCII search p95 | 35 | 11.30 (11.13–11.71) |
| Simulated cold provider | 1 | 2500.41 (2500.40–2500.41) |
| Warm provider p95 | 35 | 0.09 (0.08–0.12) |
| Warm provider median | 35 | 0.062 (0.061–0.062) |
| Interleaved ping p95 | 35 | 0.029 (0.028–0.032) |
| Concurrent playlist page p95 | 7 | 0.86 (0.86–1.07) |
| Concurrent ASCII search p95 | 7 | 26.57 (25.42–27.99) |
| Concurrent download page p95 | 7 | 0.35 (0.24–0.36) |
| Adjacent move and undo | 1 | 1.62 (1.26–1.70) |
| Multilingual all-match median | 15 | 24.56 (24.43–24.70) |
| Multilingual one-in-five match median | 15 | 16.43 (16.33–41.66) |
| Multilingual miss median | 15 | 10.04 (9.92–10.43) |

The provider ran once per benchmark. Cache hits still include stdio transport, JSON parsing, validation and response construction. The small p95 variation overlapped the earlier range, with stable hit medians. No cache change was justified.

After the concurrent phase the fixture rewrites the same 10,000 titles in Latin, Japanese, Greek, Arabic and Cyrillic scripts. Playlist-only searches cover a decomposed query matching every title, an uppercase accented query matching a decomposed prefix in one fifth of titles, and a miss. The high one-in-five result in one run remains unexplained. The multilingual and ASCII phases use different membership filters and loads.

Local substring search folds candidate titles and folds matching titles again for ranking. A trial that grouped and folded all candidates before filtering reduced the all-match median to 18.82 ms but raised the miss median to 18.28 ms. The original query was retained. The scan still scales with collection size.

### Scaling and cancellation

Run these optional checks with local Unix sockets available. The scale run grows a synthetic playlist in 500-track batches. Allow several minutes and temporary space for SQLite and its journal. The stress run starts 200 additional headless stdio clients, one at a time.

```sh
ANTHOLOGY_MCP_STRESS=1 build/tests/test-mcp build/src/anthology
ANTHOLOGY_MCP_BENCHMARK=1 ANTHOLOGY_MCP_SCALE=1 ANTHOLOGY_LIBRARY_TIMINGS=1 \
  build/tests/test-mcp build/src/anthology 2>worker-timings.log
build/tests/test-library -p /storage/interrupt-read
```

**Revocation.** An outstanding request could lose its cancellation token when calling a library or download service. In a controlled failure, a download removal queued behind a blocked writer still removed ownership after revocation. The ordinary MCP fixture now queues a removal, unlike, follow and watch edit, confirms dispatch with a ping, revokes access and only then releases the writer. All four records retain their prior state. The request token reaches the transaction and manual playlist refresh scheduling. Already committed changes, accepted playback actions and background work already launched by the application can persist.

**Reader cancellation.** Previously a cancelled snapshot scan ran to completion before the worker checked the token. The registered storage regression cancels after the first row of a 5,000-row query. A SQLite progress callback now interrupts the scan, returns cancellation and detaches before rollback. The same connection then reads all 5,000 rows without a token. This applies only to cancellable reads on the dedicated reader. The writer keeps its existing commit checks and sync deadline.

**Query plan.** On SQLite 3.55.0, `EXPLAIN QUERY PLAN` for the Music playlist-only search showed a media index scan, indexed creator lookups, an automatic membership index and a temporary B-tree for ordering. Page limits bound result hydration, but substring matching still scales with the catalog. A temporary counting function on 14,500 synthetic multilingual titles counted 29,000 title folds for all matches, 17,400 for one in five and 14,500 for a miss. A standalone SQLite probe using the same GLib folding and a streamed membership-first query reduced the all-match median from 35.60 to 24.11 ms but increased the miss from 14.62 to 21.42 ms over five warm samples. The production query, normalization, ranking, permissions and schema remain unchanged.

**Repeated comparison.** Four additional 10,000-track runs in updated, baseline, baseline, updated order produced one-in-five medians of 20.80, 26.78, 18.70 and 19.10 ms. The earlier 41.66 ms median remains unexplained. In one updated run the all-match median reached 43.77 ms, including 43.18 ms of median reader CPU and 0.006 ms median queue wait. In the other updated run the corresponding times were 28.22, 27.67 and 0.005 ms. This variation occurred largely within reader execution. The measurements do not isolate the cause of the historical outlier. Concurrent host activity varied across these development runs.

**Final synthetic run.** The x86_64 development build ran both optional checks in one process with worker timing enabled. At 10,000 entries the ASCII search p95 was 10.60 ms over 35 samples and 24.52 ms during seven rounds of concurrent writes. The provider ran once. Warm provider p95 was 0.12 ms. Each multilingual cell gives the median [range] of 15 requests in milliseconds. A separate series sent a ping immediately after requesting 20 items at offset 1,000 on the same connection. All 45 pings returned before their search. RSS covers the test process including the server, temporary library and playback doubles, excluding client processes.

| Tracks | All matches | One in five | Miss | Ping p95, ms | RSS, KiB |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 10,000 | 25.53 [24.99–27.36] | 16.50 [16.23–17.12] | 10.07 [9.90–11.46] | 0.120 | 84,272 |
| 50,000 | 147.22 [144.61–151.86] | 105.31 [102.77–113.77] | 69.20 [68.56–70.62] | 0.144 | 82,188 |
| 100,000 | 304.18 [298.13–311.87] | 217.76 [214.87–234.88] | 164.41 [147.63–836.24] | 0.873 | 86,080 |

At 100,000 tracks the slowest miss spent 835.27 ms in reader execution with 297.95 ms of thread CPU and 0.077 ms in the queue. The slowest offset read took 2,886.99 ms of reader time with 637.48 ms CPU. The timing gap does not distinguish scheduling from I/O. Pings establish main-loop responsiveness for these calls. Other library reads can still queue behind a large active search.

The stress test alternated Full Access and Read Only, checked discovery and duplicate download subscriptions, and revoked each session with a pending simulated provider lookup. All 200 clients disconnected and their tokens were cancelled. RSS was 74,376 KiB at 20, 50, 100, 150 and 200 cycles. A second run with the server test built using `-Db_sanitize=address,undefined` and a normal stdio bridge exited cleanly with leak detection enabled. Sanitized RSS grew from 320,724 to 598,160 KiB across those samples. The ordinary run showed no comparable growth. Neither observation establishes an indefinite memory bound.
