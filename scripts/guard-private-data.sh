#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Fails when the tracked tree carries something that must never be published: the name of the
# private working copy, an absolute home path, a personal e-mail or an internal project name.
# CI runs it before building; run it before opening a pull request.
#
#   ./scripts/guard-private-data.sh
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

pattern='spacepal-clone|/Users/[A-Za-z]|diegodacunha|FieldPRO|[A-Za-z0-9._%+-]+@(gmail|hotmail|outlook|icloud)\.com'

if git grep -n -I -E "$pattern" -- . ':!scripts/guard-private-data.sh' ':!.github/workflows/ci.yml'; then
    echo
    echo "error: the lines above must not be published. Remove them, or add the path to the" >&2
    echo "       exclusion list here and in .github/workflows/ci.yml if they are genuinely public." >&2
    exit 1
fi

echo "guard-private-data: clean"
