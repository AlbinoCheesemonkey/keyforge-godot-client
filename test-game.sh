#!/usr/bin/env bash
#
# Launches a full, playable KeyForge match against a headless opponent - no
# browser, one command.
#
#   ./test-game.sh              start everything and play
#   ./test-game.sh --reset      also restart keyteki's lobby+node first
#   ./test-game.sh --logs       stream the bridge/bot logs alongside Godot's
#
# What it starts, in order:
#   1. bridge/bridge.js   - Socket.IO <-> WebSocket translator Godot talks to
#   2. scenes/LiveGame.tscn - Godot, occupying test0's seat
#   3. bridge/partner-bot.js - plays test1's seat: answers prompts, passes turns
#
# Everything it starts, it kills again on exit (Ctrl-C included), so you never
# end up with an orphan bridge holding port 9700 or a stray Godot window.
#
# --reset exists because keyteki keeps games in memory only, and a half-finished
# game from a previous run WILL hijack the next one: a started game cannot be
# cleared with `leavegame`, and on reconnect the lobby immediately re-sends that
# stale game's handoff (doPostAuth, server/lobby.js:439). Restarting lobby+node
# is the reliable reset. It costs ~10s, hence not being the default.

set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

RESET=0
STREAM_LOGS=0
for arg in "$@"; do
    case "$arg" in
        --reset) RESET=1 ;;
        --logs) STREAM_LOGS=1 ;;
        # Print the header comment as the help text, stopping at the first
        # line that is not a comment (a fixed line range drifts as the header
        # is edited, and had already started leaking `set -uo pipefail`).
        -h|--help) awk 'NR>1 { if (/^#/) { sub(/^# ?/, ""); print } else exit }' "$0"; exit 0 ;;
        *) echo "unknown option: $arg (try --help)" >&2; exit 2 ;;
    esac
done

LOG_DIR="${TMPDIR:-/tmp}/keyforge-test-game"
mkdir -p "$LOG_DIR"
BRIDGE_LOG="$LOG_DIR/bridge.log"
GODOT_LOG="$LOG_DIR/godot.log"
BOT_LOG="$LOG_DIR/bot.log"

PIDS=()
cleanup() {
    echo
    echo "[test-game] shutting down..."
    for pid in "${PIDS[@]:-}"; do
        [ -n "${pid:-}" ] && kill "$pid" 2>/dev/null
    done
    wait 2>/dev/null
    echo "[test-game] logs kept in $LOG_DIR"
}
trap cleanup EXIT INT TERM

# Anything left over from a previous run would fight this one for port 9700 and
# for test0's seat.
pkill -f 'bridge/bridge\.js|bridge\.js$' 2>/dev/null
pkill -f 'partner-bot\.js' 2>/dev/null
pkill -f 'godot --path .* scenes/LiveGame\.tscn' 2>/dev/null
sleep 1

if [ "$RESET" = "1" ]; then
    echo "[test-game] restarting keyteki lobby+node (clears stale games)..."
    (cd ../keyteki && docker compose restart lobby node >/dev/null 2>&1)
    sleep 8
fi

echo "[test-game] starting bridge..."
node bridge/bridge.js > "$BRIDGE_LOG" 2>&1 &
PIDS+=($!)
# Wait for the bridge to actually be listening rather than sleeping a guess -
# Godot's first act is to connect to it, and a race here just looks like a
# connection failure.
for _ in $(seq 1 40); do
    grep -q "listening for Godot" "$BRIDGE_LOG" 2>/dev/null && break
    sleep 0.25
done

echo "[test-game] starting Godot (test0)..."
DISPLAY="${DISPLAY:-:0}" godot --path . scenes/LiveGame.tscn > "$GODOT_LOG" 2>&1 &
PIDS+=($!)

# The bot polls for a joinable game, so strictly it could start immediately -
# but waiting until Godot has actually created one keeps the logs readable and
# makes a failure to create the game obvious here rather than as bot silence.
echo "[test-game] waiting for Godot to create the game..."
for _ in $(seq 1 80); do
    grep -q "deck selected" "$GODOT_LOG" 2>/dev/null && break
    sleep 0.25
done
if ! grep -q "deck selected" "$GODOT_LOG" 2>/dev/null; then
    echo "[test-game] Godot never got as far as creating a game. Last output:" >&2
    tail -20 "$GODOT_LOG" >&2
    echo "[test-game] if it mentions a stale game or a handoff you did not expect, retry with --reset" >&2
    exit 1
fi

echo "[test-game] starting partner bot (test1)..."
node bridge/partner-bot.js > "$BOT_LOG" 2>&1 &
PIDS+=($!)

echo
echo "[test-game] ready - play in the Godot window. The bot passes its turns."
echo "[test-game]   L toggles the game log, Escape closes popups."
echo "[test-game]   logs: $LOG_DIR"
echo "[test-game] Ctrl-C here stops everything."
echo

if [ "$STREAM_LOGS" = "1" ]; then
    tail -f "$GODOT_LOG" "$BOT_LOG"
else
    tail -f "$GODOT_LOG"
fi
