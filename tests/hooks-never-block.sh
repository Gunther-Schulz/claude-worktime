#!/usr/bin/env bash
# A hook that ends with 2 makes Claude Code block the prompt or the tool call. A
# fault in the script, a syntax error too, must never do that: for a new
# installation and for one whose hooks were written earlier.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }

# the script itself, broken near its end
{ cat "${CW_SCRIPT:-$ROOT/claude-worktime.sh}"; printf '\n)\n'; } > "$TMP/broken.sh"
echo '{}' | CLAUDE_WORKTIME_DATA="$TMP/d" CLAUDE_WORKTIME_CONFIG="$TMP/c" bash "$TMP/broken.sh" log --prompt >/dev/null 2>&1
ok "a syntax error further down: the hook still ends with 0" "$?" 0

unset CLAUDE_WORKTIME_DATA CLAUDE_WORKTIME_CONFIG XDG_CONFIG_HOME XDG_DATA_HOME CLAUDE_DIR CLAUDE_CONFIG_DIR
inst() { (cd "$ROOT" && HOME="$TMP/$1" ./install.sh >/dev/null 2>&1); }
cmds() { jq -r '.hooks[][].hooks[].command | select(contains("claude-worktime"))' "$TMP/$1/.claude/settings.json"; }
run_broken() { # the installed hook commands, over a script that cannot start
  printf '#!/usr/bin/env bash\n)\n' > "$TMP/$1/.local/bin/claude-worktime"
  local c worst=0; while IFS= read -r c; do sh -c "$c" </dev/null >/dev/null 2>&1 || worst=$?; done < <(cmds "$1"); echo "$worst"
}
mkdir -p "$TMP/new"; inst new
ok "new installation: seven hooks" "$(cmds new | grep -c .)" 7
ok "new installation: none can end with anything but 0" "$(run_broken new)" 0

mkdir -p "$TMP/old/.claude"
o="$TMP/old/.local/bin/claude-worktime"
jq -n --arg cw "$o" '{hooks: {SessionStart: [{hooks: [{type: "command", command: ($cw + " log --start"), timeout: 5}]}],
  PreToolUse: [{matcher: "X", hooks: [{type: "command", command: "other-tool"}]}, {hooks: [{type: "command", command: ("A=1 " + $cw + " log --tool-start"), timeout: 9}]}]}}' > "$TMP/old/.claude/settings.json"
inst old; inst old
ok "earlier hooks get it once, the rest stays" \
  "$(jq -r '[.hooks.PreToolUse[].hooks[] | .command, .timeout] | join(",")' "$TMP/old/.claude/settings.json")" \
  "other-tool,,A=1 $o log --tool-start || true,9"
ok "earlier installation: none can end with anything but 0" "$(run_broken old)" 0
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
