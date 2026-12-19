#!/usr/bin/env bash
set -euo pipefail
test "$(uname -m)" = aarch64
printf 'Server = %s/$arch/$repo\n' "$1" > /etc/pacman.d/mirrorlist
pacman-key --init
pacman-key --populate archlinuxarm
# Docker blocks Landlock on the hosted ARM kernel. Keep signature checks,
# the unprivileged downloader and syscall filtering enabled.
sed -i '/^\[options\]$/a DisableSandboxFilesystem' /etc/pacman.conf
pacman -Syu --needed --noconfirm base-devel git python python-pip vala meson ninja pkgconf \
    glib2 json-glib sqlite gtk4 libadwaita libsoup3 gnutls libsecret qrencode avahi mpv \
    libepoxy ffmpeg gettext desktop-file-utils dbus sudo gnupg python-mutagen python-certifi \
    python-requests python-urllib3
git config --global --add safe.directory "$PWD"
bash packaging/ci/build.sh
