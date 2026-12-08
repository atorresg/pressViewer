#!/bin/bash
# Regenerates the app icon PNGs from the SVG artwork (../icon/pressViewer.svg by default).
#
#   ./scripts/make-icon.sh [path/to/icon.svg]
#
# The SVG is rendered once at 1024 px with a transparent background and then downscaled to the
# sizes macOS expects, so the artwork stays editable in Affinity Designer.
set -euo pipefail
cd "$(dirname "$0")/.."

SVG="${1:-../icon/pressViewer.svg}"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
OUT="Sources/App/Assets.xcassets/AppIcon.appiconset"

if [ ! -f "$SVG" ]; then
  echo "✖ no encuentro el SVG: $SVG"
  exit 1
fi
if [ ! -x "$CHROME" ]; then
  echo "✖ necesito Google Chrome para renderizar el SVG"
  exit 1
fi

WORK="$(mktemp -d /tmp/pressviewer-icon.XXXXXX)"
MASTER="$WORK/icon-1024.png"
ABS_SVG="$(cd "$(dirname "$SVG")" && pwd)/$(basename "$SVG")"

"$CHROME" --headless=new --disable-gpu --hide-scrollbars \
  --default-background-color=00000000 --window-size=1024,1024 \
  --screenshot="$MASTER" "file://$ABS_SVG" >/dev/null 2>&1

mkdir -p "$OUT"
SIZES=(
  "icon_16x16:16" "icon_16x16@2x:32"
  "icon_32x32:32" "icon_32x32@2x:64"
  "icon_128x128:128" "icon_128x128@2x:256"
  "icon_256x256:256" "icon_256x256@2x:512"
  "icon_512x512:512" "icon_512x512@2x:1024"
)
for entry in "${SIZES[@]}"; do
  name="${entry%%:*}"
  size="${entry##*:}"
  sips -z "$size" "$size" "$MASTER" --out "$OUT/$name.png" >/dev/null
done

echo "✔ icono regenerado en $OUT"
