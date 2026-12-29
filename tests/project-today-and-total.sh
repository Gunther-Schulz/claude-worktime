#!/usr/bin/env bash
# The project's figures on the line: "today" is the time in which a session of
# the project or you were there, overlapping time once; finished days are stored
# by the same rule, totals stored before stay as they are. Made-up events.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR
export CLAUDE_WORKTIME_DATA="$TMP/data" CLAUDE_WORKTIME_CONFIG="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/data" "$TMP/config" "$TMP/claude" "$TMP/repo/sub"
git -C "$TMP/repo" init -q
R=$(cd "$TMP/repo" && pwd -P)
printf '%s\n' 'AUTO_ROTATE=false' 'USAGE_FETCH_INTERVAL=0' 'PROJECT_GIT_ANCHOR=true' 'STATUSLINE_1="X"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' \
  'GROUP_X="d={today_project} c={today_claude} y={today_you} t={project_total} tc={total_claude} ty={total_you} all={today}"' > "$TMP/config/config.sh"
mid=$(date -d "today 00:00" +%s 2>/dev/null || date -j -f "%Y-%m-%d %H:%M:%S" "$(date +%Y-%m-%d) 00:00:00" +%s)
LOG="$TMP/data/activity.jsonl"
ev() { printf '{"t":%d,"p":"%s","s":"%s","e":"%s"}\n' "$1" "$2" "$3" "$4" >> "$LOG"; }
# a session at work from $1 for $2 seconds (a sign of life every 10 minutes), path, session
turn() { local t=$1 end=$(( $1 + $2 )); ev "$t" "$3" "$4" prompt; t=$(( t + 600 )); while [ "$t" -lt "$end" ]; do ev "$t" "$3" "$4" tool_end; t=$(( t + 600 )); done; ev "$end" "$3" "$4" response; }
line() { printf '{"session_id":"a","cwd":"%s"}\n' "$R" | "$SCRIPT" --statusline 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\033' | grep -oE 'd=[^·]*all=[0-9hm]+'; }
fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }

# a new project's first day: a session works for an hour; after a second one answered,
# you write again (until the next event of any session, as before); a third one works in a subfolder
turn $(( mid + 100 )) 3600 "$R" a
turn $(( mid + 200 )) 300 "$R" b
ev $(( mid + 1100 )) "$R" b prompt
turn $(( mid + 1900 )) 3600 "$R/sub" c
ok "first day: today is both, overlap once; total equals today" "$(line)" 'd=1h30m c=1h30m y=3m t=1h30m tc=1h30m ty=3m all=*'
today=$(line)
# the same, finished yesterday and rotated: subfolder and root overlap once
awk -v d=86400 '{ split($0, a, /"t":|,/); sub(/"t":[0-9]+/, "\"t\":" (a[2] - d)); print }' "$LOG" > "$TMP/y" && cp "$TMP/y" "$LOG"
"$SCRIPT" --rotate >/dev/null 2>&1
ok "stored: the same figures, the repository's paths once" \
  "$(jq -sr '[.[] | select(.type == "summary")] | "\(map(.active) | add) \(map(.claude) | add) \(map(.user) | add)"' "$LOG")" "5400 5400 200"
ok "the total after rotation is what today showed" "$(line)" 'd=0m c=0m y=0m t=1h30m tc=1h30m ty=3m all=0m'
# over midnight: 30 minutes before, 30 after; the stretch across midnight is lost
# to neither side but to both, as rotation always had it
rm -f "$TMP/data"/activity*.jsonl
turn $(( mid - 1801 )) 1800 "$R" a
turn $(( mid + 1 )) 1800 "$R" a
"$SCRIPT" --rotate >/dev/null 2>&1
ok "over midnight: yesterday stored, today on the line" "$(line)" 'd=30m c=30m y=0m t=1h00m tc=1h00m ty=0m all=*'
# an old store: a total counted by the old rule stays and is added to
rm -f "$TMP/data"/activity*.jsonl
printf '{"type":"summary","p":"%s","active":36000,"claude":30000,"user":6000,"period":"2000-01-01"}\n' "$R" > "$LOG"
turn $(( mid + 1 )) 1800 "$R" a
ok "old totals stay and today comes on top" "$(line)" 'd=30m c=30m y=0m t=10h30m tc=8h50m ty=1h40m all=*'
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
