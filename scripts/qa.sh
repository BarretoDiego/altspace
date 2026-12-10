#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# AltSpace QA suite — turns "seems to work" into repeatable evidence.
#
#   ./scripts/qa.sh                       # tests the installed app (/Applications/AltSpace.app)
#   ALTSPACE_APP=build/AltSpace.app ./scripts/qa.sh   # tests a specific bundle
#   ./scripts/qa.sh --build               # builds release first, then tests build/AltSpace.app
#
# Rules this script follows (see docs/TESTING.md):
#   * it never uses pkill; every app process it starts is killed by its own PID;
#   * it records the user's current Space on every display and restores it on exit;
#   * it backs up ~/Library/Application Support/AltSpace/spaces.json and only restores it
#     when the content is semantically unchanged (key order may differ after a rename);
#   * it uses `open -g` for altspace:// commands, the same path the MCP server uses;
#   * exit code is 0 only when every assertion passed.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# The installed bundle is the one with stable signing and TCC grants. A build/ bundle is
# ad-hoc signed and may lose Accessibility/Screen Recording after a rebuild.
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
EVID="$QA_DIR/evidence"
SHOTS="$QA_DIR/screenshots"
LOG="$QA_DIR/qa.log"
STATE_DIR="$HOME/Library/Application Support/AltSpace"
STATE="$STATE_DIR/spaces.json"
STATE_BACKUP="$QA_DIR/spaces.json.bak"
IPS_DIR="$HOME/Library/Logs/DiagnosticReports"
HOTKEY_LOG="$HOME/Library/Logs/AltSpace/hotkeys.log"

HELPER="$QA_DIR/space-state"
JSONCHECK="$QA_DIR/json-valid"
PANEL="$QA_DIR/panel-window"
SENDKEY="$QA_DIR/sendkey"
IMGSTATS="$QA_DIR/image-stats"
APPINFO="$QA_DIR/app-info"
CANDIDATES="$QA_DIR/space-candidates"
FOCUS="$QA_DIR/focus-window"
MATRIX="$QA_DIR/shortcut-matrix"
STATEQ="$QA_DIR/state-query"

PASS=0
FAIL=0
SKIP=0
FAILED=()
SKIPPED=()
STARTED_PIDS=()

ORIG_UUIDS=()
ORIG_CURRENT=()
SNAP_UUIDS=()
SNAP_CURRENT=()
RESTORE_UUIDS=()
RESTORE_CURRENT=()

STATE_HAD_FILE=0
STATE_HASH=""
DEFAULTS_ABSENT=0
ORIG_DIDSHOW=""
ORIG_FRONT_PID=""
SHOT_OK=0
PANEL_PID=""
PANEL_OWED=0
INPUT_BLOCKED=0

RENAME_UUID=""
RENAME_NUMBER=""
RENAME_ORIG_NAME=""
RENAME_ORIG_META=""
RENAME_ACTIVE=0

mkdir -p "$QA_DIR" "$EVID" "$SHOTS"
: > "$LOG"

# MARK: - Output

say() { printf '%s\n' "$*" | tee -a "$LOG"; }
pass() { PASS=$((PASS + 1)); say "PASS  $1${2:+ — $2}"; }
fail() { FAIL=$((FAIL + 1)); FAILED+=("$1"); say "FAIL  $1${2:+ — $2}"; }
skip() { SKIP=$((SKIP + 1)); SKIPPED+=("$1"); say "SKIP  $1${2:+ — $2}"; }
note() { say "NOTE  $*"; }

# MARK: - Topology

read_topology() {
    TP_UUIDS=()
    TP_CURRENT=()
    TP_SPACES=()
    local line rest cur ids uuid
    while IFS= read -r line; do
        case "$line" in
            "display uuid="*)
                rest="${line#display uuid=}"
                uuid="${rest%% current=*}"
                rest="${rest#* current=}"
                cur="${rest%% spaces=*}"
                ids="${rest#*spaces=}"
                case "$cur" in '' | *[!0-9]*) continue ;; esac
                TP_UUIDS+=("$uuid")
                TP_CURRENT+=("$cur")
                TP_SPACES+=("$ids")
                ;;
        esac
    done < <("$HELPER" dump 2>/dev/null)
}

current_now() {
    "$HELPER" dump 2>/dev/null |
        awk -v target="uuid=$1" '$1 == "display" && $2 == target { sub("current=", "", $3); print $3; exit }'
}

snapshot_now() {
    read_topology
    SNAP_UUIDS=("${TP_UUIDS[@]}")
    SNAP_CURRENT=("${TP_CURRENT[@]}")
}

snapshot_is_current() {
    local i now
    for i in "${!SNAP_UUIDS[@]}"; do
        now="$(current_now "${SNAP_UUIDS[$i]}")"
        [ "$now" = "${SNAP_CURRENT[$i]}" ] || return 1
    done
    return 0
}

restore_snapshot() {
    local i u id now
    for i in "${!RESTORE_UUIDS[@]}"; do
        u="${RESTORE_UUIDS[$i]}"
        id="${RESTORE_CURRENT[$i]}"
        now="$(current_now "$u")"
        [ "$now" = "$id" ] && continue
        note "restaurando Space $u: $now -> $id"
        "$HELPER" switch "$u" "$id" >>"$LOG" 2>&1
    done
}

restore_from_snapshot() {
    RESTORE_UUIDS=("${SNAP_UUIDS[@]}")
    RESTORE_CURRENT=("${SNAP_CURRENT[@]}")
}

restore_from_original() {
    RESTORE_UUIDS=("${ORIG_UUIDS[@]}")
    RESTORE_CURRENT=("${ORIG_CURRENT[@]}")
}

original_space_for() {
    local i
    for i in "${!ORIG_UUIDS[@]}"; do
        [ "${ORIG_UUIDS[$i]}" = "$1" ] && { printf '%s\n' "${ORIG_CURRENT[$i]}"; return 0; }
    done
    printf '%s\n' "${2:-}"
}

pick_target() {
    local i id offset=0 parts
    for i in "${!TP_UUIDS[@]}"; do
        IFS=',' read -r -a parts <<<"${TP_SPACES[$i]}"
        for id in "${parts[@]}"; do
            offset=$((offset + 1))
            if [ "$id" != "${TP_CURRENT[$i]}" ]; then
                PICK_UUID="${TP_UUIDS[$i]}"
                PICK_ID="$id"
                PICK_NUMBER=$offset
                return 0
            fi
        done
    done
    return 1
}

# Synthetic keystrokes are dropped while the session is locked or another app has
# Secure Input on (password prompts). Without this, the keyboard tests fail for an
# environment reason and look like product bugs.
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

refresh_input_state() {
    local reason
    if reason="$(input_block_reason)"; then
        if [ "$INPUT_BLOCKED" = 0 ]; then
            note "entrada bloqueou durante o QA ($reason); testes interativos restantes serão pulados"
        fi
        INPUT_BLOCKED=1
        INPUT_BLOCK_REASON="$reason"
    fi
}

