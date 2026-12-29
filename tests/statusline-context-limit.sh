#!/usr/bin/env bash
# {context} says how far a session is on the way to its automatic compaction,
# and where that is. The payload gives tokens, a percentage and the full window;
# the percentage is of the auto-compact window (or of the full one with
# auto-compact off), which no field names. All payloads here are made up.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="./claude-worktime.sh"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_WORKTIME_DATA CLAUDE_WORKTIME_CONFIG CLAUDE_SESSIONS_DIR
export XDG_DATA_HOME="$TMP/data" XDG_CONFIG_HOME="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$XDG_DATA_HOME/claude-worktime" "$XDG_CONFIG_HOME/claude-worktime" "$CLAUDE_CONFIG_DIR" "$TMP/demo"
printf '{"t":%d,"p":"%s","b":"","s":"sid-a","e":"prompt"}\n' "$(( $(date +%s) - 3600 ))" "$TMP/demo" \
  > "$XDG_DATA_HOME/claude-worktime/activity.jsonl"
cat > "$XDG_CONFIG_HOME/claude-worktime/config.sh" <<'EOF'
AUTO_ROTATE=false
COLD_NOTIFY=false
PROJECT_GIT_ANCHOR=false
USAGE_FETCH_INTERVAL=0
STATUSLINE_1="CONTEXT"
STATUSLINE_2=""
STATUSLINE_3=""
LINE4_CMD=""
EOF
fails=0
t() { # name settings tokens pct expected
  if [ "$2" = none ]; then rm -f "$CLAUDE_CONFIG_DIR/settings.json"; else printf '%s' "$2" > "$CLAUDE_CONFIG_DIR/settings.json"; fi
  local out
  out="$(printf '{"session_id":"sid-a","cwd":"%s","model":{"id":"claude-x-1[1m]","display_name":"X"},"context_window":{"total_input_tokens":%s,"context_window_size":1000000,"used_percentage":%s}}' \
    "$TMP/demo" "$3" "$4" | "$SCRIPT" --statusline 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | head -1)"
  if [ "$out" = "$5" ]; then printf 'PASS: %s -> %s\n' "$1" "$out"
  else printf 'FAIL: %s -> %s (expected %s)\n' "$1" "$out" "$5"; fails=$((fails + 1)); fi
}
A='"modelSettings":{"claude-x-1":{"autoCompactWindow":"auto"}}'
t "window from the settings"            '{"autoCompactWindow":400000}' 188000 47 "ctx 51% of 367k"
t "the model's own window goes first"   '{"autoCompactWindow":400000,"modelSettings":{"claude-x-1":{"autoCompactWindow":200000}}}' 100000 50 "ctx 59% of 167k"
t "a session still on the full window"  '{"autoCompactWindow":400000}' 250000 25 "ctx 25% of 967k"
t "auto names no number: the % tells"   "{$A}" 188000 47 "ctx 51% of 367k"
t "auto, too early to tell"             "{$A}" 12000 3 "ctx 3%"
t "about to compact"                    '{"autoCompactWindow":400000}' 366000 92 "ctx 99% of 367k"
t "auto-compact off"                    '{"autoCompactEnabled":false,"autoCompactWindow":400000}' 188000 19 "ctx 18% of 1000k (no auto-compact)"
t "idle compaction off"                 '{"idleCompaction":false,"autoCompactWindow":400000}' 188000 47 "ctx 51% of 367k (no idle compact)"
t "no settings file"                    none 188000 19 "ctx 19% of 967k"
t "nothing used yet"                    '{"autoCompactWindow":400000}' 0 0 "ctx 0%"

# The colour goes by size, and by percentage only where auto-compact is off.
c() { # name settings tokens pct expected-256-color ("" = none)
  local raw got
  printf '%s' "$2" > "$CLAUDE_CONFIG_DIR/settings.json"
  raw="$(printf '{"session_id":"sid-a","cwd":"%s","model":{"id":"claude-x-1","display_name":"X"},"context_window":{"total_input_tokens":%s,"context_window_size":1000000,"used_percentage":%s}}' \
    "$TMP/demo" "$3" "$4" | "$SCRIPT" --statusline 2>/dev/null | head -1)"
  got="$(printf '%s' "$raw" | sed -n 's/.*\x1b\[38;5;\([0-9]*\)m[0-9][0-9]*%.*/\1/p')"
  case "$raw" in *%*) ;; *) got="nothing rendered" ;; esac
  if [ "$got" = "$5" ]; then printf 'PASS: colour, %s -> %s\n' "$1" "${got:-none}"
  else printf 'FAIL: colour, %s -> %s (expected %s)\n' "$1" "${got:-none}" "${5:-none}"; fails=$((fails + 1)); fi
}
c "small"                               '{"autoCompactWindow":400000}' 188000 47 ""
c "the green part has no colour"        '{"autoCompactWindow":400000}' 366000 92 ""
c "up to 500k none"                     '{}' 499000 50 ""
c "from 500k yellow"                    '{}' 500000 50 226
c "then orange"                         '{}' 600000 60 214
c "huge: red"                           '{}' 900000 90 196
c "auto-compact off: by percentage"     '{"autoCompactEnabled":false}' 188000 90 196
c "auto-compact off, low: none"         '{"autoCompactEnabled":false}' 188000 45 ""
exit "$fails"
