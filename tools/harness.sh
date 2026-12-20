#!/usr/bin/env bash
# Agentic playtest harness driver for zigtempest.
#
#   tools/harness.sh start [level]     launch the game frozen at `level` (default 1)
#   tools/harness.sh key <name> [ms]   inject a keypress: left right up down space z p enter
#   tools/harness.sh step [N]          advance N sim frames (default 1)
#   tools/harness.sh slow <f>          realtime at f x speed (e.g. 0.25 = slow-mo)
#   tools/harness.sh realtime          live loop at normal speed
#   tools/harness.sh stepmode          back to frozen stepping (default mode)
#   tools/harness.sh snap <out.png>    snapshot the next rendered frame, wait for it
#   tools/harness.sh log               show harness log + game log tail
#   tools/harness.sh stop              quit the game (and the Xvfb we started)
#
# Display: uses $DISPLAY if set, else the display recorded by a previous
# `start`, else starts Xvfb :99. The choice is recorded in the harness dir
# so later invocations (fresh shells) reuse the same display.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GAME="$ROOT/zig-out/bin/zigtempest"
DIR="${ZIGTEMPEST_HARNESS_DIR:-/tmp/zigtempest-harness}"
PIDFILE="$DIR/game.pid"
XVFB_PIDFILE="$DIR/xvfb.pid"
DISPLAYFILE="$DIR/display"
WAIT_TIMEOUT=10   # seconds to wait for a command ack / snapshot file
READY_TIMEOUT=20  # seconds to wait for the game to become ready

ensure_display() {
    if [ -n "${DISPLAY:-}" ]; then
        mkdir -p "$DIR"; echo "$DISPLAY" > "$DISPLAYFILE"
        return
    fi
    if [ -f "$DISPLAYFILE" ]; then
        export DISPLAY="$(cat "$DISPLAYFILE")"
        return
    fi
    command -v Xvfb >/dev/null || { echo "harness: no DISPLAY and no Xvfb" >&2; exit 1; }
    mkdir -p "$DIR"
    Xvfb :99 -screen 0 1280x960x24 >/dev/null 2>&1 &
    echo $! > "$XVFB_PIDFILE"
    export DISPLAY=:99
    echo :99 > "$DISPLAYFILE"
    local i=0
    while [ ! -S /tmp/.X11-unix/X99 ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done
}

# send <command...> — write to the cmd file, wait for the harness ack
# (the game deletes the file after processing the command).
send() {
    printf '%s\n' "$*" > "$DIR/cmd"
    local i=0
    while [ -f "$DIR/cmd" ] && [ "$i" -lt $((WAIT_TIMEOUT * 10)) ]; do sleep 0.1; i=$((i+1)); done
    if [ -f "$DIR/cmd" ]; then
        echo "harness: command not acked (game running? try: tools/harness.sh start)" >&2
        return 1
    fi
}

cmd_start() {
    [ -x "$GAME" ] || (cd "$ROOT" && zig build)
    ensure_display
    if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
        echo "harness: already running (pid $(cat "$PIDFILE")); stop first" >&2
        exit 1
    fi
    mkdir -p "$DIR"
    rm -f "$DIR/cmd" "$DIR/log"
    local level="${1:-1}"
    ZIGTEMPEST_HARNESS=1 ZIGTEMPEST_HARNESS_DIR="$DIR" ZIGTEMPEST_START_LEVEL="$level" \
        nohup "$GAME" --harness >"$DIR/game.log" 2>&1 </dev/null &
    echo $! > "$PIDFILE"
    local i=0
    while ! grep -q 'ready' "$DIR/log" 2>/dev/null && [ "$i" -lt $((READY_TIMEOUT * 10)) ]; do
        sleep 0.1; i=$((i+1))
    done
    if ! grep -q 'ready' "$DIR/log" 2>/dev/null; then
        echo "harness: game did not become ready; see $DIR/game.log" >&2
        exit 1
    fi
    echo "harness ready: DISPLAY=$DISPLAY dir=$DIR level=$level"
}

cmd_key() {
    ensure_display
    "$GAME" inject-key "$1" "${2:-120}"
}

cmd_step() {
    if [ $# -ge 1 ] && [ -n "$1" ]; then send step "$1"; else send step; fi
}

cmd_snap() {
    local out="$1"
    mkdir -p "$(dirname "$out")"
    rm -f "$out"
    send snapshot "$out"
    local i=0
    while [ ! -f "$out" ] && [ "$i" -lt $((WAIT_TIMEOUT * 10)) ]; do sleep 0.1; i=$((i+1)); done
    if [ ! -f "$out" ]; then echo "harness: snapshot not written" >&2; exit 1; fi
    echo "$out"
}

cmd_log() {
    echo "--- $DIR/log ---"
    cat "$DIR/log" 2>/dev/null || true
    echo "--- $DIR/game.log (tail) ---"
    tail -8 "$DIR/game.log" 2>/dev/null || true
}

cmd_stop() {
    if [ -f "$PIDFILE" ]; then
        send quit 2>/dev/null || true
        local i=0
        while kill -0 "$(cat "$PIDFILE")" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done
        kill "$(cat "$PIDFILE")" 2>/dev/null || true
        rm -f "$PIDFILE"
    fi
    if [ -f "$XVFB_PIDFILE" ]; then
        kill "$(cat "$XVFB_PIDFILE")" 2>/dev/null || true
        rm -f "$XVFB_PIDFILE" "$DISPLAYFILE"
    fi
}

case "${1:-help}" in
    start)    shift; cmd_start "${1:-}" ;;
    key)      shift; cmd_key "$1" "${2:-}" ;;
    step)     shift; cmd_step "${1:-}" ;;
    slow)     shift; send scale "$1" ;;
    realtime) send realtime ;;
    stepmode) send stepmode ;;
    snap)     shift; cmd_snap "$1" ;;
    log)      cmd_log ;;
    stop)     cmd_stop ;;
    *)
        sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
        exit 1
        ;;
esac