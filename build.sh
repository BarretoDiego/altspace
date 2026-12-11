#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds AltSpace.app from the SwiftPM package: an accessory (menu bar) app with Sparkle embedded,
# signed inside-out. Ad-hoc by default; see docs/RELEASING.md for release signing.
#
#   ./build.sh [release|debug]
#
# Environment (all optional):
#   MARKETING_VERSION   CFBundleShortVersionString. Default: the VERSION file, else 0.0.0.
#   BUILD_NUMBER        CFBundleVersion, the number Sparkle compares. Default: commits on HEAD, else 1.
#   SIGN_IDENTITY       codesign identity. Default "-" (ad-hoc: macOS forgets the Accessibility and
#                       Screen Recording grants on every new build). A "Developer ID Application"
#                       identity also gets the hardened runtime and a secure timestamp.
#   SPARKLE_PUBLIC_KEY  EdDSA public key for updates. Default: resources/sparkle-public-key.txt.
#                       Without one the app is built with updates off (no SUPublicEDKey).
#   SCRATCH_PATH        SwiftPM build directory. Default: .build
#   UNIVERSAL=1         Build arm64 + x86_64.
#   APP_PATH            Output bundle. Default: build/AltSpace.app
set -euo pipefail
cd "$(dirname "$0")"

CONFIG=${1:-release}
SCRATCH=${SCRATCH_PATH:-.build}
APP=${APP_PATH:-build/AltSpace.app}
SIGN_IDENTITY=${SIGN_IDENTITY:--}
FEED_URL=${SPARKLE_FEED_URL:-https://barretodiego.github.io/altspace/appcast.xml}
MIN_MACOS=14.0

VERSION=${MARKETING_VERSION:-}
if [ -z "$VERSION" ] && [ -f VERSION ]; then VERSION=$(tr -d '[:space:]' < VERSION); fi
VERSION=${VERSION:-0.0.0}
BUILD=${BUILD_NUMBER:-}
if [ -z "$BUILD" ]; then BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1); fi
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]]; then
    echo "build.sh: MARKETING_VERSION '$VERSION' is not x.y.z" >&2; exit 1
fi
if ! [[ "$BUILD" =~ ^[0-9]+$ ]]; then
    echo "build.sh: BUILD_NUMBER '$BUILD' is not a whole number" >&2; exit 1
fi

PUBLIC_KEY=${SPARKLE_PUBLIC_KEY:-}
if [ -z "$PUBLIC_KEY" ] && [ -f resources/sparkle-public-key.txt ]; then
    PUBLIC_KEY=$(tr -d '[:space:]' < resources/sparkle-public-key.txt)
fi

ARCH_FLAGS=()
if [ "${UNIVERSAL:-0}" = "1" ]; then ARCH_FLAGS=(--arch arm64 --arch x86_64); fi

swift build -c "$CONFIG" --scratch-path "$SCRATCH" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR=$(swift build -c "$CONFIG" --scratch-path "$SCRATCH" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/AltSpace" "$APP/Contents/MacOS/AltSpace"
if [ -f "resources/AppIcon.icns" ]; then
    cp "resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

# Sparkle.framework (ditto keeps its Versions/ symlinks and the nested helpers intact).
SPARKLE_SRC="$BIN_DIR/Sparkle.framework"
if [ ! -d "$SPARKLE_SRC" ]; then
    echo "build.sh: $SPARKLE_SRC is missing (swift package resolve?)" >&2; exit 1
fi
ditto "$SPARKLE_SRC" "$APP/Contents/Frameworks/Sparkle.framework"
# The binary must find it in Contents/Frameworks (Package.swift adds this rpath; older builds may not).
if ! otool -l "$APP/Contents/MacOS/AltSpace" | grep -q "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/AltSpace"
fi

# Translations: resources/Localization/*.json → <lang>.lproj/Localizable.{strings,stringsdict}.
swift tools/l10n.swift build build/Localization
cp -R build/Localization/*.lproj "$APP/Contents/Resources/"

SPARKLE_KEYS="    <key>SUFeedURL</key><string>$FEED_URL</string>
    <key>SUEnableAutomaticChecks</key><true/>"
if [ -n "$PUBLIC_KEY" ]; then
    SPARKLE_KEYS="$SPARKLE_KEYS
    <key>SUPublicEDKey</key><string>$PUBLIC_KEY</string>"
else
    echo "note: no Sparkle public key (resources/sparkle-public-key.txt); updates are off in this build"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>AltSpace</string>
    <key>CFBundleDisplayName</key><string>AltSpace</string>
    <key>CFBundleExecutable</key><string>AltSpace</string>
    <key>CFBundleIdentifier</key><string>app.altspace.AltSpace</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>pt-BR</string></array>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSUIElement</key><true/>
    <key>LSMultipleInstancesProhibited</key><true/>
    <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSHumanReadableCopyright</key><string>AltSpace</string>
    <key>NSAppleEventsUsageDescription</key><string>AltSpace runs the Shortcuts and scripts you attach to a Space.</string>
$SPARKLE_KEYS
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key><string>AltSpace commands</string>
            <key>CFBundleURLSchemes</key><array><string>altspace</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Sign inside-out, as Sparkle's documentation lists it: XPC services, Autoupdate, Updater.app,
# the framework, then the app. Never --deep (it would strip the Downloader's entitlements).
# Hardened runtime and a secure timestamp only for Developer ID: library validation would refuse to
# load Sparkle under an ad-hoc or self-signed signature, and those cannot be notarized anyway.
SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY")
APP_FLAGS=()
if [[ "$SIGN_IDENTITY" == "Developer ID Application"* || "${HARDENED_RUNTIME:-0}" = "1" ]]; then
    SIGN_FLAGS+=(--options runtime --timestamp)
    # The hardened runtime blocks Apple Events (Space automations) unless the app asks for them.
    APP_FLAGS=(--entitlements resources/AltSpace.entitlements)
else
    SIGN_FLAGS+=(--timestamp=none)
fi
if [ -n "${SIGN_KEYCHAIN:-}" ]; then SIGN_FLAGS+=(--keychain "$SIGN_KEYCHAIN"); fi
FW="$APP/Contents/Frameworks/Sparkle.framework"
sign() { codesign "${SIGN_FLAGS[@]}" "$@"; }
sign "$FW/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$FW/Versions/B/XPCServices/Downloader.xpc"
sign "$FW/Versions/B/Autoupdate"
sign "$FW/Versions/B/Updater.app"
sign "$FW"
sign ${APP_FLAGS[@]+"${APP_FLAGS[@]}"} "$APP"
codesign --verify --strict --deep "$APP"

echo "built $APP $VERSION ($BUILD) signed: $([ "$SIGN_IDENTITY" = "-" ] && echo ad-hoc || echo "$SIGN_IDENTITY")"
