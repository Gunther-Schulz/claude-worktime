#!/usr/bin/env bash
# The login token never stands in a process's arguments: both calls of the usage
# endpoint hand it over on standard input. Made-up token, a stand-in for curl.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SCRIPT="${CW_SCRIPT:-./claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_SESSIONS_DIR CLAUDE_WORKTIME_CONFIG
export CLAUDE_WORKTIME_DATA="$TMP/data" XDG_CONFIG_HOME="$TMP/config" CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$TMP/data" "$TMP/config/claude-worktime" "$TMP/claude" "$TMP/bin"
printf '{"claudeAiOauth":{"accessToken":"made-up-token-123"}}\n' > "$TMP/claude/.credentials.json"
: > "$TMP/data/activity.jsonl"
printf '%s\n' 'AUTO_ROTATE=false' 'STATUSLINE_1="RATE_SCOPED"' 'STATUSLINE_2=""' 'STATUSLINE_3=""' > "$TMP/config/claude-worktime/config.sh"
# first call gets no answer, so the second one (past the proxy) runs too
cat > "$TMP/bin/curl" <<CURL
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$TMP/args"
cat >> "$TMP/stdin"
exit 22
CURL
chmod +x "$TMP/bin/curl"
printf '{"session_id":"s","cwd":"/tmp"}\n' | PATH="$TMP/bin:$PATH" HTTPS_PROXY=http://127.0.0.1:9 "$SCRIPT" --statusline >/dev/null 2>&1
i=0; while [ "$(grep -c . "$TMP/args" 2>/dev/null)" != 2 ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
fails=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
ok "both calls were made" "$(grep -c . "$TMP/args")" 2
ok "no argument carries the token" "$(grep -c made-up-token "$TMP/args")" 0
ok "both got it on standard input" "$(grep -o 'Authorization: Bearer made-up-token-123' "$TMP/stdin" | grep -c .)" 2
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
