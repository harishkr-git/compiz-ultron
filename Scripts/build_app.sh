#!/bin/bash
# Builds Compiz Rejuvenated and assembles it into "Compiz Rejuvenated.app", ad-hoc signed so
# Accessibility/Screen Recording TCC grants persist across rebuilds.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="release"
BUILD_SYSTEM="native" # this machine only has the Command Line Tools, not full Xcode

echo "==> Building Compiz Rejuvenated ($CONFIG)"
swift build --build-system "$BUILD_SYSTEM" -c "$CONFIG"

BIN_PATH=$(swift build --build-system "$BUILD_SYSTEM" -c "$CONFIG" --show-bin-path)
APP_DIR="Compiz Rejuvenated.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

echo "==> Assembling $APP_DIR"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH/CompizRejuvenated" "$MACOS_DIR/CompizRejuvenated"
cp Resources/Info.plist "$CONTENTS/Info.plist"
# Burn-My-Windows' images used by its ported effects (shards, dust, brush).
cp -R Resources/BMW "$RESOURCES_DIR/BMW"

echo "==> Ad-hoc signing"
codesign --force --deep --sign - "$APP_DIR"

echo "==> Done: $APP_DIR"
echo "    Run with: open \"$APP_DIR\""
