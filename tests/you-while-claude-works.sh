#!/usr/bin/env bash
# 👤 is the time before each message you write, back to your message before it or
# to the end of the answer it follows, where that is at most PAUSE_THRESHOLD ago.
# Whether Claude works meanwhile, in this session or another, does not matter. It is
# never more than the clock, and 🤖 and the totals do not change with it. Made-up
# data, two days ago, in UTC; every case holds the line, --breakdown and rotation.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${CW_SCRIPT:-$ROOT/claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
export TZ=UTC HOME="$TMP" CLAUDE_WORKTIME_DATA="$TMP/data" CLAUDE_WORKTIME_CONFIG="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude" CLAUDE_SESSIONS_DIR="$TMP/none"
mkdir -p "$TMP/data" "$TMP/config" "$TMP/claude"
printf '%s\n' 'USAGE_FETCH_INTERVAL=0' 'AUTO_ROTATE=false' 'STATUSLINE_1="TOTAL"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' \
  'GROUP_TOTAL="{project_total} c={total_claude} y={total_you}"' > "$TMP/config/config.sh"
: > "$TMP/data/.resummed"
L="$TMP/data/activity.jsonl"
fails=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
now=$(date +%s); D0=$(( now - now % 86400 - 2 * 86400 )); SINCE=$(jq -rn "$D0 | todate[:10]")
# ev MINUTE project session event (minutes after 10:00)
ev() { printf '{"t":%d,"p":"/w/%s","s":"%s","e":"%s"}\n' $(( D0 + 36000 + $1 * 60 )) "$2" "$3" "$4" >> "$L"; }
line() { printf '{"session_id":"x","cwd":"/w/%s"}\n' "$1" | bash "$SCRIPT" --statusline 2>/dev/null | sed "s/$(printf '\033')\[[0-9;]*m//g"; }
report() { bash "$SCRIPT" --breakdown --raw --since "$SINCE" --filter "/$1\$" 2>/dev/null | jq -r '"\(.active / 60) c=\(.claude / 60) y=\(.user / 60)"'; }
stored() { bash "$SCRIPT" --rotate >/dev/null 2>&1; jq -r --arg p "/w/$1" 'select(.type == "summary" and .p == $p) | "\(.active / 60) c=\(.claude / 60) y=\(.user / 60)"' "$L"; }
check() { # name, project, total, claude, you (minutes)
  ok "$1" "$(line "$2") | $(report "$2")" "$(m "$3") c=$(m "$4") y=$(m "$5") | $3 c=$4 y=$5"
}
m() { if [ "$1" -ge 60 ]; then printf '%dh%02dm' $(( $1 / 60 )) $(( $1 % 60 )); else echo "${1}m"; fi; }
done_case() { rm -f "$TMP"/data/activity-*; : > "$L"; }

# Claude works for 30 minutes, you write at 0, 8 and 20
ev 0 a s prompt; ev 4 a s tool_start; ev 8 a s prompt; ev 12 a s tool_end; ev 20 a s prompt; ev 30 a s response
check "messages sent while Claude works" a 30 30 20
ok "what rotation stores is the same" "$(stored a)" '30 c=30 y=20'
done_case

# two sessions at work, you go from one to the other
ev 0 a s prompt; ev 0 b s2 prompt
for i in 2 7 12 17; do ev $i a s tool_start; ev $(( i + 1 )) b s2 tool_start; done
ev 5 b s2 prompt; ev 10 a s prompt; ev 15 b s2 prompt; ev 20 a s response; ev 20 b s2 response
check "two sessions: each stretch goes to the project written to" a 20 20 5
check "and is not counted twice" b 20 20 10
done_case

# away for an hour while Claude works on, beside another busy session
ev 0 a s prompt; for i in 5 15 25 35 45 55; do ev $i a s tool_end; ev $i b s2 tool_end; done
ev 50 b s2 response; ev 56 a s response; ev 60 a s prompt
check "away while Claude works: only since the answer you read" a 60 56 4
check "the other session's answer, not followed by a message, is none of your time" b 50 45 0
done_case
ev 0 a s prompt; ev 10 a s tool_end; ev 20 a s tool_end; ev 30 a s prompt; ev 31 a s response
check "away, back in the middle of its work: nothing tells since when" a 31 31 0
done_case

# as before: your turn after an answer, a break, a new session, a message nobody typed
ev 0 a s start; ev 2 a s prompt; ev 5 a s response; ev 12 a s prompt; ev 13 a s response; ev 40 a s prompt; ev 41 a s response
check "reading the answer counts, a break of 27 minutes does not" a 14 5 12
done_case
ev 0 a s prompt; ev 5 a s tool_end; ev 9 a s auto; ev 10 a s response
check "a message nobody typed is no sign of you" a 10 10 0
done_case
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
