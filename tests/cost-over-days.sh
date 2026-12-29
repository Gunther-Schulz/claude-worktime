#!/usr/bin/env bash
# --cost beyond today: a session's cost is what was added inside the window,
# whatever the order of the files, across a rotation and with doubled records.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR
export CLAUDE_WORKTIME_DATA="$TMP/data" CLAUDE_WORKTIME_CONFIG="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/data" "$TMP/config" "$TMP/claude"
: > "$TMP/data/.resummed"
printf '%s\n' 'USAGE_FETCH_INTERVAL=0' > "$TMP/config/config.sh"
LOG="$TMP/data/activity.jsonl"
now=$(date +%s); y=$(( now - 100000 ))
cost() { printf '{"type":"cost","t":%d,"p":"/w/a","s":"%s","cost":%s}\n' "$1" "$2" "$3"; }
fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
total() { "$SCRIPT" --cost --since "$1" 2>&1 | grep -o 'Total: .*'; }
{ printf '{"t":%d,"p":"/w/a","s":"q","e":"prompt"}\n' "$y"
  cost $y q 10; cost $(( y + 60 )) q 20; cost "$now" q 25; cost "$now" q 30; } > "$LOG"
ok "before a rotation" "$(total 2020-01-01)" 'Total: $30.00'
"$SCRIPT" --rotate >/dev/null 2>&1
ok "today's records stay in the log" "$(grep -c '"type":"cost"' "$LOG")" 2
ok "after it, the live log read first" "$(total 2020-01-01)" 'Total: $30.00'
ok "today holds what was added today" "$("$SCRIPT" --cost --today 2>&1 | grep -o 'Total: .*')" 'Total: $10.00'
cost $y r 10 >> "$LOG"; cost $y r 10 >> "$LOG"
ok "a record there twice counts once" "$(total 2020-01-01)" 'Total: $40.00'
cost "$now" r 2 >> "$LOG"
ok "a total that starts over is added" "$(total 2020-01-01)" 'Total: $42.00'
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
