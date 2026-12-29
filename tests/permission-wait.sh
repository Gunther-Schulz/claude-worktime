#!/usr/bin/env bash
# The log notes where Claude Code starts waiting for you: a permission dialog, a
# question, a plan to approve. install.sh writes the hook, also into an earlier
# installation. Made-up HOME.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${CW_SCRIPT:-$ROOT/claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_WORKTIME_DATA CLAUDE_WORKTIME_CONFIG XDG_CONFIG_HOME XDG_DATA_HOME CLAUDE_DIR CLAUDE_CONFIG_DIR
export HOME="$TMP/home"
mkdir -p "$HOME/.claude/"
fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
hook() { printf '{"session_id":"s","cwd":"/w/a","tool_name":"%s","tool_input":{}}\n' "$2" | "$SCRIPT" log "$1"; }
last() { tail -n 1 "$HOME/.local/share/claude-worktime/activity.jsonl" | jq -r .e; }
out=$(hook --permission Bash)
ok "a permission dialog is noted" "$(last)" wait
ok "the hook says nothing, so the dialog is not touched" "$out" ''
hook --tool-start AskUserQuestion; ok "a question to you is a wait" "$(last)" wait
hook --tool-start ExitPlanMode; ok "a plan to approve is a wait" "$(last)" wait
hook --tool-start Bash; ok "another tool is not" "$(last)" tool_start
# a large file to write comes with the call: the hook has 2 seconds
{ printf '{"session_id":"big","cwd":"/w/a","tool_name":"Write","tool_input":{"content":"'; head -c 300000 /dev/zero | tr '\0' x; printf '"}}\n'; } > "$TMP/big"
a=$(date +%s); "$SCRIPT" log --tool-start < "$TMP/big"; b=$(date +%s)
ok "a large tool input is logged in time" "$(last) $(( b - a < 2 ))" 'tool_start 1'
hooks() { jq -r "[.hooks.PermissionRequest[]?.hooks[].command | select(contains(\"log --permission || true\"))] | length" "$HOME/.claude/settings.json"; }
(cd "$ROOT" && bash install.sh >/dev/null 2>&1)
ok "a new installation has the hook" "$(hooks)" 1
jq 'del(.hooks.PermissionRequest) | .hooks.PermissionRequest = [{"hooks":[{"type":"command","command":"other"}]}]' "$HOME/.claude/settings.json" > "$TMP/s" && cp "$TMP/s" "$HOME/.claude/settings.json"
(cd "$ROOT" && bash install.sh >/dev/null 2>&1); (cd "$ROOT" && bash install.sh >/dev/null 2>&1)
ok "an earlier installation gets it once" "$(hooks)" 1
ok "others' hooks stay" "$(jq -r '.hooks.PermissionRequest[0].hooks[0].command' "$HOME/.claude/settings.json")" other
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
