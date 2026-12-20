# Helper protocol v1

Transport is UTF-8 JSON Lines over stdin/stdout, one request and one terminal response per helper invocation, with optional progress events for download operations. The caller closes stdin after the request. No server, socket, authentication file, or persistent helper database is used. Diagnostics belong on stderr; raw provider error messages are suppressed because they can contain private request data and stream tokens. Stdout is exclusively protocol data.

A request (maximum 64 KiB, including newline and excluding a larger Music search or playlist continuation):

```json
{"version":1,"id":"request-uuid","operation":"video_search","params":{"value":"public search terms","limit":20}}
```

`id` is an opaque string of 1–128 characters, echoed exactly. `value` is a search query or canonical service ID, at most 1,024 characters. `limit` is 1–50 (default 20). The Vala probe currently requests 20. `music_search` optionally accepts `filter` (`songs`, `videos`, `artists`, `albums`, `playlists`). `video_search` optionally accepts `filter` (`all`, `video`, `channel`, `playlist`) and `live_only: true`. Search, channel feeds, and playlists accept a previous opaque `continuation` string unchanged. The maximum is 16,000 characters for most operations and 700,000 for `music_search` and `music_playlist`, which can carry up to 512 KiB of decoded browsing data. These continuations contain public browsing data.

| Helper | Operations |
| --- | --- |
| Deno / YouTube.js | `capabilities`, `video_search`, `search_suggestions`, `video_preview`, `related`, `comments`, `video_playlist`, `channel`, `channel_link`, `channel_profile` |
| Python / ytmusicapi | `capabilities`, `music_search`, `search_suggestions`, `related`, `artist`, `album`, `music_playlist` |
| Python / yt-dlp nightly | `media_details`, `resolve_video`, `resolve_music`, `resolve_live`, `download_video`, `download_music` |
| Python / managed yt-dlp setup | `provision_extractor`, `refresh_extractor` |

The Python capability response covers browsing and resolution. In managed mode, `extractor_pending` indicates that a verified local copy is unavailable. The version field reports the verified local version when one is available and the packaged pin otherwise. Capability checks run offline.

The managed setup operations accept an empty `value` and return an empty result on success. `provision_extractor` handles the welcome download. Its `proxy` route is for GitHub assets and its optional `feed_proxy` route is for raw.githubusercontent.com. `refresh_extractor` checks the feed in the background, using `proxy` for raw.githubusercontent.com and `extractor_proxy` for GitHub. An explicit null `extractor_proxy` prevents a new asset fetch when routing is unavailable. Existing verified copies remain available.

`search_suggestions` accepts settled partial search text of 2–256 Unicode characters and no continuation. It returns `{"suggestions":["query text"]}` with at most eight unique plain-text queries, each at most 256 characters; a smaller requested `limit` is respected. Suggestions use the corresponding Video or Music provider and remain in the bounded memory browsing cache. The application requests them only when the device-local **Live YouTube suggestions** preference is enabled, after about 350 ms of settled input. Local matching runs independently; the eight-row list reserves up to three slots for unique live suggestions and fills unused space from either source. Existing search history, saved titles, and the previous query are never sent with the request.

`comments` accepts an 11-character public video ID and an optional opaque `continuation`. It returns `{"comments":[],"continuation":null,"complete":true}` with at most five top-level comments per page in YouTube's top-comment order, respecting a smaller requested `limit`. Unconsumed comments from the provider page use the same bounded cursor buffer as other browsing results; only a top-level comment continuation can fetch another provider page. Each comment has plain `id`, `author`, `text`, `published_text`, and `like_count_text` strings plus `pinned` and `channel_owner` booleans. Bounds are 256 Unicode characters for identity/author, 8,192 for text, 128 for posting time, and 64 for likes. Empty/deleted and duplicate comments are skipped. Profile image URLs, replies, and account actions are omitted. Empty results are valid; provider failures use the ordinary error envelope. The UI loads the first page automatically and additional pages only through **Load more**, retaining existing rows on failure and stopping repeated cursors or after 100 pages.

