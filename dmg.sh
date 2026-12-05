#!/bin/bash
# Packs Embercharge.app into Embercharge-<version>.dmg: a window with the app
# next to the Applications folder, so people install it by dragging.
# Run ./build.sh first.
set -euo pipefail
cd "$(dirname "$0")"
APP=Embercharge.app
[ -d "$APP" ] || { echo "Build the app first: ./build.sh" >&2; exit 1; }
VER=$(defaults read "$PWD/$APP/Contents/Info" CFBundleShortVersionString)
OUT="Embercharge-$VER.dmg"
VOL=Embercharge
TMP="$(mktemp -d)"
MNT="/Volumes/$VOL"
cleanup() { hdiutil detach "$MNT" -quiet 2>/dev/null || true; rm -rf "$TMP"; }
trap cleanup EXIT
[ -d "$MNT" ] && hdiutil detach "$MNT" -quiet

hdiutil create -quiet -size 40m -fs HFS+ -volname "$VOL" "$TMP/rw.dmg"
hdiutil attach -quiet -noautoopen "$TMP/rw.dmg"
ditto "$APP" "$MNT/$APP"
ln -s /Applications "$MNT/Applications"
mkdir "$MNT/.background"
cp icon/dmg-background.tiff "$MNT/.background/background.tiff"
cp "$APP/Contents/Resources/Embercharge.icns" "$MNT/.VolumeIcon.icns"
SetFile -a C "$MNT" 2>/dev/null || true

# Lay out the window: 660 x 400, app on the left, Applications on the right.
osascript <<OSA
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {200, 120, 860, 548}
    set opts to icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "$APP" of container window to {170, 205}
    set position of item "Applications" of container window to {490, 205}
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA

sync
hdiutil detach -quiet "$MNT"
rm -f "$OUT"
hdiutil convert -quiet "$TMP/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$OUT"
echo "Made $OUT"
