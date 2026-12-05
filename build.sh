#!/bin/bash
# Builds VoltKeeper.app next to this script.
# "./build.sh install" also replaces the copy in Applications and reopens it.
set -euo pipefail
cd "$(dirname "$0")"
APP=VoltKeeper.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>VoltKeeper</string>
<key>CFBundleExecutable</key><string>VoltKeeper</string>
<key>CFBundleIdentifier</key><string>local.voltkeeper</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>2.3</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>CFBundleIconFile</key><string>VoltKeeper</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
OBJ="$(mktemp -d)"
trap 'rm -rf "$OBJ"' EXIT
MIN=-mmacosx-version-min=14.0
# One app for both Intel and Apple silicon Macs
ARCHS="x86_64 arm64"
ARCH_FLAGS=""
for arch in $ARCHS; do ARCH_FLAGS="$ARCH_FLAGS -arch $arch"; done
clang -O2 -Wall -Wextra $MIN $ARCH_FLAGS -c smc.c -o "$OBJ/smc.o"
clang -O2 -Wall -Wextra $MIN $ARCH_FLAGS helper.c "$OBJ/smc.o" -framework IOKit -framework CoreFoundation -o "$APP/Contents/Helpers/voltkeeper-helper"
cp helper-setup.sh "$APP/Contents/Resources/"
for arch in $ARCHS; do
  swiftc -O -parse-as-library -target "$arch-apple-macosx14.0" -import-objc-header smc.h VoltKeeper.swift DayDial.swift Dashboard.swift "$OBJ/smc.o" -o "$OBJ/VoltKeeper-$arch"
done
lipo -create "$OBJ"/VoltKeeper-* -output "$APP/Contents/MacOS/VoltKeeper"
mkdir "$OBJ/VoltKeeper.iconset"
# Up to 64 pixels the icon uses a simpler drawing, without the hour marks.
for pt in 16 32 128 256 512; do
  for scale in 1 2; do
    px=$((pt * scale)); art=icon/large.png; suffix=""
    if [ $px -le 64 ]; then art=icon/small.png; fi
    if [ $scale = 2 ]; then suffix="@2x"; fi
    sips -z $px $px "$art" --out "$OBJ/VoltKeeper.iconset/icon_${pt}x${pt}$suffix.png" >/dev/null
  done
done
iconutil -c icns "$OBJ/VoltKeeper.iconset" -o "$APP/Contents/Resources/VoltKeeper.icns"
codesign --force --sign - "$APP/Contents/Helpers/voltkeeper-helper"
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = install ]; then
  pkill -x VoltKeeper || true
  sleep 2
  rm -rf /Applications/VoltKeeper.app
  mv "$APP" /Applications/VoltKeeper.app
  open /Applications/VoltKeeper.app
  echo "Installed in Applications"
fi
