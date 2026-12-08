#!/bin/bash
# Generates the Xcode project, builds pressViewer, signs it ad-hoc, installs it and
# registers the Quick Look extensions.
#
#   ./build.sh                 build + install in ~/Applications
#   DEST=/Applications ./build.sh
#   INSTALL=0 ./build.sh       build only
set -euo pipefail
cd "$(dirname "$0")"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

APP_NAME="pressViewer"
BUNDLE_ID="com.alex.pressViewer"
DEST="${DEST:-$HOME/Applications}"
INSTALL="${INSTALL:-1}"
BUILD_DIR=".build"
PRODUCTS="$BUILD_DIR/Build/Products/Release"
APP="$PRODUCTS/$APP_NAME.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "✖ xcodegen is not installed: brew install xcodegen"
  exit 1
fi

if [ ! -x tools/7zz ]; then
  echo "▸ tools/7zz is missing: downloading it (fallback engine)"
  ./fetch-tools.sh
fi

echo "▸ Generating the project"
xcodegen generate >/dev/null

echo "▸ Building (Release)"
xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Release \
  -derivedDataPath "$BUILD_DIR" build > "$BUILD_DIR.log" 2>&1 || {
    grep -E "error:" "$BUILD_DIR.log" | head -20
    echo "✖ Build failed (full log in $BUILD_DIR.log)"
    exit 1
  }
echo "✔ Build succeeded"

# 1) Check the signature (Xcode signs the app, the extensions and the XPC service)
if ! codesign --verify --deep --strict "$APP" >/dev/null 2>&1; then
  echo "⚠ The bundle signature does not validate; check with: codesign --verify --deep --strict -vv $APP"
fi

if [ "$INSTALL" != "1" ]; then
  echo "✔ App ready at $APP (INSTALL=0, not installed)"
  exit 0
fi

# 3) Install
mkdir -p "$DEST/$APP_NAME.app"
rsync -a --delete "$APP/" "$DEST/$APP_NAME.app/"

# 4) Register the extensions
"$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
"$LSREGISTER" -f "$DEST/$APP_NAME.app" >/dev/null 2>&1 || true
open -a "$DEST/$APP_NAME.app" >/dev/null 2>&1 || true
sleep 2
pluginkit -e use -i "$BUNDLE_ID.PreviewExtension" >/dev/null 2>&1 || true
pluginkit -e use -i "$BUNDLE_ID.ThumbnailExtension" >/dev/null 2>&1 || true

echo "▸ Registered extensions:"
pluginkit -m -i "$BUNDLE_ID.PreviewExtension" 2>/dev/null || true
pluginkit -m -i "$BUNDLE_ID.ThumbnailExtension" 2>/dev/null || true
echo "✔ Installed at $DEST/$APP_NAME.app"
