#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds, signs with the stable "AltSpace Dev" identity when it exists, installs to /Applications.
# The stable identity is what keeps macOS Accessibility and Screen Recording grants across builds:
# with ad-hoc signing the grant is pinned to a cdhash that changes every time.
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY="AltSpace Dev"
APP=/Applications/AltSpace.app

# build.sh signs inside-out (Sparkle's helpers, the framework, then the app). The stable identity
# gets no hardened runtime: library validation would refuse Sparkle under a self-signed signature.
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
    SIGNED_WITH="$IDENTITY"
    SIGN_IDENTITY="$IDENTITY" ./build.sh release
else
    SIGNED_WITH="ad-hoc (grants reset on every build — see docs/PERMISSIONS.md)"
    SIGN_IDENTITY=- ./build.sh release
fi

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
# ditto keeps Sparkle.framework's symlinks, so the signature stays valid.
ditto build/AltSpace.app "$APP"
codesign --verify --strict --deep "$APP"
echo "signed with: $SIGNED_WITH"

codesign -d -r- "$APP" 2>&1 | sed -n 's/^# designated => /requirement: /p'
open "$APP"
echo "installed $APP"