keycode_for_number() {
    case "$1" in
        1) echo 18 ;;
        2) echo 19 ;;
        3) echo 20 ;;
        4) echo 21 ;;
        5) echo 23 ;;
        6) echo 22 ;;
        7) echo 26 ;;
        8) echo 28 ;;
        9) echo 25 ;;
        0) echo 29 ;;
        *) return 1 ;;
    esac
}

# MARK: - Processes

owns_pid() {
    local cmd
    cmd="$(ps -p "$1" -o command= 2>/dev/null)"
    case "$cmd" in
        "$BIN" | "$BIN "* ) return 0 ;;
        *) return 1 ;;
    esac
}

process_alive() {
    local stat
    stat="$(ps -p "$1" -o stat= 2>/dev/null | tr -d '[:space:]')"
    [ -n "$stat" ] || return 1
    case "$stat" in Z*) return 1 ;; esac
    return 0
}

find_panel_pids() {
    local pid cmd
    for pid in $(pgrep -f "$BIN" 2>/dev/null); do
        cmd="$(ps -p "$pid" -o command= 2>/dev/null)"
        case "$cmd" in
            "$BIN" | "$BIN "* ) printf '%s\n' "$pid" ;;
        esac
    done
}

refresh_panel() {
    local pid
    pid="$(find_panel_pids | head -1)"
    if [ -z "$pid" ]; then
        note "nenhuma instância de $APP rodando; iniciando com open -g"
        /usr/bin/open -g "$APP" >/dev/null 2>&1
        local i=0
        while [ "$i" -lt 25 ] && [ -z "$pid" ]; do
            sleep 0.2
            pid="$(find_panel_pids | head -1)"
            i=$((i + 1))
        done
        if [ -n "$pid" ]; then
            STARTED_PIDS+=("$pid")
            PANEL_OWED=1
        fi
    fi
    if [ -n "$pid" ] && [ "$pid" != "$PANEL_PID" ]; then
        note "instância em teste: pid $pid ($APP)"
    fi
    PANEL_PID="$pid"
    [ -n "$PANEL_PID" ]
}

start_app() {
    ALTSPACE_DEBUG=1 "$BIN" "$@" >>"$QA_DIR/app.log" 2>&1 &
    APP_PID=$!
    STARTED_PIDS+=("$APP_PID")
    printf '(launch %s %s) pid=%s\n' "$BIN" "$*" "$APP_PID" >>"$LOG"
}

kill_own() {
    local pid="${1:-}" i=0
    [ -n "$pid" ] || return 0
    if ! process_alive "$pid"; then
        wait "$pid" 2>/dev/null
        return 0
    fi
    if ! owns_pid "$pid"; then
        note "PID $pid não é $BIN; não vou matar"
        return 1
    fi
    kill "$pid" 2>/dev/null
    while [ "$i" -lt 30 ] && process_alive "$pid"; do
        sleep 0.1
        i=$((i + 1))
    done
    if process_alive "$pid"; then
        kill -9 "$pid" 2>/dev/null
    fi
    wait "$pid" 2>/dev/null
    return 0
}

stop_app() { kill_own "${1:-$APP_PID}"; }

rss_now() {
    ps -p "$1" -o rss= 2>/dev/null | tr -d '[:space:]'
}

url_open() {
    /usr/bin/open -g "$1" >>"$LOG" 2>&1
}

# MARK: - Windows and images

# panel-window prints "wid=… layer=… width=… height=…"; normalise to
# "wid width height layer" so awk can filter by geometry.
panel_rows() {
    "$PANEL" "$1" 2>/dev/null |
        sed -nE 's/^wid=([0-9]+) layer=([0-9]+) width=([0-9]+) height=([0-9]+)$/\1 \3 \4 \2/p'
}

panel_any() { panel_rows "$1" | head -1; }

panel_pick() { # pid minWidth maxWidth minHeight maxHeight
    panel_rows "$1" |
        awk -v a="$2" -v b="$3" -v c="$4" -v d="$5" \
            '$2 >= a && $2 <= b && $3 >= c && $3 <= d { print; exit }'
}

image_stat() { # file field
    "$IMGSTATS" "$1" 2>/dev/null | sed -n "s/.*$2=\([^ ]*\).*/\1/p"
}

capture_window() { # wid file
    rm -f "$2"
    screencapture -x -o -l "$1" "$2" 2>"$QA_DIR/capture.err" || return 1
    [ -s "$2" ]
}

# Closing panels with Esc needs input; the URL toggle works without it.
close_panels() {
    if [ -n "$PANEL_PID" ] && [ -n "$(panel_any "$PANEL_PID")" ]; then
        if [ "$INPUT_BLOCKED" = 0 ]; then
            "$SENDKEY" 53 >/dev/null 2>&1
            sleep 0.4
            "$SENDKEY" 53 >/dev/null 2>&1
            sleep 0.4
        fi
        if [ -n "$(panel_pick "$PANEL_PID" 1200 9999 700 9999)" ]; then
            url_open "altspace://overview"
            sleep 0.8
        fi
        if [ -n "$(panel_any "$PANEL_PID")" ] && [ "$INPUT_BLOCKED" = 0 ]; then
            "$SENDKEY" 53 >/dev/null 2>&1
            sleep 0.4
        fi
    fi
}

# MARK: - Exit cleanup

