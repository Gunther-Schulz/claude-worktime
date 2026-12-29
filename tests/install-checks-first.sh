#!/usr/bin/env bash
# install.sh checks the script before it replaces the installed one or writes a
# hook. Made-up HOME, a script that does not parse.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_WORKTIME_DATA CLAUDE_WORKTIME_CONFIG XDG_CONFIG_HOME XDG_DATA_HOME CLAUDE_DIR CLAUDE_CONFIG_DIR
fails=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
mkdir -p "$TMP/repo/docs" "$TMP/home/.local/bin" "$TMP/home/.claude"
cp "${CW_INSTALL:-$ROOT/install.sh}" "$TMP/repo/install.sh"; cp "$ROOT/config.sh" "$TMP/repo/"; cp "$ROOT/docs/cachebust-runbook.md" "$TMP/repo/docs/"
printf '#!/usr/bin/env bash\n)\n' > "$TMP/repo/claude-worktime.sh"
echo 'the old one' > "$TMP/home/.local/bin/claude-worktime"
echo '{"model":"x"}' > "$TMP/home/.claude/settings.json"
(cd "$TMP/repo" && HOME="$TMP/home" bash install.sh --statusline >"$TMP/out" 2>&1); rc=$?
ok "it stops with an error" "$rc" 1
ok "the installed script is kept" "$(cat "$TMP/home/.local/bin/claude-worktime")" "the old one"
ok "no hook and no statusline is written" "$(jq -c . "$TMP/home/.claude/settings.json")" '{"model":"x"}'
ok "it says so" "$(grep -c 'nothing was installed' "$TMP/out")" 1
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
