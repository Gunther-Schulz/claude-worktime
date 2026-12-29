#!/usr/bin/env bash
# The streak since the last break runs over midnight, also when rotation has
# already moved the day before into its archive. Made-up clock and events.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR CLAUDE_WORKTIME_CONFIG
export CLAUDE_WORKTIME_DATA="$TMP/data" XDG_CONFIG_HOME="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/data" "$TMP/config/claude-worktime" "$TMP/claude" "$TMP/bin"
printf '%s\n' 'AUTO_ROTATE=false' 'USAGE_FETCH_INTERVAL=0' 'STATUSLINE_1="X"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' \
  'GROUP_X="s={since_break}"' 'STREAK_WARNING=999999' 'STREAK_CRITICAL=999999' > "$TMP/config/claude-worktime/config.sh"
# a clock that says: ten minutes after midnight
real=$(command -v date)
mid=$(date -d "today 00:00" +%s 2>/dev/null || date -j -f "%Y-%m-%d %H:%M:%S" "$(date +%Y-%m-%d) 00:00:00" +%s)
cat > "$TMP/bin/date" <<DATE
#!/usr/bin/env bash
case "\$*" in
  +%s) echo $(( mid + 600 )) ;;
  "-d today 00:00 +%s"|*"00:00:00 +%s") echo $mid ;;
  *) exec "$real" "\$@" ;;
esac
DATE
chmod +x "$TMP/bin/date"
ev() { printf '{"t":%d,"p":"/tmp","s":"s","e":"%s"}\n' "$(( mid + $1 ))" "$2"; }
# one prompt and response every five minutes, from a given point to another
work() { local t=$1; while [ "$t" -lt "$2" ]; do ev "$t" prompt; ev $(( t + 240 )) response; t=$(( t + 300 )); done; }
line() { printf '{"session_id":"s","cwd":"/tmp"}\n' | PATH="$TMP/bin:$PATH" "$SCRIPT" --statusline 2>/dev/null | grep -oE 's=[^0-9]*[0-9hm]+' | grep -oE '[0-9hm]+$'; }
# the day before is read once and kept; a test that rewrites it starts anew
anew() { rm -f "$TMP/data/.streak"; }
fails=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
work -10800 540 > "$TMP/data/activity.jsonl"
ok "three hours without a break, one log" "$(line)" "3h09m"
anew; work -10800 0 > "$TMP/data/activity-2000-01-01.jsonl"; work 0 540 > "$TMP/data/activity.jsonl"
ok "the day before already archived" "$(line)" "3h09m"
anew; { work -10800 -7200; work -3600 0; } > "$TMP/data/activity-2000-01-01.jsonl"
ok "a break before midnight ends the streak there" "$(line)" "1h09m"
anew; work -10800 -3600 > "$TMP/data/activity-2000-01-01.jsonl"
ok "a break over midnight: only what came after" "$(line)" "9m"
# what is kept gives the figures a fresh reading gives, as the day goes on
anew; work -10800 0 > "$TMP/data/activity-2000-01-01.jsonl"; : > "$TMP/data/activity.jsonl"
ev 30 tool_end > "$TMP/data/activity.jsonl"
for step in "tool_end 90" "prompt 200" "response 440" "prompt 500"; do
  ev "${step#* }" "${step% *}" >> "$TMP/data/activity.jsonl"
  kept=$(line); anew; ok "kept and read anew agree after a $step" "$kept" "$(line)"
  line >/dev/null
done
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
