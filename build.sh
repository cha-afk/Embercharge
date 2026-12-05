#!/bin/bash
# Builds Embercharge.app next to this script.
# "./build.sh install" also replaces the copy in Applications and reopens it.
set -euo pipefail
cd "$(dirname "$0")"
APP=Embercharge.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Embercharge</string>
<key>CFBundleExecutable</key><string>Embercharge</string>
<key>CFBundleIdentifier</key><string>local.embercharge</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>2.6.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>CFBundleIconFile</key><string>Embercharge</string>
<key>LSUIElement</key><true/>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>local.embercharge</string><key>CFBundleURLSchemes</key><array><string>embercharge</string></array></dict></array>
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
clang -O2 -Wall -Wextra $MIN $ARCH_FLAGS helper.c "$OBJ/smc.o" -framework IOKit -framework CoreFoundation -o "$APP/Contents/Helpers/embercharge-helper"
cp helper-setup.sh "$APP/Contents/Resources/"
for arch in $ARCHS; do
  swiftc -O -parse-as-library -target "$arch-apple-macosx14.0" -import-objc-header smc.h Embercharge.swift DayDial.swift Dashboard.swift "$OBJ/smc.o" -o "$OBJ/Embercharge-$arch"
done
lipo -create "$OBJ"/Embercharge-* -output "$APP/Contents/MacOS/Embercharge"
mkdir "$OBJ/Embercharge.iconset"
# Up to 64 pixels the icon uses a simpler drawing, without the hour marks.
for pt in 16 32 128 256 512; do
  for scale in 1 2; do
    px=$((pt * scale)); art=icon/large.png; suffix=""
    if [ $px -le 64 ]; then art=icon/small.png; fi
    if [ $scale = 2 ]; then suffix="@2x"; fi
    sips -z $px $px "$art" --out "$OBJ/Embercharge.iconset/icon_${pt}x${pt}$suffix.png" >/dev/null
  done
done
iconutil -c icns "$OBJ/Embercharge.iconset" -o "$APP/Contents/Resources/Embercharge.icns"
codesign --force --sign - "$APP/Contents/Helpers/embercharge-helper"
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = install ]; then
  pkill -x Embercharge || true
  sleep 2
  rm -rf /Applications/Embercharge.app
  mv "$APP" /Applications/Embercharge.app
  open /Applications/Embercharge.app
  echo "Installed in Applications"
fi
