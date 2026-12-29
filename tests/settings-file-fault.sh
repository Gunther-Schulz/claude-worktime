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
{ cat "$TMP/head"; echo 'if true; then'; } > "$C"; fault "an open if" 'line 4'
{ cat "$TMP/head"; echo 'exit 3'; } > "$C"; fault "a file that ends the program" 'line 4'
{ cat "$TMP/head"; echo 'HOME_ORG="$NOT_SET_ANYWHERE"'; echo 'X=$(exit 3)'; } > "$C"; fault "an unknown variable" 'line 4 (HOME_ORG), line 5 (X)'
{ cat "$TMP/head"; echo 'UID=5'; echo 'exit 3'; } > "$C"
ok "a name bash keeps for itself: the hooks still record" "$(hooks)" '000000 6'
ok "and the line says so" "$(line)" '*today *fault in config.sh: *'
if [ "$(id -u)" -ne 0 ]; then
  cp "$TMP/head" "$C"; chmod 000 "$C"; fault "a file that cannot be read" 'cannot be read'; chmod 600 "$C"
fi

# beside a fault only plain settings count, and no command of the file is run by the
# second reading: what stood before the fault ran once, in the first
in_data() { hooks >/dev/null; [ -f "$TMP/data/activity.jsonl" ] && echo data; [ -f "$DEF/activity.jsonl" ] && echo default; }
mark="$TMP/ran"
{ cat "$TMP/head"; printf '%s\n' 'cd /nosuchdir' "echo x >> '$mark'" "A=\$(echo x >> '$mark')" "B=\"\`echo x >> '$mark'\`\"" "C=1; echo x >> '$mark'" "D=1 touch '$mark'" "E=\${F:=\$(touch '$mark')}" "if true; then echo x >> '$mark'; fi" "[ 1 = 1 ] && touch '$mark'" "G=(\$(touch '$mark'))" "H=1 & touch '$mark'" 'HOME_ORG="w"  # mine'; } > "$C"
ok "a command failed: the ones after it do not run" "$(hooks; [ -e "$mark" ] && echo RAN)" '000000 6'
ok "they are named, the first by line" "$(check; [ -e "$mark" ] && echo RAN)" $'*: line 4, line 5, line 6 (A), line 7 (B), line 8 (C), 6 more\n*met.'
ok "a plain setting after them counts" "$(bash "$SCRIPT" --today 2>/dev/null)" '*Project: a'

for d in declare export readonly 'declare -r'; do
  { echo "$d DATADIR=\"$TMP/data\""; echo 'PAUSE_THRESHOLD = 1200'; } > "$C"
  ok "$d DATADIR beside a fault counts" "$(in_data) $(check | grep -c FOLDER)" 'data 0'
done
folder() { ok "$1: records in the default folder, said with its name" "$(in_data) $(check)" "default *$2*THE FOLDER OF THE RECORDS*recording to $DEF"$'\n*'; }
{ printf '%s\n' 'if [ -n "$HOME" ]; then' "  DATADIR=\"$TMP/data\"" 'fi' 'PAUSE_THRESHOLD = 1200'; } > "$C"; folder "a folder in an if" 'line 2 (DATADIR)'
{ echo "[ 1 = 1 ] && DATADIR=$TMP/data"; echo 'D="e'; } > "$C"; folder "a folder behind a condition" 'line 1 (DATADIR)'
{ echo "DATADIR=\"\$(echo $TMP/data)\""; echo 'D="e'; } > "$C"; folder "a folder from a command" 'line 1 (DATADIR)'
{ printf '%s\n' a b c d e f; echo "declare -x -r DATADIR=$TMP/data"; } > "$C"; folder "a folder far down" '2 more'
{ printf '%s\n' '. ./other.sh' 'D="e'; } > "$C"; folder "another file read in" 'line 1'
{ printf '%s\n' '[ -f /x ] && . /x' 'D="e'; } > "$C"; folder "another file read in behind a condition" 'line 1'
{ printf '%s\n' 'if [ -f /x ]; then' '  source /x' 'fi' 'D="e'; } > "$C"; folder "another file read in inside an if" 'line 2'
{ cat "$TMP/head"; printf '%s\n' "_cout='b[\$(echo x >> $mark)]'" 'D="e'; } > "$C"
ok "a name of the script's own is not taken" "$(hooks; [ -e "$mark" ] && echo RAN)" '000000 6'
{ printf '%s\n' "if [ \"\$HOME\" = x ]; then" "DATADIR=\"$TMP/data\"" 'fi' 'D="e'; } > "$C"
ok "a folder at a line's start inside an if: counts, but said" "$(in_data) $(check)" "data *FOLDER*recording to $TMP/data"$'\n*'
{ echo "DATADIR=\"\${HOME}/r\" # mine"; echo 'exit 3'; } > "$C"; hooks >/dev/null
ok "a folder made of a name counts" "$(ls "$HOME/r/activity.jsonl") $(check | grep -c FOLDER)" "$HOME/r/activity.jsonl 0"
{ cat "$TMP/head"; printf "%s\r\n" 'HOME_ORG="w"' '' 'PAUSE_THRESHOLD=1200'; } > "$C"
ok "line ends of Windows are no fault" "$(hooks) $(check)" '000000 6*settings  ✓*'

# readonly: nothing may be written to it later
for v in PAUSE_THRESHOLD=20min AUTO_ROTATE=on; do
  { cat "$TMP/head"; echo "readonly $v"; } > "$C"; fault "readonly $v" "*(${v%%=*})"
done
for v in COLOR_NORMAL=green COLOR_DEFAULT=red LOGDIR=/x RATE_7D_PROJ_MIN_SECONDS=1; do
  { cat "$TMP/head"; echo "readonly $v"; } > "$C"
  ok "readonly $v: recorded, the line there, no fault" "$(hooks) $(line) $(check)" '000000 6*today *settings  ✓*'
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
