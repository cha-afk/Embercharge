#!/bin/bash
# Run as root by Embercharge: helper-setup.sh install <user id> | uninstall
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
LABEL=local.embercharge.helper
TOOL=/Library/PrivilegedHelperTools/$LABEL
PLIST=/Library/LaunchDaemons/$LABEL.plist
DIR="/Library/Application Support/Embercharge"
[ "$(id -u)" = 0 ] || { echo "Needs administrator rights." >&2; exit 1; }

case "${1:-}" in
install)
  [[ "${2:-}" =~ ^[0-9]+$ ]] || { echo "Missing user id." >&2; exit 1; }
  SRC="$(cd "$(dirname "$0")/../Helpers" && pwd)/embercharge-helper"
  launchctl bootout "system/$LABEL" 2>/dev/null || true
  mkdir -p /Library/PrivilegedHelperTools
  install -o root -g wheel -m 755 "$SRC" "$TOOL"
  install -d -o root -g wheel -m 755 "$DIR"
  rm -f "$DIR/limit"
  echo 100 > "$DIR/limit"          # no limit until it is switched on in the app
  chown "$2":wheel "$DIR/limit"; chmod 644 "$DIR/limit"
  cat > "$PLIST" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array><string>$TOOL</string></array>
<key>RunAtLoad</key><true/>
<key>StartInterval</key><integer>120</integer>
<key>WatchPaths</key><array><string>$DIR/limit</string></array>
</dict></plist>
XML
  chown root:wheel "$PLIST"; chmod 644 "$PLIST"
  launchctl bootstrap system "$PLIST"
  ;;
uninstall)
  launchctl bootout "system/$LABEL" 2>/dev/null || true
  if [ -x "$TOOL" ]; then "$TOOL" --reset; fi   # back to 100 before anything is removed
  rm -f "$PLIST" "$TOOL" "$DIR/limit"
  rmdir "$DIR" 2>/dev/null || true
  ;;
*) echo "usage: $0 install <user id> | uninstall" >&2; exit 1 ;;
esac
