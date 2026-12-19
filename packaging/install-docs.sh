#!/usr/bin/env bash
# Preserve relative links in the installed README and guides.
set -euo pipefail
destination=$1
install -d "$destination"
cp -r docs "$destination/"
install -Dm644 -t "$destination" README.md LICENSE
for file in assets/screenshots/*.png data/icons/hicolor/scalable/apps/com.vysp3r.Anthology.svg \
            shared/protocol-v1.md packaging/arch/deno-bin/PKGBUILD helpers/music/yt-dlp-nightly.json; do
    install -Dm644 "$file" "$destination/$file"
done
