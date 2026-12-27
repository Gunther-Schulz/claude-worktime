#!/usr/bin/env bash
# The weekly reset shows its weekday, in the last 24 hours its clock time, both in local time.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_WORKTIME_DATA CLAUDE_WORKTIME_CONFIG CLAUDE_SESSIONS_DIR
export XDG_DATA_HOME="$TMP/data" XDG_CONFIG_HOME="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$XDG_DATA_HOME/claude-worktime" "$XDG_CONFIG_HOME/claude-worktime" "$CLAUDE_CONFIG_DIR" "$TMP/demo"
printf '{"t":%d,"p":"%s","b":"","s":"sid-a","e":"prompt"}\n' "$(( $(date +%s) - 3600 ))" "$TMP/demo" > "$XDG_DATA_HOME/claude-worktime/activity.jsonl"
cat > "$XDG_CONFIG_HOME/claude-worktime/config.sh" <<'CFG'
AUTO_ROTATE=false
COLD_NOTIFY=false
PROJECT_GIT_ANCHOR=false
USAGE_FETCH_INTERVAL=0
STATUSLINE_1="RATE_7D"
STATUSLINE_2=""
STATUSLINE_3=""
LINE4_CMD=""
CFG
fails=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
shown() { # time zone, reset -> what stands behind ↻
  printf '{"session_id":"sid-a","cwd":"%s","model":{"id":"x","display_name":"X"},"rate_limits":{"seven_day":{"used_percentage":40,"resets_at":%s}}}' "$TMP/demo" "$2" \
    | TZ="$1" LC_ALL=C "$SCRIPT" --statusline 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | grep -oE '↻[A-Za-z0-9:]+' | head -1
}
at() { TZ="$1" LC_ALL=C bash -c "printf '%($2)T' $3"; }
n=$(date +%s); m=$(( n - n % 60 ))
ok "more than a day left: the weekday" "$(shown UTC $((m + 90000)))" "↻$(at UTC %a $((m + 90000)))"
ok "an hour left: the clock time" "$(shown UTC $((m + 3600)))" "↻$(at UTC %H:%M $((m + 3600)))"
ok "23 hours left: the clock time" "$(shown UTC $((m + 82800)))" "↻$(at UTC %H:%M $((m + 82800)))"
ok "a second before the full minute counts as the minute" "$(shown UTC $((m + 3599)))" "↻$(at UTC %H:%M $((m + 3600)))"
ok "the clock time is local" "$(shown XXX-5 $((m + 3600)))" "↻$(at XXX-5 %H:%M $((m + 3600)))"
r=$(( (n / 86400 + 4) * 86400 - 1800 ))  # 23:30 UTC is 00:30 of the next day one hour east
ok "shortly after midnight the day is the local one" "$(shown XXX-1 $r)" "↻$(at XXX-1 %a $r)"
ok "a reset that is over keeps the weekday" "$(shown UTC $((m - 7200)))" "↻$(at UTC %a $((m - 7200)))"
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
