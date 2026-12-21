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

All resources support `resources/read`, `resources/subscribe` and `resources/unsubscribe`. After `notifications/resources/updated`, read again for fresh data. Notifications coalesce changes over 250 ms. Position, frame counters and bitrate are snapshots on demand.

- `anthology://playback` mirrors `now_playing`.
- `anthology://queue/music` and `anthology://queue/video` return the first page of the queue.
- `anthology://library/music` and `anthology://library/video` return the first pages of playlists, likes and follows in one local snapshot.
- `anthology://playlist/{playlist_id}` takes the local UUID from `library`. Discover this template via `resources/templates/list`. General library refreshes may invalidate several subscribed playlists.
- `anthology://downloads` returns the first page of jobs with Manage Downloads enabled.

Each of up to 16 sessions can have eight outstanding calls and 12 subscriptions. Use distinct JSON-RPC request IDs. Send `notifications/cancelled` with the original `requestId` to cancel a pending call. Ordinary requests are limited to 32 KiB. A separate bounded allowance applies to Music pagination tokens.
