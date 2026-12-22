# Playback decoding and measurement

The **Hardware Decoding** preference controls libmpv. **Playback Statistics** in the main menu shows cached values including the active decoder, source frame rate, bitrates when known, frame drops and buffered time. The dialog refreshes once a second while mapped. **Use Copy-Based Decoding** bypasses direct interop for this session, for example if a driver produces corrupt frames or runs faster in copy mode. Turning off hardware decoding takes precedence.

See the [reliability report](reliability.md) for the current hardware matrix, per-process memory measurements, decoder switching, UI diagnostics and packaging results. The in-process results below are historical reference measurements.

## Selection and recovery

- yt-dlp keeps the requested height cap and existing combined-stream recovery. The native bridge leaves codec selection to mpv and FFmpeg, including H.264, VP9, AV1 and HEVC where available. A global preference for one codec would not reflect device, profile and driver support.
- The renderer passes GTK's own Wayland or X11 display to mpv and retains the GL context across reparenting. VA-API needs EGL interop. Direct NVDEC is offered on NVIDIA GL contexts. No fixed render node is selected. mpv tests each decoder against the stream and graphics device, then tries copy decoders and software. Other contexts start with copy decoders.
- [mpv's hardware decoder fallback](https://mpv.io/manual/stable/#options-hwdec-software-fallback) handles consecutive decode failures in the active stream. Its [decoder implementation](https://github.com/mpv-player/mpv/blob/v0.42.0/video/decode/vd_lavc.c) records attempted methods and can replay retained packets during startup. This avoids a second retry loop, stream reload or resetting the playback position. Corruption mid-stream may still lose frames until a keyframe. If a video output failure ends a file while the last confirmed decoder was hardware, Anthology retries the same queue occurrence at the saved position and pause state. A direct decoder may step down to copy and then software. A copy decoder goes straight to software. Each step can run once within the existing retry budget. A new occurrence restores the user's policy. A later positive software observation supersedes the first hardware frame. Missing data during teardown retains the most recent observation until replacement. GTK and MPRIS can change the pending position and pause state during decoder retries. Renderer startup failures without a hardware decoder remain terminal.
- GTK schedules rendering on its frame clock. The GL area draws on demand, including when a paused image needs redrawing after resize. A reusable GLib source coalesces mpv notifications and stays dormant between callbacks. The GTK thread releases GL resources before the shutdown worker terminates mpv.

## Offline comparison

Use the [private display wrapper](#paired-follow-up-with-independent-processes) to keep the player visible inside a virtual Wayland session. For the six-second AV1 case, use a temporary directory and a generated clip.

```bash
dir=$(mktemp -d)
ffmpeg -nostdin -hide_banner -loglevel error -f lavfi -i testsrc2=size=3840x2160:rate=60 \
  -t 6 -an -c:v libsvtav1 -preset 9 -crf 36 -g 60 -movflags +faststart "$dir/av1.mp4"
ANTHOLOGY_HEADLESS_GPU=1 bash packaging/ci/wayland.sh build/tests/measure-playback --compare "$dir/av1.mp4"
```

The benchmark plays with null audio on the same 960 × 540 GTK GL surface. It discards one warm-up per mode and rotates software, copy and automatic through all three starting positions. Inspect `decoder` and `observed_decoders` for actual selection. mpv sometimes clears `hwdec-current` just before EOF. The old two-run `--media` and [controlled HTTP](development.md) checks remain available.

### Results on the development host

Wayland EGL reported a Radeon RX 9070 XT on a dual-GPU AMD system. Native tests used mpv 0.42, GTK 4.24 and FFmpeg 9.1. Each cell gives median process CPU seconds and the observed range over three measured runs. Each clip lasted two seconds except the six-second AV1 2160p60 case. H.264 used libx264 veryfast CRF 20. VP9 used libvpx-vp9 realtime, cpu-used 8, CRF 30. All used testsrc2 and one-second GOPs. Every measured copy run observed `vaapi-copy`, every automatic run observed `vaapi`, and all software runs observed `no`. No local buffering events or decoder drops were observed.

First-frame latency and renderer drops are medians in software / copy / direct order. Peak RSS is the child process high-water mark from Linux getrusage across the **whole comparison**, including warm-ups, graphics surfaces, buffers and all three decoder modes. It cannot be assigned to one decoder. Initial H.264 and VP9 1080p60 measurements overlapped other desktop work and dropped many frames across modes. The repeats are included separately.

| Clip | Software (s) | Copy (s) | Direct (s) | First frame (ms) | Renderer drops | Peak RSS (MiB) |
| --- | --- | --- | --- | --- | --- | ---: |
| AV1 1080p30 | 0.66 [0.49–0.67] | 0.33 [0.32–0.53] | 0.27 [0.27–0.29] | 18 / 40 / 208 | 0 / 0 / 1 | 407 |
| AV1 1080p60 | 0.92 [0.91–0.92] | 0.60 [0.59–0.77] | 0.53 [0.53–0.53] | 216 / 213 / 208 | 1 / 1 / 1 | 392 |
| AV1 2160p30 | 1.16 [1.04–1.46] | 0.77 [0.42–0.78] | 0.41 [0.28–0.42] | 71 / 263 / 45 | 0 / 1 / 0 | 897 |
| AV1 2160p60 | 5.89 [5.86–5.90] | 2.47 [2.33–3.24] | 1.77 [1.59–1.87] | 55 / 250 / 44 | 0 / 1 / 0 | 958 |
| H.264 1080p30 | 0.48 [0.48–0.49] | 0.32 [0.32–0.32] | 0.28 [0.28–0.29] | 13 / 225 / 206 | 0 / 1 / 1 | 389 |
| H.264 1080p60 | 0.79 [0.65–1.00] | 0.44 [0.38–0.52] | 0.37 [0.33–0.51] | 22 / 223 / 12 | 47 / 53 / 45 | 394 |
| H.264 1080p60 repeat | 0.88 [0.88–0.88] | 0.62 [0.61–0.63] | 0.55 [0.54–0.55] | 209 / 214 / 11 | 1 / 1 / 0 | 399 |
| H.264 2160p30 | 1.08 [1.07–1.12] | 0.45 [0.41–0.46] | 0.29 [0.28–0.29] | 64 / 55 / 46 | 1 / 0 / 0 | 830 |
| H.264 2160p60 | 1.89 [1.85–2.56] | 1.39 [0.84–1.43] | 0.64 [0.55–0.82] | 235 / 242 / 31 | 1 / 1 / 0 | 834 |
| VP9 1080p30 | 0.59 [0.53–0.66] | 0.32 [0.32–0.51] | 0.29 [0.28–0.29] | 211 / 220 / 204 | 1 / 1 / 1 | 337 |
| VP9 1080p60 | 0.82 [0.82–0.92] | 0.37 [0.37–0.57] | 0.31 [0.28–0.42] | 218 / 226 / 215 | 26 / 56 / 53 | 354 |
| VP9 1080p60 repeat | 0.94 [0.92–0.95] | 0.61 [0.61–0.62] | 0.54 [0.54–0.54] | 211 / 17 / 206 | 1 / 0 / 1 | 355 |
| VP9 2160p30 | 1.24 [1.10–1.45] | 0.45 [0.44–0.48] | 0.29 [0.27–0.31] | 92 / 296 / 58 | 0 / 1 / 0 | 663 |
| VP9 2160p60 | 2.12 [2.08–2.37] | 0.83 [0.81–1.03] | 0.55 [0.54–0.73] | 234 / 246 / 209 | 1 / 1 / 1 | 703 |

### Interpreting the measurements

- The unmodified build at `7e84d10` ran the same AV1 2160p60 fixture software-first, with one discarded pair then three measured pairs. Median CPU time was 6.16 seconds [5.39–6.21] for software and 2.01 [1.88–3.12] for copy. Median renderer drops were 84 and 146. These runs did much less rendering, so compare the rotated runs above when judging decoder cost.
- In the rotated AV1 2160p60 comparison, direct VA-API used 28% less median CPU time than copy. First frame ranged from 28 to 46 ms for direct and 44 to 260 ms for copy. These short, compositor-sensitive trials do not establish performance on other GPUs. First frame measures when the GL submission completes. Physical scanout can come later.
- The [development guide's](development.md) 12-second 1080p30 H.264 local file took 2.97 CPU seconds in software and 0.59 with direct VA-API in a single run. Both dropped one renderer frame. The native prepared-audio and cancelled-handoff tests each recorded three idle libmpv dispatches in 500 ms after EOF.
- With the VA-API driver deliberately made unavailable, the generated AV1 file completed on software. The raw YUV rendering fixture verified software playback with the preference disabled before realization, enabled hardware fallback after a seek, fullscreen, floating and paused reparenting, light and dark appearance, statistics dialog focus and shutdown after unrealize.
- The native X11 and Wayland runs both observed direct VA-API. Staged GNOME 51 Platform tests initially failed to create the player because the Lua-free libmpv lacked the ytdl switch. After handling that missing option, Wayland decoded AV1 directly but X11 used software. Adding the [XPresent library](https://xorg.freedesktop.org/archive/individual/lib/libXpresent-1.0.2.tar.xz) to the Flatpak enabled mpv's X11 interop. Both backends then reported `vaapi` with the same 1080p30 AV1 clip. These checks used the benchmark with the staged runtime libraries, no networking and null audio.
- NVDEC, Intel, forced cross-device presentation and a mid-stream hardware device reset were not exercised. X11 was tested on a Wayland desktop. No live provider requests were made.
- An additional two-second HEVC 1080p30 clip generated with libx265 ultrafast used the same rotated comparison. Median CPU time in software / VA-API copy / direct VA-API order was 0.435 / 0.328 / 0.281 s, with ranges of 0.432–0.458 / 0.324–0.329 / 0.278–0.296 s. Median first frame took 209 / 228 / 206 ms. Each mode dropped one renderer frame at the median, with no decoder drops or buffering. Peak RSS was not recorded for this clip.
- The previous HTTP benchmark completed three of five pairs. See the [loopback investigation](loopback-validation.md) for the revised seek definition, limitations of the historical evidence and results across four delivery conditions.

## Paired follow-up with independent processes

Use a private headless compositor to keep the benchmark off the desktop.
The opt-in variable selects the GPU renderer for Sway. It leaves the physical
outputs and Anthology's normal backend and device policy alone. Use the
generated 6 s 4K60 AV1 clip above and a build with the measurement target.
Sway, wtype, D-Bus and a working EGL stack are required.

```bash
export ANTHOLOGY_HEADLESS_GPU=1
bash packaging/ci/wayland.sh build/tests/measure-playback --verify-switch vaapi "$dir/av1.mp4"
bash packaging/ci/wayland.sh build/tests/measure-playback --activity "$dir/av1.mp4"
bash packaging/ci/wayland.sh python3 tests/measure_gpu.py build/tests/measure-playback \
  --rounds 10 "$dir/av1.mp4" > "$dir/report.jsonl"
```

For NVDEC use `--verify-switch nvdec`. Include the app revision, distro,
CPU and GPU **models**, driver, GTK, mpv, FFmpeg, compositor, backend,
scale, refresh, GL extension when sandboxed, fixture recipe and JSON rows.
Check the active decoder sequence before classifying a run. Report failures
as well as successes. Exclude environment dumps, raw stderr, paths, bus
addresses, machine IDs and real media. GPU labels in one report are opaque,
stable across child processes and specific to that invocation. Missing
device identity is `unknown`. A missing counter is unavailable.

### Method

The comparison used x86_64 development builds of `d3cad65`, `10fdfd7`
and the revised playback implementation through `8c19cb5`. Later chapter
and accessibility changes are outside the measurement binary. Use separate
source trees and the same Meson options, dependencies, probe and clip.
For older trees copy `tests/measure_playback.vala`, `measurement-seek.vala`
and `measurement-poll.c` from the revised tests directory and use the
revised `measure_playback` source list in `tests/meson.build`. The activity
mode and cross-process GPU aliases were added after the main sweep.
Use the first binary as the positional argument and append
`--also /path/to/second --also /path/to/third`. Build numbers start at 0.

Sway 1.12, wlroots 0.20.3, GTK 4.24.2 GL, mpv 0.42, FFmpeg 9.1, null audio,
960 × 540 viewport, 8-bit AV1. The runner discarded one warm-up per build
and mode (round −1) and rotated the order across ten measured rounds.
All 90 measured runs reached EOF with no buffering or decoder drops.
All 30 software runs saw only `no`. The other runs observed the requested
VA-API mode. Seven copy and five direct runs also sampled `no` after the
hardware observation. The samples cannot separate teardown from a late
fallback. Background activity, including builds and tests, varied.

### CPU and memory

Each CPU cell shows median [range] and sample standard deviation in
seconds from load to EOF. At ten observations the nearest-rank p95 equals
the upper endpoint. Pre-load CPU includes GTK and mpv initialization in
a fresh process and is outside this interval. Peak RSS is the median of
sampled process high-water marks, in MiB, in software / copy / direct order.

| Revision | Software | VA-API copy | Direct VA-API | Peak RSS |
| --- | --- | --- | --- | --- |
| d3cad65 | 4.831 [4.459–6.128] ±0.521 | 1.243 [0.967–1.980] ±0.386 | 0.279 [0.246–0.476] ±0.083 | 557.8 / 289.2 / 217.5 |
| 10fdfd7 | 4.728 [4.518–5.589] ±0.309 | 1.093 [0.933–1.886] ±0.285 | 0.271 [0.239–0.407] ±0.055 | 557.5 / 289.3 / 217.7 |
| Revised | 4.550 [4.445–6.092] ±0.543 | 1.119 [0.924–2.071] ±0.381 | 0.273 [0.239–0.534] ±0.113 | 557.8 / 289.1 / 217.6 |

Revised medians below. Phase medians need not sum. Frame submission is
a GTK GL render signal. RSS includes buffers, allocator retention and
mapped graphics memory. The external Linux sampler reads status and
per-client DRM fdinfo every 100 ms. Its CPU is outside the child clock.

| Metric | Software | Copy | Direct |
| --- | ---: | ---: | ---: |
| Pre-load CPU, s | 0.102 | 0.102 | 0.102 |
| Load through first frame CPU, s | 0.196 | 0.067 | 0.047 |
| First frame to EOF CPU, s | 4.354 | 1.054 | 0.225 |
| First frame elapsed, ms | 292 [291–333] | 288 [276–296] | 240 [240–265] |
| CPU in 500 ms after stop, ms | 0.041 | 0.050 | 0.049 |
| Middle-half RSS, MiB | 557.1 | 289.1 | 217.5 |
| Renderer drops | 1 [1–3] | 1 [1–11] | 1 [1–16] |
| DRM gfx time / elapsed, % | 77.0 | 74.9 | 75.6 |
| DRM dec time / elapsed, % | unavailable | unavailable | 38.6 |
| GDK presentation median, ms | 16.551 | 16.583 | 16.634 |
| Median of per-run presentation p95, ms | 17.135 | 17.033 | 16.892 |
| Range of presentation p95, ms | 16.971–18.115 | 16.899–24.453 | 16.810–27.459 |
| Presentation intervals over 33.334 ms | 2 / 3590 | 1 / 3580 | 8 / 3585 |
| Missing presentation times | 10 | 10 | 0 |
| Frame clock p95, ms | 16.667 | 16.667 | 16.667 |
| Nonpositive frame clock intervals | 12 | 80 | 6 |

No nonpositive presentation intervals were observed. All intervals include
paints unrelated to video. The frame clock and feedback series can differ.
[wlroots headless output](https://gitlab.freedesktop.org/wlroots/wlroots/-/blob/0.20.3/backend/headless/output.c)
uses a timer. These observations cannot measure panel scanout.

In a separate device check on this private display the graphics and direct
decode counters mapped to a Radeon 610M. Copy used the same graphics
device and also a Navi 48 discrete GPU. Its `enc` counter reached a median
32.9% in the main sweep. This counter cannot be interpreted as a separate
decode measurement. Engine times are client activity proxies. No device
was pinned and no cross-device DMA-BUF import was established.

The earlier desktop comparison used a different graphics path. Two complete
rotated rounds on that desktop before stopping the visible probe gave software
CPU medians of 6.406 / 6.611 / 6.532 s in revision order. Revised copy and
direct medians were 3.317 and 1.713 s. Presentation p95 medians were
20.835 / 37.502 / 37.503 ms in mode order, with frame clock p95 of
16.668 / 31.251 / 31.251 ms. Excluded a partial third round. The hardware
tail appears in both GTK series and largely disappears on the virtual
display. The compositor, output cadence and active GPU changed together.
Neither physical stalls nor a pure sampling artifact can be isolated.

The paired median software CPU differences were −0.138 s from the first
to second build and −0.098 s from the second to revised. The historical
5.89 → 6.47 s increase did not recur consistently across revisions.
The bulk of the variation is after the first frame. The host was shared,
the decoder options and FFmpeg build were held fixed, and thread scheduling,
allocation cost and measurement overhead were not independently controlled.
A follow-up on the same virtual display with the revised probe in one
shared process gave 4.427 / 0.971 / 0.276 s medians across three rounds.
One fresh-process round immediately afterwards gave 4.434 / 0.983 / 0.313 s.
These controls do not support assigning the entire historical change to
process isolation. No policy or performance tuning follows from these data.

### Window activity

Three separate runs of `--activity` used the same clip and private display.
The 500 ms sampling windows counted default GLib context polls with nonzero
timeouts, including the timer itself. This approximates blocking wait
activity and excludes other threads. Initial idle includes startup work.

| State | Median CPU, ms | Median poll attempts |
| --- | ---: | ---: |
| Initial idle | 18.271 | 3 |
| Playing | 22.554 | 110 |
| Paused, second interval | 0.044 | 1 |
| Unmapped, second interval | 4.681 | 32 |
| Remapped | 22.399 | 79 |

The decoder stayed on `vaapi`. The playhead held while paused and advanced
while hidden and after remapping. Sway never indicated minimized state.
The hide/show probe exercises GTK visibility. Tray integration and actual
minimization need a desktop that provides them.