`channel_link` accepts only a validated public channel path (`@handle`, `c/name`, or `user/name`), constructs its own public YouTube URL, and resolves it to a canonical `UC…` channel ID. It returns one ordinary normalized channel item with a title and optional avatar. Original pasted URLs, tracking parameters, and local library activity are never forwarded to this operation.

`channel` optionally accepts `channel_tab` (`videos`, `live`, `playlists`) and `channel_sort` (`newest`, `popular`, `oldest`). The first page advertises supported values in `channel_tabs`/`channel_sorts` and reports its actual selection in `channel_tab`/`channel_sort`. Optional `handle`, `subscriber_count_text`, `video_count_text`, and plain `description` supply public channel context. Continuations are bound to the selected tab and sort as well as the channel ID.

Python responses can include an opaque `dependency_stamp`. The caller may echo it in subsequent requests during the same app session. The stamp identifies the checked runtimes, packages, and extractor manifest. Extraction verifies the cached binary against the manifest before using it. The helper never persists a dependency stamp.

A successful response:

```json
{"version":1,"id":"request-uuid","ok":true,"result":{"items":[],"continuation":null,"complete":true}}
```

Artist details additionally expose `singles`, `related_artists`, optional `monthly_listeners`, a plain description of at most 4,096 characters, and an optional canonical `songs_playlist` for the full popular-song list. Releases use ordinary album records, including their release year in `published_text`. Sparse artist and album track rows inherit parent artist credits. Creator names remain displayable when their `id` is null; local storage retains those names separately from navigable creator identities and separately for Music and Video.

Album pages include `total_items` and normalized `metadata` with album credits, release year, and total runtime when known. Album continuations carry normalized track tails without fetching the album again. A Music related page may include `metadata` for the requested song, including optional canonical `album_id`/`album_title`; the UI excludes that song from its suggestions. Collection playback and enqueue actions fetch remaining pages before changing the queue.

Pages contain `items`, nullable opaque `continuation`, and `complete`. Item fields are `id`, `kind`, `title`, `creators` (`id`/`name`), nullable `duration_seconds`, `is_live`, and `shorts_status`. Kinds are `video`, `live`, `song`, `channel`, `artist`, `album`, and `playlist`. IDs belong to the provider namespace and are distinct from local database IDs. Optional nullable `view_count_text` and `published_text` contain bounded public display text (at most 256 bytes each); views and relative publication text come from browsing metadata, and resolution supplies an ISO release/upload date when available. Missing statistics stay absent. These fields are retained with local media metadata. Playlist order and duplicate entries remain in the returned array. Items may additionally include `unavailable` and nullable `upstream_id` for unavailable/duplicate playlist occurrences. Playlist pages may include `title` and an advertised `total_items` count; artist details include an `albums` array.

Items may include an optional nullable `byline` (at most 4096 bytes) to preserve the original public creator credit separately from navigable `creators`. Video collaboration dialogs and linked text runs provide individual channel IDs; names without an ID remain plain display text.

Items, creators and detail pages may include nullable `artwork_uri`. This is a public HTTPS image on `ytimg.com`, `ggpht.com`, `googleusercontent.com`, or one of their subdomains, with no user information or nonstandard port. Helpers select the smallest available image at least 480 pixels wide, or the largest smaller image. Missing artwork does not prevent browsing or playback. Artwork URIs are distinct from expiring playback URLs and may be stored as normalized display metadata; schema version 4 adds nullable artwork fields to media and creators while preserving existing library records. Sparse refreshes retain previously known artwork.

The app requests artwork separately without cookies, authentication headers, or redirects. Transfers are bounded to four concurrent requests and 2 MiB per image; decoded textures are limited to 512 pixels and 64 cache entries. The removable disk cache lives under `$XDG_CACHE_HOME/anthology/artwork`, with a default capacity of 256 images, a configurable range of 0–10,000 images, and an internal 2 GiB byte ceiling. Zero disables persistent artwork caching; the memory cache remains available. Cache filenames contain URI hashes rather than media titles or request URLs. Cache I/O and decoding are asynchronous, and failures leave a placeholder without logging provider URLs.

