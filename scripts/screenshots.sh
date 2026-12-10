#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Captures one PNG per AltSpace panel into /tmp/altspace-qa/screenshots/.
#
# The app is launched from this shell (never via `open`) so it inherits the terminal's
# Screen Recording permission, and each shot is taken with `screencapture -l <windowID>`
# so only the panel is saved — no desktop, no other apps' windows.
#
#   ./scripts/screenshots.sh
#
# Exit: 0 ok | 1 falha | 3 tela bloqueada (a captura sairia da tela de bloqueio).
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -z "${ALTSPACE_APP:-}" ]; then
    if [ -d /Applications/AltSpace.app ]; then
        APP=/Applications/AltSpace.app
    else
        APP="$ROOT/build/AltSpace.app"
    fi
else
    case "$ALTSPACE_APP" in
        /*) APP="$ALTSPACE_APP" ;;
        *) APP="$ROOT/$ALTSPACE_APP" ;;
    esac
fi
BIN="$APP/Contents/MacOS/AltSpace"
QA_DIR="${ALTSPACE_QA_DIR:-/tmp/altspace-qa}"
SHOTS="$QA_DIR/screenshots"
PANEL="$QA_DIR/panel-window"

mkdir -p "$SHOTS"

if [ ! -x "$BIN" ]; then
    echo "ERRO: $BIN não existe. Rode tools/install.sh (ou ALTSPACE_APP=… ./scripts/screenshots.sh)." >&2
    exit 2
fi

if ! "$ROOT/scripts/compile-helpers.sh" "$QA_DIR" >"$QA_DIR/screenshots-helpers.log" 2>&1; then
    echo "ERRO: falha compilando helpers; veja $QA_DIR/screenshots-helpers.log" >&2
    exit 2
fi

input_block_reason() {
    local line pid
    line="$(ioreg -l -w 0 2>/dev/null | grep -m1 'CGSSessionScreenIsLocked')"
    case "$line" in
        *'"CGSSessionScreenIsLocked"=Yes'*)
            echo "tela bloqueada"
            return 0
            ;;
    esac
    line="$(ioreg -l -w 0 2>/dev/null | grep -m1 'kCGSSessionSecureInputPID')"
    pid="${line##*kCGSSessionSecureInputPID\"=}"
    pid="${pid%%[!0-9]*}"
    if [ -n "$pid" ] && [ "$pid" != "0" ]; then
        echo "Secure Input ativo (pid $pid)"
        return 0
    fi
    return 1
}

if reason="$(input_block_reason)"; then
    echo "ERRO: $reason — a captura salvaria a tela de bloqueio, não o painel." >&2
    echo "Desbloqueie a sessão e rode de novo." >&2
    exit 3
fi

PIDS=()
cleanup() {
    local pid
    for pid in "${PIDS[@]:-}"; do
        [ -n "$pid" ] || continue
        if kill -0 "$pid" 2>/dev/null; then
            cmd="$(ps -p "$pid" -o command= 2>/dev/null)"
            case "$cmd" in *"$BIN"*) kill "$pid" 2>/dev/null ;; esac
        fi
        wait "$pid" 2>/dev/null
    done
}
trap cleanup EXIT INT TERM

capture() {
    local flag="$1" name="$2" pid wid file
    echo "abrindo --$flag"
    "$BIN" "--$flag" >>"$QA_DIR/screenshots-app.log" 2>&1 &
    pid=$!
    PIDS+=("$pid")
    sleep 2.5

    if ! kill -0 "$pid" 2>/dev/null; then
        echo "ERRO: o app morreu ao abrir --$flag" >&2
        return 1
    fi

    wid="$("$PANEL" "$pid" 2>/dev/null | sed -n 's/^wid=\([0-9][0-9]*\).*/\1/p' | head -1)"
    if [ -z "$wid" ]; then
        echo "ERRO: nenhuma janela de painel do PID $pid para --$flag" >&2
        return 1
    fi

    file="$SHOTS/$name.png"
    rm -f "$file"
    if ! screencapture -x -o -l "$wid" "$file" 2>"$QA_DIR/screenshots-capture.err"; then
        echo "ERRO: screencapture falhou para --$flag: $(cat "$QA_DIR/screenshots-capture.err")" >&2
        return 1
    fi
    sleep 0.2

    local size dims
    size="$(stat -f%z "$file" 2>/dev/null || echo 0)"
    if [ "$size" -lt 20000 ]; then
        echo "ERRO: $file tem só ${size}B — captura provavelmente vazia (sem permissão de gravação de tela?)" >&2
        return 1
    fi
    dims="$(sips -g pixelWidth -g pixelHeight "$file" 2>/dev/null | awk '/pixel/ {printf "%s ", $2}')"
    echo "ok $file (${dims% } , ${size}B)"

    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    return 0
}

STATUS=0
capture overview overview || STATUS=1
capture quick quick-switch || STATUS=1
capture switcher window-switcher || STATUS=1

if [ "$STATUS" -ne 0 ]; then
    echo "screenshots: falhou; parciais em $SHOTS" >&2
    exit 1
fi

echo "screenshots em $SHOTS"
ls -lh "$SHOTS"/*.png
exit 0
