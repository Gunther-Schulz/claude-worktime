#!/usr/bin/env bash
# Cost records outlive a rotation; --summary without a date counts rotated days;
# --since refuses what is no date; old per-session state is removed; hook input
# with a space after the colon is read. Made-up data.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR
export CLAUDE_WORKTIME_DATA="$TMP/data" CLAUDE_WORKTIME_CONFIG="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/data" "$TMP/config" "$TMP/claude"
: > "$TMP/config/config.sh"
old=$(( $(date +%s) - 172800 ))
{ printf '{"t":%d,"p":"/w/a","s":"o","e":"prompt"}\n{"t":%d,"p":"/w/a","s":"o","e":"response"}\n' "$old" "$(( old + 3600 ))"
  printf '{"type":"cost","t":%d,"p":"/w/a","s":"o","cost":%s}\n' "$old" 1 "$(( old + 3600 ))" 3; } > "$TMP/data/activity.jsonl"
touch -t 202001010000 "$TMP/data/.token_prev_gone"
fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
"$SCRIPT" --rotate >/dev/null 2>&1
ok "cost records are archived with their day" "$(cat "$TMP/data"/activity-*.jsonl 2>/dev/null | grep -c '"type":"cost"')" 2
ok "--cost over more than today" "$("$SCRIPT" --cost --since 2020-01-01 2>&1 | grep Total)" '*2.00'
ok "--summary without a date counts the rotated day" "$("$SCRIPT" --summary 2>&1)" '*1h 0min*'
ok "--session does not read cost records as work" "$("$SCRIPT" --session o --raw 2>&1 | jq -r .active)" 3600
"$SCRIPT" --since gestern >"$TMP/out" 2>&1; rc=$?
ok "--since with no date is refused" "$rc $(cat "$TMP/out")" '2 *not a date: gestern'
ok "state of a long gone session is removed" "$([ -f "$TMP/data/.token_prev_gone" ] && echo there || echo gone)" gone
printf '{"session_id": "spaced", "cwd": "/w/a"}\n' | "$SCRIPT" log --tool-start >/dev/null 2>&1
ok "a space after the colon" "$(tail -n 1 "$TMP/data/activity.jsonl")" '*"p":"/w/a","s":"spaced"*'
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
