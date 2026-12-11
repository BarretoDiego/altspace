#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Renders the README / site screenshots (docs/assets/screenshots/*.png, English and -pt-BR) from
# fabricated fixture data: Apple's built-in apps, drawn window contents, made-up desktops and
# monitors. Everything is drawn offscreen by the real SwiftUI views; nothing appears on screen,
# nothing is captured from the desktop, and no permission is needed.
#
#   ./scripts/render-screenshots.sh                      # every shot, both languages
#   ./scripts/render-screenshots.sh --only launchpad,switcher
#   ALTSPACE_SCREENSHOTS_OUT=/tmp/shots ./scripts/render-screenshots.sh
#
# Then the PNGs are reduced to a 256-colour palette (python3 + Pillow, if installed) so each
# stays well under 1.5 MB.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH="${ALTSPACE_SCREENSHOTS_BUILD:-/tmp/altspace-build-shots}"
OUT="${ALTSPACE_SCREENSHOTS_OUT:-$ROOT/docs/assets/screenshots}"
cd "$ROOT"

swift build -c debug --scratch-path "$SCRATCH"
BIN="$(swift build -c debug --scratch-path "$SCRATCH" --show-bin-path)"
# Strings (and plural rules) for both languages, next to the binary where Bundle.main finds them.
swift tools/l10n.swift build "$BIN"

mkdir -p "$OUT"
"$BIN/AltSpace" --render-screenshots "$OUT" "$@"

if python3 -c 'import PIL' 2>/dev/null; then
    python3 - "$OUT" <<'PY'
import os, sys
from PIL import Image
out = sys.argv[1]
for name in sorted(os.listdir(out)):
    if not name.endswith(".png"):
        continue
    path = os.path.join(out, name)
    image = Image.open(path)
    if image.mode == "P":
        continue  # already reduced
    before = os.path.getsize(path)
    image.convert("RGB").quantize(colors=256, method=Image.Quantize.FASTOCTREE,
                                  dither=Image.Dither.FLOYDSTEINBERG).save(path, optimize=True)
    print(f"optimized {name}: {before // 1024} KB -> {os.path.getsize(path) // 1024} KB")
PY
else
    echo "note: python3 Pillow not found; PNGs left unoptimized (pip install pillow)" >&2
fi
