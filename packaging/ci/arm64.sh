#!/usr/bin/env bash
# Run on a native ephemeral GitHub ARM64 runner.
set -euo pipefail
test "$(uname -m)" = aarch64
cd "$RUNNER_TEMP"
mirror=https://ca.us.mirror.archlinuxarm.org
archive=ArchLinuxARM-aarch64-latest.tar.gz
key=68B3537F39A313B3E574D06777193F152BDBE6A6
curl -fsSL --retry 3 https://raw.githubusercontent.com/archlinuxarm/archlinuxarm-keyring/91e6b11698f8df66042d56aaa56fbe9c9263847d/packager/builder.asc -o builder.asc
export GNUPGHOME
GNUPGHOME=$(mktemp -d)
gpg --batch --import builder.asc
gpg --batch --export "$key" > builder.gpg
for file in "$archive" "$archive.sig"; do
    curl -fsSL --retry 3 "$mirror/os/$file" -o "$file"
done
gpgv --keyring "$PWD/builder.gpg" "$archive.sig" "$archive"
docker import "$archive" anthology-arm:local
cd "$GITHUB_WORKSPACE"
docker run --rm --init -v "$PWD:/work/desktop" -w /work/desktop anthology-arm:local \
    bash packaging/ci/arm64-container.sh "$mirror"
