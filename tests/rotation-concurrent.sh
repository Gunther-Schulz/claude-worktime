#!/usr/bin/env bash
# Rotation and --repair while other sessions write: no event may be lost, and a
# day may not be booked or archived twice when sessions start at once.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-$PWD/claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR
export CLAUDE_WORKTIME_DATA="$TMP/data" CLAUDE_WORKTIME_CONFIG="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/config" "$TMP/claude"
: > "$TMP/config/config.sh"
fails=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
# a full day of yesterday: 20000 events of 40 projects
old=$(( $(date +%s) - 172800 ))
awk -v t="$old" 'BEGIN { for (i = 0; i < 20000; i++) printf "{\"t\":%d,\"p\":\"/w/p%d\",\"s\":\"old-%d\",\"e\":\"tool_start\"}\n", t + i, int(i / 500), int(i / 500) }' > "$TMP/big.jsonl"
fresh() { rm -rf "$TMP/data"; mkdir -p "$TMP/data"; cp "$TMP/big.jsonl" "$TMP/data/activity.jsonl"; }
hook() { printf '{"session_id":"%s","cwd":"/w"}\n' "$1" | "$SCRIPT" log "$2" >/dev/null; }
count() { cat "$TMP/data"/activity*.jsonl | grep -c "$1"; }
writers() { # 6 sessions, 40 events each
  local w i
  for w in 1 2 3 4 5 6; do ( i=0; while [ $i -lt 40 ]; do hook "w-$w-$i" --tool-start; i=$((i + 1)); done ) & done
}

for run in 1 2 3; do
  fresh; hook t-1 --start & writers; wait
  ok "rotation run $run: events written meanwhile are all there" "$(count '"s":"w-')" 240
done
for d in 0.05 0.15 0.25 0.3 0.35 0.45; do
  fresh; hook t-1 --start & ( sleep $d; hook t-2 --start ) & wait
  ok "second start after ${d}s: each project booked once" "$(count '"type":"summary"')" 40
  ok "second start after ${d}s: each event archived once" "$(cat "$TMP/data"/activity-*.jsonl | grep -c '"s":"old-')" 20000
done
fresh; echo 'torn {"t":' >> "$TMP/data/activity.jsonl"
"$SCRIPT" --repair >/dev/null 2>&1 & writers; wait
ok "--repair: events written meanwhile are all there" "$(count '"s":"w-')" 240
ok "--repair: the torn line is gone" "$(count '^torn')" 0
# a rotation that was killed leaves nothing that stops the next one
fresh; mkdir "$TMP/data/activity.jsonl.rotating"; touch -t 202001010000 "$TMP/data/activity.jsonl.rotating"
: > "$TMP/data/activity.jsonl.rotate.lock"
hook t-1 --start
ok "what a killed rotation left behind does not stop the next" "$(count '"type":"summary"')" 40
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
