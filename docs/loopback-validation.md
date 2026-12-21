# Controlled HTTP playback validation

Use the [development build](development.md) with a visible Wayland surface.
The following Bash commands generate the 12-second H.264 fixture and run
three cycles of four conditions from its temporary directory. The benchmark
uses null audio and the Python server binds only to IPv4 loopback. Keep the
window visible. The commands retain reports and logs in the printed directory
for inspection. Remove that temporary directory when finished.

```bash
(
  set -eu
  repo=$PWD
  dir=$(mktemp -d)
  echo "$dir"
  cd "$dir"
  export XDG_DATA_HOME="$dir/data" XDG_CACHE_HOME="$dir/cache" XDG_CONFIG_HOME="$dir/config"
  export GSETTINGS_BACKEND=memory GDK_BACKEND=wayland ANTHOLOGY_PLAYBACK_TIMING=1
  export GIO_USE_VFS=local GDK_DEBUG=no-portals
  ffmpeg -hide_banner -loglevel error -nostdin -f lavfi -i testsrc2=size=1920x1080:rate=30 \
    -t 12 -an -c:v libx264 -threads 4 -preset fast -crf 20 -movflags +faststart video.mp4
  for cycle in 1 2 3; do
    for scenario in "256 450 0" "1024 0 0" "512 100 750" "2048 200 1500"; do
      set -- $scenario
      python "$repo/tests/measure_playback_network.py" "$repo/build/tests/measure-playback" video.mp4 \
        --kib-per-second "$1" --response-delay-ms "$2" --stall-ms "$3" \
        > "$cycle-$1.json" 2> "$cycle-$1.log"
    done
  done
)
```

Each GET delivers up to 32 KiB at a time, with a delay before the first
body byte and optional interruption after 128 KiB of that response. The
connection stays open and resumes at the same rate. This models a delivery
stall. TCP disconnections remain outside this test. The rate applies per response. On seek the
decoder can close a previous connection while the server still has bytes
in flight. The fixture reports bytes written, range count, last range and
stall count. The server interrupts pending sleeps and joins handlers on
shutdown. The caller retains ownership of the clip.

## Diagnosis

At `d3cad65`, multiple independent completion checks shared one opaque
error. The old benchmark accepted a post-seek restart with a position within
one second of the target. The native player temporarily returns the requested
position while a seek is pending. In one instrumented software run, the
benchmark declared recovery at 6.170 s at the exact 8.400 s target. The
buffering flag became true at 6.189 s and cleared at 10.162 s at position
8.433 s. A restart by itself did not establish advancing playback.

The benchmark now records restart separately. Recovery requires a restart,
a playhead advancing beyond the target and restart position within one second
of the target, and no active buffering. It samples on buffer changes and
every 20 ms. EOF must be within 250 ms of the expected end for these
constant-rate fixtures. First frame remains a GTK GL submission measurement.
The log distinguishes load, restart, buffering, first frame, seek and EOF.
On failure it includes partial timing, position, duration and the specific
failed check. Each playback has a 120-second deadline. The process deadline
allows both runs plus 30 seconds for initialization and shutdown.

A second defect reproduced with `size=640x360:rate=30` and `-t 1` at
1024 KiB/s and zero delay. The previous guard skipped the 0.7-second seek
because the target was at most one second. Playback reached EOF and failed
the mandatory seek check. Both modes now seek and finish. An invalid 13-byte
fixture failed with media category 8, partial timings and HTTP counters.

The historical two failed attempts have no per-check trace. All four
baseline comparisons from the temporary media directory succeeded here,
including three with event tracing. The short-clip failure and premature
recovery measurement are reproducible, but neither establishes why those
two historical attempts failed. No decoder performance conclusion follows
from comparing old and new seek numbers.

## Measurements

