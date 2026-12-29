#!/usr/bin/env bash
# The background work a draw starts is not ended with the draw: Claude Code
# cancels a status line that takes too long, and closes. Made-up data.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="$PWD/${CW_SCRIPT:-claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR
export CLAUDE_WORKTIME_DATA="$TMP/data" CLAUDE_WORKTIME_CONFIG="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/data" "$TMP/config" "$TMP/claude" "$TMP/bin"
printf '%s\n' 'AUTO_ROTATE=false' 'USAGE_FETCH_INTERVAL=0' 'STATUSLINE_1="X"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' 'GROUP_X="t={project_total}"' > "$TMP/config/config.sh"
old=$(( $(date +%s) - 5 * 86400 ))
printf '{"t":%d,"p":"/w/a","s":"a","e":"prompt"}\n{"t":%d,"p":"/w/a","s":"a","e":"response"}\n' "$old" "$(( old + 60 ))" > "$TMP/data/activity-2000-01-01.jsonl"
printf '{"type":"summary","p":"/w/a","active":60,"claude":60,"user":0,"period":"2000-01-01"}\n' > "$TMP/data/activity.jsonl"
# a jq that is slow in the background work, so that it is still at it
real=$(command -v jq)
printf '#!/usr/bin/env bash\ncase "$*" in *split_rule*"--slurpfile"*|*"--slurpfile have"*) sleep 1 ;; esac\nexec "%s" "$@"\n' "$real" > "$TMP/bin/jq"
chmod +x "$TMP/bin/jq"
fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
# the draw in a process group of its own, which is then killed as a whole
set -m
( printf '{"session_id":"s","cwd":"/w/a"}\n' | PATH="$TMP/bin:$PATH" "$SCRIPT" --statusline >/dev/null 2>&1; sleep 30 ) &
group=$!
set +m
sleep 0.5; kill -KILL -- "-$group" 2>/dev/null; wait "$group" 2>/dev/null
i=0; while [ ! -f "$TMP/data/.resummed" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
sleep 0.3
ok "the background work ran to its end" "$(cat "$TMP/data/.resummed" 2>/dev/null)" 'summed anew: 1, kept as stored: 0'
ok "and left no work files" "$(ls -A "$TMP/data" | grep -cE '\.(snap|tmp|resum)\.[0-9]')" 0
# one that was ended anyway (the machine went off): the next one clears up
rm "$TMP/data/.resummed" "$TMP/data/.resummed.try"; : > "$TMP/data/activity.jsonl.snap.99999"; : > "$TMP/data/.resum.99999.have"
printf '{"session_id":"s","cwd":"/w/a"}\n' | "$SCRIPT" --statusline >/dev/null 2>&1
i=0; while [ ! -f "$TMP/data/.resummed" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; sleep 0.3
ok "what a dead one left is removed" "$(ls -A "$TMP/data" | grep -c 99999)" 0
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
