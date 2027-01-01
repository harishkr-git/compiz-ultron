#!/bin/bash
# Builds Compiz Ultron and assembles it into "Compiz Ultron.app", ad-hoc signed so
# Accessibility/Screen Recording TCC grants persist across rebuilds.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="release"
BUILD_SYSTEM="native" # this machine only has the Command Line Tools, not full Xcode

echo "==> Building Compiz Ultron ($CONFIG)"
swift build --build-system "$BUILD_SYSTEM" -c "$CONFIG"

BIN_PATH=$(swift build --build-system "$BUILD_SYSTEM" -c "$CONFIG" --show-bin-path)
APP_DIR="Compiz Ultron.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

echo "==> Assembling $APP_DIR"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH/CompizUltron" "$MACOS_DIR/CompizUltron"
# The compiler leaves debugging records holding the paths, and so the user
# name, of whoever built the app, and a search path for its own tools.
strip -Sx "$MACOS_DIR/CompizUltron"
otool -l "$MACOS_DIR/CompizUltron" | sed -n 's/^ *path \(\/Library\/Developer\/.*\) (offset.*/\1/p' | while read -r path; do
    install_name_tool -delete_rpath "$path" "$MACOS_DIR/CompizUltron" 2>/dev/null
done
cp Resources/Info.plist "$CONTENTS/Info.plist"
cp Resources/AppIcon.icns "$RESOURCES_DIR/AppIcon.icns"
# Burn-My-Windows' images used by its ported effects (shards, dust, brush).
cp -R Resources/BMW "$RESOURCES_DIR/BMW"
# The licence and notices have to go wherever the app goes.
cp LICENSE THIRD_PARTY_NOTICES.md "$RESOURCES_DIR/"

echo "==> Ad-hoc signing"
codesign --force --deep --sign - "$APP_DIR"

echo "==> Done: $APP_DIR"
echo "    Run with: open \"$APP_DIR\""
