#!/bin/sh
# Builds "T3 Code (Swift).app" from the release binary. A bundle gives the app a
# stable identity for notifications, the keychain and the Dock.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product T3App
APP=".build/T3 Code (Swift).app"
rm -r "$APP" 2>/dev/null || true
mkdir -p "$APP/Contents/MacOS"
cp .build/release/T3App "$APP/Contents/MacOS/T3App"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>codes.t3.swift</string>
  <key>CFBundleName</key><string>T3 Code (Swift)</string>
  <key>CFBundleExecutable</key><string>T3App</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1
echo "$APP"
