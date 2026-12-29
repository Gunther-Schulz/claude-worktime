#!/usr/bin/env bash
# A slip in config.sh costs the setting it stands in and nothing else: the hooks go
# on recording with exit 0 and without a word, the line and --check say where it is.
# Made-up HOME.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${CW_SCRIPT:-$ROOT/claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'chmod -R u+rwX "$TMP"; rm -rf "$TMP"' EXIT
unset CLAUDE_WORKTIME_DATA XDG_CONFIG_HOME XDG_DATA_HOME CLAUDE_DIR
export HOME="$TMP/home" CLAUDE_WORKTIME_CONFIG="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude" CLAUDE_SESSIONS_DIR="$TMP/none"
C="$TMP/config/config.sh"; DEF="$HOME/.local/share/claude-worktime"
mkdir -p "$TMP/config" "$TMP/claude" "$HOME"
fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
input='{"session_id":"s","cwd":"/w/a","tool_name":"Bash"}'
# six hooks -> their exit codes, what they said on stderr, the events written
hooks() {
  local e rcs=""
  rm -rf "$DEF" "$TMP/data"; : > "$TMP/err"
  for e in --start --prompt --tool-start --permission --tool-end --response; do
    printf '%s\n' "$input" | bash "$SCRIPT" log $e >/dev/null 2>>"$TMP/err"; rcs="$rcs$?"
  done
  echo "$rcs $(cat "$TMP/err")$(cat "$DEF/activity.jsonl" "$TMP/data/activity.jsonl" 2>/dev/null | grep -c '"s":"s"')"
}
line() { printf '%s\n' "$input" | bash "$SCRIPT" --statusline 2>&1; }
check() { bash "$SCRIPT" --check 2>&1; }
fault() { # name, where; the file is written before
  ok "$1: the hooks record" "$(hooks)" '000000 6'
  local l; l="$(line)"
  ok "$1: the line is there and says where" "$l" "*today *fault in config.sh: $2*"
  ok "$1: --check says where, and ends well" "$(check) $?" "*fault in config.sh: $2*All dependencies met. 0"
}
printf '%s\n' '# mine' 'USAGE_FETCH_INTERVAL=0' "DATADIR=\"$TMP/data\"" > "$TMP/head"

cp "$TMP/head" "$C"
ok "a sound file: the hooks record" "$(hooks)" '000000 6'
ok "a sound file: the line says nothing of it" "$(line)" "$(line | grep -v 'fault')"
ok "a sound file: --check names it" "$(check)" "*settings  ✓*"

{ cat "$TMP/head"; echo 'PAUSE_THRESHOLD = 1200'; echo 'HOME_ORG="w"'; } > "$C"
fault "spaces around =" 'line 4 (PAUSE_THRESHOLD)'
ok "the settings after it count" "$(bash "$SCRIPT" --today 2>/dev/null)" '*Project: a'
ok "so does the folder of the log" "$(ls "$TMP/data/activity.jsonl")" "$TMP/data/activity.jsonl"
ok "--doctor finds it" "$(bash "$SCRIPT" --doctor 2>&1) $?" '*verified broken*line 4 (PAUSE_THRESHOLD)* 1'
ok "a report says so on stderr" "$(bash "$SCRIPT" --today 2>&1 >/dev/null)" '*line 4 (PAUSE_THRESHOLD)*'
ok "--raw stays JSON" "$(bash "$SCRIPT" --today --raw 2>/dev/null | jq -r 'has("active")')" true

{ echo 'GROUP_MODEL="{model}'; cat "$TMP/head"; echo 'HOME_ORG="w"'; echo "X='it'"; } > "$C"
fault "a missing closing quote" 'line 1 (GROUP_MODEL)'
ok "the folder of the log, further down, still counts" "$(ls "$TMP/data/activity.jsonl")" "$TMP/data/activity.jsonl"
{ cat "$TMP/head"; echo 'PAUSE_THRESHOLD=20min'; } > "$C"; fault "a value that is no number" 'line 4 (PAUSE_THRESHOLD)'
{ cat "$TMP/head"; echo 'TIMELINE_SLOT=0'; } > "$C"; fault "a slot of no length" 'line 4 (TIMELINE_SLOT)'
{ cat "$TMP/head"; echo 'RATE_7D_PROJ_MIN_DAYS="1,5"'; } > "$C"; fault "a comma in a number" 'line 4 (RATE_7D_PROJ_MIN_DAYS)'
{ cat "$TMP/head"; echo 'AUTO_ROTATE=on'; } > "$C"; fault "a switch that is neither true nor false" 'line 4 (AUTO_ROTATE)'
{ cat "$TMP/head"; echo 'STATUSLINE_1=PROJECT TODAY'; } > "$C"; fault "a missing pair of quotes" 'line 4 (STATUSLINE_1)'
{ cat "$TMP/head"; echo 'if true; then'; } > "$C"; fault "an open if" 'other lines not used (1, from line 4)'
{ cat "$TMP/head"; echo 'exit 3'; } > "$C"; fault "a file that ends the program" 'other lines not used (1, from line 4)'
{ cat "$TMP/head"; echo 'HOME_ORG="$NOT_SET_ANYWHERE"'; echo 'X=$(exit 3)'; } > "$C"; fault "an unknown variable" '*'
{ cat "$TMP/head"; echo 'X="a"; exit 3'; } > "$C"
ok "nothing helps: the hooks still record, with the defaults" "$(hooks) $(ls "$DEF")" '000000 6*activity.jsonl*'
ok "nothing helps: the line says so" "$(line)" '*today *fault in config.sh: it ends the program*'
if [ "$(id -u)" -ne 0 ]; then
  cp "$TMP/head" "$C"; chmod 000 "$C"; fault "a file that cannot be read" 'cannot be read'; chmod 600 "$C"