cleanup() {
    trap - EXIT INT TERM
    set +u
    local i

    if [ "$INPUT_BLOCKED" = 0 ] && [ -n "$PANEL_PID" ] && process_alive "$PANEL_PID"; then
        close_panels >/dev/null 2>&1
    fi

    if [ "${#STARTED_PIDS[@]}" -gt 0 ]; then
        for i in "${!STARTED_PIDS[@]}"; do
            kill_own "${STARTED_PIDS[$i]}" >/dev/null 2>&1
        done
    fi

    if [ "$RENAME_ACTIVE" = 1 ] && [ -n "$RENAME_UUID" ] && [ -x "$STATEQ" ]; then
        local current_name encoded
        current_name="$("$STATEQ" space-name "$RENAME_NUMBER" 2>/dev/null)"
        if [ "$current_name" != "$RENAME_ORIG_NAME" ]; then
            encoded="$("$STATEQ" urlencode "$RENAME_ORIG_META" 2>/dev/null)"
            url_open "altspace://rename/$RENAME_NUMBER?to=$encoded"
            sleep 0.6
        fi
        RENAME_ACTIVE=0
    fi

    if [ -n "$ORIG_FRONT_PID" ]; then
        "$APPINFO" activate "$ORIG_FRONT_PID" >/dev/null 2>&1
        sleep 0.2
    fi

    restore_from_original
    if [ "${#ORIG_UUIDS[@]}" -gt 0 ]; then
        SNAP_UUIDS=("${ORIG_UUIDS[@]}")
        SNAP_CURRENT=("${ORIG_CURRENT[@]}")
        restore_snapshot
        if snapshot_is_current; then
            :
        else
            note "ATENÇÃO: não consegui confirmar o Space original; confira com $HELPER dump"
        fi
    fi

    if [ "$DEFAULTS_ABSENT" = 1 ] && defaults read app.altspace.AltSpace didShowSetup >/dev/null 2>&1; then
        defaults delete app.altspace.AltSpace didShowSetup >/dev/null 2>&1
    elif [ -n "$ORIG_DIDSHOW" ] && [ "$ORIG_DIDSHOW" != "__ABSENT__" ]; then
        defaults write app.altspace.AltSpace didShowSetup -bool "$ORIG_DIDSHOW" >/dev/null 2>&1
    fi

    if [ "$STATE_HAD_FILE" = 1 ] && [ -f "$STATE_BACKUP" ] && [ -x "$JSONCHECK" ] && [ -x "$STATEQ" ]; then
        if ! "$JSONCHECK" "$STATE" >/dev/null 2>&1; then
            note "spaces.json inválido no fim do QA; restaurando $STATE_BACKUP"
            cp -p "$STATE_BACKUP" "$STATE" 2>/dev/null
        elif [ -f "$STATE" ] && "$STATEQ" equal "$STATE" "$STATE_BACKUP" >/dev/null 2>&1; then
            # Same metadata, possibly different key order after the rename test: restore
            # the exact original bytes so the user's file is untouched.
            if [ "$(shasum -a 256 "$STATE" | awk '{print $1}')" != "$STATE_HASH" ]; then
                cp -p "$STATE_BACKUP" "$STATE" 2>/dev/null
            fi
        elif [ -f "$STATE" ] && [ "$(shasum -a 256 "$STATE" | awk '{print $1}')" != "$STATE_HASH" ]; then
            note "spaces.json mudou durante o QA (escrita legítima do app/usuário); backup em $STATE_BACKUP"
        fi
    fi

    printf 'fim do QA: %d passaram, %d falharam, %d pulados\n' "$PASS" "$FAIL" "$SKIP" >>"$LOG"
}

trap cleanup EXIT INT TERM

# MARK: - Preconditions

if [ "${1:-}" = "--build" ]; then
    say "== build"
    if ! "$ROOT/build.sh" release >>"$EVID/build.log" 2>&1; then
        say "ERRO: ./build.sh release falhou; veja $EVID/build.log"
        exit 2
    fi
    if [ -z "${ALTSPACE_APP:-}" ]; then
        APP="$ROOT/build/AltSpace.app"
        BIN="$APP/Contents/MacOS/AltSpace"
        note "testando o build ad-hoc; para permissões/TCC estáveis use o app instalado"
    fi
fi

if [ ! -x "$BIN" ]; then
    say "ERRO: $BIN não existe. Rode ./build.sh release e tools/install.sh, ou ALTSPACE_APP=… ./scripts/qa.sh"
    exit 2
fi
say "app em teste: $APP"

say "== helpers"
if ! "$ROOT/scripts/compile-helpers.sh" "$QA_DIR" >>"$EVID/helpers.log" 2>&1; then
    say "ERRO: falha compilando os helpers; veja $EVID/helpers.log"
    exit 2
fi
say "helpers ok"

read_topology
if [ "${#TP_UUIDS[@]}" -eq 0 ]; then
    say "ERRO: não consegui ler nenhum display via SkyLight"
    exit 2
fi
ORIG_UUIDS=("${TP_UUIDS[@]}")
ORIG_CURRENT=("${TP_CURRENT[@]}")
say "estado inicial: ${#ORIG_UUIDS[@]} displays, $(printf '%s ' "${ORIG_CURRENT[@]}")"
"$HELPER" dump >>"$LOG"

if [ -f "$STATE" ]; then
    STATE_HAD_FILE=1
    cp -p "$STATE" "$STATE_BACKUP"
    STATE_HASH="$(shasum -a 256 "$STATE" | awk '{print $1}')"
    say "spaces.json: backup em $STATE_BACKUP ($(stat -f%z "$STATE") bytes)"
else
    say "spaces.json: ainda não existe (o app só grava quando o usuário renomeia/muda cor/ícone)"
fi

if ! defaults read app.altspace.AltSpace didShowSetup >/dev/null 2>&1; then
    DEFAULTS_ABSENT=1
    ORIG_DIDSHOW="__ABSENT__"
else
    ORIG_DIDSHOW="$(defaults read app.altspace.AltSpace didShowSetup 2>/dev/null)"
fi

ORIG_FRONT="$("$APPINFO" frontmost 2>/dev/null)"
ORIG_FRONT_PID="$(printf '%s\n' "$ORIG_FRONT" | sed -n 's/.*pid=\([0-9]*\).*/\1/p')"
note "app frontmost no início: $ORIG_FRONT"

INPUT_BLOCKED=0
INPUT_BLOCK_REASON=""
if INPUT_BLOCK_REASON="$(input_block_reason)"; then
    INPUT_BLOCKED=1
    say "AVISO: entrada bloqueada ($INPUT_BLOCK_REASON); testes interativos serão pulados."
else
    INPUT_BLOCK_REASON=""
fi

# Screen Recording is per-process: the app may have it while this terminal does not.
if [ "$INPUT_BLOCKED" = 0 ] && screencapture -x -o "$QA_DIR/screen-probe.png" >/dev/null 2>&1; then
    probe_stdev="$(image_stat "$QA_DIR/screen-probe.png" stdev)"
    if awk -v s="${probe_stdev:-0}" 'BEGIN { exit !(s > 2) }'; then
        SHOT_OK=1
    fi
fi
rm -f "$QA_DIR/screen-probe.png"
[ "$SHOT_OK" = 1 ] && note "captura de tela do terminal: ok" || note "captura de tela do terminal indisponível; testes visuais serão pulados"

refresh_panel
if [ -z "$PANEL_PID" ]; then
    say "ERRO: não consegui iniciar/achar uma instância de $APP"
    exit 2
fi

# MARK: - 1. Diagnostics

say ""
say "== 1. diagnóstico (--doctor)"
RUN_DOCTOR_OUT="$EVID/doctor-1.txt"
snapshot_now
restore_from_snapshot
"$BIN" --doctor >"$RUN_DOCTOR_OUT" 2>&1
DOCTOR_RC=$?
restore_snapshot
DOCTOR_RESTORED=0
snapshot_is_current && DOCTOR_RESTORED=1

MISSING=""
for key in bundle accessibility screenRecording spaces eventTapInstalled carbonHotKeys switchAPI captureAPI; do
    grep -Eq "^${key}: " "$RUN_DOCTOR_OUT" || MISSING="$MISSING $key"
done
if [ "$DOCTOR_RC" -ne 0 ]; then
    fail "doctor_core" "exit $DOCTOR_RC (esperado 0)"
elif [ -n "$MISSING" ]; then
    fail "doctor_core" "faltam campos:$MISSING"
elif ! grep -Eq '^accessibility: true$' "$RUN_DOCTOR_OUT"; then
    fail "doctor_core" "accessibility=false; a suíte precisa de Acessibilidade (veja docs/TESTING.md)"
