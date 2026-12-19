#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
id=com.vysp3r.Anthology
mkdir -p build-flatpak
# Stage tracked sources only. Never copy local dependencies or user data.
stage=$(mktemp -d "$PWD/build-flatpak/stage.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/source"
git ls-files -z | tar --null -T - -cf - | tar -xf - -C "$stage/source"
cp "packaging/flatpak/$id.json" "$stage/"
cd build-flatpak
builder=(flatpak run org.flatpak.Builder)
if command -v flatpak-builder >/dev/null; then
    builder=(flatpak-builder)
fi
"${builder[@]}" --force-clean --repo=repo "$@" app "$stage/$id.json"
flatpak build --runtime --unshare=network app anthology --help >/dev/null
flatpak build --runtime --unshare=network --bind-mount=/run/check-installed.py="$stage/source/packaging/check-installed.py" \
    app python3 /run/check-installed.py --flatpak
flatpak build-bundle repo "$id-$(flatpak --default-arch).flatpak" "$id"
