#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds, signs with the stable "AltSpace Dev" identity when it exists, installs to /Applications.
# The stable identity is what keeps macOS Accessibility and Screen Recording grants across builds:
# with ad-hoc signing the grant is pinned to a cdhash that changes every time.
set -euo pipefail
cd "$(dirname "$0")/.."

./build.sh release

IDENTITY="AltSpace Dev"
APP=/Applications/AltSpace.app

# Quit the running copy the normal way, so it gives Mission Control, the hot corners and ⌃↑/⌃↓
# back before its binary is replaced. Never pkill -f "MacOS/AltSpace": that also matches the
# takeover watchdog (`AltSpace --native-takeover-watchdog <pid>`), the safety net for a hard exit.
BUNDLE_ID="app.altspace.AltSpace"
app_pids() {
    pgrep -x AltSpace -U "$(id -u)" 2>/dev/null | while read -r pid; do
        ps -o args= -p "$pid" 2>/dev/null | grep -q -- "--native-takeover-watchdog" || echo "$pid"
    done
}
if [ -n "$(app_pids)" ]; then
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in $(seq 1 50); do
        [ -z "$(app_pids)" ] && break
        sleep 0.1
    done
    # Still running (a modal alert, a hang): SIGTERM goes through the same quit path.
    for pid in $(app_pids); do kill -TERM "$pid" 2>/dev/null || true; done
    for _ in $(seq 1 50); do
        [ -z "$(app_pids)" ] && break
        sleep 0.1
    done
    if [ -n "$(app_pids)" ]; then
        echo "AltSpace did not quit; not replacing a running app" >&2
        exit 1
    fi
fi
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
