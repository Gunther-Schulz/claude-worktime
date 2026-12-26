#!/usr/bin/env bash
# The 5h projection shows ↘ instead of → when the last 30 minutes were much
# slower than the mean since the window began, and only then. Made-up figures.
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
    "$TMP/demo" "$1" "$(( $(date +%s) + 18000 - $2 * 60 ))" | "$SCRIPT" --statusline 2>/dev/null | grep -oE '(→|↘)[0-9]+%' | grep -oE '→|↘'
}
seed() { # minutes since the window began, then "minutes-ago used" pairs
  local began=$1 n; n=$(date +%s); shift; : > "$D/.rate_5h_samples"
  while [ $# -gt 0 ]; do echo "$((n - $1 * 60)) $((n + 18000 - began * 60)) $2" >> "$D/.rate_5h_samples"; shift 2; done
}
seed 120 90 26 60 33 31 44 10 46; ok "busy start, then calm" "$(arrow 49 120)" "↘"
seed 120 90 12 60 24 31 36 10 44; ok "even pace" "$(arrow 48 120)" "→"
seed 120 90 5 60 10 31 12 10 30;  ok "a burst has no sign of its own" "$(arrow 48 120)" "→"
seed 120 20 47 10 48;             ok "no figure from 30 minutes ago" "$(arrow 49 120)" "→"
rm -f "$D/.rate_5h_samples";      ok "no samples yet" "$(arrow 49 120)" "→"
ok "the first look leaves a sample" "$(wc -l < "$D/.rate_5h_samples" | tr -d ' ')" 1
arrow 49 120 >/dev/null; ok "not a second one within the minute" "$(wc -l < "$D/.rate_5h_samples" | tr -d ' ')" 1
n=$(date +%s); echo "$((n - 2400)) $((n - 600)) 90" > "$D/.rate_5h_samples"; ok "samples of the last window do not count" "$(arrow 49 120)" "→"
printf 'x y z\n\n12\n' > "$D/.rate_5h_samples"; ok "a broken file does no harm" "$(arrow 49 120)" "→"
seed 120 90 10 31 20 1 48; ok "an idle session's old figure is no slowdown" "$(arrow 20 120)" "→"
seed 120 90 26 60 33 45 40 31 44 10 46; arrow 49 120 >/dev/null; ok "old samples go, the newest before the half hour stays" "$(wc -l < "$D/.rate_5h_samples" | tr -d ' ')" 3
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