`complete: false` prevents applying that page alone as a mirror snapshot. With a continuation, fetch every page and require a complete final page, `snapshot_safe` true on every page, and consistent source totals. `source_count` counts consumed source rows including excluded recognized Shorts; `snapshot_safe: false` indicates unrecognized/lost rows. Service-hidden entries also make a snapshot unsafe. Failed or incomplete refreshes must preserve the last successful snapshot. Search/artist summaries are not full catalogs.

A continuation contains a provider token plus an optional compressed buffer of normalized public rows left on that provider page. Helpers consume this tail without reissuing a search, preserving order even when a repeated search would change. No whole provider response, authentication, local activity, or playback URL enters the cursor. Cursors are bound to the operation/identity (and Music category), decode at most 512 KiB, and represent at most 500 source rows per provider page. Treat them as opaque, transient values; never store them as a playlist snapshot. The application bounds browsing/refresh to 100 pages and detects repeated cursors. Mixed Music discovery is a bounded summary; filtered category searches paginate.

Older video subscriptions may retain a channel continuation for up to 24 hours alongside a complete, bounded cached prefix. These local checkpoints are removed with their prefix, unsubscribe, or metadata-cache clearing and never enter sync or backups. The native client forwards validated page sizes from 1 to 50. Channel continuation HTTP 400/404/410 failures map to `invalid_request` so this pager can restart once within its two-request batch; throttling, server errors, and network failures keep their ordinary backoff behavior.

`media_details` accepts an 11-character public video ID and returns a normalized `item` and an array of `chapters`. Each chapter contains a `title`, `start_seconds`, and `end_seconds`.

Resolution returns `id`, `kind`, `is_live`, nullable `duration_seconds`, `streams`, and `subtitles`. Each stream carries its expiring HTTPS `url`, `format_id`, `audio_codec`, `video_codec`, and required `headers`. Missing codec names normalize to `unknown`; `none` means the track is absent. Header names/values must not contain CR/LF. Video may have separate video and audio streams; music selects audio; live resolution requires an active live result. Subtitles are normalized entries with `language`, HTTPS `url`, `format`, and `automatic`. Only English and French tracks (including regional variants) are retained. Normalization selects one supported track per language, preferring manual captions over automatic captions and VTT over SRT, ASS, and TTML. Unsupported and duplicate encodings are omitted. All stream/caption URLs and headers are ephemeral and must remain out of logs, fixtures, and library records.

Video and direct music resolution use the visionOS client first, skipping unused HLS/DASH manifests while retaining webpage metadata and captions. Both use `--check-formats` to reject unusable formats before returning URLs; this reads test media bytes into temporary files. Provider/format failures retry once with yt-dlp's default clients and manifests. Network, timeout, and dependency failures return immediately. Video keeps the requested height limit (1080p by default). Foreground music without byte caching can select HLS with `--no-check-formats`, falling back to checked direct audio when unavailable. Live resolution uses the default clients and prefers HLS, with separate audio/video as a fallback.

Resolution may also return an `item` object using the normalized display fields above. Its identity must match the resolved media. This lets directly opened links acquire their public title, creator, duration and artwork without a second extraction. Only those detached display fields are persisted; stream URLs, headers and raw provider responses remain transient. An explicit link timestamp, including zero, overrides the remembered position and is applied when the backend becomes seekable; links without a timestamp retain normal resume behavior.

The app reuses at most 32 non-live resolutions for up to ten minutes in memory (90 seconds if any stream has no advertised expiry), with a 30-second margin before advertised URL expiration. Resolution keys include operation, canonical media ID, video height, and direct-audio selection. Concurrent identical requests share extraction while retaining independent cancellation. Retry invalidates the matching resolution. Preloaded audio can pass to foreground playback before optional copying finishes; downloads and complete local cache entries still take precedence.

Failures return a structured error:

