#!/usr/bin/env bash
# {today_claude}: the time in which at least one session of this project was at
# work. Sessions side by side count once; another project's sessions take
# nothing away. Made-up events.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_WORKTIME_CONFIG CLAUDE_SESSIONS_DIR
export CLAUDE_WORKTIME_DATA="$TMP/data" XDG_CONFIG_HOME="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
export CLAUDE_SESSIONS_DIR="$TMP/sessions"
mkdir -p "$TMP/data" "$TMP/config/claude-worktime" "$TMP/claude" "$TMP/a" "$TMP/b"
printf '%s\n' 'AUTO_ROTATE=false' 'USAGE_FETCH_INTERVAL=0' 'STATUSLINE_1="X"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' \
  'GROUP_X="c={today_claude}"' > "$TMP/config/claude-worktime/config.sh"
# the events lie after today's midnight however early the test runs: a made-up "now"
mid=$(date -d "today 00:00" +%s 2>/dev/null || date -j -f "%Y-%m-%d %H:%M:%S" "$(date +%Y-%m-%d) 00:00:00" +%s)
ev() { printf '{"t":%d,"p":"%s","s":"%s","e":"%s"}\n' "$(( mid + $1 ))" "$TMP/$2" "$3" "$4" >> "$TMP/data/activity.jsonl"; }
fails=0
check() { # name, expected
  local got; got=$(printf '{"session_id":"s1","cwd":"%s"}\n' "$TMP/a" | "$SCRIPT" --statusline 2>/dev/null | grep -oE 'c=[0-9hm]+')
  if [ "$got" = "c=$2" ]; then echo "PASS: $1"; else echo "FAIL: $1: got '$got', expected 'c=$2'"; fails=$((fails + 1)); fi
}
# one hour of work in a, while b calls a tool every minute
ev 1 a s1 prompt
i=1; while [ $i -le 5 ]; do ev $(( i * 600 + 1 )) a s1 tool_end; i=$(( i + 1 )); done
i=0; while [ $i -lt 60 ]; do ev $(( i * 60 + 2 )) b s2 tool_start; i=$(( i + 1 )); done
ev 3601 a s1 response
check "another project's sessions take nothing away" 1h00m
# two sessions of a side by side, half overlapping, then one after the other
i=1801; ev $i a s3 prompt; while [ $i -lt 4801 ]; do i=$(( i + 600 )); ev $i a s3 tool_end; done; ev 5401 a s3 response
check "side by side counts once" 1h30m
ev 9000 a s1 prompt; ev 9600 a s1 response
check "stretches apart add up, the wait between them does not count" 1h40m
ev 20000 a s1 prompt; ev 20600 a s1 response
ev 30000 a s4 tool_start; ev 39000 a s4 start
check "a turn that never ended does not run into the next start" 1h50m
ev 40000 a s5 tool_start; ev 45000 a s5 prompt
check "hours without a sign of life, ended by a prompt, are not work" 1h50m
ev 50000 a s6 tool_start; ev 52400 a s6 tool_end
check "a tool of 40 minutes that finished counts in full" 2h30m
ev 60000 a s7 prompt; ev 61200 a s7 response
check "so does a long answer without tools" 2h50m
ev 62000 a s8 tool_start; ev 65000 a s8 wait; ev 65600 a s8 tool_end
check "the wait for a permission is not work" 2h50m
ev 70000 a s9 tool_start; ev 80800 a s9 tool_end
check "a finished step after more than two hours of silence is not work" 2h50m
echo 'SILENT_WORK_MAX=14400' >> "$TMP/config/claude-worktime/config.sh"
check "unless the config allows it" 5h50m
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
