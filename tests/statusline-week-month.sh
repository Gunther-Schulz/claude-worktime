#!/usr/bin/env bash
# {week_project} and {month_project}: from Monday and from the 1st, today
# included, past days summed once. Made-up data, a made-up clock.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR
export CLAUDE_WORKTIME_DATA="$TMP/data" CLAUDE_WORKTIME_CONFIG="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/data" "$TMP/config" "$TMP/claude" "$TMP/bin"
real=$(command -v date)
day() { "$real" -d "$1 00:00:00" +%s 2>/dev/null || "$real" -j -f "%Y-%m-%d %H:%M:%S" "$1 00:00:00" +%s; }
now=$(( $(day 2026-12-16) + 43200 ))   # a Wednesday, noon
cat > "$TMP/bin/date" <<DATE
#!/usr/bin/env bash
case "\$*" in
  "-d today 00:00 +%s") echo $(day 2026-12-16) ;;
  +%s) echo $now ;;
  +*) "$real" -d @$now "\$@" 2>/dev/null || "$real" -r $now "\$@" ;;
  *) exec "$real" "\$@" ;;
esac
DATE
chmod +x "$TMP/bin/date"
work() { # date, hours since midnight, minutes, path
  local t end; t=$(( $(day "$1") + $2 * 3600 )); end=$(( t + $3 * 60 ))
  while [ "$t" -lt "$end" ]; do printf '{"t":%d,"p":"%s","s":"s","e":"tool_end"}\n' "$t" "$4"; t=$(( t + 600 )); done
  # a response: the wait after it is nobody's time
  printf '{"t":%d,"p":"%s","s":"s","e":"response"}\n' "$end" "$4"
}
arch() { work "$1" 9 "$2" /w/a > "$TMP/data/activity-$1.jsonl"; }
arch 2026-11-30 300; arch 2026-12-11 60; arch 2026-12-14 120; arch 2026-12-15 30
cat "$TMP/data/activity-2026-12-15.jsonl" "$TMP/data/activity-2026-12-15.jsonl" > "$TMP/x"; cp "$TMP/x" "$TMP/data/activity-2026-12-15.jsonl"
work 2026-12-14 15 40 /w/other >> "$TMP/data/activity-2026-12-14.jsonl"
work 2026-12-16 8 60 /w/a > "$TMP/data/activity.jsonl"
conf() { printf '%s\n' 'AUTO_ROTATE=false' 'USAGE_FETCH_INTERVAL=0' 'STATUSLINE_1="X"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' "GROUP_X=\"$1\"" > "$TMP/config/config.sh"; }
line() { printf '{"session_id":"s","cwd":"/w/a"}\n' | PATH="$TMP/bin:$PATH" "$SCRIPT" --statusline 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\033'; }
built() { local i=0; line >/dev/null; while ! grep -q '^v4 2026-12-16' "$TMP/data/.days_cache" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; }
fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
conf 't={project_total}'; line >/dev/null
ok "not asked for: nothing is built" "$(ls "$TMP/data" | grep -c days)" 0
conf 'w={week_project} m={month_project}'
ok "while the past days are summed" "$(line)" 'w=… m=…*'
built
ok "from Monday and from the 1st, a day archived twice counted once" "$(line)" 'w=3h30m m=4h30m*'
rm "$TMP/data"/activity-2026-12-1[145].jsonl
ok "past days are kept, not read again" "$(line)" 'w=3h30m m=4h30m*'
rm "$TMP/data/.days_cache" "$TMP/data/.days_cache.try" "$TMP/data/activity-2026-11-30.jsonl"; arch 2026-12-11 60; arch 2026-12-14 120; built
s=$(( $(day 2026-12-15) + 36000 )); for e in "0 prompt" "60 tool_start" "3660 tool_start" "3660 tool_end" "3720 response"; do
  printf '{"t":%d,"p":"/w/o","s":"o","e":"%s"}\n' $(( s + ${e% *} )) "${e#* }"; done >> "$TMP/data/activity-2026-12-15.jsonl"
rm "$TMP/data/.days_cache" "$TMP/data/.days_cache.try"; built
ok "events of one second keep their order" "$(awk -F '\t' '$3 == "/w/o" {print $2}' "$TMP/data/.days_cache")" 120
ok "nothing on file from before the month: it is a lower bound" "$(line)" 'w=3h00m m=≥4h00m*'
# the next day: yesterday is added to what is kept
sed -i.bak '1s/^v4 2026-12-16/v4 2026-12-15/; /^2026-12-15/d' "$TMP/data/.days_cache"; rm "$TMP/data/.days_cache.try"; arch 2026-12-15 30; built
ok "a new day is added to what is kept" "$(line)" 'w=3h30m m=≥4h30m*'
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