```json
{"version":1,"id":"request-uuid","ok":false,"error":{"code":"unavailable","message":"Helper request failed","retryable":false}}
```

| Code | Meaning |
| --- | --- |
| `invalid_request` | Invalid version, operation, parameters, ID, or framing |
| `missing_dependency` | Missing/incompatible runtime, package, executable, or challenge solver |
| `network` | Provider transport failure |
| `timeout` | Provider request exceeded its deadline |
| `unavailable` | Public content cannot be accessed, including private/removed/account-required content |
| `provider` | Other provider/extraction or unexpected response failure |

The Vala client separately reports `PROTOCOL` (malformed JSON, version/ID/type mismatch, invalid normalized records), `PROCESS` (unsuccessful exit), and `OUTPUT_LIMIT`. Cancellation uses GIO's standard `IOError.CANCELLED`. Timeout is distinct from explicit cancellation. Download operations emit the progress events described below. Other operations still accept exactly one terminal response.

Responses are capped at 4 MiB including the final newline. The Vala client reads bounded chunks asynchronously and rejects NULs, invalid UTF-8, extra JSON records, and invalid normalized fields. The Python resolution subprocess independently caps raw stdout at 16 MiB and stderr at 128 KiB; duplicate subtitle encodings are reduced before the normalized response is checked against the separate 4 MiB protocol limit. Downloads cap child stdout at 4 MiB, stderr at 1 MiB, and individual output lines at 64 KiB. Provider socket timeouts are 15 seconds; the Vala client imposes a 45-second browsing/resolution deadline and a 180-second short-download deadline. Helpers inherit their own session/process group; cleanup kills the group on success, failure, cancellation, and timeout. Direct helpers are reaped with an uncancelled async wait. Descendants must not detach from the group.

Recognized Shorts are excluded using provider renderer types, `SHORT` content types, reel endpoints, and `/shorts/` navigation. Duration and aspect ratio never establish Shorts status. Missing/ambiguous metadata remains `unknown`; ordinary watch URLs are marked `regular`. ytmusicapi song/video results often lack Shorts metadata and remain `unknown`. This is a documented classification gap, not evidence that all short/vertical items are Shorts.

