# Playback and desktop reliability checks

The [follow-up investigation](#follow-up-investigation) starts at `10fdfd7`. The historical comparison below started at `d3cad65`. Tests used x86_64 CachyOS, GTK 4.24.2, libadwaita 1.10, native mpv 0.42 and FFmpeg 9.1. The [HTTP](loopback-validation.md), [MCP](mcp.md#offline-validation) and [community](community-validation.md) reports cover separate experiments.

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

Generate the [six-second clip](gpu.md#offline-comparison) first. For focus isolation use the [headless GPU commands](gpu.md#paired-follow-up-with-independent-processes). The following direct invocations present windows on the active desktop. They use null audio. The switch probe fails if the requested decoder is unavailable, the playhead stops or the item reloads. Use `nvdec` instead of `vaapi` on an appropriate NVIDIA system.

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

## Follow-up investigation

The follow-up preserves the default backend, decoder order, permissions,
schema, application version and extractor pin. The [paired GPU report](gpu.md#paired-follow-up-with-independent-processes)
separates physical-device measurements from desktop scanout. See also the
[loopback](loopback-validation.md#transport-faults), [MCP](mcp.md#scaling-and-cancellation),
[community](community-validation.md#offline-lifecycle-and-memory-follow-up)
and [Flatpak](flatpak.md#independent-build-checks) results.

| Evidence | Scope and result |
| --- | --- |
| Physical GPU, virtual outputs | Dual AMD host. Direct VA-API and graphics on Radeon 610M in a device-mapped private Wayland check. Copy also used the discrete Navi 48. Flatpak Wayland-only and XWayland-only probes advanced through direct → copy → software → direct in one load. |
| Physical GPU, limited media coverage | Generated 4 s 1280 × 720 30 fps 10-bit AV1 Main (`-vf format=yuv420p10le -c:v libsvtav1 -preset 11 -crf 36 -g 30`). Switch points at 0.267, 0.533, 0.800 and 1.067 s. FFprobe reported unknown transfer. No HDR output claim. |
| Controlled failures | Setting `LIBVA_DRIVER_NAME=anthology-unavailable` for the probe alone produced software through EOF. Raw YUV exercised unsupported hardware decoding. Backend doubles covered direct and copy failure, asynchronous decoder replies, in-stream fallback, backoff, sleep, exhaustion and new occurrences. |
| Code inspection | GTK owns the GL context and native display. mpv selects hardware. The [bundled patch review](flatpak.md) covers Wayland display ownership, failure paths and potential device differences. No pinned node or vendor workaround. |
| Confirmed outside Anthology | The AdwClamp size discrepancy and GDK duplicate feedback reproduce in standalone programs. The clamp ordering was isolated to a specific size calculation. A separate GTK list control also reproduced integer truncation. |
| Unverified | Intel integrated/discrete, both NVIDIA kernel module variants, NVDEC hardware, mixed vendors, forced DMA-BUF sharing, native Xorg, independent GL recreation, driver or device loss, compositor reconnection, hardware suspend, real minimization, mixed physical outputs, HDR presentation, additional profiles, aarch64 and spoken Orca output. |
| Unresolved | Exact origin of the historical UTF-8 event, individual SVG and throttling triggers, the desktop timing tail, external allocation lifetime, Unicode latency spikes and the two old HTTP failures. A malformed range still led to repeated GETs in one libmpv load. No host hardware disruption was attempted. |

**Recovery.** Disabling hardware while waiting to retry cleared the
decoder tier. That lost the pending seek target for transport commands
and could repeat a failed tier on re-enable. The coordinator now preserves
the in-flight tier while the backend honors the disabled preference.
`build/tests/test-playback -p /playback/decoder-recovery` turns decoding
off and back on around an MPRIS seek, changes quality and simulates sleep.
It checks pause, position, subtitles, speed, occurrence and load count.
A fake decoder observation verifies policy only. Physical switches verify
`hwdec-current` and progress. A renderer that never initializes remains
terminal. No evidence supports a generic reset/reload loop.

### Diagnostics and reproductions

[Sanitized backtraces](gtk-traces.md) retain every captured frame for four
warnings. Matching GTK, Wayland and libadwaita symbols resolved the important
calls. Some GLib, GObject and libffi frames lacked symbols. In GDB on
x86_64 use `break g_log_writer_default if ($rdi & 28)`, then `bt 90`.
For the card layout use `break gtkboxlayout.c:573` with
`ANTHOLOGY_UI_CHECK=music-details`. For the SVG trace use
`ANTHOLOGY_UI_CHECK=search-toggle`. For the two GDK traces use
`test-mini-player-actions`. Keep private paths and process arguments out
of shared logs.

The standalone controls in `tests/reproducers/` intentionally exercise
diagnostics, so run them separately from the automated suite. Use an
existing private scratch directory for `dir`.

```bash
valac --directory "$dir" --pkg libadwaita-1 tests/reproducers/clamp.vala -o "$dir/clamp"
valac --directory "$dir" --pkg gtk4 tests/reproducers/scroll.vala -o "$dir/scroll"
valac --directory "$dir" --pkg gtk4 tests/reproducers/timing.vala -o "$dir/timing"
bash packaging/ci/wayland.sh "$dir/clamp"
bash packaging/ci/wayland.sh "$dir/scroll"
bash packaging/ci/wayland.sh "$dir/timing"
ANTHOLOGY_HEADLESS_GPU=1 bash packaging/ci/wayland.sh env GSK_RENDERER=vulkan "$dir/timing"
```

- **Chapter scrollbar.** The adjustment changed during allocation. Making the next sibling visible synchronously invalidated the child count used by [GtkBoxLayout](https://github.com/GNOME/gtk/blob/4.24.2/gtk/gtkboxlayout.c#L1142). The old fixture failed with an invalid negative height under `MALLOC_PERTURB_=79`. A coalesced tick now reads the current adjustment after layout. Shutdown removes it. A method connection also removes the closure retaining the scroll widgets. Six focused runs checked overflow, a positive non-overlapping scrollbar and hiding after the list shrank.
- **Video grid.** The channel section of music-details reported three GtkButton minimum heights of 98 versus 589827 at width 1048576. GDB showed [GtkBoxLayout.distribute_remaining_size](https://github.com/GNOME/gtk/blob/4.24.2/gtk/gtkboxlayout.c#L541) reaching its search limit through the card overlay and `BrowseRowWidget.size_allocate` at 1344 × 216. Widening a 16:9 thumbnail increases the height it requires. The homogeneous grid now reuses the creator card bin to answer width requests independently of height, then measures height at the selected width. The fixture forwards diagnostics and fails on this error.
- **AdwClamp.** The menu fixture had a test-only clamp around a video card. In libadwaita 1.10.0 a standalone 208 px child with a 320 px maximum reproduced 180 minimum versus 117 natural. [AdwClampLayout](https://github.com/GNOME/libadwaita/blob/1.10.0/src/adw-clamp-layout.c#L282) recomputes the unconstrained minimum at the maximum width while retaining the narrower natural height. This violates GTK's minimum/natural ordering for this child. The menu fixture now uses the production tile and asserts the 320 px allocation.
- **Duplicate presentation.** GDB traced a 16.435 ms conflict through Wayland feedback, `gdk_frame_clock_presented` and [GDK frame timings](https://github.com/GNOME/gtk/blob/4.24.2/gdk/gdkframetimings.c#L519). [Wayland surface timing](https://github.com/GNOME/gtk/blob/4.24.2/gdk/wayland/gdksurface-wayland.c#L280) also has a frame-callback path. The independent popup/spinner fixture reproduced the duplicate on virtual Sway with software GL at 1.25×, hardware Vulkan and a separate reduced-motion run. An integer-scale software GL attempt timed out before reporting a warning. The [related upstream discussion](https://discourse.gnome.org/t/how-to-avoid-duplicate-call-with-different-values/36355) does not determine responsibility between GTK and the compositor.
- **Throttling and SVG.** Reopening the mini-player popup reached Wayland `show_popup`, `gdk_surface_thaw_updates`, `gdk_frame_clock_start` and the throttling check during preparation. Search toggle showed [gtk_svg_advance](https://github.com/GNOME/gtk/blob/4.24.2/gtk/svg/gtksvg.c#L2422) receiving an earlier time by 26 µs during frame-clock update. Neither exact warning was isolated to an independent component. Weston 16.0.93 headless kiosk lacked a usable seat for the menu test and exited with a broken display connection in the standalone timing check. This is an inconclusive comparison. Private XWayland produced a different warning in the standalone probe, `gdk_frame_timings_submitted() called on submitted frame`.
- **Text.** The older UTF-8 trace reached Pango via a label and AdwBanner before the saved title lifetime correction in `d3cad65`. It did not recur. The earlier warning cannot be conclusively attributed.

### Search popup timing on headless Wayland

The [Wayland job for PR #6](https://github.com/anthology-app/desktop/actions/runs/50970837786/job/157357616396) aborted in `test-search-ui` on GTK 4.24.2. GDK reported two presentation times 16.155 ms apart for the same frame. The [standalone timing trace](gtk-traces.md#duplicate-presentation-feedback) shows one feedback path. Disabling `wp_presentation` alone still reproduced the warning locally. The Wayland trace showed frame callbacks for the window and popup arriving together immediately before the warning.

The search fixture disables GTK animations and cursor blinking to avoid ongoing entry redraws while the popup maps. It keeps native popups, Wayland presentation feedback, fatal warnings and the keyboard checks in both themes. The settings are local to the test process. To repeat the case, run `bash packaging/ci/wayland.sh meson test -C build-ui --repeat=10 'search suggestions keyboard navigation and privacy settings' --print-errorlogs`.

### Search scroll restoration

The stack-transition wait alone did not fix the intermittent Back failure.
A trace showed a requested and painted position of 160, movement while the
search bar animated, and restoration from 153 to 160. GTK then changed the
adjustment to 159 with the same page size (686) and upper bound (2241).
The test still failed after an extra paint. This rules out merely sampling
the stack too early.

The standalone scroll fixture reproduces a one-pixel loss on GTK 4.24.2
under both Wayland and XWayland. A 312 px row in a 523 px viewport accepts
160, then allocates 159. GTK [chooses an anchor and stores a fractional
alignment](https://github.com/GNOME/gtk/blob/4.24.2/gtk/gtklistbase.c#L203-L268)
and [subtracts it into an integer](https://github.com/GNOME/gtk/blob/4.24.2/gtk/gtklistbase.c#L2151-L2164)
during allocation. For that row the calculation
`312 - ((312 - 160) / 523.0) * 523` gives 159.99999999999997 before truncation.
The application trace did not expose GTK's private anchor coordinates.

An absolute restoration now skips a no-op and otherwise seeds the list
with a leading-edge anchor using `scroll_to` before setting the clamped
adjustment in the same frame. This avoids retaining the alignment of a
row from the outgoing viewport. It requests neither focus nor selection.
In a disposable instrumented build, 16 forward/Back cycles restored 160
exactly. Another 16 restored 1450 with a 686 px viewport, including from
1438, and remained at 1450 through two subsequent paints. The first row
was offscreen. These results concern a mapped list on this GTK version.
Other row geometries can still encounter upstream integer truncation.

The test verifies GTK accepts the requested offset and records the painted
position before opening the player. It waits for stack completion and the
paint associated with restoration. The player and channel Back assertions
both retain their strict subpixel threshold. No new delay, tolerance or
automatic retry was introduced.

### Memory and repeated operations

```bash
cc -g -fsanitize=address,undefined tests/reproducers/control.c \
  $(pkg-config --cflags --libs libadwaita-1) -o "$dir/control"
export ASAN_OPTIONS=fast_unwind_on_malloc=0:detect_leaks=1
bash packaging/ci/wayland.sh "$dir/control"
meson setup "$dir/asan" -Dui_tests=true -Db_sanitize=address,undefined
meson compile -C "$dir/asan" test-video-rendering test-menu-contexts
bash packaging/ci/wayland.sh "$dir/asan/tests/test-video-rendering"
bash packaging/ci/wayland.sh "$dir/asan/tests/test-menu-contexts"
ANTHOLOGY_RENDER_STRESS=1 bash packaging/ci/wayland.sh build-ui/tests/test-video-rendering
```

The following runs preceded the final grid and scroll changes and exited nonzero under LeakSanitizer. Totals in bytes
group direct and indirect reports by the first library frame after
allocation. This identifies allocation sites, with limited evidence of
ownership. No suppressions were applied.

| Fixture | Fontconfig | EGL Mesa | MangoHud | libva Wayland | Total |
| --- | ---: | ---: | ---: | ---: | ---: |
| Standalone AdwWindow with GLArea | 492599 | 18144 | 0 | 0 | 510743 |
| Video rendering | 503525 | 18144 | 8184 | 16 | 529869 |
| Menus | 580641 | 18144 | 0 | 0 | 598785 |

An earlier control executable timed out. The checked-in control reproduced
the 510743-byte report. No invalid access or undefined behavior was found
in these runs. Fontconfig and EGL allocations occur without Anthology.
The additional menu and graphics allocations remain open. A separate
58,477,874-byte artwork leak was traced to owned entries left by queue
clears. Releasing the queues fixed it and weak references verify destruction.

The 200-cycle raw video stress run covered loads, seeks, hardware-policy
changes, reparenting, fullscreen, statistics dialog close and destruction,
and shutdown with an unrealized GL area. RSS in KiB was 378352 at cycle
20, 378944 at 80, 393312 at 100 and 393736 at 200. The step near 100
warrants longer observation. It does not establish an unbounded leak or
a hard ceiling. The standalone timing stress separately toggles a popup
200 times, while the actual app tests cover menus and navigation in
shorter runs. The MCP and community reports cover 200 client sessions,
200 pending consumers and repeated preference changes.

### Accessibility

With a private session bus and AT-SPI registry, run the rendering,
download, MCP preferences and community fixtures with
`GTK_A11Y=atspi ADW_DEBUG_HIGH_CONTRAST=1` and each of
`GDK_DPI_SCALE=1.25`, `1.5` and `2`. Traverse the live tree using
Atspi, read role, name, description and focusable/checked states, then
inspect the **names of the targets** of labelled-by and described-by.
All 12 fixture executions passed. Polling missed some short-lived rows
at individual scales. Text scaling and fractional surface scaling are
different checks.

Hardware Decoding was a checked focusable switch described by “Use the
graphics processor when available”. The mapped keyboard regression checks
its role, relation and resulting preference. Other observations included
a focusable copy switch, the Video Decoder list item and Software
(fallback) label, Client Access changing between Custom and Read Only,
and named permission switches with changed checked states. Jump to
Highlight and Undo were focusable buttons. Text exposed the skipped
category. The timeline, original metadata and textual estimates are
covered by the earlier inspection and fixture checks to different degrees.

[GTK 4.24.2 description computation](https://github.com/GNOME/gtk/blob/4.24.2/gtk/gtkatcontext.c#L1447)
resolves described-by targets before a direct description. A label's own
description can be empty while its name supplies the visible subtitle.
The empty row strings therefore coexist with useful relation targets.
Statistics refresh only while mapped. No Orca executable was available.
Spoken fallback, live updates and announcement frequency, manual skip,
complete focus order, dislike ratio and error-state speech, and full
fractional-scale accessibility remain unverified. A separate keyboard and
hardware preference check passed at surface scale 1.25 with a temporary
`ar_EG.UTF-8` locale. GTK reported right-to-left direction. Changing only
LANGUAGE on this host had left GTK in left-to-right mode.

### Native package

A signed Arch x86_64 bootstrap image dated 2026-12-01 was verified with
the Arch keyring and unpacked into disposable storage. The test used
Bubblewrap user, mount and process namespaces. Pacman ran as UID 0 only
inside the temporary root. The builder ran as UID 1000 with a temporary
passwd and group entry. Add the entry before running the release tests,
since D-Bus requires a resolvable user. Use the [packaging guide](packaging.md)
and the repository CI dependency list inside the isolated system.

Dependency installation completed with single-UID limitations on
post-install hooks for GStreamer PTP capabilities and journal/TPM access
controls. This setup cannot certify all system hooks. The first attempt
without a passwd entry failed a D-Bus check. Subsequent clean release
builds used the prepared dependency tree and a clean Git source snapshot.
Inputs came from `python packaging/prepare.py` on a clean temporary clone.
The isolated builder ran `makepkg --cleanbuild --noconfirm` and the 54 offline tests.
Installation used `pacman -U` on the archive, then a second local package
with only its disposable pkgrel increased to 2. Both passed `pacman -Qk`
with 372 files and zero missing, including the GTK trace report. Desktop validation, icons, shared library
resolution and installed helper checks passed.

With networking disabled, a private Wayland socket and real DRI, the
installed binary passed C and C.UTF-8 startup, URI forwarding, rejection
and shutdown. The release measurement executable from the `82ba2f8` package build
verified direct, copy, software and direct again at 0.283, 0.550, 0.817 and 1.083 seconds. Removal via `pacman -R`
cleared the binary, helper directory, desktop file and icon. No host
package or version changed. See [Flatpak](flatpak.md#independent-build-checks)
for the separate staged runtime and bundle comparison.

### Test isolation

The ordinary offline suite initially hit 25-second GVfs metadata timeouts
in file-heavy fixtures on a desktop with an unresponsive metadata service.
Three tests failed and three exceeded their deadlines. The default Meson
setup now uses the local GIO filesystem for fixtures. It leaves production
GIO behavior alone. See the [desktop fixture instructions](development.md#desktop-fixtures)
to keep tests on virtual displays and off the desktop session bus.

```bash
meson compile -C build
meson test -C build --print-errorlogs
meson setup build-ui -Dui_tests=true
meson compile -C build-ui
for run in 1 2 3; do
  bash packaging/ci/wayland.sh meson test -C build-ui --suite ui \
    --logbase="wayland-$run" --print-errorlogs || exit 1
done
```

The final development build passed 54/54 offline tests. The initial
sequential private runs passed 51/51 three times, but those logs exposed
the additional GtkButton critical. The first concurrent pass after
correcting the grid brought back the one-pixel Back failure in round two.
A separate run that captured the starting paint also failed. Those results
are excluded from the final pass count.

For the final load check, divide the 51 names from `meson test --list
--suite ui` among six workers, assigning the longest remaining test to
the worker with the lowest total duration from the earlier run. Give each
worker its own private Sway, session bus, XDG state and Meson log base.
Run its subset by name using `--no-rebuild`. Wait for all six workers,
verify the union is the exact 51 names with no duplicates and check exit
codes and results before starting another round. Use the same binaries
and assignments throughout. The single-display loop above exercises the
same cases serially.

All three consecutive rounds passed against the final application and
test sources at `aedc4bc`. Each recorded a requested and painted offset
of 160, with no Back mismatch. No Gtk criticals, negative heights,
GtkBox snapshot failures, AdwClamp sizing messages or Pango warnings
were found. The remaining diagnostics were forwarded unchanged.

| Round | Passed | Seconds | Duplicate feedback | Throttling | SVG time reversal |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 51/51 | 96.4 | 7 | 2 | 2 |
| 2 | 51/51 | 96.4 | 7 | 2 | 1 |
| 3 | 51/51 | 96.1 | 7 | 2 | 1 |
