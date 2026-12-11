#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Packs AltSpace.app into a styled disk image: background art (@1x + @2x), the app and an
# Applications link at fixed positions, the app icon as the volume icon. Headless (dmgbuild writes
# the .DS_Store itself), so it runs the same on a CI runner as on a Mac.
#
#   tools/make-dmg.sh [path/to/AltSpace.app] [output.dmg]
#       defaults: build/AltSpace.app → build/AltSpace.dmg
#
# Environment (optional):
#   NOTARIZED=1      use the background without the "not notarized" first-launch hint
#   SIGN_IDENTITY    sign the image too, only when it is a Developer ID (notarization needs it).
#                    A self-signed image is left unsigned on purpose: Gatekeeper rejects a signed
#                    but un-notarized disk image and macOS then refuses to mount it, so the person
#                    could not even reach the app to approve it. The app inside is always signed.
#   DMGBUILD         a dmgbuild executable; otherwise one from PATH, or a pinned copy installed
#                    into DMG_VENV (default /tmp/altspace-dmg-venv)
set -euo pipefail
cd "$(dirname "$0")/.."

APP=${1:-build/AltSpace.app}
OUT=${2:-build/AltSpace.dmg}
VOLUME_NAME=${VOLUME_NAME:-AltSpace}
DMGBUILD_VERSION=2.0.0
VENV=${DMG_VENV:-/tmp/altspace-dmg-venv}

if [ ! -d "$APP" ]; then echo "make-dmg: no app at $APP (run ./build.sh first)" >&2; exit 1; fi

BACKGROUND=resources/dmg/background.png
if [ "${NOTARIZED:-0}" = "1" ]; then BACKGROUND=resources/dmg/background-notarized.png; fi
for f in "$BACKGROUND" "${BACKGROUND%.png}@2x.png"; do
    [ -f "$f" ] || { echo "make-dmg: $f missing (swift tools/make-dmg-background.swift)" >&2; exit 1; }
done

if [ -z "${DMGBUILD:-}" ]; then
    if command -v dmgbuild >/dev/null 2>&1; then
        DMGBUILD=$(command -v dmgbuild)
    else
        if [ ! -x "$VENV/bin/dmgbuild" ]; then
            python3 -m venv "$VENV"
            "$VENV/bin/pip" install --quiet --disable-pip-version-check "dmgbuild==$DMGBUILD_VERSION"
        fi
        DMGBUILD="$VENV/bin/dmgbuild"
    fi
fi

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
"$DMGBUILD" -s tools/make-dmg-settings.py \
    -D app="$APP" \
    -D background="$BACKGROUND" \
    -D volume_icon=resources/AppIcon.icns \
    "$VOLUME_NAME" "$OUT"

if [[ "${SIGN_IDENTITY:-}" == "Developer ID Application"* ]]; then
    KEYCHAIN_FLAGS=()
    if [ -n "${SIGN_KEYCHAIN:-}" ]; then KEYCHAIN_FLAGS=(--keychain "$SIGN_KEYCHAIN"); fi
    codesign --force --sign "$SIGN_IDENTITY" --timestamp ${KEYCHAIN_FLAGS[@]+"${KEYCHAIN_FLAGS[@]}"} "$OUT"
fi

hdiutil verify "$OUT" >/dev/null
echo "built $OUT ($(du -h "$OUT" | cut -f1 | tr -d ' '))"
