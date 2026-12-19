#!/usr/bin/env bash
set -euo pipefail
export DENO_NO_UPDATE_CHECK=1
meson setup build --prefix=/app --libexecdir=lib --buildtype=release \
    -Dinstalled_helpers=true -Dflatpak=true
ninja -C build src/anthology src/anthology-library data/com.vysp3r.Anthology.desktop data/com.vysp3r.Anthology.metainfo.xml
meson install -C build --no-rebuild
root=/app/lib/anthology
install -Dm755 packaging/flatpak/anthology-video "$root/anthology-video"
cp -r helpers/video node_modules deno.json deno.lock "$root/"
install -Dm755 packaging/flatpak/anthology-music "$root/anthology-music"
install -d "$root/music"
install -m644 helpers/music/*.py "$root/music/"
python3 packaging/check-installed.py --flatpak
bash packaging/install-docs.sh /app/share/doc/anthology
install -Dm644 -t /app/share/licenses/anthology/protobuf protobuf-notices/*