elif [ "$DOCTOR_RESTORED" -ne 1 ]; then
    fail "doctor_core" "--doctor mudou o Space e não foi possível restaurar"
else
    pass "doctor_core" "exit 0, campos essenciais, Space restaurado"
fi

if grep -qx 'switchAPI: ok' "$RUN_DOCTOR_OUT"; then
    pass "doctor_switch_api" "switchAPI ok"
else
    fail "doctor_switch_api" "$(grep '^switchAPI:' "$RUN_DOCTOR_OUT" | head -1)"
fi

SCREEN_RECORDING="$(sed -n 's/^screenRecording: //p' "$RUN_DOCTOR_OUT")"
CAPTURE_API="$(sed -n 's/^captureAPI: //p' "$RUN_DOCTOR_OUT")"
case "$CAPTURE_API" in
    ok) pass "doctor_capture_api" "captureAPI ok (screenRecording=$SCREEN_RECORDING)" ;;
    denied)
        if [ "$SCREEN_RECORDING" = "true" ]; then
            fail "doctor_capture_api" "captureAPI=denied com screenRecording=true — inesperado"
        else
            pass "doctor_capture_api" "denied com screenRecording=false (permissão ausente, esperado)"
        fi
        ;;
    *) fail "doctor_capture_api" "captureAPI inesperado: '${CAPTURE_API:-ausente}'" ;;
esac

HOTKEY_COUNT="$(sed -n 's/^carbonHotKeys: //p' "$RUN_DOCTOR_OUT")"
if [ "$HOTKEY_COUNT" = "22" ]; then
    pass "doctor_hotkeys" "22 hotkeys Carbon registrados"
else
    fail "doctor_hotkeys" "carbonHotKeys=${HOTKEY_COUNT:-ausente} (esperado 22; conflito com Spacepal/AltTab ou registro incompleto)"
fi

# MARK: - 2. Jump shortcut

say ""
refresh_input_state
say "== 2. troca de Space pelo atalho ⌃⌥N"
read_topology
refresh_panel
if [ "$INPUT_BLOCKED" = 1 ]; then
    skip "shortcut_switches_space" "$INPUT_BLOCK_REASON: o sistema descarta teclas sintéticas"
    skip "shortcut_restores_space" "nada foi alterado (teste pulado)"
elif ! pick_target; then
    fail "shortcut_switches_space" "só existe um Space; nada para trocar"
    fail "shortcut_restores_space" "não executado"
else
    snapshot_now
    TARGET_UUID="$PICK_UUID"
    TARGET_ID="$PICK_ID"
    TARGET_NUMBER="$PICK_NUMBER"
    KEYCODE="$(keycode_for_number "$TARGET_NUMBER")" || KEYCODE=""
    BEFORE_LINES=0
    [ -f "$HOTKEY_LOG" ] && BEFORE_LINES="$(wc -l <"$HOTKEY_LOG" | tr -d ' ')"

    if [ -z "$KEYCODE" ]; then
        fail "shortcut_switches_space" "Space número $TARGET_NUMBER não tem tecla (1–0)"
    else
        "$SENDKEY" "$KEYCODE" ctrl,alt >"$EVID/sendkey.txt" 2>&1
        sleep 1.3
        NOW="$(current_now "$TARGET_UUID")"
        if [ "$NOW" = "$TARGET_ID" ]; then
            pass "shortcut_switches_space" "⌃⌥$TARGET_NUMBER levou o display para o Space $TARGET_ID"
        else
            fail "shortcut_switches_space" "⌃⌥$TARGET_NUMBER: esperado $TARGET_ID, atual $NOW"
        fi

        if [ -f "$HOTKEY_LOG" ]; then
            tail -n +"$((BEFORE_LINES + 1))" "$HOTKEY_LOG" >"$EVID/hotkey-tail.txt"
            if grep -q "jump $TARGET_NUMBER:" "$EVID/hotkey-tail.txt"; then
                note "atalho processado: $(grep "jump $TARGET_NUMBER:" "$EVID/hotkey-tail.txt" | head -1)"
            fi
        fi
    fi

    restore_snapshot
    if snapshot_is_current; then
        pass "shortcut_restores_space" "Space restaurado após o atalho"
    else
        fail "shortcut_restores_space" "Space não voltou ao estado anterior"
    fi
fi

# MARK: - 3. API switch

say ""
say "== 3. troca de Space pela API (sem teclado)"
snapshot_now
restore_from_snapshot
read_topology
if pick_target; then
    API_OUT="$("$HELPER" switch "$PICK_UUID" "$PICK_ID" 2>&1)"
    printf '%s\n' "$API_OUT" >>"$LOG"
    API_RC="$(printf '%s\n' "$API_OUT" | sed -n 's/^switch=\([-0-9]*\).*/\1/p')"
    API_NOW="$(current_now "$PICK_UUID")"
    if [ "$API_RC" = "0" ] && [ "$API_NOW" = "$PICK_ID" ]; then
        pass "api_switches_space" "SLS retornou 0 e o display foi para o Space $PICK_ID"
    else
        fail "api_switches_space" "SLS retornou ${API_RC:-?}, atual $API_NOW (esperado $PICK_ID)"
    fi
    restore_snapshot
    if snapshot_is_current; then
        pass "api_restores_space" "Space restaurado após a API"
    else
        fail "api_restores_space" "Space não voltou ao estado anterior"
    fi
else
    fail "api_switches_space" "só existe um Space; nada para trocar"
fi

# MARK: - 4. spaces.json

say ""
say "== 4. persistência do spaces.json"
if [ "$STATE_HAD_FILE" = 1 ]; then
    if "$JSONCHECK" "$STATE" >"$EVID/spaces-before.txt" 2>&1; then
        pass "persistence_file_valid" "$(cat "$EVID/spaces-before.txt")"
    else
        fail "persistence_file_valid" "JSON inválido antes do teste: $(cat "$EVID/spaces-before.txt")"
    fi
else
    pass "persistence_file_valid" "arquivo ainda não existe (nada a validar); o app não cria estado sem ação do usuário"
fi

start_app
sleep 2.5
PERSIST_ALIVE=0
process_alive "$APP_PID" && PERSIST_ALIVE=1
stop_app

if [ "$PERSIST_ALIVE" -ne 1 ]; then
    fail "persistence_untouched" "o app morreu durante a execução"
elif [ "$STATE_HAD_FILE" = 1 ]; then
    NOW_HASH="$(shasum -a 256 "$STATE" 2>/dev/null | awk '{print $1}')"
    if [ ! -f "$STATE" ]; then
        fail "persistence_untouched" "spaces.json desapareceu"
    elif [ "$NOW_HASH" != "$STATE_HASH" ]; then
        fail "persistence_untouched" "spaces.json mudou sem o usuário agir (hash $STATE_HASH -> ${NOW_HASH:-?})"
    elif ! "$JSONCHECK" "$STATE" >/dev/null 2>&1; then
        fail "persistence_untouched" "spaces.json ficou inválido depois da execução"
    elif LS_STRAY="$(find "$STATE_DIR" -maxdepth 1 -name 'spaces.json.*' 2>/dev/null)" && [ -n "$LS_STRAY" ]; then
        fail "persistence_untouched" "arquivo temporário deixado para trás: $LS_STRAY"
    else
        pass "persistence_untouched" "conteúdo idêntico, JSON válido, nenhum .tmp"
    fi
