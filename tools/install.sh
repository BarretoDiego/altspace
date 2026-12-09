#!/bin/bash
# Builds, signs with the stable "AltSpace Dev" identity when it exists, installs to /Applications.
# The stable identity is what keeps macOS Accessibility and Screen Recording grants across builds:
# with ad-hoc signing the grant is pinned to a cdhash that changes every time.
set -euo pipefail
cd "$(dirname "$0")/.."

./build.sh release

IDENTITY="AltSpace Dev"
APP=/Applications/AltSpace.app

pkill -f "MacOS/AltSpace" 2>/dev/null || true
sleep 0.4
rm -rf "$APP"
cp -R build/AltSpace.app "$APP"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
    codesign --force --options runtime --sign "$IDENTITY" "$APP" >/dev/null 2>&1 || \
    codesign --force --sign "$IDENTITY" "$APP" >/dev/null 2>&1 || true
    echo "signed with: $IDENTITY"
else
    codesign --force --sign - "$APP" >/dev/null 2>&1 || true
    echo "signed ad-hoc (grants reset on every build — see docs/PERMISSIONS.md)"
fi

codesign -d -r- "$APP" 2>&1 | sed -n 's/^# designated => /requirement: /p'
open "$APP"
echo "installed $APP"