fi

# what stands in an if or over several lines goes with the rest of the file
cond=$(printf '%s\n' 'USAGE_FETCH_INTERVAL=0' 'if [ -n "$HOME" ]; then' "  DATADIR=\"$TMP/data\"" 'fi' 'GROUP_MODEL="{model}' '  {effort}"')
in_data() { hooks >/dev/null; [ -f "$TMP/data/activity.jsonl" ] && echo data; [ -f "$DEF/activity.jsonl" ] && echo default; }
{ printf '%s\n' "$cond"; echo 'NO_SUCH_COMMAND_x 1'; } > "$C"
ok "a command that fails: a folder set in an if counts" "$(in_data)" data
ok "and only the command is named" "$(check)" $'*fault in config.sh: line 7\n*'
{ printf '%s\n' "$cond" | head -4; echo 'PAUSE_THRESHOLD = 1200'; } > "$C"
fault "a slip beside an if" 'line 5 (PAUSE_THRESHOLD)'
ok "the folder set in the if counts" "$(in_data)" data
ok "nothing else is named" "$(check)" $'*fault in config.sh: line 5 (PAUSE_THRESHOLD)\n*'
{ printf '%s\n' "$cond" | head -4; echo 'HOME_ORG="w'; } > "$C"
ok "an open quote beside an if: the folder counts" "$(in_data)" data
{ printf '%s\n' "$cond"; echo 'HOME_ORG="w'; } > "$C"
fault "an open quote and a value over two lines" '*THE FOLDER OF THE RECORDS*'
ok "not certain where the folder is: said, with the line" "$(check)" '*line 3 (DATADIR)*FOLDER*recording to '"$DEF"'*'
{ echo '[ 1 = 1 ] && DATADIR=/x'; echo 'A="b'; echo 'c"'; echo 'D="e'; } > "$C"
ok "a folder set behind a condition is named too" "$(check)" '*line 1 (DATADIR)*FOLDER*'
ok "other lines not used are counted" "$(check)" '*other lines not used (2, from line 1)*'
{ cat "$TMP/head"; echo 'exit 3'; } > "$C"
ok "a file that ends the program: the folder at a line's start counts" "$(in_data) $(check | grep -c FOLDER)" 'data 0'

# readonly: nothing may be written to it later
for v in PAUSE_THRESHOLD=20min COLOR_NORMAL=green COLOR_DEFAULT=red AUTO_ROTATE=on LOGDIR=/x RATE_7D_PROJ_MIN_SECONDS=1; do
  { cat "$TMP/head"; echo "readonly $v"; } > "$C"; fault "readonly $v" "*(${v%%=*})"
done
{ cat "$TMP/head"; echo 'readonly PAUSE_THRESHOLD=1200'; } > "$C"
ok "a sound readonly setting is no fault" "$(hooks) $(check)" '000000 6*settings  ✓*'

# numbers that worked before config.sh was checked
printf '{"t":%d,"p":"/w/a","s":"n","e":"response"}\n{"t":%d,"p":"/w/a","s":"n","e":"prompt"}\n' 1700000000 1700001000 > "$TMP/log"
for v in '"1200 "' '" 1200"' 1200.0 01200 '"1200"   # why'; do
  { cat "$TMP/head"; echo "PAUSE_THRESHOLD=$v"; } > "$C"
  mkdir -p "$TMP/data"; cp "$TMP/log" "$TMP/data/activity.jsonl"
  ok "PAUSE_THRESHOLD=$v is 1200" "$(bash "$SCRIPT" --today --raw --since 2023-11-01 2>&1 | jq -r .active)" 1000
done
{ cat "$TMP/head"; printf '%s\n' 'CLAUDE_CREDIT=-1' 'AUTO_ROTATE="false "' 'RATE_7D_PROJ_MIN_DAYS=.5' 'TIMELINE_SLOT=""'; } > "$C"
ok "a credit below 0, a space, half a day, an empty value: no fault" "$(check)" '*settings  ✓*'

# other files that stopped the recording
cp "$TMP/head" "$C"; hooks >/dev/null
rm -f "$TMP/data/activity.jsonl.lock"; mkdir "$TMP/data/activity.jsonl.lock"; : > "$TMP/data/activity.jsonl"
printf '%s\n' "$input" | bash "$SCRIPT" log --tool-end 2>&1
ok "a lock file that cannot be opened: the event is written, once" "$(grep -c . "$TMP/data/activity.jsonl")" 1
if [ "$(id -u)" -ne 0 ]; then
  chmod 400 "$TMP/data/activity.jsonl"
  ok "a log that cannot be written: the line says so" "$(line)" '*nothing is recorded, cannot write*activity.jsonl*'
fi
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
