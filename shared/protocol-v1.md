# Anthology library sync protocol 1

The Desktop repository owns this specification, `schema-v8.sql`, and
`tools/generate-shared.py`. Schema 9 adds the common sync infrastructure in
`sync-v1.sql`; it does not replace or weaken the existing library constraints.
Android vendors the shared files and verifies `manifest.json` during its build.
The generator's `--check` mode detects stale generated SQL, statement arrays,
embedded Vala, and manifest hashes. Desktop's native schema test compares a
historically migrated database with a fresh authoritative schema.

## Boundaries and transport

Desktop embeds an HTTPS host using libsoup and its native TLS backend. Android
is a client. There is one library group, one host, and multiple paired members.
No provider account is involved. Listening is disabled by default. Desktop does
not advertise a discovery service; pairing supplies the host address directly.
When disabled the network service stops; the local library remains writable and
its journal remains durable. Addresses are routing hints, never a
source of trust. Pairing pins the certificate fingerprint before credentials are
sent; subsequent requests must verify that same certificate identity.

The transport endpoints are `POST /sync/v1/pair` and
`POST /sync/v1/exchange`. Pairing consumes an expiring, single-use secret and
returns one random credential per device. Exchange authenticates the credential
before parsing or applying library payloads. Revocation invalidates that device's
credential. Device credentials and the TLS private key are separate from the
portable library data.

Requests are limited to 1 MiB. Changes contain at most 128 operations and senders
cap their combined encoded operations at 512 KiB. An operation is at most 64 KiB;
its scalar payload is at most 32 KiB, 32 recognized fields, with strings bounded
to 16 KiB. Causal vectors have at most 128 origins. The Desktop SQL worker stops
sync execution after a five-second instruction budget; transport concurrency,
connection timeouts, and retry limits are additional independent bounds. SQL
work runs on the serialized library worker. Android uses its local serialized
transaction and persistent background scheduling. Cancellation before commit
rolls the whole batch back; cancellation after commit may lose the response, and
retry is safe.

## Exchange envelope

An exchange request has the following shape:

```json
{
  "version": 1,
  "group_id": "32-lowercase-hex-characters",
  "epoch": "32-lowercase-hex-characters",
  "cursor": 0,
  "ack": 0,
  "share_history": false,
  "share_resume": false,
  "changes": []
}
```

The response includes `version`, `group_id`, `epoch`, `cursor`, `more`, `reset`,
`share_history`, `share_resume`, an `ack` array of accepted operation IDs, and a
`changes` array. The returned privacy flags are the intersection of the client's
and host's choices. Refused private operations are not acknowledged. Clients
retain them locally and avoid immediate retry loops when the host has declined
the category. Privacy category choices are local infrastructure, never synced
preferences.

Responses may include `remaining`, the number of eligible operations after
the returned cursor under the current sharing choices. It excludes filtered
operations and may change between pages as the library changes. Clients can
add it to the received count for the current transfer to show progress. When
this field is absent, the total is unknown. The field does not affect paging
or acknowledgement, including when a final exchange advances across a
filtered tail.

A client can set the optional `upload_complete` flag on an empty request once
its upload queue is empty under the negotiated sharing choices. A host that
supports completion reporting returns `complete: true` when that request
acknowledges the current cursor and the exchange has no new changes or reset.
It otherwise returns `complete: false`, and the client can confirm completion
in a subsequent exchange. Older implementations may omit either field.

`cursor` is a sequence in the host's journal, not a cross-device version.
`ack` in a request is the cursor the client previously committed durably. The
response cursor advances across explicitly unshared records, so private rows do
not block subsequent public changes. Turning sharing on resets the cursor for
backfill. A host privacy-policy change rotates the host epoch so paired clients
also backfill the newly allowed category.

A group mismatch requires explicitly forgetting the old pairing and pairing
again. A supported group with a changed epoch, or an out-of-range cursor, returns
`reset:true`, the current epoch, and a batch from cursor zero. The client retains
its complete local journal, requeues retained operations from every origin, and
replays the host journal. This recovers missing host changes from a surviving
replica. The host also keeps a durable checkpoint outside the library database
so restoring an older database head changes the epoch on the next host start.
A protocol-version mismatch is an actionable update-both-apps error.