else
    if [ -f "$STATE" ]; then
        fail "persistence_untouched" "o app criou spaces.json sem ação do usuário"
    else
        pass "persistence_untouched" "arquivo continua ausente; nada foi truncado"
    fi
fi

# MARK: - 5. Setup window

say ""
refresh_input_state
say "== 5. janela de Setup no launch"
if [ "$INPUT_BLOCKED" = 1 ]; then
    skip "setup_window_geometry" "$INPUT_BLOCK_REASON"
    skip "setup_renders" "tela bloqueada: a janela não fica on-screen para medir/capturar"
else
    defaults write app.altspace.AltSpace didShowSetup -bool false >/dev/null 2>&1
    start_app
    SETUP_PID="$APP_PID"
    sleep 3
    SETUP_ROW="$(panel_pick "$SETUP_PID" 440 600 300 700)"
    panel_rows "$SETUP_PID" >"$EVID/setup-windows.txt" 2>&1
    if ! process_alive "$SETUP_PID"; then
        fail "setup_window_geometry" "o app morreu ao abrir o Setup (veja $QA_DIR/app.log)"
        skip "setup_renders" "processo morto"
    elif [ -z "$SETUP_ROW" ]; then
        fail "setup_window_geometry" "nenhuma janela 440–600 × 300–700; janelas: $(tr '\n' ';' <"$EVID/setup-windows.txt")"
        skip "setup_renders" "janela de Setup não encontrada"
    else
        set -- $SETUP_ROW
        SETUP_WID="$1"
        SETUP_W="$2"
        SETUP_H="$3"
        SETUP_LAYER="$4"
        pass "setup_window_geometry" "${SETUP_W}×${SETUP_H} layer=$SETUP_LAYER (limites 440–600 × 300–700)"
        if [ "$SHOT_OK" = 1 ] && capture_window "$SETUP_WID" "$SHOTS/setup.png"; then
            STATS="$("$IMGSTATS" "$SHOTS/setup.png" 2>/dev/null)"
            printf '%s\n' "$STATS" >"$EVID/setup-image.txt"
            STDEV="$(image_stat "$SHOTS/setup.png" stdev)"
            UNIQUE="$(image_stat "$SHOTS/setup.png" unique)"
            EDGES="$(image_stat "$SHOTS/setup.png" edges)"
            if awk -v s="${STDEV:-0}" -v u="${UNIQUE:-0}" -v e="${EDGES:-0}" \
                'BEGIN { exit !(s > 2 && u > 20 && e > 0.01) }'; then
                pass "setup_renders" "PNG não uniforme: stdev=$STDEV unique=$UNIQUE edges=$EDGES"
            else
                fail "setup_renders" "PNG uniforme/em branco: stdev=${STDEV:-?} unique=${UNIQUE:-?} edges=${EDGES:-?}"
            fi
        else
            skip "setup_renders" "sem captura de tela do terminal ou screencapture falhou"
        fi
    fi
    stop_app "$SETUP_PID"
    if [ "$ORIG_DIDSHOW" = "__ABSENT__" ]; then
        defaults delete app.altspace.AltSpace didShowSetup >/dev/null 2>&1
    else
        defaults write app.altspace.AltSpace didShowSetup -bool "$ORIG_DIDSHOW" >/dev/null 2>&1
    fi
fi

# MARK: - 6. Focus a window on another Space

say ""
refresh_input_state
say "== 6. foco de janela entre Spaces"
if [ "$INPUT_BLOCKED" = 1 ]; then
    skip "focus_candidates" "$INPUT_BLOCK_REASON"
    skip "focus_restores_spaces" "nada foi alterado (teste pulado)"
else
    refresh_panel
    CANDIDATE_OUT="$("$CANDIDATES" 2>"$EVID/focus-candidates.err")"
    CANDIDATE_RC=$?
    printf '%s\n' "$CANDIDATE_OUT" >"$EVID/focus-candidates.tsv"
    if [ "$CANDIDATE_RC" -ne 0 ]; then
        fail "focus_candidates" "não consegui ler candidatos: $(head -1 "$EVID/focus-candidates.err")"
        skip "focus_restores_spaces" "não executado"
    else
        FOCUS_COUNT=0
        FOCUS_OK=0
        while IFS=$'\t' read -r kind f_id f_uuid f_number f_pid f_app f_title; do
            case "$kind" in
                candidate)
                    FOCUS_COUNT=$((FOCUS_COUNT + 1))
                    reset_id="$(original_space_for "$f_uuid" "$f_id")"
                    FOCUS_OUT="$("$FOCUS" "$f_uuid" "$f_id" "$f_pid" "$f_title" "$reset_id" 2>&1)"
                    FOCUS_RC=$?
                    printf 'space=%s uuid=%s pid=%s app=%s title=%s\n%s\n' \
                        "$f_number" "$f_uuid" "$f_pid" "$f_app" "$f_title" "$FOCUS_OUT" >>"$EVID/focus.txt"
                    case "$FOCUS_RC" in
                        3)
                            skip "focus_space_${f_number}_switch" "já estava no Space alvo"
                            skip "focus_space_${f_number}_frontmost" "já estava no Space alvo"
                            ;;
                        *)
                            if printf '%s' "$FOCUS_OUT" | grep -q 'switch=ok'; then
                                pass "focus_space_${f_number}_switch" "$f_app → Space $f_number ($f_id)"
                            else
                                fail "focus_space_${f_number}_switch" "$FOCUS_OUT"
                            fi
                            if printf '%s' "$FOCUS_OUT" | grep -q 'frontmost=ok'; then
                                pass "focus_space_${f_number}_frontmost" "$f_app ficou frontmost"
                            else
                                fail "focus_space_${f_number}_frontmost" "$FOCUS_OUT"
                            fi
                            ;;
                    esac
                    ;;
                skip)
                    note "foco ignorado no Space $f_number: $f_pid"
                    ;;
            esac
        done <<<"$CANDIDATE_OUT"

        if [ "$FOCUS_COUNT" -gt 0 ]; then
            pass "focus_candidates" "$FOCUS_COUNT Spaces não-atuais com janela de app .regular"
        else
            skip "focus_candidates" "nenhum Space não-atual com janela de app .regular"
        fi

        restore_from_original
        SNAP_UUIDS=("${ORIG_UUIDS[@]}")
        SNAP_CURRENT=("${ORIG_CURRENT[@]}")
        restore_snapshot
        if snapshot_is_current; then
            pass "focus_restores_spaces" "todos os displays voltaram ao Space original"
        else
            fail "focus_restores_spaces" "algum display não voltou ao Space original"
        fi
        if [ -n "$ORIG_FRONT_PID" ]; then
            "$APPINFO" activate "$ORIG_FRONT_PID" >/dev/null 2>&1
        fi
    fi
