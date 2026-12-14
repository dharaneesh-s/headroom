#!/bin/bash
# Builds Headroom.app with the Swift command line tools (no Xcode project needed).
# Usage: ./build.sh            -> build/Headroom.app
#        ./build.sh --install  -> also copies it to ~/Applications and opens it
#        ./build.sh --release  -> universal (Apple Silicon + Intel) build/Headroom.zip and its SHA-256
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Headroom.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

VERSION=1.0.1
compile() { swiftc -O -swift-version 5 -parse-as-library -target "$1-apple-macos13.0" Sources/*.swift -o "$2"; }

if [[ "${1:-}" == "--release" ]]; then
  compile arm64 build/Headroom-arm64
  compile x86_64 build/Headroom-x86_64
  lipo -create build/Headroom-arm64 build/Headroom-x86_64 -output "$APP/Contents/MacOS/Headroom"
  rm build/Headroom-arm64 build/Headroom-x86_64
else
  compile "$(uname -m)" "$APP/Contents/MacOS/Headroom"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Headroom</string>
  <key>CFBundleIdentifier</key><string>app.headroom.menubar</string>
  <key>CFBundleExecutable</key><string>Headroom</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"

if [[ "${1:-}" == "--release" ]]; then
  rm -f build/Headroom.zip
  ditto -c -k --keepParent "$APP" build/Headroom.zip
  (cd build && shasum -a 256 Headroom.zip > Headroom.zip.sha256)
  echo "Release: build/Headroom.zip"; cat build/Headroom.zip.sha256
fi

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p "$HOME/Applications"
  pkill -x Headroom 2>/dev/null || true
  rm -rf "$HOME/Applications/Headroom.app"
  cp -R "$APP" "$HOME/Applications/"
  open "$HOME/Applications/Headroom.app"
  echo "Installed to ~/Applications/Headroom.app"
fi
