#!/usr/bin/env bash
# The 5h projection shows ↘ or ↗ instead of → when the last 30 minutes were much
# slower or faster than the mean since the window began, and the day timeline
# shows how much each slot used. Made-up figures.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_WORKTIME_DATA CLAUDE_WORKTIME_CONFIG CLAUDE_SESSIONS_DIR
export XDG_DATA_HOME="$TMP/data" XDG_CONFIG_HOME="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
D="$XDG_DATA_HOME/claude-worktime"
mkdir -p "$D" "$XDG_CONFIG_HOME/claude-worktime" "$CLAUDE_CONFIG_DIR" "$TMP/demo"
printf '{"t":%d,"p":"%s","b":"","s":"sid-a","e":"prompt"}\n' "$(( $(date +%s) - 3600 ))" "$TMP/demo" > "$D/activity.jsonl"
cat > "$XDG_CONFIG_HOME/claude-worktime/config.sh" <<'CFG'
AUTO_ROTATE=false
COLD_NOTIFY=false
PROJECT_GIT_ANCHOR=false
USAGE_FETCH_INTERVAL=0
STATUSLINE_1="RATE_5H"
STATUSLINE_2=""
STATUSLINE_3=""
LINE4_CMD=""
CFG
fails=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
arrow() { # used, minutes since the window began -> the arrow shown
  printf '{"session_id":"sid-a","cwd":"%s","model":{"id":"x","display_name":"X"},"rate_limits":{"five_hour":{"used_percentage":%s,"resets_at":%s}}}' \
    "$TMP/demo" "$1" "$(( $(date +%s) + 18000 - $2 * 60 ))" | "$SCRIPT" --statusline 2>/dev/null | grep -oE '(→|↘|↗)[0-9]+%' | grep -oE '→|↘|↗'
}
seed() { # minutes since the window began, then "minutes-ago used" pairs
  local began=$1 n; n=$(date +%s); shift; : > "$D/.rate_5h_rises"
  while [ $# -gt 0 ]; do echo "$((n - $1 * 60)) $((n + 18000 - began * 60)) $2" >> "$D/.rate_5h_rises"; shift 2; done
}
seed 120 90 26 60 33 31 44 10 46; ok "busy start, then calm" "$(arrow 49 120)" "↘"
seed 120 90 12 60 24 31 36 10 44; ok "even pace" "$(arrow 48 120)" "→"
seed 120 90 5 60 10 31 12 10 30;  ok "much faster lately" "$(arrow 48 120)" "↗"
seed 120 20 47 10 48;             ok "no figure from 30 minutes ago" "$(arrow 49 120)" "→"
rm -f "$D/.rate_5h_rises";      ok "nothing on file yet" "$(arrow 49 120)" "→"
ok "the first look leaves a line" "$(wc -l < "$D/.rate_5h_rises" | tr -d ' ')" 1
arrow 49 120 >/dev/null; ok "the same figure leaves no second one" "$(wc -l < "$D/.rate_5h_rises" | tr -d ' ')" 1
n=$(date +%s); echo "$((n - 2400)) $((n - 600)) 90" > "$D/.rate_5h_rises"; ok "samples of the last window do not count" "$(arrow 49 120)" "→"
printf 'x y z\n\n12\n' > "$D/.rate_5h_rises"; ok "a broken file does no harm" "$(arrow 49 120)" "→"
seed 120 90 10 31 20 1 48; ok "an idle session's old figure does not count" "$(arrow 20 120)" "↗"
seed 120 110 30 60 49; ok "nothing used for an hour" "$(arrow 49 120)" "↘"

# Day timeline: 20-minute slots. The day starts at the first event, so all of it lies in the last hours.
n=$(date +%s); s0=$(( n / 1200 - 5 )); r=$(( n + 9000 ))
if [ "$(date -d "@$((s0 * 1200))" +%F 2>/dev/null)" = "$(date +%F)" ]; then
  sed -i.bak 's/STATUSLINE_1=.*/STATUSLINE_1="TIMELINE"/' "$XDG_CONFIG_HOME/claude-worktime/config.sh"
  # there in slots 0 and 1, away in 2 to 4 (no event), back now
  { for i in $(seq 0 60 2340); do echo "{\"t\":$((s0 * 1200 + i)),\"p\":\"$TMP/demo\",\"b\":\"\",\"s\":\"sid-a\",\"e\":\"prompt\"}"; done
    echo "{\"t\":$((n - 1)),\"p\":\"$TMP/demo\",\"b\":\"\",\"s\":\"sid-a\",\"e\":\"prompt\"}"; } > "$D/activity.jsonl"
  bar() { printf '{"session_id":"sid-a","cwd":"%s","model":{"id":"x","display_name":"X"}}' "$TMP/demo" | "$SCRIPT" --statusline 2>/dev/null | head -1; }
  plain() { bar | sed 's/\x1b\[[0-9;]*m//g' | sed 's/^[0-9:]* //; s/ [0-9:]*$//' | sed $'s/\xc2\xa0/_/g' | grep -oE '^(▪|·|_|▁|▂|▃|▄|▅|▆|▇|█){5}'; }  # _ stands for a blank slot
  rm -f "$D/.rate_5h_rises"; ok "no figures: the plain bar" "$(plain)" "▪▪···"
  { echo "$((s0 * 1200 - 60)) $r 10"; echo "$((s0 * 1200 + 600)) $r 17"; echo "$((s0 * 1200 + 3 * 1200 + 600)) $r 47"; } > "$D/.rate_5h_rises"
  ok "even pace is half height, none is the lowest, alone counts too" "$(plain)" "▄▁_█_"
  ok "alone is gray" "$(bar | grep -c $'\x1b\[90m█')" 1
  { echo "$((s0 * 1200 - 60)) $((s0 * 1200 + 30)) 90"; echo "$((s0 * 1200 + 600)) $r 7"; } > "$D/.rate_5h_rises"
  ok "a new window starts at zero" "$(plain)" "▄▁___"
  { echo "$((s0 * 1200 + 1300)) $r 10"; echo "$((s0 * 1200 + 1900)) $r 17"; } > "$D/.rate_5h_rises"
  ok "before the first figure the plain glyphs stay" "$(plain)" "▪▄___"
  cp "$XDG_CONFIG_HOME/claude-worktime/config.sh" "$TMP/keep"; echo 'TIMELINE_CHAR_AWAY="░"' >> "$XDG_CONFIG_HOME/claude-worktime/config.sh"
  # the five slots set up here; a sixth, the running one, is there from its half on
  ok "a glyph of one's own stays among the bars" "$(bar | sed 's/\x1b\[[0-9;]*m//g' | sed 's/^[0-9:]* //' | grep -oE '^(▪|·|▁|▂|▃|▄|▅|▆|▇|█|░){5}' | grep -o '░' | wc -l | tr -d ' ')" 3
  cp "$TMP/keep" "$XDG_CONFIG_HOME/claude-worktime/config.sh"
  echo 'TIMELINE_USAGE=false' >> "$XDG_CONFIG_HOME/claude-worktime/config.sh"; ok "switched off" "$(plain)" "▪▪···"
else echo "SKIP: timeline cases need two hours of today"; fi
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