fi

# MARK: - 7. Shortcut matrix

say ""
refresh_input_state
say "== 7. matriz de atalhos"
if [ "$INPUT_BLOCKED" = 1 ]; then
    for name in shortcut_jump_1 shortcut_jump_2 shortcut_jump_3 shortcut_jump_4 \
                shortcut_jump_restore shortcut_overview_opens shortcut_overview_closes \
                shortcut_switcher_opens shortcut_switcher_holds shortcut_switcher_closes \
                shortcut_quick_opens shortcut_quick_closes shortcut_f3_opens shortcut_f3_closes \
                shortcut_ctrl_opt_o_opens shortcut_ctrl_opt_o_closes \
                shortcut_ctrl_opt_f_opens shortcut_ctrl_opt_f_closes; do
        skip "$name" "$INPUT_BLOCK_REASON"
    done
else
    emit_matrix_results() {
        local tag status name detail
        while IFS=$'\t' read -r tag status name detail; do
            case "$tag" in
                RESULT)
                    case "$status" in
                        pass) pass "$name" "$detail" ;;
                        fail) fail "$name" "$detail" ;;
                        *) skip "$name" "$detail" ;;
                    esac
                    ;;
                NOTE) note "$status" ;;
            esac
        done <<<"$1"
    }

    MATRIX_ATTEMPT=0
    while [ "$MATRIX_ATTEMPT" -lt 2 ]; do
        MATRIX_ATTEMPT=$((MATRIX_ATTEMPT + 1))
        refresh_panel
        close_panels
        MATRIX_PID="$PANEL_PID"
        MATRIX_OUT="$("$MATRIX" "$MATRIX_PID" 2>&1)"
        MATRIX_RC=$?
        printf '%s\n' "$MATRIX_OUT" >"$EVID/shortcut-matrix.txt"
        if process_alive "$MATRIX_PID"; then
            emit_matrix_results "$MATRIX_OUT"
            if [ "$MATRIX_RC" -eq 2 ]; then
                fail "shortcut_matrix" "helper não conseguiu rodar (pid $MATRIX_PID)"
            fi
            break
        fi
        NEW_PID="$(find_panel_pids | tail -1)"
        if [ -n "$NEW_PID" ] && [ "$NEW_PID" != "$MATRIX_PID" ] && [ "$MATRIX_ATTEMPT" -lt 2 ]; then
            note "app reiniciado durante a matriz de atalhos (pid $MATRIX_PID -> $NEW_PID); repetindo uma vez"
            sleep 2
            continue
        fi
        emit_matrix_results "$MATRIX_OUT"
        if [ -n "$NEW_PID" ] && [ "$NEW_PID" != "$MATRIX_PID" ]; then
            note "app reiniciado durante a matriz (pid $MATRIX_PID -> $NEW_PID); resultados parciais mantidos"
        fi
        break
    done
    restore_from_original
    SNAP_UUIDS=("${ORIG_UUIDS[@]}")
    SNAP_CURRENT=("${ORIG_CURRENT[@]}")
    restore_snapshot
fi

# MARK: - 8. Previews

say ""
refresh_input_state
say "== 8. previews (Screen Recording)"
SELFTEST_OUT="$("$BIN" --selftest 2>&1)"
printf '%s\n' "$SELFTEST_OUT" >"$EVID/selftest.txt"
if printf '%s\n' "$SELFTEST_OUT" | grep -Eq 'legacy capture: [0-9]+x[0-9]+'; then
    pass "preview_capture_api" "$(printf '%s\n' "$SELFTEST_OUT" | grep 'legacy capture:' | head -1)"
else
    fail "preview_capture_api" "CGS.captureLegacy não devolveu imagem (veja $EVID/selftest.txt)"
fi
if printf '%s\n' "$SELFTEST_OUT" | grep -Eq 'cardWindows: [1-9]'; then
    pass "preview_card_windows" "há card com pelo menos 1 janela para desenhar preview"
else
    fail "preview_card_windows" "nenhum Space tem janela em cardWindows"
fi

if [ "$INPUT_BLOCKED" = 1 ]; then
    skip "preview_overview_opens" "$INPUT_BLOCK_REASON"
    skip "preview_pixels_nonuniform" "tela bloqueada"
elif [ "$SHOT_OK" -ne 1 ]; then
    skip "preview_overview_opens" "terminal sem Gravação de Tela; não dá para capturar o painel"
    skip "preview_pixels_nonuniform" "terminal sem Gravação de Tela"
else
    refresh_panel
    close_panels
    url_open "altspace://overview"
    sleep 2.5
    OVERVIEW_ROW="$(panel_pick "$PANEL_PID" 1200 9999 700 9999)"
    if [ -z "$OVERVIEW_ROW" ]; then
        fail "preview_overview_opens" "altspace://overview não abriu painel de tela cheia; janelas: $(panel_rows "$PANEL_PID" | tr '\n' ';')"
        skip "preview_pixels_nonuniform" "painel não abriu"
    else
        set -- $OVERVIEW_ROW
        OVERVIEW_WID="$1"
        pass "preview_overview_opens" "overview ${2}×${3} layer=$4"
        if capture_window "$OVERVIEW_WID" "$SHOTS/preview-overview.png"; then
            STATS="$("$IMGSTATS" "$SHOTS/preview-overview.png" 2>/dev/null)"
            printf '%s\n' "$STATS" >"$EVID/preview-image.txt"
            STDEV="$(image_stat "$SHOTS/preview-overview.png" stdev)"
            UNIQUE="$(image_stat "$SHOTS/preview-overview.png" unique)"
            EDGES="$(image_stat "$SHOTS/preview-overview.png" edges)"
            if awk -v s="${STDEV:-0}" -v u="${UNIQUE:-0}" -v e="${EDGES:-0}" \
                'BEGIN { exit !(s > 3 && u > 50 && e > 0.02) }'; then
                pass "preview_pixels_nonuniform" "PNG do overview: stdev=$STDEV unique=$UNIQUE edges=$EDGES"
            else
                fail "preview_pixels_nonuniform" "PNG uniforme/em branco: stdev=${STDEV:-?} unique=${UNIQUE:-?} edges=${EDGES:-?}"
            fi
        else
            fail "preview_pixels_nonuniform" "screencapture -l falhou; veja $QA_DIR/capture.err"
        fi
    fi
    url_open "altspace://overview"
    sleep 0.8
fi

# MARK: - 9. Rename persistence

say ""
refresh_input_state
say "== 9. renomear via altspace://rename e persistir"
if [ "$INPUT_BLOCKED" = 1 ]; then
    skip "rename_writes_spaces_json" "$INPUT_BLOCK_REASON"
    skip "rename_writes_state_json" "tela bloqueada"
    skip "rename_json_valid" "tela bloqueada"
    skip "rename_restores_name" "tela bloqueada"
