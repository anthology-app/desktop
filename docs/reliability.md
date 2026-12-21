# Playback and desktop reliability checks

The starting revision was `d3cad65`. Tests used x86_64 CachyOS, GTK 4.24.2, libadwaita 1.10, native mpv 0.42 and FFmpeg 9.1. The [HTTP](loopback-validation.md), [MCP](mcp.md#offline-validation) and [community](community-validation.md) reports cover separate experiments.

## Display and decoder matrix

| Environment | Evidence | Result or limit |
| --- | --- | --- |
| Dual AMD host, RX 9070 XT, native Wayland EGL | Physical GPU, generated AV1 2160p60, normal GTK backend selection | Direct VA-API, VA-API copy, software and direct again during one load. Also passed with the release build. |
| Same machine, X11 EGL via XWayland | Physical GPU, one invocation with `GDK_BACKEND=x11` | Same sequence. Native Xorg remains untested. |
| GNOME Platform 51, Mesa GL extension | Staged runtime, real DRI, separate Wayland and X11 sockets, network off | See [Flatpak results](flatpak.md). |
| Headless Sway, software GL | Synthetic raw frames, AV1 and two virtual outputs | Resize, paused reparenting, floating, fullscreen, remapping and removal of a secondary output. No physical hotplug test. |
| Intel VA-API, NVIDIA NVDEC and mixed-vendor offload | Code and driver documentation review, simulated decoder names | No physical verification. No evidence about specific profiles, cross-device imports or driver versions. |

Anthology leaves backend selection to GTK. The bridge passes the native display to [libmpv's render API](https://github.com/mpv-player/mpv/blob/v0.42.0/include/mpv/render.h) and renders to the current [GtkGLArea](https://docs.gtk.org/gtk4/class.GLArea.html) framebuffer. Its resize signal supplies the buffer dimensions. At 1.25× surface scale GTK reported 1500 × 1200 for a 750 × 600 widget. This matched the older integer calculation here. No fractional cropping was reproduced. mpv and the driver negotiate hardware surfaces. Seeing `vaapi` alone does not prove end-to-end zero-copy presentation.

The [FFmpeg hardware acceleration options](https://ffmpeg.org/ffmpeg.html#Advanced-options), [Intel media driver](https://github.com/intel/media-driver), [Mesa drivers](https://docs.mesa3d.org/systems.html) and [NVDEC capability queries](https://docs.nvidia.com/video-technologies/video-codec-sdk/13.0/nvdec-video-decoder-api-prog-guide/index.html) leave codec, bit depth and interop support device-dependent. No preference order, device path or driver override was added.

## Reproduction and failure handling

Generate the [six-second clip](gpu.md#offline-comparison) first. Keep the window visible. These checks use null audio. The switch probe fails if the requested decoder is unavailable, the playhead stops or the item reloads. Use `nvdec` instead of `vaapi` on an appropriate NVIDIA system.

```bash
build/tests/measure-playback --verify-switch vaapi "$dir/av1.mp4"
GDK_BACKEND=x11 build/tests/measure-playback --verify-switch vaapi "$dir/av1.mp4"
python3 tests/measure_gpu.py build/tests/measure-playback "$dir/av1.mp4" > "$dir/results.jsonl"
build/tests/test-playback -p /playback/decoder-recovery
```

The physical test switches policy. A separate fake backend injects video output failures, including a copy-only NVDEC observation, an in-stream software fallback and terminal errors. It checks one load per tier, the same occurrence, a French subtitle, 1.5× speed, a 720p quality change, the latest seek and pause commands via MPRIS, sleep during backoff and reset on a new occurrence. An unavailable decoder property at teardown previously looked like software, while retaining the first hardware frame could override a later real software fallback. The bridge now distinguishes these cases and discards stale replies. The raw YUV rendering test injects a late hardware reply after a newer software observation.

For the virtual output check, run the player in the [private Sway environment](development.md#desktop-fixtures), set HEADLESS-1 to scale 1.25 and create HEADLESS-2 at 3200 × 1800, 90 Hz and scale 2. Move the visible player to the second output and back, then disable the second. Playback reached EOF. The first output advertised no refresh rate. Real mixed refresh, physical sleep, minimization across desktop environments, compositor loss, driver resets, independent GL context recreation and unsupported hardware profiles remain unverified. Reparenting retained the context. No GPU reset was attempted.

## AV1 3840 × 2160 at 60 fps

One process per run, 960 × 540 logical viewport, one discarded warm-up per mode, then three rotated rounds. Each cell gives the median [minimum–maximum] of three runs. GTK reported Wayland. Every measured mode reported only the expected decoder. No buffering or decoder drops occurred.

| Metric | Software | VA-API copy | Direct VA-API |
| --- | ---: | ---: | ---: |
| Previous CPU seconds, shared process | 5.89 | 2.47 | 1.77 |
| CPU seconds | 6.473 [6.162–6.521] | 2.490 [2.440–2.762] | 1.835 [1.617–1.892] |
| First GL submission, ms | 273 [128–274] | 273 [268–278] | 234 [234–261] |
| Renderer drops | 1 [1–1] | 1 [1–2] | 1 [1–1] |
| Sampled peak RSS, MiB | 552.7 [552.6–552.8] | 283.6 [283.4–283.7] | 212.0 [211.9–212.4] |
| Middle-half median RSS, MiB | 552.0 [551.9–552.2] | 283.4 [283.2–283.5] | 212.0 [211.7–212.4] |
| CPU ms in 500 ms after stop | 0.074 [0.036–9.034] | 0.042 [0.032–0.209] | 0.037 [0.036–0.049] |
| GDK median interval, ms | 16.667 [16.667–16.667] | 12.501 [12.501–12.502] | 12.501 [12.501–12.501] |
| GDK p95 interval, ms | 20.834 [20.834–20.835] | 37.501 [33.335–37.502] | 37.501 [37.501–37.502] |
| DRM graphics engine time / playback time, % | 10.6 [10.4–11.5] | 10.2 [9.6–10.9] | 8.0 [7.8–8.3] |

Linux status and fdinfo samples every 100 ms include graphics allocations and setup. DRM time is a per-client proxy. The driver exposed an `enc` counter but no distinct decode counter. GDK intervals include all reported paints and cannot establish scanout cadence. The native audio tests observed two to three idle mpv dispatches per 500 ms across runs. These exclude unrelated main-loop wakeups.

A synchronous decoder check introduced during development increased median direct renderer drops from 1 [1–4] at baseline to 13 [1–14] in nine paired comparisons. Two instrumented calls took 198 and 203 ms, both with 13 drops. Removing just the query gave one drop twice. The final asynchronous probe restored the one-drop result while checking the actual decoder. Fresh processes, background load and different startup costs limit comparisons with the older CPU and first-frame figures. The higher software CPU time remains unexplained. No decoder policy changed.

## UI diagnostics and accessibility

Run the [desktop fixtures](development.md#desktop-fixtures) on a separate UI-enabled build. For the traces, start the affected process in GDB inside the private compositor, break on `g_log_writer_default`, inspect the structured MESSAGE field and record `bt 65`. For allocation failures inspect the widget address in the message with `gtk_widget_get_parent` and `g_type_name_from_instance`. Addresses vary by process.

| Diagnostic | Before → final | Trace and interpretation |
| --- | --- | --- |
| GtkBox without allocation | 12 → 0 | The motion fixture showed GtkBox → GtkViewport → GtkScrolledWindow → AdwBreakpointBin → GtkStack → AnthologyPlayerPane. Adjustment notifications fired during allocation and changed child size requests before snapshot. The pane now coalesces the work on the next frame tick and removes it on stop. The motion test forwards all logs and fails on this diagnostic. |
| Duplicate presentation times | 7 → 7 | Mini-player actions, about 16.4 ms difference. GTK → libffi → Wayland dispatch → GLib main loop → application run. Two throttling-hint warnings also remained. |
| SVG time went backward | 1 → 3 | Search toggle reproduced a 25 µs delta. GTK signal emission and GLib frame dispatch were on the stack. |

The latter two traces implicate GTK timing and compositor feedback in the private environment. The evidence does not isolate one upstream component. Anthology does not submit presentation timestamps. Six AdwClamp sizing diagnostics remained. A baseline Pango invalid UTF-8 warning did not recur in three menu reruns or the final suite. One intermediate run under load reported an invalid scrollbar height in the chapter fixture and a one-pixel scroll mismatch on Back. Both passed unchanged on the final run. The cause of these intermittent failures remains open.

ASan and UBSan checks covered decoder recovery, request cancellation, community responses, menus and rendering. The [waiter lifetime fix](community-validation.md#offline-checks) cleared the reproducible application leak. No invalid memory access or undefined behavior was identified in these checks. LeakSanitizer still reported 529,851 bytes for rendering and 600,988 for menus, with stacks including Fontconfig, graphics libraries and the host overlay. Attribution remains incomplete.

The final 51 UI cases passed in three isolated Sway sessions with XWayland disabled. Additional community, MCP and rendering fixtures passed with `ADW_DEBUG_HIGH_CONTRAST=1 GDK_DPI_SCALE=1.25`. The suite exercises light, dark, narrow layouts and keyboard focus. For AT-SPI, start a registry on the isolated session bus, override the fixture default with `GTK_A11Y=atspi` and inspect the synthetic windows with an AT-SPI client while running the rendering, MCP preferences, community and download checks.

At 1.25×, inspection found a focusable copy switch, decoder list item and value labels, access combo, four named permission switches, a timeline slider describing categories and timestamps, skip text, Undo, Jump to Highlight and the original DeArrow title. The tests also activate a custom permission and verify the resulting mask. Some libadwaita row descriptions were empty over AT-SPI despite visible child labels. Dislike count and percentage have textual labels in the implementation. Spoken announcements, full focus order, manual skip, hardware switch and ratio exposure still need confirmation with a screen reader. The ordinary host bus was unavailable.

## Packaging and repeatability

The [Flatpak guide](flatpak.md) covers staged runtime checks. Native validation used a source staging tree, release Meson build with installed helpers and temporary DESTDIR under /usr, cached Deno inputs, Python dependencies from the development environment, desktop-file-validate and `packaging/check-installed.py --root`. The staged binary passed isolated startup, URI forwarding, rejection and shutdown checks in C, C.UTF-8, en_CA.UTF-8 and en_US.UTF-8. No clean Arch container or chroot was available. Fresh dependency installation, pacman transactions and aarch64 remain untested. No system packages, user installation or graphics settings were changed.
