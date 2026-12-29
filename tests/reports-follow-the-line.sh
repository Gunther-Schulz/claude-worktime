#!/usr/bin/env bash
# The reports count by the rule of the line: waiting for you, a window closed while
# Claude worked and the time a session spent elsewhere are no work. Each case holds
# every report beside the line's total. Made-up data, two days ago, in UTC.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${CW_SCRIPT:-$ROOT/claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
export TZ=UTC HOME="$TMP" CLAUDE_WORKTIME_DATA="$TMP/data" CLAUDE_WORKTIME_CONFIG="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude" CLAUDE_SESSIONS_DIR="$TMP/none"
mkdir -p "$TMP/data" "$TMP/config" "$TMP/claude"
printf '%s\n' 'USAGE_FETCH_INTERVAL=0' 'STATUSLINE_1="TOTAL"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' > "$TMP/config/config.sh"
: > "$TMP/data/.resummed"
L="$TMP/data/activity.jsonl"
fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
now=$(date +%s); D0=$(( now - now % 86400 - 2 * 86400 )); SINCE=$(jq -rn "$D0 | todate[:10]")
# ev DAY HH:MM project session event
ev() { local h=${2%:*} m=${2#*:}; printf '{"t":%d,"p":"/w/%s","s":"%s","e":"%s"}\n' $(( D0 + $1 * 86400 + 10#$h * 3600 + 10#$m * 60 )) "$3" "$4" "$5" >> "$L"; }
cw() { bash "$SCRIPT" "$@" --since "$SINCE" 2>/dev/null; }
line() { printf '{"session_id":"%s","cwd":"/w/%s"}\n' x "$1" | bash "$SCRIPT" --statusline 2>/dev/null | sed "s/$(printf '\033')\[[0-9;]*m//g"; }
# all reports for project a, in minutes, and the line's total
all_reports() {
  local f; f="$(cw --raw --filter /a)"
  echo "filter $(jq '.active / 60' <<< "$f") summary $(cw --summary --raw | jq '.["w/a"] / 60') breakdown $(cw --breakdown --raw --filter /a | jq '.active / 60') csv $(cw --csv --filter /a | awk -F, 'NR > 1 { s += $4 } END { print s + 0 }') $(line a)"
}
case_is() { ok "$1" "$(all_reports)" "filter $2 summary $2 breakdown $2 csv $2 total $3"; : > "$L"; }

ev 0 10:00 a s prompt; ev 0 10:04 a s tool_start; ev 0 10:05 a s wait; ev 0 10:55 a s tool_end; ev 0 11:00 a s response
ok "over all projects too" "$(cw --raw | jq '.active / 60')" 10
ok "one session" "$(cw --session s --raw | jq '.active / 60')" 10
ok "the current session" "$(bash "$SCRIPT" --raw | jq '.active / 60')" 10
ok "time in which Claude waited is not Claude's in --breakdown" "$(cw --breakdown --raw | jq '.claude / 60')" 10
case_is "a permission unanswered for 50 minutes" 10 10m

ev 0 17:55 a s prompt; ev 0 18:00 a s wait; ev 1 08:00 a s tool_end; ev 1 08:10 a s response
case_is "a question left open over night" 15 15m

ev 0 16:00 a s prompt; ev 0 16:10 a s tool_start; ev 1 09:00 a s2 start; ev 1 09:01 a s2 prompt; ev 1 09:10 a s2 response
case_is "a window closed while Claude worked, a new one the next day" 20 20m

ev 0 08:00 a s prompt; ev 0 08:10 a s tool_start; ev 0 13:00 a s start; ev 0 13:01 a s prompt; ev 0 13:10 a s response
case_is "a window closed while Claude worked, resumed the same day" 20 20m

ev 0 23:50 a s prompt; ev 0 23:56 a s tool_start; ev 1 00:04 a s tool_end; ev 1 00:10 a s response
printf '{"type":"summary","p":"/w/a","active":360,"claude":360,"user":0,"period":"x","v":2}\n' > "$TMP/stored"
# as after a daily rotation: the first day stored, the second still in the log
{ cat "$TMP/stored"; tail -n 2 "$L"; } > "$TMP/rotated"
ok "a turn over midnight: the stretch across it is left out in the reports" "$(cw --raw --filter /a | jq '.active / 60')" 12
cp "$TMP/rotated" "$L"
ok "and on the line, once the day is stored" "$(line a)" 'total 12m'; : > "$L"

# the filter picked events, so the hours in b were counted for a
ev 0 10:00 a s prompt; ev 0 10:05 a s tool_start; ev 0 10:06 b s tool_end
for h in 10 11 12; do for m in 10 20 30 40 50; do ev 0 $h:$m b s tool_start; ev 0 $h:$(( m + 5 )) b s tool_end; done; done
ev 0 13:00 a s tool_start; ev 0 13:05 a s response
case_is "a session that worked elsewhere in between" 11 11m

ev 0 10:00 a s prompt; ev 0 10:00 b s2 prompt
for m in 10 20 30 40 50; do ev 0 10:$m a s tool_start; ev 0 10:$m b s2 tool_start; ev 0 10:$(( m + 5 )) a s tool_end; ev 0 10:$(( m + 5 )) b s2 tool_end; done
ev 0 11:00 a s response; ev 0 11:00 b s2 response
ok "side by side: all together is the clock" "$(cw --raw | jq '.active / 60')" 60
ok "side by side: --summary says why its rows add up to more" "$(cw --summary)" '*w/a  1h 0min*w/b  1h 0min*side by side*1h 0min*'
ok "side by side: --csv has one row for each session" "$(cw --csv | awk -F, 'NR > 1 { print $2, $3, $4, $6 }' | tr '\n' '|')" '10:00 11:00 60 w/a|10:00 11:00 60 w/b|'
ok "and says beside the table that they overlap" "$(bash "$SCRIPT" --csv --since "$SINCE" 2>&1 >/dev/null)" '*side by side*60 min more*'
case_is "two projects side by side each count in full" 60 '1h00m'

ok "no events: said, not computed" "$(cw --breakdown) $(cw --summary) $(cw --raw | jq .active) $(cw --csv)" 'No activity recorded No activity recorded 0 date,*session_id'
ev 0 10:00 a s prompt; ev 0 10:05 a s response
bash "$SCRIPT" --since "$SINCE" --filter '[' > "$TMP/out" 2>&1; rc=$?
ok "a pattern that cannot be read is an error, not 'no activity'" "$(( rc > 0 )) $(grep -c 'No activity' "$TMP/out")" '1 0'
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