else
    refresh_panel
    read_topology
    RENAME_UUID="${TP_UUIDS[0]}"
    RENAME_NUMBER=1
    RENAME_ORIG_NAME="$("$STATEQ" space-name "$RENAME_NUMBER" 2>/dev/null)"
    RENAME_ORIG_META="$("$STATEQ" spaces-name "$RENAME_UUID" "$RENAME_NUMBER" 2>/dev/null)"
    RENAME_NEW="QA-$$-$RANDOM"
    RENAME_ACTIVE=1
    url_open "altspace://rename/$RENAME_NUMBER?to=$RENAME_NEW"
    sleep 1.2
    META_AFTER="$("$STATEQ" spaces-name "$RENAME_UUID" "$RENAME_NUMBER" 2>/dev/null)"
    STATE_AFTER="$("$STATEQ" space-name "$RENAME_NUMBER" 2>/dev/null)"
    printf 'before meta=%s state=%s\nafter meta=%s state=%s\n' \
        "$RENAME_ORIG_META" "$RENAME_ORIG_NAME" "$META_AFTER" "$STATE_AFTER" >>"$EVID/rename.txt"

    if [ "$META_AFTER" = "$RENAME_NEW" ]; then
        pass "rename_writes_spaces_json" "spaces.json: $RENAME_UUID#$RENAME_NUMBER = $RENAME_NEW"
    else
        fail "rename_writes_spaces_json" "esperado '$RENAME_NEW', veio '${META_AFTER:-vazio}'"
    fi
    if [ "$STATE_AFTER" = "$RENAME_NEW" ]; then
        pass "rename_writes_state_json" "state.json: Space $RENAME_NUMBER = $RENAME_NEW"
    else
        fail "rename_writes_state_json" "esperado '$RENAME_NEW', veio '${STATE_AFTER:-vazio}'"
    fi
    if "$JSONCHECK" "$STATE" >/dev/null 2>&1; then
        pass "rename_json_valid" "spaces.json continua JSON válido depois do rename"
    else
        fail "rename_json_valid" "spaces.json inválido depois do rename"
    fi

    RENAME_RESTORE_ENC="$("$STATEQ" urlencode "$RENAME_ORIG_META" 2>/dev/null)"
    url_open "altspace://rename/$RENAME_NUMBER?to=$RENAME_RESTORE_ENC"
    sleep 1.2
    STATE_FINAL="$("$STATEQ" space-name "$RENAME_NUMBER" 2>/dev/null)"
    if [ "$STATE_FINAL" = "$RENAME_ORIG_NAME" ]; then
        pass "rename_restores_name" "Space $RENAME_NUMBER voltou a '$RENAME_ORIG_NAME'"
        RENAME_ACTIVE=0
    else
        fail "rename_restores_name" "esperado '$RENAME_ORIG_NAME', veio '${STATE_FINAL:-vazio}'"
    fi

    if [ "$STATE_HAD_FILE" = 1 ] && [ -f "$STATE_BACKUP" ] && \
       "$STATEQ" equal "$STATE" "$STATE_BACKUP" >/dev/null 2>&1; then
        cp -p "$STATE_BACKUP" "$STATE"
        note "spaces.json restaurado byte-a-byte (o rename só mudou a ordem das chaves)"
    fi
fi

# MARK: - 10. Crash: each panel survives

say ""
say "== 10. crash: abrir cada painel e sobreviver 3s"
ips_list() {
    find "$IPS_DIR" -maxdepth 1 -type f -name 'AltSpace*.ips' -exec basename {} \; 2>/dev/null | sort
}
ips_list >"$QA_DIR/ips-before.txt"

CRASH_PANELS=("overview" "switcher" "quick")
for panel in "${CRASH_PANELS[@]}"; do
    start_app "--$panel"
    pid="$APP_PID"
    sleep 3
    panel_win="$(panel_any "$pid")"
    if ! process_alive "$pid"; then
        fail "crash_$panel" "processo morreu nos primeiros 3s (log: $QA_DIR/app.log)"
    elif [ -z "$panel_win" ]; then
        fail "crash_$panel" "processo vivo, mas nenhuma janela de painel apareceu"
    else
        pass "crash_$panel" "vivo após 3s, painel aberto ($panel_win)"
    fi
    stop_app "$pid"
done

sleep 1
ips_list >"$QA_DIR/ips-after.txt"
NEW_IPS="$(comm -13 "$QA_DIR/ips-before.txt" "$QA_DIR/ips-after.txt")"
if [ -z "$NEW_IPS" ]; then
    pass "crash_no_new_ips" "nenhum .ips novo em $IPS_DIR"
else
    OURS=""
    while IFS= read -r report; do
        [ -n "$report" ] || continue
        if grep -qF "$BIN" "$IPS_DIR/$report" 2>/dev/null; then
            OURS="$OURS $report"
        fi
    done <<<"$NEW_IPS"
    if [ -n "$OURS" ]; then
        fail "crash_no_new_ips" "relatório deste binário:$OURS"
    else
        note "novo(s) .ips de outra instância (não deste binário): $(printf '%s ' $NEW_IPS)"
        pass "crash_no_new_ips" "nenhum relatório deste binário"
    fi
fi

# MARK: - 11. Stability: 5 cycles per panel

say ""
refresh_input_state
say "== 11. estabilidade: 5 ciclos de abrir/fechar cada painel"
if [ "$INPUT_BLOCKED" = 1 ]; then
    skip "leak_overview_cycles" "$INPUT_BLOCK_REASON"
    skip "leak_switcher_cycles" "$INPUT_BLOCK_REASON"
    skip "leak_quick_cycles" "$INPUT_BLOCK_REASON"
    skip "leak_process_alive" "$INPUT_BLOCK_REASON"
    skip "leak_rss_growth" "não medido (teclado bloqueado)"
    skip "leak_no_new_ips" "não executado"
