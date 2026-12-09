#!/bin/bash
# Builds AltSpace.app from the SwiftPM package: an accessory (menu bar) app, ad-hoc signed.
set -euo pipefail
cd "$(dirname "$0")"

CONFIG=${1:-release}
swift build -c "$CONFIG"

BIN=".build/$CONFIG/AltSpace"
APP="build/AltSpace.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AltSpace"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>AltSpace</string>
    <key>CFBundleDisplayName</key><string>AltSpace</string>
    <key>CFBundleExecutable</key><string>AltSpace</string>
    <key>CFBundleIdentifier</key><string>app.altspace.AltSpace</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSUIElement</key><true/>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSHumanReadableCopyright</key><string>AltSpace</string>
</dict>
</plist>
PLIST

codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 || true
echo "built $APP"
