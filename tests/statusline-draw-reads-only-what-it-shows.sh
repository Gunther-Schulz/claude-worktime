#!/usr/bin/env bash
# A draw does no work for what is not shown: cold, cost and token records are not
# handed to jq, and the cost budget is added up only when {cost_budget} is on a line.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR CLAUDE_WORKTIME_CONFIG
export CLAUDE_WORKTIME_DATA="$TMP/data" XDG_CONFIG_HOME="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/data" "$TMP/config/claude-worktime" "$TMP/claude" "$TMP/bin"
now=$(date +%s)
: > "$TMP/data/.resummed"   # the once-only summing of old totals is not the draw
printf '%s\n' \
  '{"type":"cold","t":'"$now"',"s":"s","k":"pass","gap":1,"ctx":1,"cc":0,"cause":"x","mdl":"m"}' \
  '{"type":"cost","t":'"$now"',"p":"/tmp","s":"s","cost":1}' \
  '{"type":"tokens","t":'"$now"',"s":"s","cr":1,"cc":1,"ui":1,"out":1,"cst":1}' \
  '{"t":'"$now"',"p":"/tmp","s":"s","e":"prompt"}' > "$TMP/data/activity.jsonl"
# a jq that notes whether any of those records reached it
real=$(command -v jq)
cat > "$TMP/bin/jq" <<JQ
#!/usr/bin/env bash
last=; for a in "\$@"; do last=\$a; done
case "\$last" in
  */activity.jsonl) grep -q '^{"type":"\(cold\|cost\)"' "\$last" && echo seen >> "$TMP/seen"; exec "$real" "\$@" ;;
  *) tee "$TMP/in.\$\$" | "$real" "\$@"; rc=\${PIPESTATUS[1]}
     grep -q '^{"type":"\(cold\|cost\|tokens\)"' "$TMP/in.\$\$" && echo seen >> "$TMP/seen"; exit \$rc ;;
esac
JQ
chmod +x "$TMP/bin/jq"
fails=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
conf() { printf '%s\n' 'AUTO_ROTATE=false' 'USAGE_FETCH_INTERVAL=0' 'STATUSLINE_1="X"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' "GROUP_X=\"$1\"" > "$TMP/config/claude-worktime/config.sh"; }
draw() {
  printf '{"session_id":"s","cwd":"/tmp","rate_limits":{"five_hour":{"used_percentage":10,"resets_at":%s}},"context_window":{"used_percentage":1,"current_usage":{"cache_creation_input_tokens":5,"cache_read_input_tokens":5}}}\n' "$(( $(date +%s) + 9000 ))" | PATH="$TMP/bin:$PATH" "$SCRIPT" --statusline 2>/dev/null
}
conf 't={today_project}'; draw >/dev/null
ok "no cold, cost or token record reaches jq" "$(grep -c seen "$TMP/seen" 2>/dev/null || echo 0)" 0
ok "no budget is kept while it is not shown" "$([ -f "$TMP/data/.budget" ] && echo kept || echo none)" none
conf 'b={cost_budget}'; draw >/dev/null
ok "shown, it is added up" "$([ -f "$TMP/data/.budget" ] && echo kept || echo none)" kept
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
