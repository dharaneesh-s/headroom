#!/bin/bash
# Builds Headroom.app with the Swift command line tools (no Xcode project needed).
# Usage: ./build.sh            -> build/Headroom.app
#        ./build.sh --install  -> also copies it to ~/Applications and opens it
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Headroom.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -swift-version 5 -parse-as-library \
  -target "$(uname -m)-apple-macos13.0" \
  Sources/main.swift -o "$APP/Contents/MacOS/Headroom"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Headroom</string>
  <key>CFBundleIdentifier</key><string>app.headroom.menubar</string>
  <key>CFBundleExecutable</key><string>Headroom</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p "$HOME/Applications"
  pkill -x Headroom 2>/dev/null || true
  rm -rf "$HOME/Applications/Headroom.app"
  cp -R "$APP" "$HOME/Applications/"
  open "$HOME/Applications/Headroom.app"
  echo "Installed to ~/Applications/Headroom.app"
fi