Upstream references: [YouTube.js setup](https://ytjs.dev/guide/getting-started), [ytmusicapi account-free access](https://ytmusicapi.readthedocs.io/en/stable/usage.html), [yt-dlp EJS/runtime requirements](https://github.com/yt-dlp/yt-dlp/wiki/EJS), and [GIO subprocess ownership](https://docs.gtk.org/gio/class.Subprocess.html). The installed pinned provider source was also checked when selecting calls and cursor accessors.


## Explicit proxy routing

Native helper requests include an optional `params.proxy` string: an HTTP proxy origin, including transient percent-encoded credentials when needed, or `""` to force a direct connection. This field is request-only: helpers must never return, log, cache, or persist it. Unsupported schemes fail as `invalid_request`; they never fall through to a direct connection. Capability operations remain offline and do not resolve proxy settings.

The native launcher clears inherited HTTP/HTTPS/ALL_PROXY/NO_PROXY variables for explicit requests. Python requests uses `trust_env=False` and explicit routing for both destination schemes. Authenticated yt-dlp routing uses a sanitized per-child environment so secrets do not appear in process command lines; unauthenticated/direct requests use `--proxy`, including its empty direct value. Deno creates a dedicated HTTP client and supplies it to YouTube.js fetch. Extraction requests can carry a separate `extractor_proxy` for GitHub assets. A standalone development probe using the system extractor without `params.proxy` retains its existing environment policy.

Only fixed HTTP proxy endpoints are supported, including for HTTPS destinations. The application resolves System routing for the helper's primary YouTube URL; helper subrequests inherit that route. Native playback redirects and HLS children similarly inherit the selected parent media route. Automatic/PAC and arbitrary per-host routing across these descendants are unsupported. A running download retains its per-process route until restarted. Proxy preferences and credentials never enter sync or portable backups; saved credentials use the desktop keyring.

## Development clip downloads and progress

`download_video` and `download_music` require `params.value` to be an 11-character public video ID and `params.directory` to be an existing absolute empty staging folder owned by the caller. A development clip supplies integer `params.seconds` of 1–30; the standalone probe defaults to 10. Omitting `seconds` selects a full download, as described below. They invoke the pinned nightly as an argument-array subprocess with user configuration, plugins, remote components, playlists, and retries disabled. FFmpeg downloads a short section. Video selects up to 1080p plus audio; music extracts best available audio without unnecessary transcoding.

Before the terminal result, downloads may emit:

```json
{"version":1,"id":"request-uuid","event":"progress","stage":"downloading","downloaded_bytes":0,"total_bytes":0}
```

The only stages are `downloading` and `processing`. Counters are nonnegative integers; zero totals mean unknown. Events omit filenames, provider messages, URLs, and headers. FFmpeg section downloads may report only start/completion rather than intermediate byte counts. Event IDs/versions, stages, counters, and allowed fields are validated before delivery. Events may be split across pipe reads. The 4 MiB protocol budget covers all records combined; progress is never accepted after the terminal response.

The terminal success result is `{"path":"/absolute/staging/media.webm","bytes":12345}`. Vala validates the path belongs directly to its staging directory, moves it to a unique ordinary destination without overwriting an existing file, and removes that job's remaining staging files asynchronously. Failure/cancellation stops and reaps the helper group before cleanup. SIGKILL/power-loss recovery is outside this experiment; an abandoned `.anthology-*` folder may be removed explicitly.

## Persistent downloads

`download_video` and `download_music` accept an absolute, caller-owned empty `directory` and an optional `height` (144, 240, 360, 480, 720, 1080 default, 1440, 2160, or 4320). Without `seconds`, the helper downloads the entire finished item. Optional integer `seconds` from 1 through 30 retains the bounded development clip route. Live/upcoming items are excluded. Audio selects best available without a fixed transcode target; metadata/artwork are embedded when supported, and raw information JSON is not saved or embedded.

Progress retains the existing fixed stages and numeric byte counters, throttled to roughly five-second updates. Completion returns only the staging `path` and positive `bytes`. The helper does not publish final files, update ownership, or modify the library. Vala verifies the staged file, journals publication intent, publishes exclusively, and commits completion/owners. The production caller uses a 24-hour deadline and the existing output/cancellation bounds. Destination selection and filename generation remain Vala responsibilities.

Music `related` accepts one canonical media ID and returns at most the requested `limit` normalized songs from an account-free watch/radio playlist. Provider feedback tokens, library flags, and like status are discarded. It has no continuation. Both providers filter recognized Shorts. Unknown classifications remain eligible, including legitimate brief recordings. Music autoplay fetches related songs for the current song and may fetch the original song's results separately when it needs to rebuild that context. Music radio uses one seed. Video autoplay may issue up to three individual related requests for the current video and recently played public IDs. Ranking, recent-ID exclusion, and conservative Music recording deduplication happen locally. Recommendation scores, history lists, local feedback, and creator affinity never enter helper parameters.


## Hover previews

The application uses the Deno helper's `video_preview`, which reads YouTube.js basic player metadata with its Android client and selects a public storyboard sheet without media format selection, manifests, or yt-dlp extraction. It accepts an 11-character public video ID and no continuation, and returns only `id`, a public HTTPS sheet `uri`, and bounded integer `columns`, `rows`, and `frames`. The Python helper retains its older preview operation for standalone compatibility.

Cold previews wait for a 200 ms dwell; warm decoded sheets appear immediately. Identical requests share work, the helper has a six-second deadline, and the complete metadata/image/decode operation has an eight-second deadline. The app validates identity and image host before fetching at most 2 MiB without cookies or redirects, then decodes asynchronously to at most 1536×1536 pixels. Only one preview is visible; leaving cancels unused work. Up to eight decoded sheets use at most 16 MiB in memory and expire after ten minutes without use; URLs and provider payloads are not persisted. Unsupported or unavailable storyboards leave the original thumbnail visible.