else
    open_overview() { "$SENDKEY" 31 ctrl,alt >/dev/null 2>&1; }
    open_switcher() { "$SENDKEY" 3 ctrl,alt >/dev/null 2>&1; }
    open_quick() { "$SENDKEY" 49 ctrl >/dev/null 2>&1; }
    close_panel() { "$SENDKEY" 53 >/dev/null 2>&1; }

    STAB_RESULTS=()
    emit_stab_results() {
        local entry name status detail
        for entry in "${STAB_RESULTS[@]:-}"; do
            [ -n "$entry" ] || continue
            IFS='|' read -r name status detail <<<"$entry"
            case "$status" in
                pass) pass "$name" "$detail" ;;
                fail) fail "$name" "$detail" ;;
            esac
        done
    }

    cycle_panel() { # name openFn minW maxW minH maxH
        local name="$1" open="$2" minw="$3" maxw="$4" minh="$5" maxh="$6"
        local i appeared=0 row status detail
        for i in 1 2 3 4 5; do
            "$open"
            sleep 0.6
            row="$(panel_pick "$LEAK_PID" "$minw" "$maxw" "$minh" "$maxh")"
            [ -n "$row" ] && appeared=$((appeared + 1))
            close_panel
            sleep 0.45
        done
        if [ "$appeared" -gt 0 ]; then
            status=pass
            detail="painel apareceu em $appeared/5 ciclos"
        else
            status=fail
            detail="painel não apareceu em nenhum dos 5 ciclos"
        fi
        STAB_RESULTS+=("leak_${name}_cycles|$status|$detail")
    }

    STAB_ATTEMPT=0
    STAB_FINISHED=0
    while [ "$STAB_ATTEMPT" -lt 2 ]; do
        STAB_ATTEMPT=$((STAB_ATTEMPT + 1))
        refresh_panel
        LEAK_PID="$PANEL_PID"
        close_panels
        STAB_RESULTS=()

        # Warm-up: the first overview loads thumbnails and inflates RSS once.
        open_overview; sleep 1.2
        close_panel; sleep 0.5
        open_switcher; sleep 0.8
        close_panel; sleep 0.5
        open_quick; sleep 0.8
        close_panel; sleep 0.5

        RSS_BEFORE="$(rss_now "$LEAK_PID")"
        cycle_panel overview open_overview 1200 9999 700 9999
        cycle_panel switcher open_switcher 926 954 586 614
        cycle_panel quick open_quick 446 474 240 430
        sleep 1
        RSS_AFTER="$(rss_now "$LEAK_PID")"

        if process_alive "$LEAK_PID"; then
            emit_stab_results
            pass "leak_process_alive" "vivo após 5 ciclos de cada painel"
            if [ -z "$RSS_BEFORE" ] || [ -z "$RSS_AFTER" ]; then
                fail "leak_rss_growth" "não consegui ler o RSS"
            else
                DELTA=$((RSS_AFTER - RSS_BEFORE))
                LIMIT=$((RSS_BEFORE * 40 / 100))
                if [ "$DELTA" -le "$LIMIT" ]; then
                    pass "leak_rss_growth" "RSS ${RSS_BEFORE}KB -> ${RSS_AFTER}KB (${DELTA}KB, limite ${LIMIT}KB)"
                else
                    fail "leak_rss_growth" "RSS ${RSS_BEFORE}KB -> ${RSS_AFTER}KB (+$DELTA KB > 40%)"
                fi
            fi
            STAB_FINISHED=1
            break
        fi

        NEW_PID="$(find_panel_pids | tail -1)"
        if [ -n "$NEW_PID" ] && [ "$NEW_PID" != "$LEAK_PID" ]; then
            if [ "$STAB_ATTEMPT" -lt 2 ]; then
                note "app reiniciado durante a estabilidade (pid $LEAK_PID -> $NEW_PID); repetindo uma vez"
                sleep 2
                continue
            fi
            emit_stab_results
            skip "leak_process_alive" "app reiniciado externamente durante o teste (pid $LEAK_PID -> $NEW_PID)"
            skip "leak_rss_growth" "não medido: reinício externo no meio dos ciclos"
            STAB_FINISHED=1
            break
        fi

        emit_stab_results
        fail "leak_process_alive" "o app morreu durante os 5 ciclos e nenhuma instância nova apareceu"
        fail "leak_rss_growth" "não medido (processo morto)"
        STAB_FINISHED=1
        break
    done

    ips_list >"$QA_DIR/ips-stability.txt"
    NEW_IPS2="$(comm -13 "$QA_DIR/ips-before.txt" "$QA_DIR/ips-stability.txt")"
    if [ -z "$NEW_IPS2" ]; then
        pass "leak_no_new_ips" "nenhum .ips novo após os 5 ciclos"
    else
        OURS2=""
        while IFS= read -r report; do
            [ -n "$report" ] || continue
            if grep -qF "$BIN" "$IPS_DIR/$report" 2>/dev/null; then
                OURS2="$OURS2 $report"
            fi
        done <<<"$NEW_IPS2"
        if [ -n "$OURS2" ]; then
            fail "leak_no_new_ips" "relatório deste binário:$OURS2"
        else
            pass "leak_no_new_ips" "nenhum relatório deste binário"
        fi
    fi
fi

# MARK: - 12. Idempotency

say ""
say "== 12. idempotência (--doctor duas vezes)"
snapshot_now
restore_from_snapshot
"$BIN" --doctor >"$EVID/doctor-2.txt" 2>&1
DOC2_RC=$?
restore_snapshot
"$BIN" --doctor >"$EVID/doctor-3.txt" 2>&1
DOC3_RC=$?
restore_snapshot

COUNT_2="$(grep '^spaces: ' "$EVID/doctor-2.txt")"
COUNT_3="$(grep '^spaces: ' "$EVID/doctor-3.txt")"
if [ "$DOC2_RC" -ne 0 ] || [ "$DOC3_RC" -ne 0 ]; then
    fail "idempotency_counts" "exit codes $DOC2_RC/$DOC3_RC"
elif [ "$COUNT_2" != "$COUNT_3" ]; then
    fail "idempotency_counts" "'$COUNT_2' != '$COUNT_3'"
else
    pass "idempotency_counts" "$COUNT_2 (igual nas duas execuções)"
fi

# MARK: - Summary

TOTAL=$((PASS + FAIL + SKIP))
say ""
say "=============================================="
say "testes: $TOTAL | passaram: $PASS | falharam: $FAIL | pulados: $SKIP"
if [ "$FAIL" -gt 0 ]; then
    say "falhas: ${FAILED[*]}"
fi
if [ "$SKIP" -gt 0 ]; then
    say "pulados: ${SKIPPED[*]}"
    say "motivo dos pulos: ${INPUT_BLOCK_REASON:-veja o log}"
fi
say "evidências: $EVID | log: $LOG | espaços: $HELPER dump | shots: $SHOTS"
say "exit 1 = falha | exit 3 = incompleto (ambiente bloqueou testes) | exit 0 = tudo verificado"
say "=============================================="

FAILED_JSON=""
if [ "${#FAILED[@]}" -gt 0 ]; then
    for name in "${FAILED[@]}"; do
        [ -n "$FAILED_JSON" ] && FAILED_JSON="$FAILED_JSON,"
        FAILED_JSON="$FAILED_JSON\"$name\""
    done
fi
SKIPPED_JSON=""
if [ "${#SKIPPED[@]}" -gt 0 ]; then
    for name in "${SKIPPED[@]}"; do
        [ -n "$SKIPPED_JSON" ] && SKIPPED_JSON="$SKIPPED_JSON,"
        SKIPPED_JSON="$SKIPPED_JSON\"$name\""
    done
fi
cat >"$QA_DIR/result.json" <<JSON
{"total":$TOTAL,"pass":$PASS,"fail":$FAIL,"skip":$SKIP,"failed":[$FAILED_JSON],"skipped":[$SKIPPED_JSON]}
JSON

if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
if [ "$SKIP" -gt 0 ]; then
    exit 3
fi
exit 0
