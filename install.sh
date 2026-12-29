#!/usr/bin/env bash
# Install claude-worktime hooks and script for Claude Code
#
# Platform: Linux primary; macOS supported with vanilla system bash 3.2.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/Gunther-Schulz/claude-worktime/main/install.sh | bash
#   # or
#   git clone https://github.com/Gunther-Schulz/claude-worktime.git && cd claude-worktime && ./install.sh
#
# Options:
#   --force         Overwrite existing hooks
#   --statusline    Enable statusline display

set -euo pipefail

# Portability: GNU `sed -i` takes no arg, BSD requires ''.
if [[ ${OSTYPE:-} == darwin* ]]; then
    _sedi() { sed -i '' "$@"; }
else
    _sedi() { sed -i "$@"; }
fi

BIN_DIR="${HOME}/.local/bin"
CLAUDE_DIR="${CLAUDE_DIR:-${HOME}/.claude}"
SETTINGS="${CLAUDE_DIR}/settings.json"
SCRIPT_NAME="claude-worktime"
SCRIPT_URL="https://raw.githubusercontent.com/Gunther-Schulz/claude-worktime/main/claude-worktime.sh"
CONFIG_URL="https://raw.githubusercontent.com/Gunther-Schulz/claude-worktime/main/config.sh"
RUNBOOK_URL="https://raw.githubusercontent.com/Gunther-Schulz/claude-worktime/main/docs/cachebust-runbook.md"

# XDG paths
CONFIGDIR="${CLAUDE_WORKTIME_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/claude-worktime}"
DATADIR="${CLAUDE_WORKTIME_DATA:-${XDG_DATA_HOME:-$HOME/.local/share}/claude-worktime}"

ENABLE_STATUSLINE=false
FORCE=false

for arg in "$@"; do
    case "$arg" in
        --statusline) ENABLE_STATUSLINE=true ;;
        --force) FORCE=true ;;
    esac
done

echo "Installing claude-worktime..."

mkdir -p "$BIN_DIR" "$CONFIGDIR" "$DATADIR" "$CLAUDE_DIR"

# Check for jq
if ! command -v jq &>/dev/null; then
    echo "Error: jq is required. Install with your package manager."
    echo "  apt: sudo apt install jq  |  brew: brew install jq  |  pacman: sudo pacman -S jq"
    exit 1
fi

# Install the script, after checking it: a script that does not run on this
# machine must neither replace a working one nor get hooks that call it.
NEW="$(mktemp)"
trap 'rm -f "$NEW"' EXIT
if [ -f "claude-worktime.sh" ]; then
    cp "claude-worktime.sh" "$NEW"
else
    curl -fsSL "$SCRIPT_URL" -o "$NEW"
fi
if ! bash -n "$NEW" || ! bash "$NEW" --check; then
    echo "Error: the script does not run with this bash ($(command -v bash)); nothing was installed."
    echo "Please report it: https://github.com/Gunther-Schulz/claude-worktime/issues"
    exit 1
fi
cp "$NEW" "$BIN_DIR/$SCRIPT_NAME"
chmod +x "$BIN_DIR/$SCRIPT_NAME"
echo "  Installed $BIN_DIR/$SCRIPT_NAME"

# Install default config (don't overwrite existing)
if [ ! -f "$CONFIGDIR/config.sh" ]; then
    if [ -f "config.sh" ]; then
        cp "config.sh" "$CONFIGDIR/config.sh"
    else
        curl -fsSL "$CONFIG_URL" -o "$CONFIGDIR/config.sh"
    fi
    echo "  Installed default config at $CONFIGDIR/config.sh"
else
    echo "  Config already exists at $CONFIGDIR/config.sh (kept)"
fi

# Install the cache-bust investigation runbook — the ❄ hit notification
# points here. Always refreshed (like the script itself), not preserved
# like config.sh: it's documentation, not user state to protect from
# overwrite.
if [ -f "docs/cachebust-runbook.md" ] && [ "docs/cachebust-runbook.md" -ef "$CLAUDE_DIR/cachebust-runbook.md" ]; then
    echo "  Runbook already linked to this repo at $CLAUDE_DIR/cachebust-runbook.md (left in place)"
elif [ -f "docs/cachebust-runbook.md" ]; then
    cp "docs/cachebust-runbook.md" "$CLAUDE_DIR/cachebust-runbook.md"
    echo "  Installed cache-bust runbook at $CLAUDE_DIR/cachebust-runbook.md"
else
    curl -fsSL "$RUNBOOK_URL" -o "$CLAUDE_DIR/cachebust-runbook.md"
    echo "  Installed cache-bust runbook at $CLAUDE_DIR/cachebust-runbook.md"
fi

# Check PATH
if ! echo "$PATH" | tr ':' '\n' | grep -q "$BIN_DIR"; then
    echo "  Note: $BIN_DIR is not on your PATH."
    echo "  Add to your shell profile: export PATH=\"\$HOME/.local/bin:\$PATH\""
fi

# Create settings.json if it doesn't exist
[ ! -f "$SETTINGS" ] && echo '{}' > "$SETTINGS"

