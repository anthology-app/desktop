#!/usr/bin/env bash
# Run a command under an isolated Wayland compositor as an unprivileged user.
set -euo pipefail
if [[ $# == 0 ]]; then
    printf 'Usage: bash packaging/ci/wayland.sh COMMAND [ARGS...]\n' >&2
    exit 2
fi

runtime=$(mktemp -d)
sway_pid=
keyboard_pid=
cleanup() {
    if [[ -n $keyboard_pid ]]; then
        kill "$keyboard_pid" 2>/dev/null || true
        wait "$keyboard_pid" 2>/dev/null || true
    fi
    if [[ -n $sway_pid ]]; then
        kill "$sway_pid" 2>/dev/null || true
        wait "$sway_pid" 2>/dev/null || true
    fi
    rm -rf -- "$runtime"
}
trap cleanup EXIT

# The layout fixtures request exact floating sizes from 360 through 2560px.
cat > "$runtime/sway.conf" <<'CONFIG'
output HEADLESS-1 mode 2800x1440
default_border none
default_floating_border none
for_window [all] floating enable
swaybg_command -
xwayland disable
CONFIG

export XDG_RUNTIME_DIR="$runtime" XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=sway
export GDK_BACKEND=wayland GTK_A11Y=none GSK_RENDERER=gl GIO_USE_VFS=local GSETTINGS_BACKEND=memory
# Opt in only for hardware measurements. Both modes have a private seat,
# virtual output and session bus, even when a desktop is already running.
renderer=pixman
if [[ ${ANTHOLOGY_HEADLESS_GPU:-0} == 1 ]]; then
    renderer=gles2
    unset LIBGL_ALWAYS_SOFTWARE
else
    export LIBGL_ALWAYS_SOFTWARE=1
fi
# Headless fixtures have no desktop session to inhibit. Use GTK's native
# fallback when the container's desktop portal lacks this interface.
export GDK_DEBUG="${GDK_DEBUG:+$GDK_DEBUG:}no-portals"
unset WAYLAND_DISPLAY WAYLAND_SOCKET DISPLAY SWAYSOCK
WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_RENDERER="$renderer" \
    sway --config "$runtime/sway.conf" > "$runtime/sway.log" 2>&1 &
sway_pid=$!
for ((attempt = 0; attempt < 200; attempt++)); do
    for socket in "$runtime"/wayland-*; do
        if [[ -S $socket ]]; then
            export WAYLAND_DISPLAY="${socket##*/}"
            break 2
        fi
    done
    if ! kill -0 "$sway_pid" 2>/dev/null; then break; fi
    sleep .05
done
if [[ -z ${WAYLAND_DISPLAY:-} ]]; then
    cat "$runtime/sway.log" >&2
    exit 1
fi

# A headless output has no physical seat keyboard. Keep a virtual keyboard
# attached so GTK receives genuine toplevel activation and focus events.
wtype -s 3600000 > "$runtime/keyboard.log" 2>&1 &
keyboard_pid=$!
keyboard_ready=false
for ((attempt = 0; attempt < 100; attempt++)); do
    if ! kill -0 "$keyboard_pid" 2>/dev/null; then break; fi
    for ipc in "$runtime"/sway-ipc.*.sock; do
        if [[ -S $ipc ]] && swaymsg --socket "$ipc" --type get_inputs --raw 2>/dev/null |
            grep -qE '"type"[[:space:]]*:[[:space:]]*"keyboard"'; then
            keyboard_ready=true
            break 2
        fi
    done
    sleep .05
done
if [[ $keyboard_ready == false ]]; then
    printf 'Sway never reported a virtual keyboard.\n' >&2
    cat "$runtime/sway.log" "$runtime/keyboard.log" >&2
    exit 1
fi
if dbus-run-session -- "$@"; then exit 0; fi
cat "$runtime/sway.log" >&2
exit 1