## Operations, identities, and causal versions

Each immutable operation has these fields:

```json
{
  "id": "32-lowercase-hex-characters",
  "actor": "32-lowercase-hex-characters",
  "counter": 17,
  "clock": 42,
  "entity": "likes",
  "key": "video:youtube:aaaaaaaaaaa",
  "deleted": false,
  "data": { "id": "local-record-UUID", "media_id": "youtube:aaaaaaaaaaa", "mode": "video" },
  "context": { "another-actor-identity": 12 }
}
```

The example abbreviates the record payload. Actual ordinary record payloads
contain the columns of the corresponding Desktop table, including creation and
modification metadata. References to media, creators, and playlists are portable
natural keys rather than another device's SQLite foreign-key IDs. Unknown record
kinds, nested payload values, unsupported fields, non-public artwork, invalid
versions, and malformed batches are rejected transactionally. IDs are immutable:
reusing an ID with different semantic contents is an error. JSON object key order
does not change equality.

`actor` is a persistent random replica identity. Its counter increases for each
local operation. `clock` is Lamport logical time, advanced on local operations
and receiving another operation. `context` is a version vector of causal
knowledge, including transitively observed contexts. Receiving a later counter
establishes a causal prefix even when an earlier operation's private payload was
withheld. The vector describes happens-before, not arrival order or wall time.
Counters, clocks, and cursors are restricted to exact JSON integer range.

The authenticated device is the transport principal. A paired member is trusted
to replicate the library and may relay immutable operations from other actors
while preserving their provenance. This is necessary to recover a restored host
when an operation's original device is no longer available. Receiving an
operation marks it acknowledged locally and never emits a new operation, so
ordinary replication does not create change echoes.

Natural identities are:

| Entity | Wire identity |
| --- | --- |
| Media | `youtube:<service_id>` |
| Creator | `youtube:<channel-or-artist>:<service_id>` |
| Media credit | Media key + `/` + creator key |
| Follow | Creator key |
| Like | Mode + `:` + media key |
| Feedback | Mode + `:` + media or creator key |
| Local playlist | Its stable Desktop UUID |
| Saved upstream playlist | Mode + `:` + upstream playlist ID |
| Local playlist entry | Its stable occurrence UUID |
| Upstream entry with provider identity | Playlist key + `/upstream:` + provider entry ID |
| Upstream entry without provider identity | Playlist key + `/media:` + media key + `/occurrence:` + rank among that media's occurrences |
| Unidentified unavailable placeholder | Its stable occurrence UUID |
| Recent collection | Mode, kind, local flag, and collection identity |

Natural-key reconciliation preserves an existing physical local ID. Updates and
deletions retain the accepted wire incarnation even when the physical local ID
is an alias. Independent local playlists with the same title remain independent.
Duplicate media occurrences retain independent entry identities and order.
For upstream snapshots without provider entry IDs, matching by media occurrence
rank follows Desktop's existing snapshot reconciliation behavior.

## Conflict policies

A causally later record update wins. Concurrent deletion wins over an update.
Other concurrent edits choose the greater logical clock, then actor identity.
Device wall clocks are retained only for display recency and existing Desktop
metadata behavior; they do not decide conflicts.

Playlist additions are separate entry records, so independent additions merge.
Each entry's desired ordinal is a register; materialization sorts by that ordinal
and stable wire entry key, then assigns contiguous SQLite ordinals. Concurrent
reorders therefore converge predictably, including when their combined ordering
matches neither author's complete proposed order. Playlist titles resolve by the
same deterministic register rule.

Deletion barriers retain the deleted record's full identity, incarnation, actor,
counter, and operation ID. A deleted local playlist or occurrence UUID cannot be
revived. A saved upstream playlist can be deliberately saved again with a fresh
row UUID after observing all prior deletion barriers. Entries must also observe
all deletion barriers for their parent playlist. A stale offline addition or
refresh therefore cannot populate a newly saved incarnation of a deleted
playlist. A causally later explicit like/follow action may re-add that natural
record; a stale update cannot.

## History and resume

