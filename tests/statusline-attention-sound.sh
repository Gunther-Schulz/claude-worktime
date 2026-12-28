#!/usr/bin/env bash
# One sound for one wait: not again at a redraw, not once per terminal, none when
# switched off or for a wait under the limit, and the line itself unchanged.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="$PWD/claude-worktime.sh"
TMP="$(mktemp -d)" || exit 1
sleep 300 & A=$!
sleep 300 & B=$!
trap 'kill $A $B 2>/dev/null; wait $A $B 2>/dev/null; rm -rf "$TMP"' EXIT

unset CLAUDE_WORKTIME_DATA CLAUDE_WORKTIME_CONFIG
export XDG_DATA_HOME="$TMP/data" XDG_CONFIG_HOME="$TMP/config" CLAUDE_SESSIONS_DIR="$TMP/s"
DATADIR="$XDG_DATA_HOME/claude-worktime"
CFG="$XDG_CONFIG_HOME/claude-worktime/config.sh"
mkdir -p "$DATADIR" "${CFG%/*}" "$TMP/s" "$TMP/bin"
printf '{"t":%d,"p":"/tmp/x","b":"","s":"one","e":"prompt"}\n' "$(( $(date +%s) - 90000 ))" > "$DATADIR/activity.jsonl"
# A player that writes a line instead of playing. It stands first on PATH.
printf '#!/bin/sh\necho "$1" >> "%s/heard"\n' "$TMP" > "$TMP/bin/paplay"; chmod +x "$TMP/bin/paplay"
export PATH="$TMP/bin:$PATH"
: > "$TMP/tone"; : > "$TMP/heard"

config() { cat > "$CFG" <<EOC
AUTO_ROTATE=false
COLD_NOTIFY=false
USAGE_FETCH_INTERVAL=0
STATUSLINE_1="ATTENTION"
STATUSLINE_2=""
STATUSLINE_3=""
ATTENTION_SOUND_FILE="$TMP/tone"
$1
EOC
}
NOW=$(( $(date +%s) * 1000 ))
waits() { printf '{"pid":%d,"name":"n%d","status":"waiting","statusUpdatedAt":%d}' "$1" "$1" "$(( NOW - $2 * 1000 ))" > "$TMP/s/$1.json"; }
draw() { printf '{"session_id":"one","cwd":"/tmp"}' | "$SCRIPT" --statusline 2>&1; }
fails=0
heard() { # what expected
  sleep 0.4; local n; n=$(wc -l < "$TMP/heard"); n=$(( n ))
  if [ "$n" = "$2" ]; then echo "  ok   $1"; else echo "  FAIL $1: heard $n, expected $2"; fails=$((fails + 1)); fi
}

config ""; waits $A 900
quiet="$(draw)"; heard "off by default" 0
config "ATTENTION_SOUND=true"
loud="$(draw)"; heard "a wait rings" 1
[ -n "$quiet" ] && [ "$quiet" = "$loud" ] && echo "  ok   the line is the same" || { echo "  FAIL the line changed: $quiet | $loud"; fails=$((fails + 1)); }
draw >/dev/null; draw >/dev/null; heard "a redraw does not ring again" 1

waits $B 5; draw >/dev/null; heard "a wait under the limit is silent" 1
waits $B 60
drawn=()
for _ in 1 2 3 4 5 6 7 8; do draw >/dev/null & drawn+=($!); done; wait "${drawn[@]}"
heard "eight terminals at once ring once" 2

# Each terminal leaves out its own session. They must not undo each other's claim.
mkdir "$TMP/sa" "$TMP/sb"; cp "$TMP/s/$A.json" "$TMP/sa/"; cp "$TMP/s/$B.json" "$TMP/sb/"
for _ in 1 2 3; do CLAUDE_SESSIONS_DIR="$TMP/sa" draw >/dev/null; CLAUDE_SESSIONS_DIR="$TMP/sb" draw >/dev/null; done
heard "two waiting sessions do not ring in turns" 2

waits $A 40; draw >/dev/null; heard "the same session waiting anew rings" 3
claims=("$DATADIR"/.rang_*); [ "${#claims[@]}" = 2 ] && echo "  ok   the old claim is gone" || { echo "  FAIL claims pile up"; fails=$((fails + 1)); }

"$SCRIPT" --sound off >/dev/null; waits $A 50; draw >/dev/null; heard "switched off by the command, against the config" 3
"$SCRIPT" --sound on >/dev/null; config "ATTENTION_SOUND=false"; draw >/dev/null; heard "switched on by the command, against the config" 4
"$SCRIPT" --sound loud >/dev/null 2>&1; [ $? = 2 ] && echo "  ok   a wrong word is refused" || { echo "  FAIL a wrong word is taken"; fails=$((fails + 1)); }

config 'ATTENTION_SOUND_FILE="/not/there"'; waits $A 70
out="$(draw)"; case "$out" in *"n$A 1m"*) echo "  ok   without a sound file the line stands" ;; *) echo "  FAIL no line: $out"; fails=$((fails + 1)) ;; esac
heard "and nothing plays" 4

[ "$fails" -eq 0 ] && { echo "statusline-attention-sound: all checks passed"; exit 0; }
echo "statusline-attention-sound: $fails check(s) failed"; exit 1
