#!/usr/bin/env bash
# The status line shows 100 hours and more without minutes; the reports keep them.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR
export CLAUDE_WORKTIME_DATA="$TMP/data" CLAUDE_WORKTIME_CONFIG="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/data" "$TMP/config" "$TMP/claude"
printf '%s\n' 'AUTO_ROTATE=false' 'USAGE_FETCH_INTERVAL=0' 'STATUSLINE_1="X"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' 'GROUP_X="t={project_total}"' > "$TMP/config/config.sh"
fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
total() { printf '{"type":"summary","p":"/w/a","active":%d,"claude":%d,"user":0,"period":"2000-01-01"}\n' "$1" "$1" > "$TMP/data/activity.jsonl"
  printf '{"session_id":"s","cwd":"/w/a"}\n' | "$SCRIPT" --statusline 2>/dev/null | grep -oE 't=[0-9hm]+'; }
ok "just under: as before" "$(total $((99 * 3600 + 59 * 60)))" "t=99h59m"
ok "a hundred" "$(total $((100 * 3600)))" "t=100h"
ok "132h25m" "$(total $((132 * 3600 + 25 * 60)))" "t=132h"
ok "the report keeps the stored figure" "$(grep -o '"active":[0-9]*' "$TMP/data/activity.jsonl")" '"active":476700'
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
