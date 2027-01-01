#!/bin/bash
# Builds the app and packs it for a GitHub release: a disk image to install
# from and a zip of the app, both in dist/. Publishes nothing.
set -euo pipefail

cd "$(dirname "$0")/.."

./Scripts/build_app.sh

APP="Compiz Ultron.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
case "$(lipo -archs "$APP/Contents/MacOS/CompizUltron")" in
    arm64) MACS="Apple-silicon" ;;
    x86_64) MACS="Intel" ;;
    *) MACS="Universal" ;;
esac
NAME="Compiz-Ultron-$VERSION-$MACS"

# Anyone can download these files, so nothing about the builder or their Mac
# may be in them.
for private in "$HOME" "$(id -un)" "$(scutil --get ComputerName)" "$(scutil --get LocalHostName)"; do
    if grep -rqaiwF -- "$private" "$APP"; then
        echo "The app contains your home folder, user name or computer name; not packing it." >&2
        exit 1
    fi
done

mkdir -p dist
rm -f "dist/$NAME.dmg" "dist/$NAME.zip"

echo "==> Zipping"
ditto -c -k --norsrc --noextattr --noacl --keepParent "$APP" "dist/$NAME.zip"

echo "==> Making the disk image"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto --norsrc --noextattr --noacl "$APP" "$STAGE/$APP"
# So the app can be dragged straight into Applications.
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Compiz Ultron" -srcfolder "$STAGE" -fs HFS+ -format UDZO "dist/$NAME.dmg"

echo "==> Done: dist/$NAME.dmg and dist/$NAME.zip"