# Remove old CLAUDE.md section (no longer used)
CLAUDE_MD="${CLAUDE_DIR}/CLAUDE.md"
MARKER_START="<!-- claude-worktime:start -->"
if [ -f "$CLAUDE_MD" ] && grep -q "$MARKER_START" "$CLAUDE_MD"; then
    awk -v start="$MARKER_START" '
        $0 == start { skip=1; next }
        skip && /^<!-- claude-worktime:end -->/ { skip=0; next }
        !skip { print }
    ' "$CLAUDE_MD" > "${CLAUDE_MD}.tmp" && mv "${CLAUDE_MD}.tmp" "$CLAUDE_MD"
    # Remove trailing blank lines left behind
    _sedi -e :a -e '/^\n*$/{$d;N;ba' -e '}' "$CLAUDE_MD" 2>/dev/null || true
    echo "  Removed old claude-worktime section from CLAUDE.md"
fi

# Hook commands
CW="${BIN_DIR}/${SCRIPT_NAME}"

# Append hooks — remove any existing worktime hooks first, then add fresh ones.
# This preserves hooks from other tools (unlike the old approach that overwrote entire events).
if $FORCE || ! jq -e '.hooks.SessionStart[]? | select(.hooks[0].command | contains("claude-worktime"))' "$SETTINGS" &>/dev/null; then
    jq --arg cw "$CW" '
      # Ensure .hooks exists so the |= update below has something to walk
      .hooks //= {} |
      # Remove existing worktime hooks from all events
      .hooks |= with_entries(
        .value |= map(select((.hooks[0].command // "") | contains("claude-worktime") | not))
      ) |
      # Append fresh worktime hooks
      .hooks.SessionStart += [{"hooks": [{"type": "command", "command": ($cw + " log --start || true"), "timeout": 5}]}] |
      .hooks.UserPromptSubmit += [{"hooks": [{"type": "command", "command": ($cw + " log --prompt || true"), "timeout": 2}]}] |
      .hooks.PreToolUse += [{"hooks": [{"type": "command", "command": ($cw + " log --tool-start || true"), "timeout": 2}]}] |
      .hooks.PostToolUse += [{"hooks": [{"type": "command", "command": ($cw + " log --tool-end || true"), "timeout": 2}]}] |
      .hooks.PermissionRequest += [{"hooks": [{"type": "command", "command": ($cw + " log --permission || true"), "timeout": 2}]}] |
      .hooks.Stop += [{"hooks": [{"type": "command", "command": ($cw + " log --response || true"), "timeout": 2}]}] |
      .hooks.StopFailure += [{"hooks": [{"type": "command", "command": ($cw + " log --response || true"), "timeout": 2}]}]
    ' "$SETTINGS" > "${SETTINGS}.tmp" && cp "${SETTINGS}.tmp" "$SETTINGS" && rm -f "${SETTINGS}.tmp"
    echo "  Added hooks (SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, PermissionRequest, Stop, StopFailure)"
else
    echo "  Hooks already exist (use --force to overwrite)"
fi

# An earlier installation has no hook for the permission dialog
if ! jq -e '[.hooks.PermissionRequest[]?.hooks[]?.command // ""] | any(contains("claude-worktime"))' "$SETTINGS" &>/dev/null; then
    jq --arg cw "$CW" '.hooks.PermissionRequest += [{"hooks": [{"type": "command", "command": ($cw + " log --permission || true"), "timeout": 2}]}]' \
        "$SETTINGS" > "${SETTINGS}.tmp" && cp "${SETTINGS}.tmp" "$SETTINGS" && rm -f "${SETTINGS}.tmp"
    echo "  Added the PermissionRequest hook"
fi

# Hooks of an earlier installation lack "|| true": a script that fails to start
# would block prompts and tool calls. Nothing else in them is changed.
jq 'if .hooks then .hooks |= with_entries(.value |= map(
      if .hooks then .hooks |= map(
        if (.command // "") | (contains("claude-worktime") and contains(" log --") and (endswith("|| true") | not))
        then .command += " || true" else . end)
      else . end))
    else . end' "$SETTINGS" > "${SETTINGS}.tmp"
if [ "$(jq -S . "$SETTINGS")" != "$(jq -S . "${SETTINGS}.tmp")" ]; then
    cp "${SETTINGS}.tmp" "$SETTINGS"
    echo "  Updated the hooks: they can no longer block Claude Code"
fi
rm -f "${SETTINGS}.tmp"

# Statusline
if $ENABLE_STATUSLINE; then
    jq --arg cmd "${CW} --statusline" \
        '.statusLine = {"type": "command", "command": $cmd}' \
        "$SETTINGS" > "${SETTINGS}.tmp" && cp "${SETTINGS}.tmp" "$SETTINGS" && rm -f "${SETTINGS}.tmp"
    echo "  Enabled statusline"
fi

echo ""
echo "Done! Restart Claude Code to activate."
echo ""
echo "Config: $CONFIGDIR/config.sh"
echo "Data:   $DATADIR/"
echo ""
echo "Recommended: enable the cold guard — uncomment CACHE_GUARD_TTL=3600 in"
echo "the config. It warns before an idle gap forces a full-context rewrite."
echo "Off by default because it blocks a prompt rather than just informing you."
echo ""
echo "Usage:"
echo "  claude-worktime              # current session"
echo "  claude-worktime --today      # today's total"
echo "  claude-worktime --summary    # per-project breakdown"
if ! $ENABLE_STATUSLINE; then
    echo ""
    echo "Tip: Re-run with --statusline to show time in the status bar"
fi
