#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Installs the latest AltSpace release into /Applications.
#
#   curl -fsSL https://barretodiego.github.io/altspace/install.sh | bash
#
# Why a script instead of the disk image: AltSpace releases are signed but not notarized by
# Apple, and macOS treats anything a browser downloads as coming from the internet, so the first
# launch is blocked until the person approves it in System Settings. curl does not set that
# quarantine flag, so this path installs and opens the app with no prompt at all.
#
# What it does: downloads the release over HTTPS from GitHub, checks that the code signature is
# valid, replaces /Applications/AltSpace.app (quitting a running copy first), and opens it.
set -euo pipefail

REPO="BarretoDiego/altspace"
DMG_URL="https://github.com/${REPO}/releases/latest/download/AltSpace.dmg"
APP="/Applications/AltSpace.app"

say()  { printf '%s\n' "$*"; }
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || fail "AltSpace is a macOS app."
[ "$(uname -m)" = "arm64" ] || [ "$(uname -m)" = "x86_64" ] || fail "unsupported architecture: $(uname -m)"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/altspace-install.XXXXXX")
VOLUME=""
cleanup() {
    if [ -n "$VOLUME" ] && [ -d "$VOLUME" ]; then hdiutil detach -quiet "$VOLUME" >/dev/null 2>&1 || true; fi
    rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

say "Downloading the latest AltSpace…"
curl -fL --proto '=https' --tlsv1.2 -# "$DMG_URL" -o "$TMP/AltSpace.dmg" \
    || fail "could not download $DMG_URL"

say "Mounting the disk image…"
# -plist instead of parsing the human output: a second mounted copy lands on "/Volumes/AltSpace 1".
hdiutil attach -nobrowse -readonly -plist "$TMP/AltSpace.dmg" > "$TMP/attach.plist" 2>/dev/null \
    || fail "could not mount the disk image"
VOLUME=$(/usr/libexec/PlistBuddy -c 'Print :system-entities:0:mount-point' "$TMP/attach.plist" 2>/dev/null || true)
[ -n "$VOLUME" ] && [ -d "$VOLUME/AltSpace.app" ] || fail "AltSpace.app not found in the image"

SOURCE="$VOLUME/AltSpace.app"
/usr/bin/codesign --verify --strict --deep "$SOURCE" >/dev/null 2>&1 \
    || fail "the downloaded app failed its signature check; nothing was installed"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$SOURCE/Contents/Info.plist" 2>/dev/null || echo "?")

if [ -d "$APP" ]; then
    say "Replacing the copy in Applications…"
else
    say "Installing into Applications…"
fi

# An app running from the old copy would hold the bundle and any open panel.
osascript -e 'tell application "AltSpace" to quit' >/dev/null 2>&1 || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -f "$APP/Contents/MacOS/AltSpace" >/dev/null 2>&1 || break
    sleep 0.5
done

rm -rf "$APP" || fail "could not replace $APP (move it out of the way and run this again)"
/usr/bin/ditto "$SOURCE" "$APP" || fail "could not copy the app to $APP"

# Belt and braces: this path should have no quarantine, but an old download may have left one.
/usr/bin/xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
/usr/bin/codesign --verify --strict --deep "$APP" >/dev/null 2>&1 || fail "the installed app failed its signature check"

say "AltSpace $VERSION installed."
/usr/bin/open -a "$APP"
say "Opening it. Grant Accessibility and Screen Recording on first run; the setup window walks you through both."
