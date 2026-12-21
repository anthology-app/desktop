# Community service validation

Community features stay off by default. These tests use temporary SQLite libraries. Neither test opens the user's library, uploads submissions, records views or casts votes.

## Reproduce

From a configured native build, run the offline regression test with loopback sockets available.

```sh
meson compile -C build test-community test-community-live
meson test -C build 'optional community services and response validation' --print-errorlogs
```

The live probe requires explicit consent via the command line. Run it once on a network that permits the three public services.

```sh
build/tests/test-community-live --live
```

A build configured with `-Dlive_probes=true` also registers this command as `live community services` in the Meson live suite. The probe refuses other URLs and duplicate lookups. It uses the system proxy policy, including captured environment settings. It omits raw response bodies, URLs and credentials from output.

## Results on 2026-12-21

Both Meson tests passed on x86_64 CachyOS with libsoup 3.8.2 and JSON-GLib 1.10.8. The live probe made one GET per row. Its two public example IDs share the four-character SHA-256 prefix `5f6b` from the [SponsorBlock privacy example](https://github.com/ajayyy/SponsorBlock/wiki/K-Anonymity). A prefix narrows the candidate set and does not guarantee anonymity.

| Upstream contract | Information sent | Observed result |
| --- | --- | --- |
| [SponsorBlock segments](https://wiki.sponsor.ajay.app/w/API_Docs) | Prefix and repeated category and action filters | The production parser returned matching segments for `ifI_fwg55k8`. |
| [DeArrow branding](https://wiki.sponsor.ajay.app/w/API_Docs/DeArrow) | Prefix only | The response included both arrays for `dQw4w9WgXcQ`. The client accepted a title and thumbnail timestamp, then found the same branding in memory. |
| [Return YouTube Dislike](https://returnyoutubedislike.com/docs/fetching) | Full public ID `dQw4w9WgXcQ` | The response ID matched and both count fields were nonnegative integers. |

The first trial used the music video for all three lookups and found no matching segments with the selected categories. The final probe uses the documented intro example for SponsorBlock. A changed or withdrawn submission can fail a future live check. No live thumbnail image was requested. Fetching that separate image in the app sends the video ID and timestamp to the thumbnail server. The probe does not assess the accuracy of dislike estimates.

## Offline checks

- Synthetic prefix collisions exercise exact ID matching. The fixtures reject malformed timestamps, unsupported actions and invalid vote data. DeArrow considers only the first ranked submission, accepts a moderator lock or a nonnegative score, and preserves originals if requested or untrusted.
- Disabled-service calls issue no requests. Shared DeArrow and dislike lookups cover cancellation by one consumer, cancellation on preference changes, hits, misses, expiry, backoff and eviction.
- A non-forwarding local HTTP proxy exercises the actual Soup transport. It checks GET routing, refusal of redirects, the 512 KiB response cap and prevention of a second request after HTTP 429 or 503. The tests cover numeric and HTTP-date `Retry-After` values. Empty and signed numeric fields now fall back to 60 seconds. Vala's integer parser previously accepted an empty field as zero, shortening the cooldown to one second.
- JSON-GLib truncated a string at an escaped NUL, so a malformed ID with extra data matched the requested video. The transport now rejects Unicode and nonstandard octal NUL escapes before parsing, while accepting literal backslash text.

LeakSanitizer reported 512 bytes in eight allocations from queued requests. The shared browsing budget retained a delegate through its own closure. Disconnecting the callbacks and clearing the delegate now releases the waiter and its cancellation token. The same cycle affected pending browsing results and artwork textures. Artwork now shares the provider completion code so cancellation and completion run on the same main context. Weak references verify release after promotion and cancellation. The two suites below passed after the fix.

```sh
meson setup build-community-asan -Db_sanitize=address,undefined
meson test -C build-community-asan --print-errorlogs \
  'browsing request order, cancellation and wakeups' \
  'optional community services and response validation'
```

No live rate limits were triggered deliberately. The application backs off in memory per host and shares the SponsorBlock cooldown with DeArrow. The probe does not measure sustained quotas, aggregate traffic across processes or real authenticated proxy deployments. See [Return YouTube Dislike's usage limits](https://returnyoutubedislike.com/docs/usage-rights).
