#!/usr/bin/env bash
# An idle session is handed the figures of a 5h window that has ended. The line
# shows the running window from the figures on file, or nothing.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR CLAUDE_WORKTIME_CONFIG
export CLAUDE_WORKTIME_DATA="$TMP/data" XDG_CONFIG_HOME="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/data" "$TMP/config/claude-worktime" "$TMP/claude"
: > "$TMP/data/activity.jsonl"
printf '%s\n' 'AUTO_ROTATE=false' 'USAGE_FETCH_INTERVAL=0' 'STATUSLINE_1="X"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' \
  'GROUP_X="{rate_5h} {rate_5h_reset} {rate_5h_proj}"' 'COLOR_RATE_WARNING=""' 'COLOR_RATE_CRITICAL=""' > "$TMP/config/claude-worktime/config.sh"
now=$(date +%s)
line() { # minutes since the window in the input ended
  printf '{"session_id":"s","cwd":"/tmp","rate_limits":{"five_hour":{"used_percentage":80,"resets_at":%s}}}\n' "$(( now - $1 * 60 ))" \
    | "$SCRIPT" --statusline 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\033'
}
fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
ok "nothing newer on file: no figure of the ended window" "$(line 40)" ""
ok "three hours on, the same" "$(line 180)" ""
echo "$((now - 60)) $((now + 9000)) 12" > "$TMP/data/.rate_5h_rises"
ok "the running window from the figures on file" "$(line 40)" "12% 2h[23]*m →2?%"
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
