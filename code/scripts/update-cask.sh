#!/bin/bash
# Updates Casks/pressviewer.rb with the version and checksum of a published release.
#
#   ./scripts/update-cask.sh 0.2.0
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?uso: update-cask.sh <versión>}"
URL="https://github.com/atorresg/pressViewer/releases/download/v$VERSION/pressViewer-$VERSION.zip"

echo "▸ Descargando $URL para calcular el sha256"
SHA="$(curl -fsSL "$URL" | shasum -a 256 | awk '{print $1}')"
if [ -z "$SHA" ]; then
  echo "✖ no pude calcular el sha256"
  exit 1
fi

python3 - "$VERSION" "$SHA" <<'PY'
import pathlib, re, sys
version, sha = sys.argv[1], sys.argv[2]
path = pathlib.Path("../Casks/pressviewer.rb")
text = path.read_text()
text = re.sub(r'version "[^"]+"', f'version "{version}"', text, count=1)
text = re.sub(r'sha256 "[^"]+"', f'sha256 "{sha}"', text, count=1)
path.write_text(text)
print(f"✔ cask actualizado: version {version}, sha256 {sha}")
PY