History is a play-event ledger projected into Desktop's existing aggregate
`history` table. A new selection or repeat creates a play event; extraction
retries and transport checkpoints do not. Existing play counts migrate as one
baseline event per device and item/mode. Merging populated independent libraries
adds those baselines without losing counts. Immutable operation IDs deduplicate
retries and repeated delivery. A checkpoint never increments history counts.

Explicit item removal and Clear history create causal clear barriers even when
the local history is already empty. A play contributes only if its context
observed every applicable clear barrier. Clear therefore defeats stale offline
history and concurrent unobserved plays. A new play after observing the clear is
recorded normally. Clear history emits separate history and resume operations,
so each category obeys its own sharing choice. Pausing history recording prevents
new play events on that device; saving resume positions remains independently
available. Explicit clears made offline or while sync is disabled propagate when
that category is next shared.

Resume checkpoints belong to an explicit playback session. A session begins on
a new selection/repeat, including when history recording is paused. Each session
has a monotonically increasing checkpoint sequence; its latest checkpoint may
move backward. Winning saved state is chosen by session creation's logical
version, then the session-local checkpoint sequence. Maximum position is never
the general merge rule. Completion is part of that checkpoint state, so a later
rewatch can be unfinished at a lower position.

A reset is a separate causal barrier. A session that did not observe a relevant
reset cannot restore progress, even if an old checkpoint is delivered after the
reset or its own operation clock is greater. A genuinely new session after the
reset can save positions normally. Remote commits update saved library state
and notify views; they do not call seek, play, pause, or stop on an active player.
Desktop coalesces ordinary checkpoints at ten-second intervals and flushes
important state; Android also deduplicates play receipts and ordered checkpoint
reports. New sessions, explicit resets, completion, and sharing changes flush
without waiting for a periodic checkpoint.

## Persistence, retention, and maintenance

Local SQL triggers append operations in the same transaction as the library
mutation. The legacy `changes` table remains a device-local audit foundation;
its revisions and sequences are never treated as cross-device versions.
Incoming operations are inserted, resolved, and materialized in one transaction.
Missing foreign-key dependencies retain dirty markers and are retried in the
next batch, so bounded batches and arrival order do not lose child records.
Durable cursor and acknowledgements commit with the incoming data.

During an Android pull with `more:true`, the validated journal, causal state,
dirty markers, and cursor commit durably, while physical library materialization
waits for the final catch-up batch. A clear later in the retained journal cannot
temporarily restore already-cleared history during initial sync or resync.
Existing local data remains usable during a partial or interrupted catch-up.
Client uploads drain clear/reset operations and playlist/entry deletion markers
before ordinary queued operations, so the host also receives barriers before
stale journal entries from the same source. Both paths remain bounded batches;
an interrupted catch-up continues from its durable cursor.

The portable allowlist is the catalog and creator identities/credits, follows,
likes, local and upstream playlists and entries, feedback, recent collections,
play events/clear barriers, and resume sessions/checkpoints/reset barriers.
The explicit portable-settings allowlist is empty in protocol 1. Active queues,
queue restoration, downloads and ownership, device/profile identity, filesystem
paths, cache files, hardware preferences, UI preferences, credentials, and
platform infrastructure remain local.

Metadata/cache eviction and the bounded recent-collection shelf do not emit
portable deletions. Explicit Clear history uses a semantic barrier. Database
maintenance therefore cannot erase another device's playback activity.

Protocol 1 retains the complete operation journal and all deletion barriers;
it performs no unsafe age-based compaction. Long-offline devices can rejoin
without an expiration deadline. This favors correctness and recovery but means
journal storage grows with library edits and playback checkpoints. A future
compaction protocol must add a membership frontier and snapshot generation;
clients predating that frontier must rebase from a retained snapshot and replay
local operations before advancing acknowledgements. It must not discard
unacknowledged deletion identities based only on elapsed wall time.

`protocol-v1-fixtures.json` is synthetic and consumed on both platforms. Native
Desktop and Android fixtures additionally cover migration, transactional
rollback, idempotency, clear/reset barriers, populated initial merge, sessions,
playlist occurrences, local-only data preservation, pairing, authentication,
revocation, TLS identity rejection, malformed requests, and disabled lifecycle.
