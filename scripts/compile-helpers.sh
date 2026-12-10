#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Compiles the QA helper sources into the QA directory (default /tmp/altspace-qa).
# No packages are downloaded or installed: these small Swift files from scripts/ plus the
# existing tools/sendkey.swift are compiled with the system Swift toolchain.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-/tmp/altspace-qa}"
mkdir -p "$OUT"

swiftc -O "$ROOT/scripts/space-state.swift" -o "$OUT/space-state"
swiftc -O "$ROOT/scripts/json-valid.swift" -o "$OUT/json-valid"
swiftc -O "$ROOT/scripts/panel-window.swift" -o "$OUT/panel-window"
swiftc -O "$ROOT/scripts/state-query.swift" -o "$OUT/state-query"
swiftc -O "$ROOT/scripts/image-stats.swift" -o "$OUT/image-stats"
swiftc -O "$ROOT/scripts/app-info.swift" -o "$OUT/app-info"
swiftc -O "$ROOT/scripts/space-candidates.swift" -o "$OUT/space-candidates"
swiftc -O "$ROOT/scripts/focus-window.swift" -o "$OUT/focus-window"
swiftc -O "$ROOT/scripts/shortcut-matrix.swift" -o "$OUT/shortcut-matrix"
swiftc -O "$ROOT/tools/sendkey.swift" -o "$OUT/sendkey"

echo "helpers em $OUT"
