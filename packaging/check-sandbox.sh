#!/usr/bin/env bash
# Run a staged executable without the checkout, HOME or developer dependencies.
# Requires bubblewrap user namespaces and an active Wayland session.
set -euo pipefail
stage=$(realpath "$1")
program=$(realpath "$2")
shift 2
exec bwrap --overlay-src /usr --overlay-src "$stage/usr" --ro-overlay /usr \
    --symlink usr/lib /lib --symlink usr/lib /lib64 --symlink usr/bin /bin \
    --ro-bind /etc /etc --ro-bind /run /run --ro-bind /sys /sys \
    --dev-bind /dev /dev --proc /proc --tmpfs /tmp --dir /tmp/home \
    --ro-bind "$program" /check --chdir /tmp --clearenv \
    --setenv PATH /usr/bin --setenv HOME /tmp/home --setenv LANG C.UTF-8 \
    --setenv GDK_BACKEND wayland --setenv WAYLAND_DISPLAY "${WAYLAND_DISPLAY:?}" \
    --setenv XDG_RUNTIME_DIR "${XDG_RUNTIME_DIR:?}" \
    --setenv DBUS_SESSION_BUS_ADDRESS "${DBUS_SESSION_BUS_ADDRESS:?}" \
    --setenv GSETTINGS_BACKEND memory \
    --setenv DENO_NO_UPDATE_CHECK 1 \
    /check "$@"
