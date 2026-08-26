#!/usr/bin/env bash
#
# Renders every fixture to a PNG, so a change can be judged by looking at the
# whole set rather than the one board that happened to be open.
#
#   tools/shots.sh <out-dir>          render all fixtures into <out-dir>
#   tools/shots.sh <out-dir> a b c    render only those fixtures
#
# Each run writes <out-dir>/<fixture>.png. Point two runs at two directories
# and diff them to see exactly what a change did:
#
#   tools/shots.sh /tmp/before
#   ...make a change...
#   tools/shots.sh /tmp/after
#   for f in /tmp/before/*.png; do
#       cmp -s "$f" "/tmp/after/$(basename "$f")" || echo "CHANGED: $(basename "$f")"
#   done
#
# Needs a real display. The BOARD_SCREENSHOT self-check awaits a drawn frame,
# and under --headless no GPU frame ever completes, so it would hang forever.

set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

OUT="${1:-}"
if [ -z "$OUT" ]; then
    awk 'NR>1 { if (/^#/) { sub(/^# ?/, ""); print } else exit }' "${BASH_SOURCE[0]}"
    exit 2
fi
shift

FIXTURE_DIR="godot-client-notes/fixtures"

# No fixtures named: do all of them, in a stable order so two runs line up.
if [ "$#" -gt 0 ]; then
    FIXTURES=("$@")
else
    FIXTURES=()
    for f in "$FIXTURE_DIR"/*.json; do
        FIXTURES+=("$(basename "$f" .json)")
    done
fi

mkdir -p "$OUT"
command -v godot >/dev/null || { echo "[shots] godot not found on PATH" >&2; exit 1; }

failed=0
for name in "${FIXTURES[@]}"; do
    src="$FIXTURE_DIR/$name.json"
    if [ ! -f "$src" ]; then
        echo "[shots] no such fixture: $name" >&2
        failed=1
        continue
    fi
    printf '[shots] %-16s ' "$name"
    # A timeout rather than trusting the scene to always quit: a runtime error
    # before _maybe_screenshot() leaves Godot sitting there with a window open,
    # which would stall the whole sweep.
    if timeout 90 env \
            DISPLAY="${DISPLAY:-:0}" \
            BOARD_FIXTURE="res://$src" \
            BOARD_SCREENSHOT="$OUT/$name.png" \
            godot --path . scenes/Board.tscn > "$OUT/$name.log" 2>&1; then
        echo "ok"
    else
        echo "FAILED (see $OUT/$name.log)"
        failed=1
    fi
done

# Godot exits 0 on a script error, so the exit code alone proves nothing -
# the logs are the real check.
if grep -lqs "SCRIPT ERROR" "$OUT"/*.log 2>/dev/null; then
    echo
    echo "[shots] script errors were reported:"
    grep -l "SCRIPT ERROR" "$OUT"/*.log
    failed=1
fi

echo "[shots] wrote to $OUT"
exit $failed