The generated file was 12,107,974 bytes, 1920 × 1080 at 30 fps, with
keyframes at 0 and 8.333 s. The target was 8.4 s. GTK 4.24.2 and libmpv
client API 2.6 ran on the host's native Wayland display with a 960 × 540
viewport. Each comparison ran software first and automatic second.
Timing traces were enabled. The desktop was shared with other validation
work and GTK reported an unavailable accessibility bus. These observations
characterize the harness under load. Use the [separate GPU measurements](gpu.md)
to assess decoder cost.

Each cell gives the median and full range of three comparisons. Delay and
stall are milliseconds per response. Restart and progress are measured from
the seek request. The old rows use the three instrumented baseline runs
at 256 KiB/s and 450 ms delay. Their progress column shows the old recovery
check, which accepted a stationary playhead. In every row software reported
`no` and automatic observed `vaapi`. The long runs preceded the native
decoder reporting change and could also observe `no` at teardown.

| KiB/s, delay, stall | Mode | CPU s | First frame ms | Buffering ms | Restart ms | Progress ms | Renderer drops | Decoder drops |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| old | software | 1.17 [1.05–1.21] | 2974 [2968–2975] | 8837 [8837–8871] | — | 3173 [3170–3193] | 0 [0–12] | 0 [0–0] |
| old | auto | 0.56 [0.09–0.64] | 1454 [1454–1455] | 9893 [8930–9904] | — | 1826 [1808–2026] | 0 [0–113] | 0 [0–0] |
| 256, 450, 0 | software | 1.17 [1.08–1.28] | 2966 [2966–2979] | 8829 [8829–8830] | 3171 [3156–3172] | 7169 [7162–7170] | 0 [0–0] | 0 [0–0] |
| 256, 450, 0 | auto | 0.62 [0.23–0.75] | 1453 [1453–1454] | 9883 [9883–9983] | 1815 [1802–1820] | 5697 [5689–5740] | 0 [0–0] | 0 [0–0] |
| 1024, 0, 0 | software | 1.06 [1.04–1.16] | 641 [640–644] | 1042 [1042–1042] | 689 [686–690] | 729 [726–730] | 0 [0–0] | 0 [0–0] |
| 1024, 0, 0 | auto | 0.23 [0.22–0.27] | 253 [253–253] | 0 [0–0] | 318 [318–320] | 363 [363–365] | 0 [0–0] | 0 [0–0] |
| 512, 100, 750 | software | 1.22 [1.06–1.25] | 2118 [2117–2118] | 3741 [3741–3741] | 2195 [2194–2196] | 4215 [4214–4217] | 0 [0–0] | 0 [0–0] |
| 512, 100, 750 | auto | 0.31 [0.22–0.31] | 1353 [1353–1354] | 4000 [3999–4217] | 1527 [1506–1527] | 3488 [3466–3489] | 0 [0–0] | 0 [0–0] |
| 2048, 200, 1500 | software | 1.06 [1.04–1.21] | 2029 [2029–2030] | 0 [0–0] | 2045 [2042–2045] | 2066 [2053–2067] | 0 [0–0] | 0 [0–0] |
| 2048, 200, 1500 | auto | 0.56 [0.54–0.65] | 1828 [1828–1828] | 0 [0–0] | 1867 [1863–1874] | 1896 [1888–1897] | 0 [0–0] | 0 [0–0] |

All 12 consecutive comparisons completed. Each pair made four range
requests. The two interrupted scenarios recorded four stalls per pair.
At 256 KiB/s, both restart medians were close to the old recovery medians
while advancing playback took about four seconds longer. A zero buffering
duration only means mpv never signalled a cache pause. Startup and seek
can still block while a response is stalled.

After rebuilding with the native decoder reporting change, 10 more
consecutive pairs completed with a 2-second 640 × 360 fixture generated
by changing the size and duration above. They alternated 1024 KiB/s with
no delays and 512 KiB/s with 100 ms response delay and 300 ms stall.
The latter logged two stalls per pair. All software runs observed only
`no` and all automatic runs observed only `vaapi`. These shorter checks
exercise playback and decoder reporting. The short fixture fits in one
range per mode.
