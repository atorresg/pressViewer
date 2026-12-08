#!/bin/bash
# Downloads the official 7-Zip command line (7zz, universal) into tools/.
# 7zz is only used as a fallback engine when libarchive cannot list an archive.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${SEVENZIP_VERSION:-2604}"          # 7-Zip 26.04
TAG="${VERSION:0:2}.${VERSION:2:2}"
WORK="$(mktemp -d /tmp/pressviewer-7zz.XXXXXX)"

echo "▸ Downloading 7-Zip ${TAG} for macOS"
curl -fL -o "$WORK/7z.tar.xz" "https://github.com/ip7z/7zip/releases/download/${TAG}/7z${VERSION}-mac.tar.xz"
tar -xJf "$WORK/7z.tar.xz" -C "$WORK"

mkdir -p tools
cp "$WORK/7zz" tools/7zz
cp "$WORK/License.txt" tools/7zip-license.txt
chmod +x tools/7zz
xattr -c tools/7zz 2>/dev/null || true

echo "✔ tools/7zz ready:"
tools/7zz i 2>/dev/null | head -3 || true
