#!/bin/bash
# Builds pressViewer, packages it as a zip and prints the checksum Homebrew needs.
#
#   ./release.sh                # version taken from project.yml
#   ./release.sh 0.2.0          # explicit version
#   PUBLISH=1 ./release.sh      # also create the GitHub release (needs gh, logged in)
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${1:-$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml | head -1)}"
if [ -z "$VERSION" ]; then
  echo "✖ no pude determinar la versión; pásamela como argumento"
  exit 1
fi

DIST="dist"
ZIP="$DIST/pressViewer-$VERSION.zip"

echo "▸ Compilando pressViewer $VERSION"
INSTALL=0 ./build.sh

echo "▸ Empaquetando"
mkdir -p "$DIST"
ditto -c -k --keepParent ".build/Build/Products/Release/pressViewer.app" "$ZIP"

SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
printf '%s' "$SHA" > "$ZIP.sha256"

echo "✔ $ZIP"
echo "  sha256: $SHA"

if [ "${PUBLISH:-0}" = "1" ]; then
  echo "▸ Publicando la release en GitHub"
  gh release create "v$VERSION" "$ZIP" --title "pressViewer $VERSION" --generate-notes
  echo "✔ Release v$VERSION publicada"
  echo "  Ahora actualiza el cask: ./scripts/update-cask.sh $VERSION"
fi
