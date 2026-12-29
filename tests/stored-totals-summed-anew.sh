#!/usr/bin/env bash
# Totals an earlier version stored on the shared clock are summed anew from the
# archive they were made of, once; where there is none, or it does not give the
# stored figure by the old rule, they stay. Made-up data.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR
export CLAUDE_WORKTIME_DATA="$TMP/data" CLAUDE_WORKTIME_CONFIG="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/data" "$TMP/config" "$TMP/claude"
LOG="$TMP/data/activity.jsonl"
printf '%s\n' 'AUTO_ROTATE=false' 'USAGE_FETCH_INTERVAL=0' 'STATUSLINE_1="X"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' 'GROUP_X="t={project_total}"' > "$TMP/config/config.sh"
old=$(( $(date +%s) - 5 * 86400 ))
# one hour of work in a while b logs every minute: on the shared clock a got 1 minute
{ printf '{"t":%d,"p":"/w/a","s":"a","e":"prompt"}\n' "$old"
  i=0; while [ $i -lt 60 ]; do printf '{"t":%d,"p":"/w/b","s":"b","e":"tool_end"}\n' $(( old + i * 60 + 1 )); i=$(( i + 1 )); done
  printf '{"t":%d,"p":"/w/a","s":"a","e":"response"}\n' $(( old + 3600 )); } > "$TMP/data/activity-2000-01-01.jsonl"
cp "$TMP/data/activity-2000-01-01.jsonl" "$TMP/data/activity-2000-01-02.jsonl"
sum() { printf '{"type":"summary","p":"%s","active":%d,"claude":%d,"user":0,"period":"%s"}\n' "$1" "$2" "$2" "$3" >> "$LOG"; }
sum /w/a 1    2000-01-01; sum /w/b 3599 2000-01-01   # as the old version stored this archive
sum /w/a 7000 2000-01-02                             # not what that archive gives
cp "$TMP/data/activity-2000-01-01.jsonl" "$TMP/data/activity-2000-01-03.jsonl"
sum /w/a 1 2000-01-03; sum /w/b 3599 2000-01-03; sum /w/gone 30 2000-01-03   # a project the archive lacks
# written in one second: a tool_start and its end, after an hour of silence. The
# order in which they were written stands
t=$old; for e in "0 prompt" "60 tool_start" "3660 tool_start" "3660 tool_end" "3720 response"; do
  printf '{"t":%d,"p":"/w/o","s":"o","e":"%s"}\n' $(( t + ${e% *} )) "${e#* }"; done > "$TMP/data/activity-2000-01-04.jsonl"
cat "$TMP/data/activity-2000-01-04.jsonl" "$TMP/data/activity-2000-01-04.jsonl" > "$TMP/x"; mv "$TMP/x" "$TMP/data/activity-2000-01-04.jsonl"
sum /w/o 3720 2000-01-04
sum /w/a 500  1999-12-31                             # no archive left
draw() { printf '{"session_id":"s","cwd":"/w/a"}\n' | "$SCRIPT" --statusline 2>/dev/null | grep -oE 't=[0-9hm]+'; }
fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
stored=$(jq -r 'select(.type == "summary") | "\(.period) \(.p) \(.active)"' "$LOG" | sort | paste -sd' ' -)
ok "the draw itself waits for nothing" "$(draw)" 't=*'
printf '{"session_id":"w","cwd":"/w/c"}\n' | "$SCRIPT" log --tool-start
i=0; while [ ! -f "$TMP/data/.resummed" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
of() { jq -r --arg p "$1" --arg d "$2" 'select(.type == "summary" and .p == $p and .period == $d) | .active' "$LOG" | paste -sd+ -; }
ok "summed anew from its archive" "$(of /w/a 2000-01-01)" 3600
ok "a figure its archive does not give stays" "$(of /w/a 2000-01-02)" 7000
ok "nothing of a project the archive lacks is dropped" "$(of /w/gone 2000-01-03)" 30
ok "a day without archive stays" "$(of /w/a 1999-12-31)" 500
ok "the replaced records are kept" "$(grep -c '"period":"2000-01-01"' "$TMP/data/summaries-before-v2.jsonl" 2>/dev/null)" 2
ok "events of one second keep their order" "$(jq -r 'select(.type == "summary" and .period == "2000-01-04") | .claude' "$LOG")" 120
ok "the total" "$(draw)" "t=3h05m"
ok "an event written meanwhile is there" "$(grep -c '"s":"w"' "$LOG")" 1
cp "$LOG" "$TMP/before"; rm "$TMP/data/.resummed.try"; draw >/dev/null; sleep 0.5
ok "only once" "$(cmp -s "$LOG" "$TMP/before" && echo same)" same
all() { jq -r 'select(.type == "summary") | "\(.period) \(.p) \(.active)"' "$LOG" | sort | paste -sd' ' -; }
"$SCRIPT" --restore-sums >/dev/null 2>&1
ok "the way back: the stored figures of before" "$(all)" "$stored"
ok "events stay" "$(grep -c '"s":"w"' "$LOG")" 1
rm -f "$TMP/data/.resummed.try"; draw >/dev/null; sleep 0.5
ok "and they stay back" "$(all)" "$stored"
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
