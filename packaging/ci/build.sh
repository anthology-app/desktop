#!/usr/bin/env bash
# Run as root inside a disposable Arch/CachyOS container, never on a workstation.
set -euo pipefail
test "$(id -u)" = 0
# Arch Linux ARM may default to xz. Use one release format on both targets.
export PKGEXT=.pkg.tar.zst
# The ephemeral host executor creates private parent directories. Allow the
# unprivileged makepkg user to traverse this disposable job workspace.
chmod 0755 "$PWD" "$(dirname "$PWD")"
python packaging/prepare.py build-packages
useradd --create-home builder
printf 'builder ALL=(ALL) NOPASSWD: /usr/bin/pacman\n' > /etc/sudoers.d/anthology-builder
if [[ $(uname -m) == aarch64 ]] && ! command -v deno >/dev/null; then
    cp -r packaging/arch/deno-bin build-packages/
    chown -R builder:builder build-packages/deno-bin
    runuser -u builder -- bash -c 'cd "$1"; makepkg --cleanbuild' bash "$PWD/build-packages/deno-bin"
    pacman --noconfirm -U build-packages/deno-bin/*.pkg.tar.zst
fi
chown -R builder:builder build-packages
mkdir -p build-artifacts build-initial
python tests/test_packaging.py
runuser -u builder -- bash -c 'cd "$1"; makepkg --syncdeps --noconfirm --cleanbuild' bash "$PWD/build-packages/anthology"
cp build-packages/anthology/*.pkg.tar.zst build-initial/
pacman --noconfirm -U build-packages/anthology/*.pkg.tar.zst
python packaging/check-installed.py
cp build-packages/anthology/{PKGBUILD,anthology-*.tar.gz} build-artifacts/
runuser -u builder -- bash -c 'cd "$1"; makepkg --printsrcinfo' bash "$PWD/build-packages/anthology" > build-artifacts/SRCINFO
# Repackage a newer pkgrel to exercise a genuine signed pacman -Syu upgrade.
initial_pkgrel=$(sed -n 's/^pkgrel=//p' build-packages/anthology/PKGBUILD)
upgrade_pkgrel=$((initial_pkgrel + 1))
sed -i "s/^pkgrel=$initial_pkgrel$/pkgrel=$upgrade_pkgrel/" build-packages/anthology/PKGBUILD
runuser -u builder -- bash -c 'cd "$1"; makepkg --repackage --force --noconfirm' bash "$PWD/build-packages/anthology"
mkdir -p build-upgrade
cp build-packages/anthology/*-"$upgrade_pkgrel"-"$(uname -m)".pkg.tar.zst build-upgrade/
python packaging/test-transaction.py build-initial build-upgrade --seed build-packages/anthology/src/anthology-*/build/tests/seed-package
cp build-initial/*.pkg.tar.zst build-artifacts/
cp build-packages/anthology/src/anthology-*/build/meson-logs/testlog.txt build-artifacts/
cp build-packages/anthology/PKGBUILD build-artifacts/PKGBUILD-upgrade
(cd build-artifacts && sha256sum -- *.pkg.tar.zst > SHA256SUMS)
