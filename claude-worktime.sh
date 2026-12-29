#!/usr/bin/env bash
# claude-worktime — track active working time in Claude Code sessions
#
# Platform support: Linux is the primary target (GNU coreutils, bash 4+).
# macOS is supported as a second-class target with vanilla system bash 3.2;
# bash 4+ idioms (mapfile, ${var,,}) are polyfilled in the macOS compat
# layer below. All OS-conditional code lives there; the rest of the file
# is pure Linux bash 4.
#
# JSONL log: {"t":TS,"p":"/path","b":"branch","s":"session-id","e":"EVENT"}
# Event types: start, prompt, tool_start, tool_end, response, wait, auto
#
# Active time: a gap is idle when the user had the ball (prev event was response/start)
# and the gap exceeds PAUSE_THRESHOLD, when Claude Code waits for an answer (wait), or
# when a silence is too long to be work (SILENT_WORK_MAX). See "stretches".
# Presence: prompt-to-prompt spans exceeding threshold = user was away.
#
# Known limitation: Claude Code hooks fire ~93% of the time. Missed events don't
# affect total active time but can skew the Claude/You breakdown by a few percent.
# Mitigation option: supplement hooks with transcript file mtime polling. Claude Code
# writes to ~/.claude/projects/{path-hash}/{session}.jsonl — checking its mtime
# detects activity even when hooks don't fire. See cyanglee/Kilok for this approach.
# This would add a heartbeat entry in the statusline command when mtime is recent
# but no hook event has fired recently.
#
# Usage:
#   claude-worktime log [--EVENT]           # append entry (called by hooks, reads stdin)
#   claude-worktime                         # current session stats
#   claude-worktime --today                 # today's total
#   claude-worktime --week                  # this week
#   claude-worktime --since 2026-03-25      # since a date
#   claude-worktime --filter PATH           # filter by project path
#   claude-worktime --branch BRANCH         # filter by git branch
#   claude-worktime --session ID             # stats for a specific session
#   claude-worktime --breakdown [--today]   # phase breakdown (Claude/You)
#   claude-worktime --gaps [--today]        # gap distribution (tune threshold)
#   claude-worktime --cost [--today]        # cost analysis
#   claude-worktime --cold [--today] [--all]  # cold-cache rewrites (❄ history;
#                                             # --all adds compact/resume cost)
#   claude-worktime --summary [--today]     # per-project breakdown
#   claude-worktime --csv [--today]         # export as CSV
#   claude-worktime --statusline            # compact for status bar (reads stdin)
#   claude-worktime --rotate                # archive old entries
#   claude-worktime --check                 # verify dependencies and the settings file
#   claude-worktime --debug                 # full diagnostic info
#   claude-worktime --doctor                # verdicts over the ledger's own health
#   claude-worktime --repair                # remove corrupt log lines
#   claude-worktime --restore-sums          # undo the one-time summing anew
#   claude-worktime --sound [on|off|test]   # sound when another session waits for you
#   claude-worktime --raw                   # JSON output (any mode)

# A hook must end with 0, whatever goes wrong: exit 2 makes Claude Code block the
# prompt or the tool call. Set before anything else, so that it also covers a
# syntax error further down (bash reads the script as it goes). The cold guard
# blocks by what it prints, not by its exit status.
if [ "${1:-}" = log ]; then trap 'exit 0' EXIT; fi

set -euo pipefail
# Bash 5.2+ reads an unquoted `&` in a ${var//pattern/replacement} replacement
# as "the matched text", so the token substitution rendered a value containing
# "&" with the {token} name spliced in ("fix {agents} test"). No replacement in
# this script means that; older bash has no such option.
shopt -u patsub_replacement 2>/dev/null || true
export LC_ALL=C

# ============================================================
# macOS compatibility layer — Linux is the canonical target.
#
# The rest of this file is pure Linux code: bash 4+ syntax,
# GNU coreutils, no OS branches. Linux runtime path never
# touches the macOS conditionals — the check fires once at
# load time and locks the function bodies.
#
# macOS default target: vanilla system bash 3.2 + BSD utilities.
# All compatibility work for macOS lives in this section only.
# Anywhere else in the file, write canonical Linux bash 4.
# ============================================================
if [[ ${OSTYPE:-} == darwin* ]]; then
    _CW_IS_DARWIN=1

    # In-place sed: GNU takes no arg, BSD requires an explicit ''.
    _sedi() { sed -i '' "$@"; }

    # Reverse line order: GNU has tac; BSD ships tail -r.
    _tac() { tail -r; }

    # Lowercase: bash 4's ${var,,} doesn't exist in 3.2; tr fallback.
    _lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
    _lower_v() { _V=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]'); }

    # File mtime as epoch seconds: BSD stat syntax.
    _mtime_v() { _V=$(stat -f %m "$1" 2>/dev/null || echo 0); }

    # Millisecond epoch: BSD date lacks %N. Use python3 if present,
    # else seconds-resolution. Only used for --debug perf timer.
    if command -v python3 &>/dev/null; then
        _epoch_ms() { python3 -c 'import time; print(int(time.time()*1000))'; }
    else
        _epoch_ms() { echo $(( $(date +%s) * 1000 )); }
    fi

    # bash 3.2 polyfill for `mapfile -t VAR < <(cmd)`. Defined as a
    # function literally named `mapfile` so call sites stay literal;
    # bash resolves functions before built-ins. On Linux this function
    # is not defined and the bash 4 built-in is used directly — zero
    # cost to the Linux path.
    if ! type -t mapfile &>/dev/null; then
        mapfile() {
            local _name _line _arr=()
            # Consume flags; we only need to honor -t (strip trailing newline,
            # which `read -r` already does). Accept and ignore other -X flags.
            while [[ ${1:-} == -* ]]; do
                case $1 in
                    --) shift; break ;;
                    *) shift ;;
                esac
            done
            _name=${1:?mapfile: variable name required}
            # `|| [ -n "$_line" ]` catches the final line when input lacks a
            # trailing newline (read returns non-zero but $_line is set).
            while IFS= read -r _line || [ -n "$_line" ]; do _arr+=("$_line"); done
            eval "$_name=(\"\${_arr[@]}\")"
        }
    fi
else
    _CW_IS_DARWIN=0
    _sedi() { sed -i "$@"; }
    _tac() { tac; }
    # `eval` defers parsing of bash 4's ${v,,} so bash 3.2 (macOS) never
    # encounters it at script-load time — even though only the Darwin
    # branch executes there.
    eval '_lower() { local v=$1; printf "%s" "${v,,}"; }'
    # Variable-setting lowercase — no subshell on the statusline hot path.
    eval '_lower_v() { _V=${1,,}; }'

    # File mtime as epoch seconds (GNU stat).
    _mtime_v() { _V=$(stat -c %Y "$1" 2>/dev/null || echo 0); }

    # bash 5 has $EPOCHREALTIME (seconds.microseconds, no fork).
    # Older bash 4 falls back to GNU date +%s%N.
    if [[ ${EPOCHREALTIME:-} == *.* ]]; then
        _epoch_ms() { local r=${EPOCHREALTIME%.*}${EPOCHREALTIME#*.}; echo "${r:0:13}"; }
    else
        _epoch_ms() { echo $(( $(date +%s%N) / 1000000 )); }
    fi

fi
# ============================================================
# End of macOS compatibility layer.
# ============================================================

# Rate-limit group glyphs (platform-independent).
#   5h: U+29D7 ⧗ BLACK HOURGLASS — a short-window "time" mark, EAW=Neutral
#       (one cell everywhere) so it sits tight against the digit with no
#       de-crowding space: "⧗30%".
#   7d: U+2790 ➐ DINGBAT-7. Was U+2466 ⑦, which renders as tofu in several
#       common macOS monospace fonts; ➐ renders cleanly on both Linux and
#       macOS, so it replaces the old per-platform ⑦/➐ split with one glyph.
#       Trailing space de-crowds the digit.
_CW_GLYPH_5H="⧗"
_CW_GLYPH_7D="➐ "

# Paths: env vars > XDG spec > defaults
CONFIGDIR="${CLAUDE_WORKTIME_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/claude-worktime}"
CONFIGFILE="${CONFIGDIR}/config.sh"
DATADIR="${CLAUDE_WORKTIME_DATA:-${XDG_DATA_HOME:-$HOME/.local/share}/claude-worktime}"
# Claude Code's live-session registry: one <pid>.json per running session,
# carrying that session's peer `name` — the address other sessions reach it by.
# Undocumented internal format, so every read of it fails soft (see {peer_name}).
CLAUDE_SESSIONS_DIR="${CLAUDE_SESSIONS_DIR:-$HOME/.claude/sessions}"

# --- Defaults (overridden by config.sh) ---
PAUSE_THRESHOLD=900
# The longest silence a finished tool or answer still counts as work. Longer ones
# are mostly a machine asleep or a question left open over night, which the log
# cannot tell from work.
SILENT_WORK_MAX=7200
CLAUDE_CREDIT=0          # seconds of Claude response time credited as "user watching"
                         # 0 = auto (PAUSE_THRESHOLD / 3, ~5min at default 15min threshold)
HOME_ORG=""              # drop this leading "org/" from {project} (e.g. your code-host user dir); empty = keep full label
PROJECT_GIT_ANCHOR=false # anchor {project} to the git repo root so subdirs/worktrees show the repo
GROUP_PROJECT="{project} ({git})"
GROUP_TODAY="{status} today {today_project} 🤖{today_claude} 👤{today_you}"
GROUP_TOTAL="total {project_total}"
GROUP_TIMELINE="{today_start} {timeline} {today_now}"
GROUP_BREAKS="{since_break} {last_break}"
GROUP_RATE_5H="${_CW_GLYPH_5H}{rate_5h} ↻{rate_5h_reset} {rate_5h_proj}"
GROUP_RATE_7D="${_CW_GLYPH_7D}{rate_7d} ↻{rate_7d_day} {rate_7d_proj}"
GROUP_RATE_SCOPED="{rate_7d_scoped_name} {rate_7d_scoped} {rate_7d_scoped_proj}"
GROUP_CONTEXT="ctx {context}"
GROUP_COMPACTED="compacted {compacted} ago"
GROUP_COLD="{cold}"
GROUP_MODEL="{model}"
GROUP_SESSION_NAME="{session_name}"
# {session_name} and {peer_name} are cut to SESSION_NAME_MAX characters (an
# auto-named session carries its first prompt as its name); 0 keeps them whole.
SESSION_NAME_MAX=24
# Two ways to keep the line to what is unusual. SCOPED_HIDE_ZERO hides the
# model-scoped weekly limit while nothing of it is used. COLD_HIDE_CAUSES is a
# space-separated list of causes whose rewrite is not shown as ❄ (for example
# "compact auto-compact", which are planned and have {compacted}); --cold
# still lists them.
SCOPED_HIDE_ZERO=false
COLD_HIDE_CAUSES=""
GROUP_EFFORT="{effort}"
GROUP_PEER="{peer_name}"
GROUP_AGENTS="agents {agents}"
# {agents}: subagents of this session that are working now. Nothing whose
# newest log record is older than AGENTS_WINDOW_SECS is shown (a killed agent's
# log is never marked finished, so a ghost must age out); a busy agent quiet
# for AGENTS_QUIET_WARN_SECS or longer is flagged ⚠; at most AGENTS_MAX_SHOWN
# busy agents are named, the rest counted.
AGENTS_WINDOW_SECS=3600
AGENTS_QUIET_WARN_SECS=600
AGENTS_MAX_SHOWN=3
GROUP_ATTENTION="{attention}"
GROUP_ATTENTION_COLOR="yellow"
# {attention}: OTHER sessions on this machine that the harness reports as
# waiting for you, longest wait first. Nothing waiting under
# ATTENTION_MIN_SECS is shown — routine approvals clear in seconds, and a
# line that flickers on those is a line you learn to stop reading. At most
# ATTENTION_MAX_SHOWN are named, the rest counted. This session is never
# listed: if the terminal you are reading is the one waiting, you can see it.
ATTENTION_MIN_SECS=30
ATTENTION_MAX_SHOWN=3
# A sound, once per wait, when {attention} starts to name a session. Off unless
# switched on here or with `claude-worktime --sound on` (the command wins).
# ATTENTION_SOUND_FILE: empty = the first of ATTENTION_SOUNDS that exists.
ATTENTION_SOUND=false
ATTENTION_SOUND_FILE=""
# token_budget removed: weighted tokens only tracked main conversation,
# missing subagent costs (1.1-2.4x underestimate). Use {cost_budget} instead.
GROUP_TOKENS=""
GROUP_RATE_7D_COLOR="dark-gray"
GROUP_RATE_SCOPED_COLOR="dark-gray"
GROUP_CONTEXT_COLOR="dark-gray"
GROUP_COMPACTED_COLOR="dark-gray"
GROUP_BUDGET_COLOR="dark-gray"
GROUP_PEER_COLOR="dark-gray"
# ❄ self-colours (cyan fresh / gray stale) — "none" stops the group wrapper
# from repainting it, and its own group means the ` · ` divider is inserted
# automatically only when a cold rewrite exists.
GROUP_COLD_COLOR="none"
GROUP_DIVIDER=" · "
STATUSLINE_1="PROJECT TODAY TOTAL"
# ATTENTION leads line 2 so a waiting session is the first thing read there.
# Its group collapses to nothing when nobody is waiting, so the default line is
# byte-identical to before in the ordinary case. For a line of its OWN, put
# ATTENTION alone in a STATUSLINE_N — an all-empty line is not rendered at all,
# so that line simply appears when someone is waiting and is absent otherwise.
STATUSLINE_2="ATTENTION TIMELINE BREAKS AGENTS"
STATUSLINE_3="MODEL SESSION_NAME RATE_5H RATE_7D RATE_SCOPED CONTEXT COMPACTED COLD PEER"
# LINE4_CMD: a fourth statusline line rendered from YOUR OWN command's stdout
# instead of a built-in token — an extension point rather than a domain
# feature. Empty (unset) by default: no fourth line, output unchanged.
# When set, it runs per render via `bash -c`, in the same directory {project}
# is resolved from (the session's cwd; $HOME if that never resolved), wrapped
# in `timeout 1` when the `timeout` binary is present (stock macOS lacks it,
# so there it runs unguarded). Only the first stdout line is shown, stripped
# of surrounding whitespace. Fails open, unconditionally: unset, empty
# stdout, a nonzero exit, or a timeout all fall back to exactly today's
# three lines — never error text on the statusline. Caching is the
# command's own job, not this script's.
LINE4_CMD=""
# Per-model colors for {model}: comma list of "substring=color" pairs,
# matched case-insensitively against the model id and display name.
# First match wins; unmatched models keep the group color.
MODEL_COLORS="fable=pink,opus=cyan"
# Model-scoped weekly limit (e.g. Fable on Max plans) is NOT in the
# statusline stdin — it's fetched from the OAuth usage endpoint in the
# background and cached. Seconds between fetches; 0 disables entirely.
USAGE_FETCH_INTERVAL=60
# Max age of a CACHED usage figure that may still be displayed. Past this,
# the percentage renders as "?" instead of a number: a fetch that keeps
# failing (expired token, no network, API change) must never leave a stale
# number on screen looking current. Generous vs USAGE_FETCH_INTERVAL so a
# brief offline blip doesn't blank the display.
USAGE_STALE_MAX=900
COLOR_NORMAL="green"
COLOR_RATE_WARNING="yellow"
COLOR_RATE_CRITICAL="red"
STREAK_WARNING=5400    # 1.5h — work streak turns yellow
STREAK_CRITICAL=9000   # 2.5h — work streak turns red
# Context % color ramp: smooth gradient from green → yellow → orange → red
# By size, in thousand tokens: a session that compacts by itself meets no wall,
# but a big one costs more per message, wherever its limit is set.
# Below start: default color. Set to "" to disable ramp.
CTX_RAMP_START_K=200   # where the ramp begins (yellow from 3/7 of it on)
CTX_RAMP_END_K=900     # fully red at this size
# By percentage, where auto-compact is off or the size is not known.
CTX_RAMP_START=20      # where the ramp begins (yellow from 3/7 of it on)
CTX_RAMP_END=90        # fully red at this %
COLOR_TIMELINE_WORK="green"    # color for present slots
COLOR_TIMELINE_BREAK="green"   # color for away slots
COLOR_TIMELINE_ALONE="gray"    # color for the usage of slots you were away in
TIMELINE_USAGE=true            # bar height = share of the 5h limit used in the slot
# Timeline glyphs — single characters, must differ. Use non-ASCII block
# glyphs: the colorizer substitutes them inside an already-escaped string,
# so an ASCII glyph could match inside an ANSI sequence.
#   ■ □ square    ▪ ▫ small square (default)    █ ░ full cell    ▮ ▯ vertical bar
TIMELINE_CHAR_WORK="▪"
TIMELINE_CHAR_AWAY=""   # "" = · among the plain squares, blank among the usage bars
TIMELINE_SLOT=1200  # seconds per timeline block (1200=20min, 1800=30min, 3600=1h)
COLOR_DEFAULT="dark-gray"
RATE_7D_PROJ_MIN_DAYS=1
RATE_5H_TREND_POINTS=25  # ↘ or ↗ when the last 30 min lead this many points lower or higher than the mean
AUTO_ROTATE=true
ROTATE_INTERVAL=daily  # daily, weekly, monthly
GAP_BUCKETS="60,300,600,900,1800"  # seconds: 1m, 5m, 10m, 15m, 30m
# Cold-cache tracking: ❄<size> statusline token (last rewrite) + prompt guard.
# TTL basis: Claude Code requests a 1h prompt-cache TTL for main-thread
# requests and detects expiry itself by clock math — both hardcoded in the
# CLI, no API to query (see docs/cache-ttl-verification.md; re-verify after
# CLI updates).
CACHE_GUARD_TTL=0         # cold-guard warning: OFF by default (0). Set to the
                          # prompt-cache TTL in seconds (e.g. 3600) to enable —
                          # then it warns at 0.9× that, mirroring the CLI's own
                          # warmth test. The ❄ display is unaffected either way.
CACHE_GUARD_MIN_CTX=50000 # don't warn below this context size (tokens)
CACHE_GUARD_CLIPBOARD=true # on a block, copy the prompt to the system clipboard
                          # (wl-copy/pbcopy/xclip/xsel) so resending is paste +
                          # submit. Set false to leave the clipboard untouched.
COLD_MIN_CTX=0            # optional cosmetic floor: hide rewrites whose prior
                          # context was below this (0 = show all). Session-start
                          # is excluded structurally, not by this — see below.
COLD_FRESH_SECS=900      # the ❄ token shows in cyan for this long after a
                          # rewrite, then dims to gray so an old value recedes

# --- Reading the settings file ----------------------------------------------
# A slip in it must cost no more than the setting it stands in: the hooks read it
# too, and a script that dies here records nothing, without a word. A sound file is
# sourced as it is. If anything in it ends the script, up to where its values are
# used below, the trap starts the script again with the next, more careful reading:
#   whole  as one text, so an `if` or a value over several lines holds, going on
#          after a command that fails; if it is no bash (an open quote), without the
#          settings that are none by themselves. Only where it is certain which
#          lines to leave out; else at once the next.
#   lines  each NAME=value at the start of a line, by itself; the rest is left out.
#   skip   nothing of the file.
# _CONFIG_FAULT says where: "line 12 (PAUSE_THRESHOLD)"; "" = no fault.
_CONFIG_FAULT=""
_config_fault() { # each only once
    case ", $_CONFIG_FAULT, " in *", $1, "*) return 0 ;; esac
    _CONFIG_FAULT="${_CONFIG_FAULT:+$_CONFIG_FAULT, }$1"
}
_config_again() {
    exec 2>&7 7>&-
    local next=whole
    case "$_config_how" in whole) next=lines ;; lines) next=skip ;; esac
    _CW_CONFIG_HOW=$next exec "${BASH:-bash}" "$0" ${_config_args[@]+"${_config_args[@]}"}
}
_config_set='^[[:space:]]*((export|readonly|declare|typeset)[[:space:]]+(-[A-Za-z]+[[:space:]]+)*)?([A-Za-z_][A-Za-z0-9_]*)='
_config_gap='^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]+='
_config_name_v() { # line, its number -> _V: "line 12 (NAME)"
    _V="line $2"
    if [[ $1 =~ $_config_set ]]; then _V="$_V (${BASH_REMATCH[4]})"
    elif [[ $1 =~ $_config_gap ]]; then _V="$_V (${BASH_REMATCH[1]})"; fi
}
# Is $1 bash, by itself? Only parsed (as the body of a function), nothing runs.
_config_parses() { eval "_config_probe() {
$1
}"; }
_config_text_v() { # -> _ctext, _cbad (what was left out); 1 = not certain what to
    local _cl _cn=0 _cq _V=""
    _ctext=$(tr -d '\r' < "$CONFIGFILE"); _cbad=""
    printf '%s\n' "$_ctext" | "${BASH:-bash}" -n && return 0
    _ctext=""
    while IFS= read -r _cl <&5 || [ -n "$_cl" ]; do
        _cn=$(( _cn + 1 )); _cl="${_cl%$'\r'}"
        case "$_cl" in ''|'#'*) ;; *)
            if [[ $_cl =~ $_config_gap ]] || { [[ $_cl =~ $_config_set ]] && ! _config_parses "$_cl"; }; then
                _config_name_v "$_cl" "$_cn"; _cbad="${_cbad:+$_cbad, }$_V"; _cl=""
            elif ! _config_parses "$_cl"; then
                # half of something: with an odd quote it may be the rest of a value
                # over several lines, and taking out its start would turn the quotes round
                _cq="${_cl//[!\"]/}"; [ $(( ${#_cq} % 2 )) -eq 0 ] || return 1
                _cq="${_cl//[!\']/}"; [ $(( ${#_cq} % 2 )) -eq 0 ] || return 1
            fi ;;
        esac
        _ctext="$_ctext$_cl
"
    done 5< "$CONFIGFILE"
    printf '%s' "$_ctext" | "${BASH:-bash}" -n
}
# Not to be called before || or in an if: there no command counts as failed.
_config_whole() {
    [ -n "$_cbad" ] && _config_fault "$_cbad"
    set -E
    trap '_config_failed $(( LINENO - _config_base + 1 ))' ERR
    eval "_config_base=\$LINENO; $_ctext
:"
    trap - ERR; set +E
    [ -n "$_CONFIG_FAULT" ] || _config_fault "a command in it fails"
}
_config_failed() { # number of the line whose command failed
    local _V=""
    _config_name_v "$(sed -n "${1}p" "$CONFIGFILE")" "$1"; _config_fault "$_V"
}
_config_lines() {
    local _cl _cn=0 _cleft=0 _cfirst="" _V=""
    while IFS= read -r _cl <&5 || [ -n "$_cl" ]; do
        _cn=$(( _cn + 1 )); _cl="${_cl%$'\r'}"
        case "$_cl" in [A-Za-z_]*=*)
            if [[ $_cl =~ $_config_set ]]; then
                case "${BASH_REMATCH[2]}" in ''|export)
                    if ! eval "$_cl"; then _config_name_v "$_cl" "$_cn"; _config_fault "$_V"; fi
                    continue ;;
                esac
            fi ;;
        esac
        [[ $_cl =~ ^[[:space:]]*(#.*)?$ ]] && continue
        _config_name_v "$_cl" "$_cn"
        case "$_V" in
            *'('*) _config_fault "$_V" ;;
            *)  _cleft=$(( _cleft + 1 )); _cfirst="${_cfirst:-$_cn}"
                [[ $_cl == *DATADIR=* ]] && _config_fault "$_V (DATADIR)" ;;
        esac
    done 5< "$CONFIGFILE"
    [ "$_cleft" -eq 0 ] || _config_fault "other lines not used ($_cleft, from line $_cfirst)"
    [ -n "$_CONFIG_FAULT" ] || _config_fault "a command in it fails"
}
# The settings whose wrong value stops more than themselves: every figure, the
# whole script (RATE_7D_PROJ_MIN_DAYS goes into awk below), or a command that never
# ends (AUTO_ROTATE is run as one).
_config_value() { # name, default, what it must be
    local v="${!1:-}" _cl
    v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
    case "$3" in number|over0)
        # 900.0 and 0900 are 900; a CLAUDE_CREDIT below 0 means automatic, like 0
        case "$v" in *.*.*) ;; [0-9]*.*) case "${v#*.}" in *[!0-9]*) ;; *) v="${v%%.*}" ;; esac ;; esac
        while :; do case "$v" in 0[0-9]*) v="${v#0}" ;; *) break ;; esac; done
        [ "$1" = CLAUDE_CREDIT ] && case "$v" in -[0-9]*) v=0 ;; esac ;;
    esac
    case "$v" in '') v="$2" ;; *)
        case "$3:$v" in
            number:*[!0-9]*|over0:*[!0-9]*|over0:0|decimal:*[!0-9.*/+-]*) v="" ;;
            switch:true|switch:false) ;;
            switch:*) v="" ;;
        esac ;;
    esac
    if [ -z "$v" ]; then
        _cl=$(grep -nE "^([^#]*[[:space:];])?$1=" "$CONFIGFILE" 2>/dev/null | tail -n 1) || true
        _config_fault "${_cl:+line ${_cl%%:*} }($1)"
        v="$2"
    fi
    # one that is readonly and wrong ends the script here: see _config_again
    [ "${!1:-}" = "$v" ] || printf -v "$1" '%s' "$v"
}
_config_done() {
    if [ "${1:-}" = log ]; then trap 'exit 0' EXIT; else trap - EXIT; fi
    exec 2>&7 7>&-
}
_config_how="${_CW_CONFIG_HOW:-}"; unset _CW_CONFIG_HOW
_config_args=("$@")
exec 7>&2
if [ -f "$CONFIGFILE" ]; then
    _config_defaults=("$PAUSE_THRESHOLD" "$SILENT_WORK_MAX" "$CLAUDE_CREDIT" "$TIMELINE_SLOT" "$AUTO_ROTATE" "$RATE_7D_PROJ_MIN_DAYS")
    exec 2>/dev/null
    [ -r "$CONFIGFILE" ] || _config_how=unreadable
    case "$_config_how" in skip|unreadable) ;; *) trap _config_again EXIT ;; esac
    case "$_config_how" in
        '')    # shellcheck disable=SC1090 # the person's own file
               source "$CONFIGFILE" ;;
        whole) set +eu
               _config_text_v || _config_how=lines
               if [ "$_config_how" = lines ]; then _config_lines; else _config_whole; fi
               set -eu ;;
        lines) set +eu; _config_lines; set -eu ;;
        skip)  _config_fault "it ends the program, no setting is used"
               if grep -q '^[^#]*DATADIR=' "$CONFIGFILE"; then _config_fault "(DATADIR)"; fi ;;
        *)     _config_fault "cannot be read" ;;
    esac
    _config_value PAUSE_THRESHOLD "${_config_defaults[0]}" number
    _config_value SILENT_WORK_MAX "${_config_defaults[1]}" number
    _config_value CLAUDE_CREDIT   "${_config_defaults[2]}" number
    _config_value TIMELINE_SLOT   "${_config_defaults[3]}" over0
    _config_value AUTO_ROTATE     "${_config_defaults[4]}" switch
    _config_value RATE_7D_PROJ_MIN_DAYS "${_config_defaults[5]}" decimal
    # the one setting whose loss splits the records
    case "$_CONFIG_FAULT" in *"(DATADIR)"*|"cannot be read")
        _CONFIG_FAULT="$_CONFIG_FAULT; THE FOLDER OF THE RECORDS MAY BE THE WRONG ONE, recording to $DATADIR" ;;
    esac
fi

# DATADIR can be overridden in config.sh, so set LOGDIR/LOGFILE after sourcing
LOGDIR="${DATADIR}"
LOGFILE="${LOGDIR}/activity.jsonl"

# Sets _V: what keeps the settings or the recording from being right, in a few
# words, or "".
_trouble_v() {
    _V=""
    [ -n "$_CONFIG_FAULT" ] && _V="fault in ${CONFIGFILE##*/}: ${_CONFIG_FAULT}"
    if { [ -e "$LOGFILE" ] && [ ! -w "$LOGFILE" ]; } || { [ -d "$LOGDIR" ] && [ ! -w "$LOGDIR" ]; }; then
        _V="${_V:+$_V; }nothing is recorded, cannot write ${LOGFILE}"
    fi
    return 0
}

# Reusable jq definitions for time classification
#
# Two models, one fork point:
#
#   ACTIVE TIME (line 1 — "was work happening?")
#     Gap-by-gap classification. Every gap between consecutive events is either
#     productive (counted) or idle (excluded). Long Claude turns always count.
#     Uses: is_idle
#
#   PRESENCE (line 2 — "was the user at their desk?")
#     Prompt-to-prompt spans with capped Claude credit. Claude response time
#     up to pause/3 is subtracted ("user might be watching"). Beyond that,
#     excess counts toward absence — a 3h overnight autonomous task shows as
#     a break. Credit is a fraction of pause, not equal, because the threshold
#     answers "how long without interaction = away?" while the credit answers
#     "how long would you realistically watch Claude output?" (~5min at 15min).
#     Uses: away_spans
#
# Both share the same events, same threshold, same log. They agree in normal
# conversation and only diverge during long autonomous Claude turns.
#
# Display labels (--breakdown only):
#   claude     — attended Claude work (prompt→response, user present)
#   user       — user's active turns (response→prompt, within threshold)
#   unattended — time within an away span (user wasn't present)
#   breaks     — idle user turn outside away spans (response→prompt over threshold)
#   downtime   — idle + quit CLI outside away spans (response→start over threshold)

# --- Active time predicates (line 1) ---
JQ_PREDICATES='def is_user_turn($a; $i):
  ($a[$i-1].e == "response" or $a[$i-1].e == "start");
def is_idle($a; $i; $pause):
  is_user_turn($a; $i) and (($a[$i].t - $a[$i-1].t) > $pause or $a[$i].alone == true);
# An "auto" event is a message nobody typed: a timer, another session, an agent
# reporting back. The wait before it is yours only when you write within $pause
# of its start; otherwise it is marked `alone`, which is_idle reads. Input:
# sorted events. A log without "auto" events passes through untouched.
def mark_alone($pause):
  if any(.[]; .e == "auto") | not then .
  else . as $a
    | reduce range(($a|length) - 1; 0; -1) as $i ({next: null, alone: {}};
        if $a[$i].e == "prompt" then .next = $a[$i].t
        elif $a[$i].e == "auto" and (.next == null or (.next - $a[$i-1].t) > $pause)
        then .alone[$i|tostring] = true
        else . end)
    | .alone as $m
    | [range(0; $a|length) as $i | if $m[$i|tostring] then $a[$i] + {alone: true} else $a[$i] end]
  end;'

# --- Presence: away span computation (line 2) ---
# Prompt-to-prompt gaps with capped Claude credit.
# Claude response time (up to pause/3) is subtracted from the gap before the
# threshold check — "how long would you plausibly watch Claude output?"
# With a 15min threshold, credit ≈ 5min, breaks trigger at ~20min of Claude work.
# Returns array of {from_t, to_t, return_idx} objects.
# Input: event array (sorted by time). $pause: threshold.
JQ_AWAY='def away_spans($pause; $credit):
  [to_entries[] | select(.value.e == "response" or .value.e == "start" or .value.e == "prompt")
   | {orig_idx: .key, e: .value.e, t: .value.t}] as $events
  | if ($events | length) < 2 then []
    else reduce range(0; $events | length) as $i (
      {last_prompt_t: null, last_response_t: null, spans: []};
      if $events[$i].e == "prompt" then
        if .last_prompt_t != null then
          ($events[$i].t - .last_prompt_t) as $total
          | (if .last_response_t != null and .last_response_t > .last_prompt_t
             then .last_response_t - .last_prompt_t else 0 end) as $claude
          | ($total - ([$claude, $credit] | min)) as $adjusted
          | if $adjusted > $pause then
              .spans += [{from_t: .last_prompt_t, to_t: $events[$i].t, return_idx: $events[$i].orig_idx}]
            else . end
        else . end
        | .last_prompt_t = $events[$i].t | .last_response_t = null
      elif $events[$i].e == "response" then
        .last_response_t = $events[$i].t
      elif $events[$i].e == "start" then
        # Session start: check gap from last prompt, then reset like a prompt
        if .last_prompt_t != null then
          ($events[$i].t - .last_prompt_t) as $total
          | (if .last_response_t != null and .last_response_t > .last_prompt_t
             then .last_response_t - .last_prompt_t else 0 end) as $claude
          | ($total - ([$claude, $credit] | min)) as $adjusted
          | if $adjusted > $pause then
              .spans += [{from_t: .last_prompt_t, to_t: $events[$i].t, return_idx: $events[$i].orig_idx}]
            else . end
        else . end
        | .last_prompt_t = $events[$i].t | .last_response_t = null
      else . end
    ) | .spans
    end;'

# Compute active seconds: total time minus idle gaps
# Long Claude turns count as productive — uses is_idle, not away_spans.
JQ_CALC="${JQ_PREDICATES}${JQ_AWAY}"'
def calc_active($pause):
  mark_alone($pause) as $a | reduce range(1; $a|length) as $i (0;
    ($a[$i].t - $a[$i-1].t) as $gap
    | if $gap <= 0 then .
      elif is_idle($a; $i; $pause) then .
      else . + $gap
      end);

# --- Per-project active time ------------------------------------------------
#
# THE RULE, settled 2026-08-08: walk the FULL sorted event stream and credit
# each gap to the project of its EARLIER endpoint — the project the clock was
# running in when the gap opened — subject to the same is_idle suppression
# calc_active uses. Every gap is therefore credited exactly once, which is what
# makes the sum over all projects bounded by the log wall span.
#
# Do NOT go back to walking a per-project SLICE (`map(select(.p == $proj))`).
# Two events adjacent IN THE SLICE are not adjacent in time: the interval
# between them is every second the session spent in OTHER repos, and slicing
# bills all of it here. The bug hides because is_idle only suppresses a gap
# whose predecessor is `response` or `start`, and `tool_start`/`tool_end`/
# `prompt` can never be idle by construction — so a session that moves away
# mid-tool bills its whole absence to the project it left. Measured on the
# live log 2026-08-08: dotfiles read 2205h24m, of which a single 90-day
# gap (session 00e18b84, 2026-04-28 -> 2026-07-27) was 97.9%. Under this rule
# the same data reads 29h01m, and the all-projects sum falls from 6.6x the wall
# span to 0.31x.
#
# A gap that STRADDLES a project switch goes to the PREDECESSOR. Rejected:
# requiring BOTH endpoints to match, which drops straddling gaps entirely and
# under-counts a session interleaving repos rapidly — 19h11m on the same data,
# a floor rather than an answer; and splitting the gap, which would invent a
# boundary the log does not record.
#
# $root is the aggregation key. $fold additionally claims every path BELOW the
# root, which is what makes the key equal the label PROJECT_GIT_ANCHOR renders:
# the anchor folds subdirectories and linked worktrees into the repo root for
# the DISPLAY token, so the total must fold the same way or the label sits over
# a body it does not describe. $fold is only ever true for a resolved repo root
# (see _project_root_v) — an empty root must never fold, since "" + "/" is a
# prefix of every absolute path.
# The `// ""` is not decoration: startswith() raises on a null input, and this
# predicate is applied to summary records straight off disk. One summary
# without a .p would abort the whole statusline query and blank the display,
# which the mode goes out of its way never to do. The exact-match form it
# replaces was null-safe by accident; this one is null-safe on purpose.
def in_project($root; $fold):
  (.p // "") as $p
  | ($p == $root) or ($fold and ($p | startswith($root + "/")));

# Same rule, every project at once, with the Claude/You split:
# {path: {claude, user, active}}. Seeded with zeros for every path present, so a
# project that is never a gap predecessor still gets a row — dropping it would
# silently change what --summary lists.
#
# This is the ONE implementation of the rule for the all-projects case. The
# rotation summary WRITER (_do_rotate) needs the split, the statusline and
# --summary needed the totals, and a second walk written for the writer is how the
# read and write paths diverged in the first place: `f40e104` fixed every read
# path while the writer kept a per-project-SLICE calc_active — and a summary
# record REPLACES the events it summarises, so a reader cannot repair a value
# that was mis-computed at write time.
#
# Since the figures of a project are made of stretches (below), this is only the
# old way of counting, kept for _resum_stored to recognize what it stored.
def split_by_project($pause):
  mark_alone($pause) as $a | reduce range(1; $a|length) as $i (
    (reduce $a[] as $e ({}; .[$e.p] = {claude: 0, user: 0}));
    ($a[$i-1].p) as $proj
    | ($a[$i].t - $a[$i-1].t) as $gap
    | if $gap <= 0 then .
      elif is_idle($a; $i; $pause) then .
      elif is_user_turn($a; $i) then .[$proj].user += $gap
      else .[$proj].claude += $gap
      end)
  | map_values(. + {active: (.claude + .user)});

# --- The figures of one project ({today_project}, its totals, week, month) ----
#
# claude: the time in which at least one session of the project was at work.
#   Each session is read by itself, from an event of a Claude turn to the next
#   event of the SAME session, whatever other sessions log meanwhile. A stretch
#   longer than $pause counts only where it ends in tool_end or response (a long
#   tool or answer that did finish) and is no longer than $silent. A wait event
#   says Claude Code is asking you something: from it to the next event of the
#   session nothing counts. An interruption ends in a prompt; up to $pause it
#   counts like any stretch, beyond it not.
# user: your turns on the one shared clock, in the project of the earlier event.
# active: the time in which either was there, overlapping time once. So claude
#   and user are each at most active, and their sum may be more.
#
# The reports use the same stretches (JQ_REPORT). {today}, {session} and
# {since_break} stay on the shared clock (calc_active), which counts waiting.

# input: events sorted by time -> [[from, to, "c" or "u", path, session]]. keep picks the
# paths wanted; it is applied here, so that nothing is built for the others.
def stretches($pause; $silent; keep):
  (mark_alone($pause) as $a
   | [ range(1; $a|length) as $i | $a[$i-1] as $p
       | select(($p.e == "response" or $p.e == "start") and ($p | keep)
                and $a[$i].t > $p.t and (is_idle($a; $i; $pause) | not))
       | [$p.t, $a[$i].t, "u", $p.p, $p.s] ])
  # each event with the one before it of its session, in one pass
  + [ foreach .[] as $q ({last: {}};
        .p = .last[$q.s // ""] | .last[$q.s // ""] = $q; .p as $p
      | select($p != null and $p.e != "response" and $p.e != "start" and $p.e != "wait"
               and $q.e != "start" and ($p | keep) and $q.t > $p.t
               and ($q.t - $p.t <= $pause
                    or (($q.e == "tool_end" or $q.e == "response") and $q.t - $p.t <= $silent)))
      | [$p.t, $q.t, "c", $p.p, $p.s]) ];
# seconds covered by stretches sorted by their start
def union:
  reduce .[] as $iv ({sum: 0, end: 0};
      if $iv[1] > .end
      then .sum += $iv[1] - ([$iv[0], .end] | max) | .end = $iv[1]
      else . end)
  | .sum;
def figures:
  sort
  | {claude: (map(select(.[2] == "c")) | union),
     user: (map(select(.[2] == "u")) | union),
     active: union};
def project_figures($pause; $silent; $root; $fold):
  stretches($pause; $silent; in_project($root; $fold)) | figures;
# What rotation and the week keep, one {p, claude, user, active} per path. The
# paths of one repository ($groups: path -> root) are counted one after the
# other, the root first, each with what it ADDS to those before: their sum is
# the time of the repository, overlapping time once.
def split_rule($pause; $silent; $groups; keep):
  . as $a
  | (stretches($pause; $silent; keep) | group_by(.[3] // "") | map({key: (.[0][3] // ""), value: .}) | from_entries) as $by
  | [ $a[] | select(keep) | .p // "" ] | unique | group_by($groups[.] // .)[]
  | ($groups[.[0]] // .[0]) as $root
  | foreach sort_by(. != $root, .)[] as $p
      ({all: [], was: {claude: 0, user: 0, active: 0}};
       .all += ($by[$p] // []) | (.all | figures) as $f
       | .out = {p: $p, claude: ($f.claude - .was.claude), user: ($f.user - .was.user), active: ($f.active - .was.active)}
       | .was = $f;
       .out);
def split_rule($pause; $silent; $groups): split_rule($pause; $silent; $groups; true);'

# What a report counts: the stretches of the project's figures, day by day like
# the stored totals and the week, so that a report over a week is the week on the
# line. $fp and $fb: patterns for path and branch, "" = all. They pick stretches
# and not events: what is left out still ends your turn, as it does on the line.
JQ_REPORT="${JQ_CALC}"'
def kept: ($fp == "" or ((.p // "") | test($fp))) and ($fb == "" or ((.b // "") | test($fb)));
def by_day: sort_by(.t) | group_by(.t | strflocaltime("%Y-%m-%d"))[];
def report_stretches($pause; $silent): [by_day | stretches($pause; $silent; kept)[]];
def short: split("/") | if length >= 2 then [.[-2], .[-1]] | join("/") else last end;'

# Presence for --breakdown: when you were not there. Pre-computes away spans, then
# classifies each gap by whether it falls within an away span or not.
JQ_BREAKDOWN='
def calc_breakdown($pause; $credit):
  away_spans($pause; $credit) as $away
  | mark_alone($pause) as $a | reduce range(1; $a|length) as $i (
    {away: 0, away_count: 0, breaks: 0, break_count: 0, downtime: 0, downtime_count: 0};
    ($a[$i].t - $a[$i-1].t) as $gap
    | if $gap <= 0 then .
      elif any($away[]; .from_t <= $a[$i-1].t and $a[$i].t <= .to_t) then
        .away += $gap | if $a[$i].e == "prompt" then .away_count += 1 else . end
      elif is_idle($a; $i; $pause) and ($a[$i].e == "start") then
        .downtime += $gap | .downtime_count += 1
      elif is_idle($a; $i; $pause) then
        .breaks += $gap | .break_count += 1
      else . end);'

# --- Color name resolver: "red" → actual ANSI escape bytes ---
# Variable-setting variant: sets _V instead of printing (avoids subshell)
_resolve_color_v() {
    case "${1:-}" in
        black)        _V=$'\033[30m' ;;
        red)          _V=$'\033[31m' ;;
        green)        _V=$'\033[32m' ;;
        yellow)       _V=$'\033[33m' ;;
        blue)         _V=$'\033[34m' ;;
        magenta)      _V=$'\033[35m' ;;
        cyan)         _V=$'\033[36m' ;;
        white)        _V=$'\033[37m' ;;
        gray|grey)    _V=$'\033[90m' ;;
        orange)       _V=$'\033[38;5;208m' ;;
        pink)         _V=$'\033[38;5;213m' ;;
        purple)       _V=$'\033[38;5;141m' ;;
        bright-green) _V=$'\033[1;32m' ;;
        bright-red)   _V=$'\033[1;31m' ;;
        bright-yellow) _V=$'\033[1;33m' ;;
        bright-blue)  _V=$'\033[1;34m' ;;
        bright-white) _V=$'\033[1;37m' ;;
        dim)          _V=$'\033[2m' ;;
        dark-gray|dark-grey) _V=$'\033[38;5;246m' ;;
        light-gray|light-grey) _V=$'\033[38;5;248m' ;;
        reset)        _V=$'\033[0m' ;;
        ""|none)      _V='' ;;
        *)            printf -v _V '%b' "$1" ;;  # passthrough raw ANSI codes
    esac
}

# Resolve all color config values (no subshells)
_resolve_color_v "$COLOR_NORMAL"; COLOR_NORMAL="$_V"
_resolve_color_v "$COLOR_RATE_WARNING"; COLOR_RATE_WARNING="$_V"
_resolve_color_v "$COLOR_RATE_CRITICAL"; COLOR_RATE_CRITICAL="$_V"
_resolve_color_v "$COLOR_TIMELINE_WORK"; COLOR_TIMELINE_WORK="$_V"
_resolve_color_v "$COLOR_TIMELINE_BREAK"; COLOR_TIMELINE_BREAK="$_V"
_resolve_color_v "$COLOR_TIMELINE_ALONE"; COLOR_TIMELINE_ALONE="$_V"
_resolve_color_v "${COLOR_DEFAULT:-reset}"; COLOR_DEFAULT="$_V"

# Precompute derived config values (once, not per statusline call)
# Convert RATE_7D_PROJ_MIN_DAYS (float) to seconds (integer) for bash comparison
RATE_7D_PROJ_MIN_SECONDS=$(awk "BEGIN { printf \"%d\", ${RATE_7D_PROJ_MIN_DAYS:-0.5} * 86400 }") \
    || { RATE_7D_PROJ_MIN_SECONDS=86400; _config_fault "(RATE_7D_PROJ_MIN_DAYS)"; }
# from here on nothing depends on what config.sh may have done to the script
_config_done "$@"

# The parent of a pid, printed; non-zero and silent if it cannot be read.
# /proc first because the caller walks a chain and the statusline re-renders
# constantly — a `ps` spawn per hop would put a process on the hot path — with
# `ps` kept as the macOS branch, which has no /proc. Read from `status` rather
# than field 4 of `stat`: a process name containing a space or a parenthesis
# shifts stat's fields and silently returns the wrong number.
_ppid_of() {
    local _p="$1" _line _v
    if [ -r "/proc/$_p/status" ]; then
        while IFS= read -r _line; do
            case "$_line" in
                PPid:*) _v="${_line#PPid:}"; _v="${_v//[[:space:]]/}"
                        [ -n "$_v" ] || return 1
                        printf '%s' "$_v"; return 0 ;;
            esac
        done < "/proc/$_p/status"
        return 1
    fi
    # macOS branch. `tr` rather than pattern substitution: this path is
    # already a spawn, and it runs only where the walk itself is rare, so the
    # cheap-and-certain construct beats saving a process on bash 3.2.
    _v=$(ps -o ppid= -p "$_p" 2>/dev/null | tr -d '[:space:]') || return 1
    [ -n "$_v" ] || return 1
    printf '%s' "$_v"
}

# --- Date helpers (GNU coreutils, BSD fallback) ---
_date_at() { date -d "@$1" "+$2" 2>/dev/null || date -r "$1" "+$2" 2>/dev/null; }
# BSD `date -j -f "%Y-%m-%d" "$d"` inherits current time-of-day for unspecified
# fields, so parsing a date alone returns ~now rather than midnight. We force
# midnight with an explicit 00:00:00 in both format and value on the BSD branch.
_today_start() { date -d "today 00:00" +%s 2>/dev/null || date -j -f "%Y-%m-%d %H:%M:%S" "$(date +%Y-%m-%d) 00:00:00" +%s 2>/dev/null; }
_week_start() {
    local dow; dow=$(date +%u)
    if [ "$dow" = "1" ]; then _today_start
    else date -d "last monday" +%s 2>/dev/null || date -j -v-monday -v0H -v0M -v0S +%s 2>/dev/null; fi
}
_date_parse() { date -d "$1" +%s 2>/dev/null || date -j -f "%Y-%m-%d %H:%M:%S" "$1 00:00:00" +%s 2>/dev/null || echo 0; }

# --- Dependency check ---
_require_jq() { command -v jq &>/dev/null || { echo "Error: jq is required." >&2; exit 1; }; }

# Read log file safely — single pass, skips corrupt lines
_safe_log() {
    local file="${1:-$LOGFILE}"
    jq -Rc 'fromjson? // empty' "$file" 2>/dev/null
}

# Minimum versions: bash 3.2 (macOS vanilla) / 4.0 preferred, jq 1.6, git 2.22
cmd_check() {
    local ok=true

    # bash — Linux uses bash 4 idioms directly; macOS uses polyfills on bash 3.2
    local bash_ver="${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
        printf "  bash %s  ✓\n" "$bash_ver"
    elif [ "${BASH_VERSINFO[0]}" -eq 3 ] && [ "${BASH_VERSINFO[1]}" -ge 2 ]; then
        if (( _CW_IS_DARWIN )); then
            printf "  bash %s  ✓  (macOS, polyfills active)\n" "$bash_ver"
        else
            printf "  bash %s  ⚠  (works via polyfills; bash 4+ preferred on Linux)\n" "$bash_ver"
        fi
    else
        printf "  bash %s  ✗  (need ≥3.2)\n" "$bash_ver"
        ok=false
    fi

    # jq
    if command -v jq &>/dev/null; then
        local jq_ver; jq_ver=$(jq --version 2>/dev/null | sed 's/jq-//')
        local jq_major; jq_major=$(echo "$jq_ver" | cut -d. -f1)
        local jq_minor; jq_minor=$(echo "$jq_ver" | cut -d. -f2)
        if [ "$jq_major" -ge 1 ] && [ "$jq_minor" -ge 6 ]; then
            printf "  jq %s  ✓  (need ≥1.6)\n" "$jq_ver"
        else
            printf "  jq %s  ✗  (need ≥1.6 — @tsv, try-catch, def args)\n" "$jq_ver"
            ok=false
        fi
    else
        printf "  jq  ✗  (not installed)\n"
        ok=false
    fi

    # curl (optional — model-scoped weekly limit fetch)
    if command -v curl &>/dev/null; then
        printf "  curl  ✓  (optional, for {rate_7d_scoped} tokens)\n"
    else
        printf "  curl  —  (not installed, {rate_7d_scoped} tokens unavailable)\n"
    fi

    # git (optional)
    if command -v git &>/dev/null; then
        local git_ver; git_ver=$(git --version | sed 's/git version //')
        printf "  git %s  ✓  (optional, for {git} token)\n" "$git_ver"
    else
        printf "  git  —  (not installed, {git} token unavailable)\n"
    fi

    # date
    if date -d "today 00:00" +%s &>/dev/null; then
        printf "  date (GNU coreutils)  ✓\n"
    elif date -j -f "%Y-%m-%d" "2026-01-01" +%s &>/dev/null; then
        printf "  date (BSD)  ✓\n"
    else
        printf "  date  ✗  (neither GNU nor BSD date found)\n"
        ok=false
    fi

    # settings and log: not a dependency, so the verdict below leaves them out
    _trouble_v
    if [ -n "$_V" ]; then printf "  settings  ⚠  %s\n                (file: %s; a setting with a fault keeps its default)\n" "$_V" "$CONFIGFILE"
    elif [ -f "$CONFIGFILE" ]; then printf "  settings  ✓  (%s)\n" "$CONFIGFILE"
    else printf "  settings  —  (no %s, defaults are used)\n" "$CONFIGFILE"
    fi

    echo ""
    $ok && echo "All dependencies met." || echo "Some dependencies missing or outdated."
    $ok
}

cmd_debug() {
    echo "claude-worktime debug"
    echo "====================="
    echo ""

    # Paths
    echo "Paths:"
    echo "  Config:     $CONFIGFILE $([ -f "$CONFIGFILE" ] && echo "✓" || echo "✗")"
    echo "  Data dir:   $LOGDIR"
    echo "  Log file:   $LOGFILE $([ -f "$LOGFILE" ] && echo "✓" || echo "✗")"
    echo ""

    # Log stats
    if [ -f "$LOGFILE" ]; then
        local total_lines valid_lines corrupt_lines
        total_lines=$(wc -l < "$LOGFILE")
        valid_lines=$(jq -Rc 'fromjson? // empty' "$LOGFILE" 2>/dev/null | wc -l)
        corrupt_lines=$((total_lines - valid_lines))
        local file_size; file_size=$(du -h "$LOGFILE" | cut -f1)
        echo "Log file:"
        echo "  Size:           $file_size"
        echo "  Total lines:    $total_lines"
        echo "  Valid entries:   $valid_lines"
        echo "  Corrupt lines:  $corrupt_lines"
        if [ "$corrupt_lines" -gt 0 ]; then
            echo "  ⚠ Corrupt lines found! Run with --repair to fix."
        fi

        # Session info
        local sid; sid=$(_current_session_id)
        echo "  Current session: ${sid:-none}"

        # Event counts
        echo "  Events:"
        jq -Rc 'fromjson? // empty' "$LOGFILE" 2>/dev/null \
            | jq -r 'select((.type // null) == null) | .e' 2>/dev/null \
            | sort | uniq -c | sort -rn | while read -r count event; do
                printf "    %-15s %s\n" "$event" "$count"
            done

        # Summaries
        local summary_count
        summary_count=$(jq -Rc 'fromjson? // empty' "$LOGFILE" 2>/dev/null | jq 'select(.type == "summary")' 2>/dev/null | wc -l)
        echo "  Summaries:      $summary_count"

        # Time range
        local first_ts last_ts
        first_ts=$(jq -Rc 'fromjson? // empty' "$LOGFILE" 2>/dev/null | jq -r 'select((.type // null) == null) | .t' 2>/dev/null | head -1 || true)
        last_ts=$(jq -Rc 'fromjson? // empty' "$LOGFILE" 2>/dev/null | jq -r 'select((.type // null) == null) | .t' 2>/dev/null | tail -1 || true)
        [ -n "$first_ts" ] && echo "  First entry:    $(_date_at "$first_ts" "%Y-%m-%d %H:%M")"
        [ -n "$last_ts" ] && echo "  Last entry:     $(_date_at "$last_ts" "%Y-%m-%d %H:%M")"

        # Projects
        echo "  Projects:"
        jq -Rc 'fromjson? // empty' "$LOGFILE" 2>/dev/null \
            | jq -r 'select((.type // null) == null) | .p' 2>/dev/null \
            | sort -u | while read -r p; do
                printf "    %s\n" "$(_short_project "$p")"
            done
    fi
    echo ""

    # Archives
    local archives=("$LOGDIR"/activity-*.jsonl)
    if [ -f "${archives[0]:-}" ]; then
        echo "Archives:"
        for f in "${archives[@]}"; do
            [ -f "$f" ] || continue
            local name; name=$(basename "$f")
            local lines; lines=$(wc -l < "$f")
            local size; size=$(du -h "$f" | cut -f1)
            printf "  %-30s %s lines  %s\n" "$name" "$lines" "$size"
        done
    else
        echo "Archives: none"
    fi
    echo ""

    # Config
    echo "Config:"
    local _eff_credit="${CLAUDE_CREDIT:-0}"
    [ "$_eff_credit" -le 0 ] 2>/dev/null && _eff_credit=$(( PAUSE_THRESHOLD / 3 ))
    echo "  PAUSE_THRESHOLD:    ${PAUSE_THRESHOLD}s ($((PAUSE_THRESHOLD / 60))min)"
    echo "  CLAUDE_CREDIT:      ${_eff_credit}s ($((${_eff_credit} / 60))min) — $([ "${CLAUDE_CREDIT:-0}" -gt 0 ] 2>/dev/null && echo "configured" || echo "auto: threshold/3")"
    echo "  AUTO_ROTATE:        $AUTO_ROTATE"
    echo "  ROTATE_INTERVAL:    $ROTATE_INTERVAL"
    echo "  RATE_7D_PROJ_MIN:   ${RATE_7D_PROJ_MIN_DAYS} days"
    echo "  USAGE_FETCH_INTERVAL: ${USAGE_FETCH_INTERVAL}s"
    echo "  USAGE_STALE_MAX: ${USAGE_STALE_MAX}s"
    echo "  MODEL_COLORS:       ${MODEL_COLORS:-none}"
    echo "  STATUSLINE_1:       $STATUSLINE_1"
    [ -n "${STATUSLINE_2:-}" ] && echo "  STATUSLINE_2:       $STATUSLINE_2"
    [ -n "${STATUSLINE_3:-}" ] && echo "  STATUSLINE_3:       $STATUSLINE_3"
    echo "  GROUP_DIVIDER:      '${GROUP_DIVIDER}'"
    local _v
    for _v in $(compgen -A variable GROUP_ 2>/dev/null); do
        [[ "$_v" == "GROUP_DIVIDER" ]] && continue
        echo "  ${_v}:$(printf '%*s' $((18 - ${#_v})) '')${!_v}"
    done
    echo ""

    # Hooks
    local settings="${HOME}/.claude/settings.json"
    if [ -f "$settings" ]; then
        echo "Hooks in settings.json:"
        local hook
        for hook in SessionStart UserPromptSubmit PreToolUse PostToolUse Stop StopFailure; do
            if jq -e ".hooks.$hook" "$settings" &>/dev/null; then
                local cmd; cmd=$(jq -r ".hooks.${hook}[0].hooks[0].command // \"?\"" "$settings")
                printf "  %-20s ✓  %s\n" "$hook" "$cmd"
            else
                printf "  %-20s ✗  missing\n" "$hook"
            fi
        done
        if jq -e '.statusLine' "$settings" &>/dev/null; then
            local sl_cmd; sl_cmd=$(jq -r '.statusLine.command // "?"' "$settings")
            printf "  %-20s ✓  %s\n" "statusLine" "$sl_cmd"
        else
            printf "  %-20s ✗  not configured\n" "statusLine"
        fi
    else
        echo "Hooks: settings.json not found at $settings"
    fi
    echo ""

    # Performance
    echo "Performance:"
    local t0 t1
    t0=$(_epoch_ms)
    "$0" --statusline >/dev/null 2>&1
    t1=$(_epoch_ms)
    echo "  Statusline: $(( t1 - t0 ))ms"

    # Rotation errors
    if [ -f "${LOGDIR}/.rotation_errors" ]; then
        echo ""
        echo "Rotation errors:"
        cat "${LOGDIR}/.rotation_errors"
    fi

    # Dependencies
    echo ""
    echo "Dependencies:"
    cmd_check
}

# `--doctor`: verdicts over the LEDGER's own health, as opposed to --check
# (host dependencies) and --debug (a dump for a human to read). Every check
# answers one of three ways, never silence:
#   verified clean    — the property holds
#   verified broken    — it does not, with the numbers that make it actionable
#   COULD NOT VERIFY   — an input the verdict needs is unreadable or absent
#
# First (and currently only) check: rotation staleness. 1,052 consecutive
# rotation failures over 129 days went unnoticed because nothing asked
# whether rotation was still running — .rotation_errors only prints under
# --debug, which nobody runs unprompted (see BACKLOG.md). Further checks
# (unreadable-line count, contradictory cold-event classes, cold state-file
# shape, ...) are booked there and are out of scope here.
cmd_doctor() {
    _require_jq
    local rc=0

    echo "claude-worktime doctor"
    echo "======================="
    echo ""
    echo "Rotation staleness:"

    if [ ! -d "$LOGDIR" ] || [ ! -r "$LOGDIR" ]; then
        # Absent/unreadable data dir is COULD NOT VERIFY, not clean: silently
        # reading "nothing to check" as "nothing wrong" is the exact failure
        # mode this mode exists to close (mode_rotate's own history, above).
        echo "  COULD NOT VERIFY — data directory unreadable or does not exist: $LOGDIR"
        rc=2
    elif [ ! -f "$LOGFILE" ]; then
        # A data dir with no log yet is a legitimate fresh install — nothing
        # has ever been written, so nothing can be stale.
        echo "  verified clean — no log file yet, nothing to rotate ($LOGFILE)"
    elif [ ! -r "$LOGFILE" ]; then
        echo "  COULD NOT VERIFY — log file unreadable: $LOGFILE"
        rc=2
    elif ! $AUTO_ROTATE; then
        # Deliberate guard, kept intentionally: without it this check fires on
        # every machine that has rotation switched off on purpose, which is
        # the guard-fires-on-a-non-defect shape (BACKLOG.md, Fixing rules).
        echo "  verified clean — AUTO_ROTATE is off, staleness does not apply"
    else
        # Reuse the cutoff machinery rather than re-deriving it: _rotate_boundaries
        # sets ROTATE_CUTOFF/ROTATE_SUFFIX (the same values _do_rotate and
        # mode_rotate act on), and _rotate_first_event_ts is the one shared
        # copy of the safe-read guard both of them already carry.
        _rotate_boundaries
        local first_event_ts; first_event_ts=$(_rotate_first_event_ts)

        if [ -z "$first_event_ts" ] || [ "$first_event_ts" -ge "$ROTATE_CUTOFF" ]; then
            echo "  verified clean — live log holds no entries older than the current $ROTATE_INTERVAL period"
        else
            local n=2
            # Threshold expressed as a SUFFIX, in the same format
            # _rotate_boundaries assigns to ROTATE_SUFFIX for this
            # ROTATE_INTERVAL — never as an mtime cutoff. mtime is mutable
            # (touch, cp, rsync without -a, a backup restore); the filename's
            # own period suffix is not, and _do_rotate never renames an
            # archive after writing it. Comparing suffixes keeps the verdict
            # tied to what the archive IS, not to when its inode was last
            # touched — see BACKLOG.md for the mtime false-clean this replaced.
            local threshold_suffix; threshold_suffix=$(_rotate_periods_ago_suffix "$n")

            shopt -s nullglob
            local archives=( "$LOGDIR"/activity-*.jsonl )
            shopt -u nullglob

            local oldest_desc; oldest_desc=$(_date_at "$first_event_ts" "%Y-%m-%d")

            if [ "${#archives[@]}" -eq 0 ]; then
                echo "  verified broken — no archive exists for $ROTATE_INTERVAL rotation (threshold:" \
                     "no archive older than period $threshold_suffix), live log holds entries from $oldest_desc"
                rc=1
            else
                # ISO-shaped suffixes (YYYY-MM-DD / YYYY-Www / YYYY-MM) sort
                # lexicographically in chronological order, so a plain sort
                # finds the newest without parsing each format.
                local newest; newest=$(printf '%s\n' "${archives[@]}" | sort | tail -1)
                local newest_name; newest_name=$(basename "$newest")
                local archive_suffix="${newest_name#activity-}"
                archive_suffix="${archive_suffix%.jsonl}"

                if [[ "$archive_suffix" < "$threshold_suffix" ]]; then
                    echo "  verified broken — newest archive $newest_name (period $archive_suffix) predates" \
                         "the staleness threshold $threshold_suffix ($n × $ROTATE_INTERVAL back), live log" \
                         "holds entries from $oldest_desc"
                    rc=1
                else
                    echo "  verified clean — newest archive $newest_name (period $archive_suffix) is within" \
                         "$n × $ROTATE_INTERVAL of today (threshold: $threshold_suffix)"
                fi
            fi
        fi
    fi

    echo ""
    echo "Settings and recording:"
    _trouble_v
    if [ -n "$_V" ]; then echo "  verified broken — $_V"; [ "$rc" -ne 0 ] || rc=1
    elif [ ! -d "$LOGDIR" ]; then echo "  COULD NOT VERIFY — settings can be read; without a data directory nothing says whether the log can be written"
    else echo "  verified clean — settings can be read, the log can be written"
    fi

    echo ""
    return "$rc"
}

# --- Where this session compacts ---
# Sets _CTX_LIMIT (tokens at which it is full: it compacts there, or the whole
# window with auto-compact off; "" = not known), _CTX_OFF (what is switched
# off, else "") and _CTX_WALL (1 = auto-compact is off, the end is a real one). Claude Code's used_percentage is of the auto-compact window, or
# of context_window_size with auto-compact off (docs: statusline, context window
# fields), and the payload does not name that window. So a window from the
# settings, or the full one, counts only where it fits the percentage: a running
# session may still use an older setting, and "auto" names no number.
# CTX_COMPACT_BUFFER: it compacts this much before the window is full (/context
# shows 33k; seen at 367-371k of 400k, Claude Code 2.1.354).
_ctx_limit_v() { # used% tokens window_size model_id
    _CTX_LIMIT="" _CTX_OFF="" _CTX_WALL=""
    local pct="$1" tok="$2" size="$3" w window="" on idle per top
    local settings="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
    IFS=$'\t' read -r on idle per top <<< "$(jq -r --arg m "${4%%\[*}" '[
        (.autoCompactEnabled != false), (.idleCompaction != false),
        (.modelSettings[$m].autoCompactWindow // "_"), (.autoCompactWindow // "_")
        ] | join("\t")' "$settings" 2>/dev/null)"
    if [ "$on" = "false" ]; then _CTX_OFF=" (no auto-compact)" _CTX_WALL=1
    elif [ "$idle" = "false" ]; then _CTX_OFF=" (no idle compact)"
    fi
    case "$pct" in ''|*[!0-9]*) return 0 ;; esac
    case "$tok" in ''|*[!0-9]*) return 0 ;; esac
    [ "$tok" -gt 0 ] || return 0
    [ "$on" = "false" ] && per="_" top="_"
    for w in "$per" "$top" "$size"; do
        case "$w" in ''|0|*[!0-9]*) continue ;; esac
        # within one point of the percentage, both sides times w
        if [ $(( tok * 100 )) -ge $(( (pct - 1) * w )) ] && [ $(( tok * 100 )) -le $(( (pct + 1) * w )) ]; then
            window="$w"; break
        fi
    done
    # no candidate fits: the percentage itself tells it, to 50k, once it is large enough
    [ -z "$window" ] && [ "$pct" -ge 15 ] && window=$(( (tok * 100 / pct + 25000) / 50000 * 50000 ))
    [ -n "$window" ] || return 0
    [ "$on" = "false" ] || window=$(( window - ${CTX_COMPACT_BUFFER:-33000} ))
    [ "$window" -gt 0 ] && _CTX_LIMIT="$window"
    return 0
}

# --- Read hook stdin JSON ---
# Uses [ -t 0 ] to skip immediately when invoked without a pipe (the common
# direct-CLI case). When a pipe is present, `read -t 1` is enough: hook
# stdin is buffered before the hook runs, so the read returns instantly on
# real data — the timeout only kicks in for the empty-pipe edge case.
# Integer timeout keeps this compatible with bash 3.2 (vanilla macOS).
_read_hook_stdin() {
    HOOK_SESSION_ID=""
    HOOK_CWD=""
    HOOK_PROJECT_DIR=""
    HOOK_TRANSCRIPT=""
    _STDIN_JSON=""
    [ -t 0 ] && return
    if read -t 1 -r _STDIN_JSON 2>/dev/null && [ -n "$_STDIN_JSON" ]; then
        # Fast bash parsing — avoid jq on the hot path
        # Extract "session_id":"VALUE" and "cwd":"VALUE" with parameter expansion
        _hook_field_v session_id; HOOK_SESSION_ID="$_V"
        _hook_field_v cwd; HOOK_CWD="$_V"
        # Statusline input only: the folder the session was STARTED in.
        _hook_field_v project_dir; HOOK_PROJECT_DIR="$_V"
        _hook_field_v transcript_path; HOOK_TRANSCRIPT="$_V"
    fi
}
# _hook_field_v key -> _V: the string value of "key" in the hook input, with or
# without a space after the colon; "" when there is none.
# The fields wanted stand at the front. A tool's input or a prompt can be
# hundreds of KB, over which bash's pattern removal takes longer than the hook
# may run: only the first 8 KB are searched.
_hook_field_v() {
    local head="${_STDIN_JSON:0:8192}"
    _V="${head#*\"$1\":}"
    if [ "$_V" = "$head" ]; then _V=""; return; fi
    _V="${_V# }"
    case "$_V" in
        \"*) _V="${_V#\"}"; _V="${_V%%\"*}" ;;
        *) _V="" ;;
    esac
}

# --- Format helpers ---
_fmt() {
    local s=${1:-0}
    local h=$((s / 3600)) m=$(( (s % 3600) / 60 ))
    if [ "$h" -gt 0 ]; then printf "%dh %dmin" "$h" "$m"
    else printf "%dmin" "$m"; fi
}
_fmt_short() {
    local s=${1:-0}
    local h=$((s / 3600)) m=$(( (s % 3600) / 60 ))
    if [ "$h" -gt 0 ]; then printf "%dh%02dm" "$h" "$m"
    else printf "%dm" "$m"; fi
}
# Variable-setting variant: sets _V instead of printing (avoids subshell)
# _clip_v text max -> _V: text cut to max CHARACTERS, the last an ellipsis.
# LC_ALL=C is forced for the script (top of file), where ${#…} and ${:0:n}
# count bytes and would split a multibyte character, so the cut runs under a
# UTF-8 locale of its own. A max that is not a positive number leaves the
# text whole.
_clip_v() {
    _V="$1"
    case "$2" in ""|*[!0-9]*|0) return ;; esac
    local LC_ALL=C.UTF-8
    [ "${#_V}" -gt "$2" ] && _V="${_V:0:$(( $2 - 1 ))}…"
    return 0
}

_fmt_short_v() {
    local s=${1:-0}
    local h=$((s / 3600)) m=$(( (s % 3600) / 60 ))
    # from 100 hours on the minutes say nothing: "132h" (status line only)
    if [ "$h" -ge 100 ]; then
        _V="${h}h"
    elif [ "$h" -gt 0 ]; then
        [ "$m" -lt 10 ] && _V="${h}h0${m}m" || _V="${h}h${m}m"
    else
        _V="${m}m"
    fi
}
_short_project() {
    local p="${1%/}"
    local last="${p##*/}"
    local rest="${p%/*}"
    local second="${rest##*/}"
    local label
    if [ -n "$second" ] && [ "$second" != "$last" ]; then
        label="$second/$last"
    else
        label="$last"
    fi
    [ -n "$HOME_ORG" ] && label="${label#"$HOME_ORG"/}"
    echo "$label"
}
# Variable-setting variant
_short_project_v() {
    local p="${1%/}"
    local last="${p##*/}"
    local rest="${p%/*}"
    local second="${rest##*/}"
    if [ -n "$second" ] && [ "$second" != "$last" ]; then
        _V="$second/$last"
    else
        _V="$last"
    fi
    [ -n "$HOME_ORG" ] && _V="${_V#"$HOME_ORG"/}"
}
# Statusline project label: optionally anchor to the git repo root (so subdirs and
# worktrees show the repo), then shorten + drop HOME_ORG. Sets _V.
_project_label_v() {
    local path="$1"
    if [ -n "$path" ] && [ "${PROJECT_GIT_ANCHOR:-false}" = true ] && command -v git &>/dev/null; then
        # --show-toplevel is WORKTREE-scoped: inside a linked worktree it returns
        # that worktree's own root, i.e. it anchors to the very thing this option
        # exists to escape. The shared repo is --git-common-dir. Measured
        # 2026-08-07 with agent worktrees live: --show-toplevel gave
        # <repo>/.claude/worktrees/agent-<id> while --git-common-dir gave
        # <repo>/.git, so every agent lane silently booked its time under a
        # separate "project" that vanishes with the worktree.
        local common; common=$(git -C "$path" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
        if [ -n "$common" ] && [ "${common##*/}" = ".git" ]; then
            path="${common%/.git}"
        else
            # --path-format needs git >= 2.31, and a non-standard layout may put
            # the common dir somewhere that is not <repo>/.git. Falling back to
            # the old behaviour is right: it is correct for subdirectories, which
            # is the common case, and wrong only where it was always wrong.
            local top; top=$(git -C "$path" rev-parse --show-toplevel 2>/dev/null)
            [ -n "$top" ] && path="$top"
        fi
    fi
    _short_project_v "$path"
}
# Statusline AGGREGATION KEY: the path a project's time is counted under.
# Sets _V (the root path) and _V_ANCHORED (true when the git anchor actually
# resolved — which is what licenses folding the paths BELOW the root into it).
#
# The git resolution is a deliberate second copy of _project_label_v's, not a
# shared call: tests/label-git-anchor.sh extracts _project_label_v verbatim with
# awk and sources it on its own, so delegating from there would leave the
# extracted function calling a name that is not in the extract. The copy is
# pinned against the original on the same cases by tests/project-total-fold.sh,
# so a divergence goes red rather than drifting quietly.
_project_root_v() {
    local path="$1"
    _V_ANCHORED=false
    if [ -n "$path" ] && [ "${PROJECT_GIT_ANCHOR:-false}" = true ] && command -v git &>/dev/null; then
        local common; common=$(git -C "$path" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
        if [ -n "$common" ] && [ "${common##*/}" = ".git" ]; then
            path="${common%/.git}"; _V_ANCHORED=true
        else
            local top; top=$(git -C "$path" rev-parse --show-toplevel 2>/dev/null)
            [ -n "$top" ] && { path="$top"; _V_ANCHORED=true; }
        fi
    fi
    _V="$path"
}

# ============================================================
# Cold-cache guard — runs on UserPromptSubmit (log --prompt)
# ============================================================
# After an idle gap past the prompt-cache TTL, the next request silently
# re-writes the entire conversation prefix at the cache-write premium.
# Claude Code warns about this on resume-from-closed but not in an open idle
# session — its own check is the same clock math used here (idle time vs the
# TTL it requested; see docs/cache-ttl-verification.md). This guard blocks
# the first prompt after such a gap — once — so the user can /compact or
# /clear at the only moment that's cheap; resubmitting proceeds normally
# (the blocked prompt is copied to the clipboard to make that resend cheap).
# Every failure path returns silently: the guard must never block on error.
_cold_guard() {
    [ "${CACHE_GUARD_TTL:-0}" -gt 0 ] 2>/dev/null || return 0
    local sid="${HOOK_SESSION_ID:-}"
    [ -n "$sid" ] || return 0

    local now gap
    now=$(date +%s)

    # Both the context size and the idle gap come from the last logged token
    # entry for this session.
    #
    # NOT the transcript mtime, which is what this guard measured until
    # 2026-07-22 and why it never fired once across seven cold rewrites:
    # Claude Code appends the user message to the transcript *before* running
    # the UserPromptSubmit hook, so by the time we look, the file was written
    # milliseconds ago and the gap reads ~0. A token entry is only written
    # when a new API response arrives, which is precisely the event that last
    # warmed the cache — so its age is the idle gap we actually want.
    local line tmp last_tok=""
    while IFS= read -r line; do
        case "$line" in
            *'"type":"tokens"'*'"s":"'"$sid"'"'*) last_tok="$line" ;;
        esac
    done < <(tail -n 2000 "$LOGFILE" 2>/dev/null)
    [ -n "$last_tok" ] || return 0
    local cr cc ui
    # Trailing `}` strip: these fields are mid-record in every entry the
    # writer emits, so `%%,*` is enough today. If one ever lands last, the
    # captured value would carry the closing brace, fail the digit check
    # below, and silently switch this guard off — the failure mode it exists
    # to prevent. One substitution buys immunity to that.
    tmp="${last_tok#*\"cr\":}"; cr="${tmp%%,*}"; cr="${cr%\}}"
    tmp="${last_tok#*\"cc\":}"; cc="${tmp%%,*}"; cc="${cc%\}}"
    tmp="${last_tok#*\"ui\":}"; ui="${tmp%%,*}"; ui="${ui%\}}"
    tmp="${last_tok#*\"t\":}"; local last_ts="${tmp%%,*}"
    [ -n "$cr" ] && [ -n "$cc" ] && [ -n "$ui" ] && [ -n "$last_ts" ] || return 0
    case "${cr}${cc}${ui}${last_ts}" in *[!0-9]*) return 0 ;; esac
    local ctx_tok=$(( cr + cc + ui ))
    gap=$(( now - last_ts ))

    # Warn at 0.9×TTL, mirroring Claude Code's own warmth test
    # (`elapsed < TTL×0.9 ⟺ warm`, see docs/cache-ttl-verification.md): it
    # treats the cache as cold once 90% of the TTL has passed, giving a safety
    # margin so the warning lands just before — not after — the cache is gone.
    # CACHE_GUARD_TTL is the cache TTL itself; the warn point is derived.
    local warn_after=$(( CACHE_GUARD_TTL * 9 / 10 ))
    local met=0
    [ "$gap" -ge "$warn_after" ] \
        && [ "$ctx_tok" -ge "${CACHE_GUARD_MIN_CTX:-50000}" ] && met=1

    # Shadow entry on every evaluation, including the silent ones. A guard
    # that only records its hits cannot be told apart from a guard that never
    # runs — which is exactly how the transcript-mtime bug stayed invisible.
    # These make the miss rate measurable instead of assumed; tests/ replays
    # them. Kept 90 days by rotation, same as the hit entries.
    #
    # `met` is "both thresholds cleared", NOT "the user saw a warning": the
    # one-shot marker below still suppresses repeats within a single gap. The
    # k="warn" entries are the record of warnings actually delivered.
    (
        flock -w 2 9 2>/dev/null || true
        printf '{"type":"cold","t":%d,"s":"%s","k":"gauge","met":%d,"gap":%d,"ctx":%d}\n' \
            "$now" "$sid" "$met" "$gap" "$ctx_tok" >> "$LOGFILE"
    ) 9>"${LOGFILE}.lock"

    [ "$met" -eq 1 ] || return 0

    # A compact boundary NEWER than the last tokens entry means the context
    # that entry describes no longer exists: compaction writes no tokens
    # entry, so ctx_tok and gap above are pre-compact numbers. The old prefix
    # is already discarded — the next send writes the new (small) context
    # fresh no matter what the user does — and "compact now" was just done.
    # Observed 2026-08-05: warned "~422k context" sixty seconds after a
    # /compact that left ~57k. The boundary lives only in the transcript.
    # jq is fine here — this path is only reached past both thresholds, not
    # on every prompt (same reasoning as the clipboard block below).
    if [ -n "${HOOK_TRANSCRIPT:-}" ] && [ -f "$HOOK_TRANSCRIPT" ]; then
        local _bnd_info _bnd
        _bnd_info=$(_cw_compact_boundary_info "$HOOK_TRANSCRIPT")
        _bnd=${_bnd_info%% *}
        if [ "$_bnd" -gt "$last_ts" ] 2>/dev/null; then
            # Shadow entry, same rationale as the gauge one: a silent
            # suppression must be distinguishable from a guard that never ran.
            (
                flock -w 2 9 2>/dev/null || true
                printf '{"type":"cold","t":%d,"s":"%s","k":"stale-ctx","gap":%d,"ctx":%d,"bnd":%d}\n' \
                    "$now" "$sid" "$gap" "$ctx_tok" "$_bnd" >> "$LOGFILE"
            ) 9>"${LOGFILE}.lock"
            return 0
        fi
    fi

    # One-shot per idle gap: a marker newer than the last API response means
    # we already warned about this gap and the user chose to resubmit.
    local marker="${LOGDIR}/.cold_guard_last"
    if [ -f "$marker" ]; then
        local m_sid=""
        read -r m_sid < "$marker" 2>/dev/null
        _mtime_v "$marker"
        [ "$m_sid" = "$sid" ] && [ "${_V:-0}" -gt "$last_ts" ] && return 0
    fi
    echo "$sid" > "$marker" 2>/dev/null

    # Persist the event for longitudinal analysis (kept 90 days by rotation)
    (
        flock -w 2 9 2>/dev/null || true
        printf '{"type":"cold","t":%d,"s":"%s","k":"warn","gap":%d,"ctx":%d}\n' \
            "$now" "$sid" "$gap" "$ctx_tok" >> "$LOGFILE"
    ) 9>"${LOGFILE}.lock"

    # Copy the blocked prompt to the system clipboard so resending is
    # paste-and-submit, not a hand-select from scrollback — the whole point
    # of the guard is to make the cheap moment cheap, and re-typing a large
    # prompt is its own tax. Best-effort across platforms (wl-copy Wayland,
    # pbcopy macOS, xclip/xsel X11); backgrounded and output-swallowed so a
    # missing tool or a dead clipboard daemon never hangs or fails the hook
    # (line 837's prime directive). Opt out with CACHE_GUARD_CLIPBOARD=false.
    # jq is fine here — the block path is rare, unlike the log hot path.
    local copied=0
    if [ "${CACHE_GUARD_CLIPBOARD:-true}" != "false" ]; then
        local _prompt; _prompt=$(printf '%s' "$_STDIN_JSON" | jq -r '.prompt // empty' 2>/dev/null)
        if [ -n "$_prompt" ]; then
            local _clip=""
            if command -v wl-copy >/dev/null 2>&1;   then _clip="wl-copy"
            elif command -v pbcopy >/dev/null 2>&1;  then _clip="pbcopy"
            elif command -v xclip >/dev/null 2>&1;   then _clip="xclip -selection clipboard"
            elif command -v xsel >/dev/null 2>&1;    then _clip="xsel --clipboard --input"
            fi
            if [ -n "$_clip" ]; then
                ( printf '%s' "$_prompt" | $_clip >/dev/null 2>&1 & ) 2>/dev/null
                copied=1
            fi
        fi
    fi

    local gap_h=$(( gap / 3600 )) gap_m=$(( (gap % 3600) / 60 ))

    # Session-to-date rewrite tally. The ❄ statusline token shows only the
    # LAST hit, and shows it at whatever age it had when the statusline was
    # last rendered — an idle CLI never re-renders, so a hours-old event can
    # sit there reading "(7m)" and be mistaken for something that just
    # happened (observed 2026-07-27). This block is generated at read time,
    # by definition: whatever it says is true right now. A running total is
    # also the number that answers "is this costing me anything", which a
    # single most-recent event never does.
    local _tally=""
    if [ -f "$LOGFILE" ]; then
        local _hits _hitcc
        _hits=$(grep -c "\"k\":\"hit\".*\"s\":\"${sid}\"\|\"s\":\"${sid}\".*\"k\":\"hit\"" \
            "$LOGFILE" 2>/dev/null) || _hits=0
        case "${_hits:-}" in ''|*[!0-9]*) _hits=0 ;; esac
        # k:"hit-retract" markers cancel their matching hits (late-bind
        # resume-split); the tally must not report a retracted hit as cost.
        local _rt
        _rt=$(grep -c "\"k\":\"hit-retract\".*\"s\":\"${sid}\"\|\"s\":\"${sid}\".*\"k\":\"hit-retract\"" \
            "$LOGFILE" 2>/dev/null) || _rt=0
        case "${_rt:-}" in ''|*[!0-9]*) _rt=0 ;; esac
        _hits=$(( _hits - _rt )); [ "$_hits" -lt 0 ] && _hits=0
        if [ "$_hits" -gt 0 ]; then
            # Sum cc (tokens re-written at the write premium) across this
            # session's hits — the felt cost, not an event count — minus the
            # cc carried on each retract marker.
            _hitcc=$(grep "\"s\":\"${sid}\"" "$LOGFILE" 2>/dev/null \
                | grep "\"k\":\"hit\"" \
                | sed -n 's/.*"cc":\([0-9]*\).*/\1/p' \
                | awk '{s+=$1} END {print s+0}') || _hitcc=0
            case "${_hitcc:-}" in ''|*[!0-9]*) _hitcc=0 ;; esac
            local _rtcc
            _rtcc=$(grep "\"s\":\"${sid}\"" "$LOGFILE" 2>/dev/null \
                | grep "\"k\":\"hit-retract\"" \
                | sed -n 's/.*"cc":\([0-9]*\).*/\1/p' \
                | awk '{s+=$1} END {print s+0}') || _rtcc=0
            case "${_rtcc:-}" in ''|*[!0-9]*) _rtcc=0 ;; esac
            _hitcc=$(( _hitcc - _rtcc )); [ "$_hitcc" -lt 0 ] && _hitcc=0
            _tally=" Session so far: ${_hits} rewrite(s), ~$(( _hitcc / 1000 ))k."
        fi
    fi

    local _resend
    if [ "$copied" -eq 1 ]; then
        # "prompt text" not "prompt": the UserPromptSubmit payload carries only
        # the .prompt string — no image/attachment field exists (verified against
        # the hooks doc), so a pasted image can't be copied and must be
        # re-attached by hand. The word "text" signals that boundary without a
        # clutter line the hook can't scope (it can't detect whether an image
        # was pasted, so any explicit caveat would fire on every text-only block).
        _resend="Your prompt text is on the clipboard — paste and submit to send anyway (also echoed below)."
    else
        _resend="To send anyway, submit the prompt again — it is echoed below."
    fi
    printf '{"decision":"block","reason":"❄ Prompt cache likely cold: idle %dh%02dm (TTL %dmin) with ~%dk context. Sending now re-writes the whole context at the cache-write premium — cheapest moment to /compact or /clear is now.%s %s Warns once per gap."}' \
        "$gap_h" "$gap_m" "$(( CACHE_GUARD_TTL / 60 ))" "$(( ctx_tok / 1000 ))" "$_tally" "$_resend"
}

# ============================================================
# Who sent this prompt? Sets _V to "prompt" (a person) or "auto".
# ============================================================
# UserPromptSubmit also runs for timers, messages from other sessions and
# agents reporting back, and its input does not say which. The transcript does,
# but only AFTER the hook: measured 2026-12-26 on 2.1.354, the record of the
# prompt is not there yet while the hook runs. So the caller waits in the
# background and reads what was written behind $2 (the file size at the hook).
# The first of these decides:
#   "promptSource":"system"                a timer, a session, an agent
#   "promptSource":"typed" (or "queued")   a person
#   a queued_command attachment            a message during a turn, by its origin
# Escaped quotes inside message text (\") never match. Nothing found in time,
# as for a typed slash command, means a person: what was assumed before.
_prompt_sender_v() { # transcript, offset
    local tries="${PROMPT_SENDER_TRIES:-20}" hit
    _V="prompt"
    [ -f "$1" ] || return 0
    while [ "$tries" -gt 0 ]; do
        hit=$(tail -c "+$(( $2 + 1 ))" "$1" 2>/dev/null \
            | grep -E '"promptSource":"|"type":"queued_command"' | head -n 1)
        case "$hit" in
            "") ;;
            *'"promptSource":"system"'*) _V="auto"; return 0 ;;
            *'"promptSource":"'*) return 0 ;;
            *'"origin":{"kind":"human"'*) return 0 ;;
            *) _V="auto"; return 0 ;;
        esac
        sleep 0.5; tries=$(( tries - 1 ))
    done
}

# ============================================================
# Subcommand: log — append a JSONL entry (called by hooks)
# ============================================================
cmd_log() {
    exec 2>/dev/null  # Claude Code treats any stderr as hook error (#34859)
    set +e  # hooks must not fail — a missed entry is better than blocking Claude Code

    # Skip logging when set by subprocesses (e.g. claude -p calls from hooks)
    # Prevents short-lived subprocess sessions from inflating Claude time
    [ "${CLAUDE_WORKTIME_SKIP_LOG:-}" = "1" ] && return 0

    mkdir -p "$LOGDIR"

    _read_hook_stdin

    local event="prompt"
    case "${1:-}" in
        --start)      event="start" ;;
        --prompt)     event="prompt" ;;
        --tool-start)
            event="tool_start"
            # these two ask you something: from here on it is a wait
            case "${_STDIN_JSON:0:8192}" in
                *'"tool_name":"AskUserQuestion"'*|*'"tool_name": "AskUserQuestion"'*) event="wait" ;;
                *'"tool_name":"ExitPlanMode"'*|*'"tool_name": "ExitPlanMode"'*) event="wait" ;;
            esac ;;
        --permission) event="wait" ;;
        --tool-end)   event="tool_end" ;;
        --response)   event="response" ;;
    esac

    local ts path branch session_id
    ts=$(date +%s)
    path="${HOOK_CWD:-$(pwd)}"
    branch=$(git -C "$path" branch --show-current 2>/dev/null || true)
    session_id="${HOOK_SESSION_ID:-unknown}"

    # Write JSONL directly — escape \ and " for valid JSON, avoid jq on hot path
    local jp="${path//\\/\\\\}"; jp="${jp//\"/\\\"}"
    local jb="${branch//\\/\\\\}"; jb="${jb//\"/\\\"}"
    local js="${session_id//\\/\\\\}"; js="${js//\"/\\\"}"
    _write_line() {
        if [ -n "$branch" ]; then
            printf '{"t":%d,"p":"%s","b":"%s","s":"%s","e":"%s"}\n' "$ts" "$jp" "$jb" "$js" "$event" >> "$LOGFILE"
        else
            printf '{"t":%d,"p":"%s","s":"%s","e":"%s"}\n' "$ts" "$jp" "$js" "$event" >> "$LOGFILE"
        fi
    }
    _write_event() {
        # flock: serialize log writes with rotation to prevent lost entries. A
        # lock file that cannot be opened (another user's) must not cost the event.
        (
            flock -w 2 9 2>/dev/null || true  # best-effort lock — don't block hooks
            _write_line
        ) 9>"${LOGFILE}.lock" || _write_line
    }
    if [ "$event" = "prompt" ] && [ -f "${HOOK_TRANSCRIPT:-}" ]; then
        # Written by a child once the sender is known; readers sort by .t, so a
        # line that lands a moment late changes nothing.
        local _size; _size=$(wc -c < "$HOOK_TRANSCRIPT")
        ( trap '' HUP; _prompt_sender_v "$HOOK_TRANSCRIPT" "${_size// /}"; event="$_V"; _write_event ) </dev/null >/dev/null 2>&1 &
    else
        _write_event
    fi

    if [ "$event" = "start" ]; then
        # Auto-rotate on session start
        $AUTO_ROTATE && [ -f "$LOGFILE" ] && _do_rotate true
        printf '{"systemMessage":"Session timer started at %s"}' "$(date +%H:%M)"
    elif [ "$event" = "prompt" ]; then
        # May block this prompt (one-shot) if the cache expired while idle
        _cold_guard
    fi
    return 0
}


# ============================================================
# Query helpers
# ============================================================

# Collect log files that may contain entries for the given time range
_log_files() {
    local since=${1:-0}
    # Always include the active log
    local files=("$LOGFILE")
    # If querying historical data, include matching archives
    if [ "$since" -gt 0 ]; then
        local f
        for f in "$LOGDIR"/activity-*.jsonl; do
            [ -f "$f" ] || continue
            files+=("$f")
        done
    fi
    printf '%s\n' "${files[@]}"
}

_entries() {
    local since=${1:-0} filter=${2:-} branch_filter=${3:-} session_filter=${4:-}
    local jq_filter=". | select((.type // null) == null) | select(.t >= $since)"
    [ -n "$filter" ] && jq_filter="$jq_filter | select(.p | test(\"$filter\"))"
    [ -n "$branch_filter" ] && jq_filter="$jq_filter | select(.b // \"\" | test(\"$branch_filter\"))"
    [ -n "$session_filter" ] && jq_filter="$jq_filter | select(.s | test(\"$session_filter\"))"

    local files
    # If filtering by session, always include archives (session may span rotation)
    local search_since="$since"
    [ -n "$session_filter" ] && search_since=1
    mapfile -t files < <(_log_files "$search_since")
    cat "${files[@]}" 2>/dev/null | jq -Rc 'fromjson? // empty' 2>/dev/null | jq -c "$jq_filter" 2>/dev/null || true
}

_current_session_id() {
    # Read last few lines to find session ID — avoids reading entire file
    # tail is safe even on large files; 50 lines covers any reasonable gap
    local line tmp sid
    while IFS= read -r line; do
        tmp="${line#*\"s\":\"}"
        [ "$tmp" = "$line" ] && continue  # no "s" field
        sid="${tmp%%\"*}"
        [ -n "$sid" ] && { echo "$sid"; return; }
    done < <(tail -50 "$LOGFILE" 2>/dev/null | _tac || true)
}

# Paths on stdin, one a line -> JSON {path: root of its repository}, for
# split_rule. Only paths inside their root's folder are put together; with the
# git anchor off, or outside a repository, a path stands for itself.
_path_groups() {
    local p r best n=0 i=0
    local -a paths roots
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        paths[$i]="$p"; i=$(( i + 1 ))
        _project_root_v "$p"
        [ "$_V_ANCHORED" = true ] && { roots[$n]="$_V"; n=$(( n + 1 )); }
    done
    local j k
    for (( j = 0; j < i; j++ )); do
        p="${paths[$j]}" best=""
        for (( k = 0; k < n; k++ )); do
            r="${roots[$k]}"
            [[ "$p" == "$r" || "$p" == "$r"/* ]] && [ "${#r}" -gt "${#best}" ] && best="$r"
        done
        printf '%s\t%s\n' "$p" "${best:-$p}"
    done | jq -Rn '[inputs | split("\t") | {key: .[0], value: .[1]}] | from_entries'
}

# Run "$@" in the background in a process group of its own: Claude Code ends a
# status line it cancels, and what was started with it, group and all.
_detached() {
    ( set -m; "$@" >/dev/null 2>&1 </dev/null & )
}

# ============================================================
# Totals stored by an earlier version, summed anew once
# ============================================================
# Stored totals were counted on the shared clock; week, month and today count by
# split_rule, so a week could be larger than the total beside it. Each rotation
# left one archive and one set of totals under the same name (period): where the
# archive is there, the period is summed anew from it. It is replaced only if the
# old rule, run over that archive, gives what is stored, within 2 minutes or 2%:
# then the archive is what the figure was made of. Every other period stays as it
# is. The replaced records are kept in summaries-before-v2.jsonl. Runs in the
# background under the rotation lock; nothing changes until the one swap at the
# end.
_resum_stored() {
    local done_file="${LOGDIR}/.resummed"
    _rotate_lock || return 0
    local snap="${LOGFILE}.snap.$$" work="${LOGDIR}/.resum.$$" ok=true
    # under the lock nobody else has work files: these are left by a dead one
    rm -f "${LOGFILE}".snap.* "${LOGFILE}".tmp.* "${LOGDIR}"/.resum.[0-9]* 2>/dev/null
    if [ ! -f "$done_file" ] && _log_open_copy "$snap"; then
        _resum_copy "$snap" "$work" || ok=false
        $ok && printf '%s\n' "${_RESUM_RESULT}" > "$done_file"
    fi
    rm -f "$snap" "$work".* "${LOGFILE}.tmp.$$" 2>/dev/null
    exec 8<&-
    _rotate_unlock
}

_resum_copy() { # copy of the log, prefix for work files
    local snap="$1" work="$2" period archive n=0 kept=0 groups
    : > "$work.old"; : > "$work.new"
    local periods
    periods=$(_safe_log "$snap" | jq -r 'select(.type == "summary" and .v == null) | .period // empty' | sort -u) || return 1
    while IFS= read -r period; do
        [ -n "$period" ] || continue
        case "$period" in *[!0-9W-]*) kept=$(( kept + 1 )); continue ;; esac
        archive="${LOGDIR}/activity-${period}.jsonl"
        if [ ! -f "$archive" ]; then kept=$(( kept + 1 )); continue; fi
        # the period's stored records; one written by this version keeps it as it is
        _safe_log "$snap" | jq -c --arg p "$period" 'select(.type == "summary" and .period == $p)' > "$work.have" || return 1
        grep -q '"v":2' "$work.have" && continue
        { grep -a '^{"t":' "$archive" || true; } | awk '!seen[$0]++' > "$work.events" || return 1
        groups=$(jq -nRr 'inputs | fromjson? | .p // empty' "$work.events" | sort -u | _path_groups)
        if jq -nRc --slurpfile have "$work.have" --arg period "$period" --argjson pause "$PAUSE_THRESHOLD" --argjson silent "$SILENT_WORK_MAX" --argjson groups "${groups:-null}" "
                ${JQ_CALC}
                [inputs | fromjson?] | sort_by(.t)
                | ([\$have[] | .active] | add // 0) as \$stored
                | ([split_by_project(\$pause)[] | .active] | add // 0) as \$again
                | if (\$again - \$stored | fabs) > ([120, \$stored / 50] | max)
                    or (([\$have[] | .p] - [.[] | .p]) | length) > 0 then error(\"differs\") else . end
                | split_rule(\$pause; \$silent; \$groups // {})
                | {type: \"summary\", p: .p, active: .active, claude: .claude, user: .user, period: \$period, v: 2, resum: true}
            " "$work.events" > "$work.one" 2>/dev/null && [ -s "$work.one" ]; then
            cat "$work.one" >> "$work.new"
            # the lines as they stand in the log, to take them out
            { grep -a -F "\"period\":\"${period}\"" "$snap" || true; } | { grep -a '"type":"summary"' || true; } >> "$work.old"
            n=$(( n + 1 ))
        else
            kept=$(( kept + 1 ))
        fi
    done <<< "$periods"
    _RESUM_RESULT="summed anew: $n, kept as stored: $kept"
    [ "$n" -gt 0 ] || return 0
    cat "$work.old" >> "${LOGDIR}/summaries-before-v2.jsonl" || return 1
    { cat "$work.new"; grep -a -v -x -F -f "$work.old" "$snap" || true; } > "${LOGFILE}.tmp.$$" || return 1
    _log_swap "${LOGFILE}.tmp.$$"
}

# --restore-sums: the stored totals as they were before they were summed anew.
# Only the records that summing wrote are taken out; .resummed stays, so it does
# not happen again.
_restore_sums() {
    local backup="${LOGDIR}/summaries-before-v2.jsonl" _try=0
    [ -s "$backup" ] && [ -f "$LOGFILE" ] || { echo "Nothing to restore: no stored totals were summed anew"; return 0; }
    until _rotate_lock; do
        _try=$(( _try + 1 ))
        [ "$_try" -lt 50 ] || { echo "A rotation is running, try again"; return 1; }
        sleep 0.2
    done
    local snap="${LOGFILE}.snap.$$" rc=1
    if _log_open_copy "$snap"; then
        if ! grep -a -q '"resum":true}' "$snap"; then
            echo "Nothing to restore: no stored totals were summed anew"; rc=0
        elif { awk '!seen[$0]++' "$backup"; grep -a -v '"resum":true}' "$snap" || true; } > "${LOGFILE}.tmp.$$" \
             && _log_swap "${LOGFILE}.tmp.$$"; then
            : > "${LOGDIR}/.resummed"
            echo "Restored the stored totals of before"; rc=0
        fi
    fi
    rm -f "$snap" "${LOGFILE}.tmp.$$" 2>/dev/null
    exec 8<&-
    _rotate_unlock
    return $rc
}

# ============================================================
# Week and month of a project ({week_project}, {month_project})
# ============================================================
# The days before today are summed once, per day and path, and kept in
# .days_cache; a draw only adds them up. A day is summed from its events, by the
# rule of the total (split_rule), each day by itself as daily rotation
# does it. Built in the background, never during a draw.
#
# .days_cache: "v4 <built on> <days from> <pause> <oldest event on file>", then
# one "day TAB seconds TAB path" per line.
_days_build() { # today (date), its midnight, first day needed (date), cache
    local today="$1" today_ts="$2" need="$3" cache="$4" start="$3" keep="" first
    local v built from pause rest
    if [ -f "$cache" ] && read -r v built from pause rest < "$cache" \
       && [ "$v" = v4 ] && [ "$pause" = "$PAUSE_THRESHOLD/$SILENT_WORK_MAX" ] && ! [[ "$from" > "$need" ]]; then
        start="$built"
        keep=$(awk -F '\t' -v a="$need" -v b="$built" 'NR > 1 && $1 >= a && $1 < b' "$cache")
    fi
    local start_ts f; start_ts=$(_date_parse "$start")
    [ "$start_ts" -gt 0 ] || return 1
    # The log is copied first and read last: rotation appends to an archive before
    # it takes the events out of the log, so none is missed. Events seen twice are
    # dropped without sorting: those of one second keep the order they were
    # written in.
    local -a files
    files=()
    for f in "$LOGDIR"/activity-*.jsonl; do
        [ -f "$f" ] || continue
        _mtime_v "$f"; [ "$_V" -ge "$start_ts" ] && files[${#files[@]}]="$f"
    done
    first=$( for f in "$LOGDIR"/activity-*.jsonl "$LOGFILE"; do
                 [ -f "$f" ] && grep -a -m 1 '^{"t":' "$f"
             done | cut -c 6-15 | sort | head -n 1 )
    local rows events="${cache}.events.$$" groups
    cat "$LOGFILE" > "${events}.log" 2>/dev/null
    files[${#files[@]}]="${events}.log"
    cat "${files[@]}" | { grep -a '^{"t":' || true; } | awk '!seen[$0]++' > "$events" || return 1
    rm -f "${events}.log"
    groups=$(jq -nRr 'inputs | fromjson? | .p // empty' "$events" | sort -u | _path_groups)
    rows=$(jq -nRr --argjson from "$start_ts" --argjson to "$today_ts" --argjson pause "$PAUSE_THRESHOLD" --argjson silent "$SILENT_WORK_MAX" --argjson groups "${groups:-null}" "
        ${JQ_CALC}
        [inputs | fromjson? | select(.t >= \$from and .t < \$to)] | sort_by(.t)
        | group_by(.t | strflocaltime(\"%Y-%m-%d\"))[]
        | (.[0].t | strflocaltime(\"%Y-%m-%d\")) as \$d
        | split_rule(\$pause; \$silent; \$groups // {})
        | select(.active > 0)
        | \"\(\$d)\t\(.active)\t\(.p)\"
    " "$events") || { rm -f "$events"; return 1; }
    rm -f "$events"
    { printf 'v4 %s %s %s %s\n' "$today" "$need" "$PAUSE_THRESHOLD/$SILENT_WORK_MAX" "${first:-0}"
      [ -n "$keep" ] && printf '%s\n' "$keep"
      [ -n "$rows" ] && printf '%s\n' "$rows"
      :
    } > "${cache}.$$" && mv "${cache}.$$" "$cache"
}

# Sets _WEEK and _MONTH: the project's time this week (from Monday) and this
# month, today included. "…" while the past days are being summed, "≥" in front
# where the oldest data on file is younger than the start of the period.
_period_totals_v() { # root, fold, today's seconds, today's midnight, now
    local root="$1" fold="$2" today_secs="$3" today_ts="$4" now="$5"
    local today monday month need dow cache="${LOGDIR}/.days_cache"
    today=$(_date_at $(( today_ts + 43200 )) %Y-%m-%d)
    dow=$(_date_at $(( today_ts + 43200 )) %u)
    monday=$(_date_at $(( today_ts + 43200 - (dow - 1) * 86400 )) %Y-%m-%d)
    month="${today%??}01"
    need="$monday"; [[ "$month" < "$need" ]] && need="$month"
    local v built from pause first
    _WEEK="…" _MONTH="…"
    if ! { [ -f "$cache" ] && read -r v built from pause first < "$cache" \
           && [ "$v" = v4 ] && [ "$built" = "$today" ] && [ "$pause" = "$PAUSE_THRESHOLD/$SILENT_WORK_MAX" ] \
           && ! [[ "$from" > "$need" ]]; }; then
        # at most one build a minute, so a failing one cannot pile up
        _mtime_v "${cache}.try"
        if [ $(( now - _V )) -ge 60 ]; then
            touch "${cache}.try" 2>/dev/null
            _detached _days_build "$today" "$today_ts" "$need" "$cache"
        fi
        return
    fi
    local w m
    read -r w m <<< "$(CW_ROOT="$root" awk -F '\t' -v fold="$fold" -v week="$monday" -v month="$month" '
        NR > 1 && ($3 == ENVIRON["CW_ROOT"] || (fold == "true" && index($3, ENVIRON["CW_ROOT"] "/") == 1)) {
            if ($1 >= week) w += $2
            if ($1 >= month) m += $2
        }
        END { printf "%d %d\n", w, m }' "$cache")"
    _fmt_short_v $(( ${w:-0} + today_secs )); _WEEK="$_V"
    _fmt_short_v $(( ${m:-0} + today_secs )); _MONTH="$_V"
    [ "${first:-0}" -ge "$(_date_parse "$monday")" ] && _WEEK="≥$_WEEK"
    [ "${first:-0}" -ge "$(_date_parse "$month")" ] && _MONTH="≥$_MONTH"
    return 0
}

# ============================================================
# Statusline
# ============================================================

mode_statusline() {
    # Disable errexit in statusline — a crash should never blank the display
    set +e

    _read_hook_stdin

    local sid="${HOOK_SESSION_ID:-$(_current_session_id)}"
    [ -z "$sid" ] && { printf '%s' "⏱ --"; return; }

    local now=$(date +%s)

    local today_start; today_start=$(_today_start)

    # once after an update; at most one try a minute
    if [ ! -f "${LOGDIR}/.resummed" ] && [ -f "$LOGFILE" ]; then
        _mtime_v "${LOGDIR}/.resummed.try"
        if [ $(( now - _V )) -ge 60 ]; then
            touch "${LOGDIR}/.resummed.try" 2>/dev/null
            _detached _resum_stored
        fi
    fi

    # Single jq call: compute session info + today + today_project + project_total
    local all_info
    local _jq_query="
        ${JQ_CALC}
        . as \$raw
        | [.[] | select((.type // null) == null)] as \$all
        | (\$all | sort_by(.t)) as \$stream
        | (\$stream | map(select(.s == \$sid))) as \$session
        | (\$stream | map(select(.t >= \$since))) as \$today
        | (\$today | project_figures(\$pause; \$silent; \$proot; \$pfold)) as \$tp
        # after a rotation the log holds today only: then the two are the same
        | (if (\$stream | length) == (\$today | length) then \$tp
           else (\$stream | project_figures(\$pause; \$silent; \$proot; \$pfold)) end) as \$tot
        | [\$raw[] | select(.type == \"summary\") | select(in_project(\$proot; \$pfold))] as \$sums
        | (\$today | away_spans(\$pause; \$credit)) as \$away
        | (\$today | calc_active(\$pause)) as \$tact
        | {
            session_active: (\$session | calc_active(\$pause)),
            first_t: (\$session | if length > 0 then .[0].t else 0 end),
            last_break: (\$away | if length > 0 then last | (.to_t - .from_t) else 0 end),
            since_break: (if (\$away | length) > 0 then \$today[\$away[-1].return_idx:] | calc_active(\$pause)
                  else \$tact end),
            # no break yet, and the day began soon enough after midnight that the
            # streak may have begun before it
            streak_open: ((\$away | length) == 0 and (\$today | length) > 0 and (\$today[0].t - \$since) <= (\$pause + \$credit)),
            first_prompt_t: (first(\$today[] | select(.e == \"prompt\" or .e == \"start\") | .t) // 0),
            project: \$proot,
            branch: (\$session | [.[] | select(in_project(\$proot; \$pfold)) | .b // empty] | if length > 0 then last else \"\" end),
            today_first_t: (\$today | if length > 0 then .[0].t else 0 end),
            today_active: \$tact,
            today_project_active: \$tp.active,
            today_project_split: {claude: \$tp.claude, user: \$tp.user},
            project_total_active: (\$tot.active + ([\$sums[] | .active] | add // 0)),
            project_total_split: {
                claude: (\$tot.claude + ([\$sums[] | .claude // 0] | add // 0)),
                user: (\$tot.user + ([\$sums[] | .user // 0] | add // 0))
            },
            timeline: (if (\$today | length) > 0 then
                # One character per time slot (configurable via TIMELINE_SLOT)
                # \$tlwork = present (worked more than half the slot), \$tlaway = away
                (\$today[0].t) as \$tstart
                | ((\$tstart / \$slot) | floor) as \$first_slot
                | ((\$now / \$slot) | floor) as \$current_slot
                | [\$away[] | {from: .from_t, to: .to_t}] as \$away_intervals
                | [range(\$first_slot; \$current_slot + 1) | . as \$s
                    | (\$s * \$slot) as \$slot_start
                    | ((\$s + 1) * \$slot) as \$slot_end
                    | ([(\$slot_start), \$tstart] | max) as \$eff_start
                    | ([(\$slot_end), \$now] | min) as \$eff_end
                    | (\$eff_end - \$eff_start) as \$slot_len
                    # Skip current slot until at least half has elapsed
                    | select(\$slot_len >= (\$slot / 2) or \$slot_end <= \$now)
                    | ([\$away_intervals[]
                        | ([.from, \$eff_start] | max) as \$os
                        | ([.to, \$eff_end] | min) as \$oe
                        | if \$oe > \$os then (\$oe - \$os) else 0 end
                      ] | add // 0) as \$away_in_slot
                    | if \$slot_len > 0 and (\$away_in_slot < (\$slot_len / 2)) then \$tlwork else \$tlaway end
                ] | join(\"\")
              else \"\" end)
        }
        | [.session_active, .first_t, .last_break, .since_break, .project, .branch, .today_first_t, .today_active, .today_project_active, .project_total_active, .today_project_split.claude, .today_project_split.user, .project_total_split.claude, .project_total_split.user, .timeline, .streak_open, .first_prompt_t]
        | map(. // \"\" | tostring) | join(\"\\u001e\")
    "
    local all_formats=""
    local _gname _gvar
    for _gname in ${STATUSLINE_1:-} ${STATUSLINE_2:-} ${STATUSLINE_3:-}; do
        _gvar="GROUP_${_gname}"
        all_formats="${all_formats}${!_gvar:-}"
    done
    local _credit="${CLAUDE_CREDIT:-0}"
    [ "$_credit" -le 0 ] 2>/dev/null && _credit=$(( PAUSE_THRESHOLD / 3 ))
    local _tl_work="${TIMELINE_CHAR_WORK:-▪}" _tl_away="${TIMELINE_CHAR_AWAY:-·}"
    # A glyph pair that collides would make every slot read as "present" and
    # break the leading-away trim below; fall back rather than lie.
    [ "$_tl_work" = "$_tl_away" ] && { _tl_work="▪"; _tl_away="·"; }
    # The AGGREGATION KEY for every per-project number below, resolved from the
    # same expression the log writer stamps into .p (see cmd_log), through the
    # same git anchor the label uses. That is the point: before 2026-08-08 the
    # key was the RAW logged cwd while the label was the ANCHORED one, so the
    # statusline showed "dotfiles" over a total that counted one exact cwd and
    # treated every subdirectory and agent worktree of the same repo as a
    # separate project. Deriving both from one value makes them equal by
    # construction rather than by convention.
    local _proot _pfold
    # The line stays on the repo the session was STARTED in: the cwd follows
    # every `cd` Claude makes, so a short job in another repo swapped the whole
    # line to that repo's numbers. Only a start folder that is itself a repo
    # counts; a session started above its repos (~/dev) keeps following the cwd.
    _V_ANCHORED=false
    [ -n "$HOOK_PROJECT_DIR" ] && _project_root_v "$HOOK_PROJECT_DIR"
    [ "$_V_ANCHORED" = true ] || _project_root_v "${HOOK_CWD:-$(pwd)}"
    _proot="$_V"; _pfold="$_V_ANCHORED"
    # Folding claims every path BELOW the root, which is only meaningful once a
    # real repo root resolved. With the anchor off the root is the raw cwd and
    # exact match is the whole rule; an empty root must never fold, since
    # "" + "/" is a prefix of every absolute path.
    [ -n "$_proot" ] || _pfold=false
    local _jq_args=(--argjson pause "$PAUSE_THRESHOLD" --argjson silent "$SILENT_WORK_MAX" --argjson credit "$_credit" --argjson since "$today_start" --arg sid "$sid" --argjson now "$now" --argjson slot "${TIMELINE_SLOT:-1800}" --arg tlwork "$_tl_work" --arg tlaway "$_tl_away" --arg proot "$_proot" --argjson pfold "$_pfold")

    # The line is made of events and summaries. The other records (cold, cost,
    # tokens) are left out before jq sees them: they are many, stay for weeks,
    # and parsing them was a large part of every draw.
    _draw_log() { grep -a -v -e '^{"type":"cold"' -e '^{"type":"cost"' -e '^{"type":"tokens"' "$LOGFILE" || true; }
    # Fast path: direct read. Fallback: skip corrupt lines.
    all_info=$(_draw_log | jq -sr "${_jq_args[@]}" "$_jq_query" 2>/dev/null) \
        || all_info=$(_draw_log | jq -Rc 'fromjson? // empty' 2>/dev/null | jq -sr "${_jq_args[@]}" "$_jq_query" 2>/dev/null)
    # If both paths failed, show minimal display
    [ -z "$all_info" ] && { printf '%s' "${COLOR_NORMAL}⏱ --${COLOR_DEFAULT}"; return; }

    local session_active session_first last_break since_break project branch today_first today_active today_project_active project_total_active today_claude_active today_you_active total_claude_active total_you_active tok_timeline
    IFS=$'\x1e' read -r session_active session_first last_break since_break project branch today_first today_active today_project_active project_total_active today_claude_active today_you_active total_claude_active total_you_active tok_timeline streak_open first_prompt <<< "$all_info"

    # {since_break} runs over midnight: with no break yet today, look at the day
    # before too, in the log or in the newest archive rotation moved it to. What
    # that day adds to today's figure changes only when today's first prompt
    # arrives, so it is read once and kept in .streak.
    if [ "$streak_open" = true ]; then
        local _sb_key="$today_start $PAUSE_THRESHOLD $_credit ${first_prompt:-0}"
        local _sb_carry="" _k1 _k2 _k3 _k4 _k5
        if [ -f "${LOGDIR}/.streak" ] && read -r _k1 _k2 _k3 _k4 _k5 < "${LOGDIR}/.streak" \
           && [ "$_k1 $_k2 $_k3 $_k4" = "$_sb_key" ]; then
            _sb_carry=$_k5
        else
            local _sb_file _sb_prev=""
            for _sb_file in "$LOGDIR"/activity-*.jsonl; do [ -f "$_sb_file" ] && _sb_prev="$_sb_file"; done
            _sb_carry=$(cat ${_sb_prev:+"$_sb_prev"} "$LOGFILE" 2>/dev/null | grep -a -v '^{"type":' \
                | jq -Rc 'fromjson? // empty' 2>/dev/null \
                | jq -sr "${_jq_args[@]}" "${JQ_CALC}
                    [.[] | select((.type // null) == null and .t >= \$since - 86400)] | sort_by(.t)
                    | . as \$all | away_spans(\$pause; \$credit) as \$away
                    | ((if (\$away | length) > 0 then \$all[\$away[-1].return_idx:] else \$all end)
                       | calc_active(\$pause))
                      - (\$all | map(select(.t >= \$since)) | calc_active(\$pause))" 2>/dev/null)
            [ -n "$_sb_carry" ] && printf '%s %s\n' "$_sb_key" "$_sb_carry" > "${LOGDIR}/.streak" 2>/dev/null
        fi
        [ -n "$_sb_carry" ] && since_break=$(( since_break + _sb_carry ))
    fi

    local session_wall=$(( now - ${session_first:-$now} ))
    local today_wall=0
    [ "${today_first:-0}" -gt 0 ] && today_wall=$(( now - today_first ))

    local color="$COLOR_NORMAL"

    # Build tokens (using _v variants to avoid subshells)
    local tok_session tok_session_wall tok_today tok_today_wall tok_today_project tok_today_claude tok_today_you tok_project_total tok_project tok_branch tok_last_break tok_since_break tok_git
    _fmt_short_v "$session_active"; tok_session="$_V"
    _fmt_short_v "$session_wall"; tok_session_wall="$_V"
    _fmt_short_v "$today_active"; tok_today="$_V"
    _fmt_short_v "$today_wall"; tok_today_wall="$_V"
    local tok_today_start="" tok_today_now=""
    local _tl_slot0=$(( ${today_first:-0} / ${TIMELINE_SLOT:-1800} ))  # slot of the first glyph shown
    # Trim leading away-slots from timeline and adjust start time
    if [ -n "$tok_timeline" ]; then
        local trimmed="${tok_timeline#"${tok_timeline%%"$_tl_work"*}"}"
        if [ -n "$trimmed" ]; then
            # Count leading away-slots as GLYPHS, not bytes. LC_ALL=C is forced
            # (see top of file), so ${#…} counts bytes and · is 2 bytes — a byte
            # delta would double the count and push today_start hours forward.
            local _away="${tok_timeline%%"$_tl_work"*}" trimmed_count=0
            while [ -n "$_away" ]; do _away="${_away#"$_tl_away"}"; trimmed_count=$(( trimmed_count + 1 )); done
            local slot_secs="${TIMELINE_SLOT:-1800}"
            local adjusted_start=$(( (today_first / slot_secs + trimmed_count) * slot_secs ))
            tok_timeline="$trimmed"
            _tl_slot0=$(( adjusted_start / slot_secs ))
            tok_today_start=$(date -d "@$adjusted_start" +%H:%M 2>/dev/null || date -r "$adjusted_start" +%H:%M 2>/dev/null)
        else
            [ "${today_first:-0}" -gt 0 ] && tok_today_start=$(date -d "@$today_first" +%H:%M 2>/dev/null || date -r "$today_first" +%H:%M 2>/dev/null)
        fi
    else
        [ "${today_first:-0}" -gt 0 ] && tok_today_start=$(date -d "@$today_first" +%H:%M 2>/dev/null || date -r "$today_first" +%H:%M 2>/dev/null)
    fi
    tok_today_now=$(date +%H:%M)
    _fmt_short_v "$today_project_active"; tok_today_project="$_V"
    _fmt_short_v "${today_claude_active:-0}"; tok_today_claude="$_V"
    _fmt_short_v "${today_you_active:-0}"; tok_today_you="$_V"
    _fmt_short_v "$project_total_active"; tok_project_total="$_V"
    _fmt_short_v "${total_claude_active:-0}"; local tok_total_claude="$_V"
    _fmt_short_v "${total_you_active:-0}"; local tok_total_you="$_V"
    # only when a line shows them: otherwise they cost nothing
    local tok_week_project="" tok_month_project=""
    if [[ "$all_formats" == *"{week_project}"* || "$all_formats" == *"{month_project}"* ]]; then
        _period_totals_v "$_proot" "$_pfold" "${today_project_active:-0}" "$today_start" "$now"
        tok_week_project="$_WEEK" tok_month_project="$_MONTH"
    fi
    # $project is already the anchored root (jq echoes back $proot), so only the
    # shortening is left — anchoring it twice would be the same work, and going
    # through _project_label_v here would let the label drift from the key the
    # totals were computed under.
    _short_project_v "$project"; tok_project="$_V"
    tok_branch="$branch"
    # since_break always shows (continuous work streak); last_break only after first break
    # Streak color warning: yellow at STREAK_WARNING, red at STREAK_CRITICAL
    tok_last_break=""
    local lb=${last_break:-0}
    local sb=${since_break:-0}
    _fmt_short_v "$sb"
    local streak_color=""
    if [ "$sb" -ge "${STREAK_CRITICAL:-9000}" ] && [ -n "${COLOR_RATE_CRITICAL:-}" ]; then
        streak_color="$COLOR_RATE_CRITICAL"
    elif [ "$sb" -ge "${STREAK_WARNING:-5400}" ] && [ -n "${COLOR_RATE_WARNING:-}" ]; then
        streak_color="$COLOR_RATE_WARNING"
    fi
    if [ -n "$streak_color" ]; then
        tok_since_break="${streak_color}▶ $_V${COLOR_DEFAULT}"
    else
        tok_since_break="▶ $_V"
    fi
    if [ "$lb" -gt 0 ]; then
        _fmt_short_v "$lb"; tok_last_break="⏸ $_V"
    fi


    # Git status — only compute if {git} is in any format string
    tok_git=""
    if [[ "$all_formats" == *"{git}"* ]] && [ -n "$project" ]; then
        local git_status
        git_status=$(git -C "$project" status --porcelain -b 2>/dev/null || true)
        if [ -n "$git_status" ]; then
            local git_state="" gb="" ahead="" behind=""
            local dirty=false staged=false untracked=false
            local _line _first=true
            while IFS= read -r _line; do
                if $_first; then
                    _first=false
                    # Parse "## branch...tracking [ahead N, behind N]"
                    gb="${_line#\#\# }"; gb="${gb%%...*}"
                    [[ "$_line" =~ ahead\ ([0-9]+) ]] && ahead="${BASH_REMATCH[1]}"
                    [[ "$_line" =~ behind\ ([0-9]+) ]] && behind="${BASH_REMATCH[1]}"
                else
                    case "${_line:0:2}" in
                        '??') untracked=true ;;
                        *)
                            [[ "${_line:0:1}" == [MADRC] ]] && staged=true
                            [[ "${_line:1:1}" == [MDRC] ]] && dirty=true
                            ;;
                    esac
                fi
            done <<< "$git_status"
            if ! $dirty && ! $staged && ! $untracked; then
                git_state="✓"
            else
                $staged && git_state="${git_state}+"
                $dirty && git_state="${git_state}✗"
                $untracked && git_state="${git_state}?"
            fi
            [ -n "$ahead" ] && git_state="${git_state}↑${ahead}"
            [ -n "$behind" ] && git_state="${git_state}↓${behind}"
            tok_git="${gb} ${git_state}"
        fi
    fi

    # Tokens from Claude Code stdin JSON (rate limits, context, cost, model, effort)
    local tok_rate_5h="" tok_rate_5h_reset="" tok_rate_5h_proj="" tok_rate_7d="" tok_rate_7d_reset="" tok_rate_7d_day="" tok_rate_7d_proj="" tok_context="" tok_cold="" tok_compacted="" tok_cost_budget="" tok_cost="" tok_model="" tok_session_name="" tok_effort=""
    local tok_rate_7d_scoped="" tok_rate_7d_scoped_name="" tok_rate_7d_scoped_proj=""
    local -a _rise_t=() _rise_r=() _rise_u=()
    if [ -f "${LOGDIR}/.rate_5h_rises" ]; then
        local _rt _rr _ru
        while read -r _rt _rr _ru; do
            [ -n "$_ru" ] || continue
            case "${_rt}${_rr}${_ru}" in *[!0-9]*) continue ;; esac
            _rise_t+=("$_rt"); _rise_r+=("$_rr"); _rise_u+=("$_ru")
        done < "${LOGDIR}/.rate_5h_rises"
    fi
    if [ -n "${_STDIN_JSON:-}" ]; then
        # Single jq call to extract all fields
        local stdin_parsed
        stdin_parsed=$(jq -r '[
            (.rate_limits.five_hour.used_percentage // "_"),
            (.rate_limits.five_hour.resets_at // "_"),
            (.rate_limits.seven_day.used_percentage // "_"),
            (.rate_limits.seven_day.resets_at // "_"),
            (.context_window.used_percentage // "_"),
            (.context_window.current_usage.cache_creation_input_tokens // "_"),
            (.context_window.current_usage.cache_read_input_tokens // "_"),
            (.context_window.current_usage.input_tokens // "_"),
            (.context_window.current_usage.output_tokens // "_"),
            (.context_window.total_input_tokens // "_"),
            (.context_window.total_output_tokens // "_"),
            (.cost.total_cost_usd // "_"),
            (.model.display_name // "_"),
            (.model.id // "_"),
            (.session_name // "_"),
            (.effort.level // "_"),
            (.transcript_path // "_"),
            (.context_window.context_window_size // "_")
        ] | join("\t")' <<< "$_STDIN_JSON" 2>/dev/null || true)

        local r5h r5h_reset r7d r7d_reset ctx cache_create cache_read uncached_input output_tokens cum_input cum_output cst mdl mdl_id sess_name eff tp_path ctx_size
        IFS=$'\t' read -r r5h r5h_reset r7d r7d_reset ctx cache_create cache_read uncached_input output_tokens cum_input cum_output cst mdl mdl_id sess_name eff tp_path ctx_size <<< "$stdin_parsed"
        # Replace placeholder with empty
        [ "$r5h" = "_" ] && r5h=""
        [ "$r5h_reset" = "_" ] && r5h_reset=""
        [ "$r7d" = "_" ] && r7d=""
        [ "$r7d_reset" = "_" ] && r7d_reset=""
        [ "$ctx" = "_" ] && ctx=""
        [ "$cache_create" = "_" ] && cache_create=""
        [ "$cache_read" = "_" ] && cache_read=""
        [ "$uncached_input" = "_" ] && uncached_input=""
        [ "$output_tokens" = "_" ] && output_tokens=""
        [ "$cum_input" = "_" ] && cum_input=""
        [ "$cum_output" = "_" ] && cum_output=""
        [ "$cst" = "_" ] && cst=""
        [ "$mdl" = "_" ] && mdl=""
        [ "$mdl_id" = "_" ] && mdl_id=""
        # session_name: absent key and empty-string value both collapse to ""
        # here (the "_" placeholder only stands in for a missing/null key; an
        # empty string survives jq's `//` untouched) — both render the
        # segment out, never an empty separator or the literal word "null".
        [ "$sess_name" = "_" ] && sess_name=""
        [ -n "$sess_name" ] && { _clip_v "$sess_name" "${SESSION_NAME_MAX:-24}"; tok_session_name="$_V"; }
        # Strip the context-window suffix (e.g. " (1M context)") from the
        # display name — redundant in the statusline.
        [[ "$mdl" == *" ("*"context)" ]] && mdl="${mdl% (*context)}"
        # Persist the current model for external consumers. DEPRECATED as a
        # primary source (2026-08-19): last-writer-wins across concurrent
        # sessions, so with parallel desks of different tiers it describes
        # whichever session rendered last — it once reported an Opus desk
        # during a Fable session's commit. Session-accurate consumers read
        # their own transcript via CLAUDE_CODE_SESSION_ID instead (see
        # pbs-office scripts/modell_trailer_warnung.sh, dotfiles
        # claude/hooks/skill-payload-gate.py); this file remains ONLY as
        # their advisory fallback for contexts without a session identity
        # (hand commits). File mtime doubles as the freshness signal. No
        # new consumers.
        [ -n "$mdl" ] && printf '%s\n' "$mdl" > "${LOGDIR}/.current_model" 2>/dev/null
        [ "$eff" = "_" ] && eff=""
        [ -n "$eff" ] && tok_effort="$eff"

        # An idle session is handed old figures: a 5h window that has ended
        # would read as one that still runs. Take the running one the other
        # sessions filed in .rate_5h_rises; with none on file, show nothing.
        # (d5h is what is shown; the records keep what the input said)
        local d5h="$r5h" d5h_reset="$r5h_reset"
        if [ -n "$r5h_reset" ] && [ "$r5h_reset" -le "$now" ] 2>/dev/null; then
            local _i _new=0 _top=""
            for (( _i = 0; _i < ${#_rise_t[@]}; _i++ )); do
                [ "${_rise_r[_i]}" -gt "$now" ] && [ $(( _rise_r[_i] - now )) -le 18600 ] \
                    && [ "${_rise_r[_i]}" -gt "$_new" ] && _new=${_rise_r[_i]}
            done
            for (( _i = 0; _i < ${#_rise_t[@]}; _i++ )); do
                [ "$_new" -gt 0 ] && [ $(( _new - _rise_r[_i] )) -lt 600 ] \
                    && [ "${_rise_u[_i]}" -gt "${_top:--1}" ] && _top=${_rise_u[_i]}
            done
            d5h="$_top" d5h_reset=""
            [ -n "$_top" ] && d5h_reset="$_new"
        fi
        [ "$tp_path" = "_" ] && tp_path=""

        # {compacted}: how long ago this session was last compacted.
        # Read only when a line shows it, on its own or inside another group.
        local _cmp_used="${STATUSLINE_1:-} ${STATUSLINE_2:-} ${STATUSLINE_3:-} ${GROUP_CONTEXT:-} ${GROUP_COLD:-} ${GROUP_SESSION_NAME:-} ${GROUP_MODEL:-}"
        if [[ "$_cmp_used" == *COMPACTED* || "$_cmp_used" == *"{compacted}"* ]] && [ -f "$tp_path" ]; then
            local _cmp_t; _cmp_t=$(_cw_compact_boundary_info "$tp_path"); _cmp_t="${_cmp_t%% *}"
            if [ "${_cmp_t:-0}" -gt 0 ] 2>/dev/null; then
                local _cmp_m=$(( (now - _cmp_t) / 60 ))
                [ "$_cmp_m" -lt 0 ] && _cmp_m=0
                if [ "$_cmp_m" -lt 60 ]; then tok_compacted="${_cmp_m}m"
                else tok_compacted="$(( _cmp_m / 60 ))h$(( _cmp_m % 60 ))m"; fi
            fi
        fi

        # Context token: fullness % with color ramp, plus ❄<size> for the
        # most recent cold rewrite. No hit-ratio metric: it pins at 95-99% in steady state
        # (cached prefix dwarfs each turn's new tokens). Instead the token
        # logger below counts actual cold rewrites — rare events where an
        # idle gap expired the cache and the full context was re-written
        # at the cache-write premium.
        if [ -n "$ctx" ]; then
            local ctx_int="${ctx%%.*}"
            local ctx_color="" ctx_of=""
            _ctx_limit_v "$ctx_int" "$cum_input" "$ctx_size" "$mdl_id"
            if [ -n "$_CTX_LIMIT" ]; then
                ctx_int=$(( cum_input * 100 / _CTX_LIMIT ))
                ctx_of=" of $(( _CTX_LIMIT / 1000 ))k"
            fi
            ctx_of="${ctx_of}${_CTX_OFF}"
            # Color ramp (ANSI 256): nothing while there is nothing to do, then
            # 226(yellow) 214(orange) 208 202 196(red), in eighths of the range
            local ramp_at="$ctx_int" ramp_from="${CTX_RAMP_START:-}" ramp_to="${CTX_RAMP_END:-90}"
            if [ -n "$_CTX_LIMIT" ] && [ -z "$_CTX_WALL" ]; then
                ramp_at=$(( cum_input / 1000 )) ramp_from="${CTX_RAMP_START_K:-}" ramp_to="${CTX_RAMP_END_K:-900}"
            fi
            if [ -n "$ramp_from" ] && [ "$ramp_at" -ge "$ramp_from" ]; then
                local -a _ctx_ramp=("" "" "" 226 214 208 202 196)
                local ramp_range=$(( ramp_to > ramp_from ? ramp_to - ramp_from : 1 ))
                local ramp_pos=$(( ramp_at - ramp_from ))
                [ "$ramp_pos" -gt "$ramp_range" ] && ramp_pos=$ramp_range
                local idx=$(( ramp_pos * 7 / ramp_range ))
                [ "$idx" -gt 7 ] && idx=7
                # no colour of its own in the green part of the ramp: only
                # yellow and on say "look here"
                [ "$idx" -ge 3 ] && ctx_color=$'\033[38;5;'"${_ctx_ramp[$idx]}m"
            fi
            local ctx_str="${ctx_int}%"
            [ -n "$ctx_color" ] && ctx_str="${ctx_color}${ctx_int}%${COLOR_DEFAULT}"
            tok_context="${ctx_str}${ctx_of}"

            # ❄ shows the SIZE of the most recent cold rewrite this session
            # (4th state field), not a count: 130k re-written at the write
            # premium is the felt cost; a bare tally flattens a 504k event and
            # a 25k one into the same "2". Both maintained by the token logger
            # below (reads the previous render's value — fine, it only grows).
            # Gate on the size, not the count: a pre-existing state file with
            # no size stays hidden until its next rewrite instead of ❄0k.
            # Renders SIZE CAUSE (AGE), e.g. "❄ 397k other (2m)": what / why /
            # when. Space-separated so the group divider's ` · ` stays the only
            # ` · ` on the line; the age is parenthesised so it reads plainly as
            # "how long ago" rather than an arbitrary duration. Its own {cold}
            # token (GROUP_COLD), self-coloured cyan when fresh and dimming to
            # gray past COLD_FRESH_SECS so a ghost value visually recedes — the
            # age answers what a static value can't: did this just happen?
            local cold_lastcc=0 cold_lasthit_t=0 cold_lastcause="-" cold_count=0
            [ -f "${LOGDIR}/.cold_${sid}" ] && read -r cold_count _ _ cold_lastcc cold_lasthit_t cold_lastcause _ < "${LOGDIR}/.cold_${sid}" 2>/dev/null
            case "${cold_lastcc:-}" in ''|*[!0-9]*) cold_lastcc=0 ;; esac
            case "${cold_lasthit_t:-}" in ''|*[!0-9]*) cold_lasthit_t=0 ;; esac
            case "${cold_count:-}" in ''|*[!0-9]*) cold_count=0 ;; esac
            if [ "$cold_lastcc" -gt 0 ]; then
                # Round to nearest k so 130098 → 130k, 54344 → 54k
                local _cold_k=$(( (cold_lastcc + 500) / 1000 ))
                # Session index, PREFIXED. A suffixed count (`… idle (17m) ×3`)
                # reads as a multiplier on the event it follows — "this 263k
                # idle bust, three times" — which is the opposite of the truth.
                # As a leading ordinal it frames what follows: "bust #3 this
                # session; the latest was 263k, idle, 17m ago". Omitted at N=1.
                # The index is also the only part of the token that stays honest
                # on a frozen statusline: an idle CLI never re-renders, so the
                # age can sit at "(4m)" for hours (observed 2026-07-27), but a
                # monotonic count can only under-report, never mislead.
                local _cold_txt="❄ "
                # #N counts BUSTS; when the displayed event is a controlled
                # cost class (compact/resume) the index would misread as that
                # class's count, so it shows only on bust-class causes.
                case "$cold_lastcause" in
                    compact|auto-compact|resume) ;;
                    *) [ "$cold_count" -gt 1 ] && _cold_txt="❄ #${cold_count} " ;;
                esac
                _cold_txt="${_cold_txt}${_cold_k}k"
                # Cause (skip the legacy "-" placeholder)
                [ -n "$cold_lastcause" ] && [ "$cold_lastcause" != "-" ] && _cold_txt="${_cold_txt} ${cold_lastcause}"
                # Age since the rewrite, parenthesised (2m, 1h3m); omit if unknown
                local _cold_color=$'\033[38;5;81m'   # cyan = fresh
                if [ "$cold_lasthit_t" -gt 0 ]; then
                    local _cold_age=$(( now - cold_lasthit_t ))
                    [ "$_cold_age" -lt 0 ] && _cold_age=0
                    local _cold_agestr
                    if [ "$_cold_age" -lt 3600 ]; then _cold_agestr="$(( _cold_age / 60 ))m"
                    else _cold_agestr="$(( _cold_age / 3600 ))h$(( (_cold_age % 3600) / 60 ))m"; fi
                    _cold_txt="${_cold_txt} (${_cold_agestr})"
                    # Dim once it's no longer "just now"
                    [ "$_cold_age" -ge "${COLD_FRESH_SECS:-900}" ] && _cold_color=$'\033[38;5;246m'
                fi
                tok_cold="${_cold_color}${_cold_txt}${COLOR_DEFAULT}"
                case " ${COLD_HIDE_CAUSES:-} " in *" ${cold_lastcause:--} "*) tok_cold="" ;; esac
            fi
        fi

        if [ -n "$d5h" ]; then
            # Just the percentage — the ⧗ hourglass label lives in
            # GROUP_RATE_5H (like ➐ for 7d), not baked into the token, so a
            # near-empty limit still reads plainly and the glyph never
            # depends on the value.
            tok_rate_5h="${d5h%%.*}%"
        fi
        if [ -n "$d5h_reset" ]; then _fmt_short_v $(( d5h_reset - now )); tok_rate_5h_reset="$_V"; fi
        [ -n "$r7d" ] && tok_rate_7d="${r7d%%.*}%"
        if [ -n "$r7d_reset" ]; then _fmt_short_v $(( r7d_reset - now )); tok_rate_7d_reset="$_V"; fi
        if [ -n "$r7d_reset" ]; then
            # local time (a reset at 00:30 is not the day before); in the last 24 hours the clock time says more than the day
            local -a _days=(Sun Mon Tue Wed Thu Fri Sat)
            local _r7=$(( r7d_reset + 30 )) _wday
            # printf's %(…)T came with bash 4.2; macOS system bash asks date
            local _r7f='%w'
            [ $(( r7d_reset - now )) -gt 0 ] && [ $(( r7d_reset - now )) -lt 86400 ] && _r7f='%H:%M'
            if [ "${BASH_VERSINFO[0]}" -ge 5 ]; then printf -v _wday "%($_r7f)T" "$_r7"
            else _wday=$(_date_at "$_r7" "$_r7f"); fi
            if [ "$_r7f" = '%w' ]; then tok_rate_7d_day="${_days[$_wday]}"; else tok_rate_7d_day="$_wday"; fi
        fi
        # tok_context already set above (with cache merge)
        [ -n "$cst" ] && tok_cost=$(printf "$%.2f" "$cst")
        if [ -n "$mdl" ]; then
            # Infer model source by checking settings files in priority order.
            # Uses model.id (e.g. "claude-opus-4-6") for matching against settings
            # values which may be short ("opus") or full IDs ("claude-opus-4-6").
            local _model_source="default"
            local _ms_file _ms_raw _ms_val _ms_src
            for _ms_file in \
                "${HOOK_CWD:-.}/.claude/settings.local.json" \
                "${HOOK_CWD:-.}/.claude/settings.json" \
                "$HOME/.claude/settings.json"; do
                [ -f "$_ms_file" ] || continue
                _ms_raw=$(<"$_ms_file")
                # Match "model": "val" or "model":"val"
                _ms_val="${_ms_raw#*\"model\": \"}"
                if [ "$_ms_val" = "$_ms_raw" ]; then
                    _ms_val="${_ms_raw#*\"model\":\"}"
                fi
                [ "$_ms_val" = "$_ms_raw" ] && continue
                _ms_val="${_ms_val%%\"*}"
                case "$_ms_file" in
                    "$HOME/.claude/settings.json") _ms_src="global" ;;
                    *settings.local.json) _ms_src="local" ;;
                    *) _ms_src="project" ;;
                esac
                # Normalize before matching: settings values may carry a
                # context-window suffix ("claude-fable-5[1m]") that model.id
                # never has — strip any trailing [..] from both sides.
                _ms_val="${_ms_val%%\[*}"
                local _id_lc _val_lc
                _lower_v "${mdl_id%%\[*}"; _id_lc="$_V"
                _lower_v "$_ms_val"; _val_lc="$_V"
                # Check if settings value matches model.id (substring match)
                # e.g. "opus" matches "claude-opus-4-6", "claude-opus-4-6" matches exactly
                if [ "$_val_lc" = "default" ]; then
                    # Explicit "default" = account default, not a session override
                    _model_source="$_ms_src"
                elif [ "$_val_lc" = "opusplan" ]; then
                    # opusplan runs Opus for planning, Sonnet otherwise —
                    # both are the configured model, not a session override
                    case "$_id_lc" in
                        *opus*|*sonnet*) _model_source="$_ms_src" ;;
                        *) _model_source="session" ;;
                    esac
                elif [ -n "$_id_lc" ] && [[ "$_id_lc" == *"$_val_lc"* ]]; then
                    _model_source="$_ms_src"
                else
                    _model_source="session"
                fi
                break
            done
            if [ "$_model_source" = "default" ] || [ "$_model_source" = "global" ]; then
                tok_model="$mdl"
            else
                tok_model="$mdl ($_model_source)"
            fi

            # Per-model color: first matching "substring=color" pair wins.
            # COLOR_DEFAULT is rewritten to the group color at render time,
            # so the rest of the group keeps its own color.
            if [ -n "${MODEL_COLORS:-}" ]; then
                local _mc_pair _mc_pat _mc_col _mc_hay _saveIFS
                _lower_v "$mdl_id $mdl"; _mc_hay="$_V"
                _saveIFS="$IFS"; IFS=','
                for _mc_pair in $MODEL_COLORS; do
                    _mc_pat="${_mc_pair%%=*}"
                    _mc_col="${_mc_pair#*=}"
                    [ -z "$_mc_pat" ] || [ "$_mc_pat" = "$_mc_pair" ] && continue
                    _lower_v "$_mc_pat"
                    if [[ "$_mc_hay" == *"$_V"* ]]; then
                        _resolve_color_v "$_mc_col"
                        [ -n "$_V" ] && tok_model="${_V}${tok_model}${COLOR_DEFAULT}"
                        break
                    fi
                done
                IFS="$_saveIFS"
            fi
        fi

        # Projected rate limit usage at window reset (pure bash integer math)
        # proj = used% * window / elapsed  (equivalent to used + burn_rate * remaining)
        _project_rate_v() {
            local used=${1%%.*} reset_at=$2 window=$3
            local remaining=$(( reset_at - now ))
            local elapsed=$(( window - remaining ))
            [ "$elapsed" -le 60 ] && { _V=""; return; }
            local proj=$(( used * window / elapsed ))
            local proj_color=""
            if [ "$proj" -ge 100 ] && [ -n "${COLOR_RATE_CRITICAL:-}" ]; then
                proj_color="$COLOR_RATE_CRITICAL"
            elif [ "$proj" -ge 90 ] && [ -n "${COLOR_RATE_WARNING:-}" ]; then
                proj_color="$COLOR_RATE_WARNING"
            fi
            if [ -n "$proj_color" ]; then
                _V="${proj_color}→${proj}%${COLOR_DEFAULT}"
            else
                _V="→${proj}%"
            fi
        }
        # Sets _V to the arrow in front of the 5h projection. ↘ or ↗ when the last 30
        # minutes lead RATE_5H_TREND_POINTS lower or higher than the mean since the
        # window began. Replayed on 79 windows (2026-12-26): at ↘ the mean was too
        # high in 26 of 31 moments. ↗ is mostly a burst (the mean too low in 21 of
        # 50), but with a mean below 100% the limit was still reached in 4 of 34,
        # against 2 of 288 without an arrow.
        # Every rise of the figure is one line "time reset used", from whichever
        # session sees it first; an idle session shows an old, lower figure and
        # adds nothing. The day timeline takes its heights from the same lines.
        _trend_5h_v() {
            local used=${1%%.*} reset_at=$2 file="${LOGDIR}/.rate_5h_rises"
            local i d old="" top=-1
            _V="→"
            for (( i = 0; i < ${#_rise_t[@]}; i++ )); do
                d=$(( _rise_r[i] - reset_at ))
                [ "${d#-}" -lt 600 ] || continue
                [ "${_rise_u[i]}" -gt "$top" ] && top=${_rise_u[i]}
                [ "${_rise_t[i]}" -le $(( now - 1800 )) ] && old=$top
            done
            local left=$(( reset_at - now ))
            [ "$left" -gt 0 ] || return 0
            if [ "$used" -gt "$top" ]; then
                if [ "${#_rise_t[@]}" -gt 1500 ]; then
                    for (( i = 750; i < ${#_rise_t[@]}; i++ )); do printf '%s %s %s\n' "${_rise_t[i]}" "${_rise_r[i]}" "${_rise_u[i]}"; done > "$file" 2>/dev/null || true
                fi
                printf '%s %s %s\n' "$now" "$reset_at" "$used" >> "$file" 2>/dev/null || true
                _rise_t+=("$now"); _rise_r+=("$reset_at"); _rise_u+=("$used")
            else
                used=$top
            fi
            [ -n "$old" ] && [ "$left" -lt 16200 ] || return 0
            d=$(( used + (used - old) * left / 1800 - used * 18000 / (18000 - left) ))
            if [ "$d" -le "-${RATE_5H_TREND_POINTS:-25}" ]; then _V="↘"
            elif [ "$d" -ge "${RATE_5H_TREND_POINTS:-25}" ]; then _V="↗"; fi
        }
        if [ -n "$d5h" ] && [ -n "$d5h_reset" ]; then
            _project_rate_v "$d5h" "$d5h_reset" 18000; tok_rate_5h_proj="$_V"
            _trend_5h_v "$d5h" "$d5h_reset"; tok_rate_5h_proj="${tok_rate_5h_proj/→/$_V}"
        fi
        # 7d projection: pure bash integer math
        if [ -n "$r7d" ] && [ -n "$r7d_reset" ]; then
            local elapsed_s=$(( 7 * 86400 - (r7d_reset - now) ))
            [ "$elapsed_s" -lt 60 ] && elapsed_s=60
            local proj=""
            if [ "$elapsed_s" -ge "$RATE_7D_PROJ_MIN_SECONDS" ]; then
                proj=$(( ${r7d%%.*} * 7 * 86400 / elapsed_s ))
            else
                tok_rate_7d_proj="→…"
            fi
            if [ -n "$proj" ]; then
                local proj_color=""
                if [ "$proj" -ge 100 ] && [ -n "${COLOR_RATE_CRITICAL:-}" ]; then
                    proj_color="$COLOR_RATE_CRITICAL"
                elif [ "$proj" -ge 90 ] && [ -n "${COLOR_RATE_WARNING:-}" ]; then
                    proj_color="$COLOR_RATE_WARNING"
                fi
                if [ -n "$proj_color" ]; then
                    tok_rate_7d_proj="${proj_color}→${proj}%${COLOR_DEFAULT}"
                else
                    tok_rate_7d_proj="→${proj}%"
                fi
            fi
        fi

        # Model-scoped weekly limit (e.g. the Fable bucket on Max plans) —
        # Claude Code does NOT include it in the statusline stdin, only the
        # all-models 5h/7d buckets. It lives in the `limits` array of
        # GET /api/oauth/usage as kind="weekly_scoped" with a model scope.
        # Fetched in the background and cached; the statusline never blocks
        # on the network — it renders the cache and kicks off a refresh
        # when the cache is older than USAGE_FETCH_INTERVAL.
        #
        # The fetch interval is keyed on a SEPARATE lock file, never on the
        # cache itself: the cache's mtime is the age of the last SUCCESSFUL
        # response, which is what the USAGE_STALE_MAX gate below reads.
        # Touching the cache to rate-limit would forge that freshness and a
        # permanently failing fetch would display its last number forever.
        if [[ "$all_formats" == *"{rate_7d_scoped"* ]] && [ "${USAGE_FETCH_INTERVAL:-0}" -gt 0 ] 2>/dev/null; then
            local usage_cache="${LOGDIR}/.usage_cache"
            local usage_lock="${LOGDIR}/.usage_fetch"
            local _ul_mtime; _mtime_v "$usage_lock"; _ul_mtime="$_V"
            if [ $(( now - _ul_mtime )) -ge "$USAGE_FETCH_INTERVAL" ]; then
                # Touch first: acts as a lock so overlapping statusline runs
                # don't stack up fetches while this one is in flight.
                touch "$usage_lock" 2>/dev/null
                (
                    _tok=$(jq -r '.claudeAiOauth.accessToken // empty' \
                        "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json" 2>/dev/null)
                    # macOS stores credentials in the Keychain, not a file
                    [ -z "$_tok" ] && command -v security &>/dev/null && \
                        _tok=$(security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null \
                            | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
                    if [ -n "$_tok" ]; then
                        # The token goes to curl on standard input (-H @-):
                        # as an argument every process list would show it.
                        _resp=$(printf 'Authorization: Bearer %s\n' "$_tok" | curl -sf --max-time 10 "https://api.anthropic.com/api/oauth/usage" \
                            -H @- \
                            -H "anthropic-beta: oauth-2025-04-20" 2>/dev/null)
                        # TLS-intercepting proxies (claude-code-cache-fix,
                        # corporate MITM) re-sign with a CA that node trusts
                        # via NODE_EXTRA_CA_CERTS but curl does not — retry
                        # once bypassing the proxy before giving up.
                        [ -z "$_resp" ] && [ -n "${HTTPS_PROXY:-${https_proxy:-}}" ] && \
                            _resp=$(printf 'Authorization: Bearer %s\n' "$_tok" | curl -sf --max-time 10 --noproxy '*' \
                                "https://api.anthropic.com/api/oauth/usage" \
                                -H @- \
                                -H "anthropic-beta: oauth-2025-04-20" 2>/dev/null)
                        # Only overwrite the cache with a well-formed response
                        [ -n "$_resp" ] && jq -e '.limits' <<< "$_resp" >/dev/null 2>&1 \
                            && printf '%s\n' "$_resp" > "$usage_cache" 2>/dev/null
                    fi
                ) >/dev/null 2>&1 </dev/null &
            fi
            if [ -s "$usage_cache" ]; then
                local scoped_parsed
                scoped_parsed=$(jq -r '
                    [.limits[]? | select(.kind == "weekly_scoped" and .scope.model != null)][0] // empty
                    | [
                        (.scope.model.display_name // "model"),
                        ((.percent // "_") | tostring),
                        (((.resets_at // "" | sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z")) | try fromdateiso8601 catch "_") | tostring)
                      ] | join("\t")
                ' "$usage_cache" 2>/dev/null || true)
                if [ -n "$scoped_parsed" ]; then
                    local sc_name sc_pct sc_reset
                    IFS=$'\t' read -r sc_name sc_pct sc_reset <<< "$scoped_parsed"
                    # Staleness gate: the cache mtime is the age of the last
                    # successful fetch. Past USAGE_STALE_MAX the number is no
                    # longer evidence of anything — show "?" so a silently
                    # broken fetch reads as unknown, never as current.
                    local _uc_mtime; _mtime_v "$usage_cache"; _uc_mtime="$_V"
                    local sc_stale=0
                    [ $(( now - _uc_mtime )) -ge "${USAGE_STALE_MAX:-900}" ] && sc_stale=1
                    if [ "${SCOPED_HIDE_ZERO:-false}" = true ] && [ "${sc_pct%%.*}" = 0 ]; then
                        :   # unused when last fetched; an old zero is not worth a "?" either
                    elif [ "$sc_stale" = 1 ]; then
                        tok_rate_7d_scoped_name="${sc_name:-model}"
                        tok_rate_7d_scoped="?%"
                    elif [ -n "$sc_pct" ] && [ "$sc_pct" != "_" ]; then
                        tok_rate_7d_scoped_name="$sc_name"
                        tok_rate_7d_scoped="${sc_pct%%.*}%"
                        # Projection at week's end — same math and coloring as {rate_7d_proj}
                        if [ "$sc_reset" != "_" ] && [ "$sc_reset" -gt "$now" ] 2>/dev/null; then
                            local sc_elapsed=$(( 7 * 86400 - (sc_reset - now) ))
                            [ "$sc_elapsed" -lt 60 ] && sc_elapsed=60
                            if [ "$sc_elapsed" -ge "$RATE_7D_PROJ_MIN_SECONDS" ]; then
                                local sc_proj=$(( ${sc_pct%%.*} * 7 * 86400 / sc_elapsed ))
                                local sc_proj_color=""
                                if [ "$sc_proj" -ge 100 ] && [ -n "${COLOR_RATE_CRITICAL:-}" ]; then
                                    sc_proj_color="$COLOR_RATE_CRITICAL"
                                elif [ "$sc_proj" -ge 90 ] && [ -n "${COLOR_RATE_WARNING:-}" ]; then
                                    sc_proj_color="$COLOR_RATE_WARNING"
                                fi
                                if [ -n "$sc_proj_color" ]; then
                                    tok_rate_7d_scoped_proj="${sc_proj_color}→${sc_proj}%${COLOR_DEFAULT}"
                                else
                                    tok_rate_7d_scoped_proj="→${sc_proj}%"
                                fi
                            else
                                tok_rate_7d_scoped_proj="→…"
                            fi
                        fi
                    fi
                fi
            fi
        fi

        # Token tracking: log per request, compute from log for display
        if [ -n "$cache_create" ] && [ -n "$cache_read" ]; then
            local t_cc=${cache_create%.*} t_cr=${cache_read%.*} t_ui=${uncached_input%.*} t_out=${output_tokens%.*}
            [ -z "$t_ui" ] && t_ui=0
            [ -z "$t_out" ] && t_out=0

            # Log token entry (skip if no valid session context)
            #
            # Keyed per-session, matching the per-session .cold_<sid> state
            # file below — NOT the old global ${LOGDIR}/.token_prev. A global
            # file lets a foreign session's write sit between two renders of
            # the SAME call: the duplicate re-render's (cr,cc) then compares
            # against the OTHER session's last-seen pair instead of its own,
            # the gate reads "changed" when it did not, and the render is
            # re-processed as a brand-new event — compared against this
            # session's own cs_prev from the real prior turn, which is
            # exactly the false-❄ shape measured 2026-08-07 01:00:55Z (three
            # renders of one API call, the third booked a 336k hit against
            # itself). Per-session, the duplicate's own last-seen pair is
            # always its own, so identical (cr,cc) is filtered before any
            # hit classification runs, foreign-session interleaving or not.
            local token_prev="${LOGDIR}/.token_prev_${sid}"
            local tp_cr=0 tp_cc=0
            [ -f "$token_prev" ] && read -r tp_cr tp_cc < "$token_prev" 2>/dev/null
            # cr+cc+ui == 0 is "no usage data yet", never a measurement — no
            # API response bills zero tokens everywhere. Compact/clear
            # completion renders report exactly that, and persisting one as a
            # real turn resets the idle clock and zeroes prev-ctx, defeating
            # both the idle classifier and the /compact skip (measured
            # 2026-07-31 (capture since rotated): a post-compact 51k first write booked as
            # a false hit against prev=0 with a 10h idle gap read as 32min).
            if [ -n "${sid:-}" ] && [ "${sid:-}" != "" ] \
                && [ $(( ${t_cr:-0} + ${t_cc:-0} + ${t_ui:-0} )) -gt 0 ] \
                && ([ "${t_cr:-0}" != "$tp_cr" ] || [ "${t_cc:-0}" != "$tp_cc" ]); then
                echo "${t_cr:-0} ${t_cc:-0}" > "$token_prev" 2>/dev/null
                # Cold-rewrite detection for the ❄ token: this request wrote
                # (cc) most of the previous context while reading (cr) almost
                # none of it back from cache — the cache expired and the full
                # prefix was re-written at the write premium. Ratios instead of
                # cr==0 so a surviving global system-prompt cache entry can't
                # mask a cold conversation, and /compact (small cc relative to
                # the previous context) doesn't false-positive.
                # State fields (space-delimited):
                #   count ctx now lastcc lasthit_t lastcause prevmodel
                # The first four are numeric; ctx/now/prevmodel update every
                # turn (they describe THIS turn, read as "previous" next turn),
                # while lastcc/lasthit_t/lastcause change only on a hit and are
                # carried forward otherwise. lasthit_t + lastcause feed the ❄
                # token's age and cause; prevmodel lets a hit tell a model
                # switch from an idle expiry. Old 4-field files: the three new
                # fields read empty and default cleanly.
                local cold_state="${LOGDIR}/.cold_${sid}"
                local cs_count=0 cs_prev=0 cs_prev_t=0 cs_lastcc=0 cs_lasthit_t=0 cs_lastcause="-" cs_prevmodel="-" cold_hit="" cold_cost="" cold_gap=0
                local _cw_cause="" _cw_miss_tok=0 _cw_prev_blocks="[]" _cw_prev_stop="" _cw_user_bytes=0 _cw_concur=0
                [ -f "$cold_state" ] && read -r cs_count cs_prev cs_prev_t cs_lastcc cs_lasthit_t cs_lastcause cs_prevmodel < "$cold_state" 2>/dev/null
                # Validate the numeric fields only; strings default below.
                case "${cs_count:-}${cs_prev:-}${cs_prev_t:-}${cs_lastcc:-}${cs_lasthit_t:-}" in
                    ''|*[!0-9]*) cs_count=0; cs_prev=0; cs_prev_t=0; cs_lastcc=0; cs_lasthit_t=0 ;;
                esac
                cs_count=${cs_count:-0}; cs_prev=${cs_prev:-0}; cs_prev_t=${cs_prev_t:-0}
                cs_lastcc=${cs_lastcc:-0}; cs_lasthit_t=${cs_lasthit_t:-0}
                [ -n "$cs_lastcause" ] || cs_lastcause="-"
                [ -n "$cs_prevmodel" ] || cs_prevmodel="-"
                # Current model id, sanitized for the space-delimited state file.
                local cur_model="${mdl_id:-}"
                [ -n "$cur_model" ] || cur_model="-"
                cur_model="${cur_model// /_}"
                local ctx_tok=$(( ${t_cr:-0} + ${t_cc:-0} + ${t_ui:-0} ))
                # Skip the session's first write: cr=0 / cc=whole-initial-context
                # is mechanically identical to a cold rewrite, so telling them
                # apart used to need a 25k magnitude floor. cs_prev_t>0 asks the
                # real question — has a prior turn been logged this session? — so
                # a brand-new session is skipped while a resume after cache expiry
                # (prior turn exists, cache gone) still flags. COLD_MIN_CTX is now
                # just an optional cosmetic floor (default 0, shows everything).
                if [ "$cs_prev_t" -gt 0 ] && [ "$cs_prev" -ge "${COLD_MIN_CTX:-0}" ] \
                    && [ "${t_cc:-0}" -ge $(( cs_prev * 6 / 10 )) ] \
                    && [ "${t_cr:-0}" -le $(( cs_prev / 5 )) ]; then
                    [ "$cs_prev_t" -gt 0 ] && cold_gap=$(( now - cs_prev_t ))
                    # Consult the transcript diagnostic BEFORE the idle/model
                    # cause is assumed, not only in the residual bucket as
                    # before. Moved ahead 2026-08-08: idle used to
                    # short-circuit straight to cs_lastcause="idle" without
                    # ever reading the transcript, so a genuine resume/fork/
                    # compact (diagnostic previous_message_not_found) landing
                    # on a long idle gap booked as an idle bust (measured
                    # 2026-08-06T23:59:10Z, cc 215,873, gap 22,702s — and
                    # recurred 2026-08-07T03:32:02Z). Ask the API itself
                    # instead of tail-grepping for co-occurrence strings:
                    # every assistant transcript entry carries
                    # message.diagnostics.cache_miss_reason {type,
                    # cache_missed_input_tokens} straight from the provider.
                    # Observed types (1,137 events, 2026-07-31):
                    # messages_changed / tools_changed / system_changed /
                    # previous_message_not_found / unavailable — the last two
                    # arrive BARE, with no cache_missed_input_tokens key, so
                    # the // 0 default below is what makes them read as 0
                    # rather than null. The list is observed, not exhaustive,
                    # and the read below passes .type through verbatim: an
                    # unlisted value logs correctly without a code change.
                    # Read only on a hit (rare) so the statusline stays
                    # cheap; missing/older transcripts (no diagnostics field)
                    # degrade to empty and the gap/model ladder below runs
                    # exactly as it did before this diagnostic existed.
                    if [ -n "${tp_path:-}" ] && [ -r "$tp_path" ]; then
                        local _cw_diag
                        # ANCHOR THE READ TO THE BUSTING TURN.
                        #
                        # This used to be `tail -n 1` over all assistant
                        # entries — "the newest entry is the turn that just
                        # busted". It frequently is not: CC writes the entry
                        # AFTER the response returns while this hook fires ON
                        # that response, so the newest entry on disk is often
                        # the PREVIOUS turn. That silently copied a foreign
                        # turn's diagnostics onto this bust.
                        #
                        # Measured 2026-07-27, ❄ #9: recorded
                        # cause=unavailable for a cc=245997 bust. The 245997
                        # turn's own diagnostic was messages_changed;
                        # "unavailable" belonged to an earlier, HEALTHY turn
                        # (cc=5386, cr=260636) that was merely the last one
                        # written at read time. A plausible-but-wrong cause is
                        # worse than "other" — "other" at least announces that
                        # it knows nothing.
                        #
                        # cache_creation_input_tokens identifies the turn: it
                        # is exactly the t_cc this bust was detected on. No
                        # match means the busting entry has not been flushed
                        # yet, which is the honest "other" — and the
                        # late-binding re-read below upgrades it once it lands.
                        # Entries with no usage block cannot be matched or
                        # excluded on cc, so they stay eligible: an entry
                        # that carries usage must MATCH this bust's cc,
                        # while one that carries none is accepted as before.
                        # That keeps the anchor strict exactly where the
                        # evidence to be strict exists.
                        _cw_diag=$(jq -c --argjson cc "${t_cc:-0}" \
                            'select(.type == "assistant")
                             | select((.message.usage | not)
                                      or (.message.usage.cache_creation_input_tokens == $cc))' \
                            "$tp_path" 2>/dev/null | tail -n 1)
                        if [ -n "$_cw_diag" ]; then
                            _cw_cause=$(jq -r '.message.diagnostics.cache_miss_reason.type // empty' <<< "$_cw_diag" 2>/dev/null)
                            _cw_miss_tok=$(jq -r '.message.diagnostics.cache_miss_reason.cache_missed_input_tokens // 0' <<< "$_cw_diag" 2>/dev/null)
                            case "$_cw_miss_tok" in ''|*[!0-9]*) _cw_miss_tok=0 ;; esac
                            # Forensic fields (change 3): content-block types
                            # of the preceding assistant turn, its stop_reason
                            # (tool_use = the turn before the busting one was
                            # still mid-flight), byte size of the newest
                            # user-role entry before the bust, and how many
                            # other transcripts in this project dir were
                            # touched within the last 5 minutes (concurrent
                            # subagent proxy). All cheap jq/stat, all gated
                            # behind the hit branch so the non-hit path never
                            # pays for them.
                            _cw_prev_blocks=$(jq -c '[.message.content[]?.type] // []' <<< "$_cw_diag" 2>/dev/null)
                            [ -n "$_cw_prev_blocks" ] || _cw_prev_blocks="[]"
                            _cw_prev_stop=$(jq -r '.message.stop_reason // empty' <<< "$_cw_diag" 2>/dev/null)
                            local _cw_last_user
                            _cw_last_user=$(jq -c 'select(.type == "user")' "$tp_path" 2>/dev/null | tail -n 1)
                            _cw_user_bytes=${#_cw_last_user}
                            if [ -n "${tp_path:-}" ]; then
                                local _cw_pdir; _cw_pdir=$(dirname "$tp_path")
                                _cw_concur=$(find "$_cw_pdir" -maxdepth 1 -name '*.jsonl' -newermt "@$(( now - 300 ))" 2>/dev/null | wc -l | tr -d ' ')
                                case "$_cw_concur" in ''|*[!0-9]*) _cw_concur=0 ;; esac
                                [ "$_cw_concur" -gt 0 ] && _cw_concur=$(( _cw_concur - 1 ))
                            fi
                        fi
                    fi
                    # Classify the cause. previous_message_not_found (the
                    # diagnostic just read) wins outright: it identifies a
                    # resume/fork/compact artifact regardless of gap or
                    # model, and the block below routes it to cost, never a
                    # hit — this is what stops idle/model from
                    # short-circuiting past it, per the gap leg being struck
                    # (a bare gap>TTL with no diagnostic still falls through
                    # to idle below, unchanged). Else idle: a gap past the
                    # cache TTL kills the cache regardless of model. Else a
                    # model change since the previous turn is a cache-key
                    # switch. Else the diagnostic's own cause, if one was
                    # read. Else "other" — same model, no idle, no matching
                    # diagnostic: an injection/eviction/race not visible in
                    # the usage numbers alone.
                    local cause_ttl=${CACHE_GUARD_TTL:-3600}
                    [ "$cause_ttl" -gt 0 ] 2>/dev/null || cause_ttl=3600
                    if [ "$_cw_cause" = "previous_message_not_found" ]; then
                        cs_lastcause="previous_message_not_found"
                    elif [ "$cold_gap" -ge $(( cause_ttl * 9 / 10 )) ]; then
                        cs_lastcause="idle"
                    elif [ "$cs_prevmodel" != "-" ] && [ "$cs_prevmodel" != "$cur_model" ]; then
                        cs_lastcause="model"
                    elif [ -n "$_cw_cause" ]; then
                        cs_lastcause="$_cw_cause"
                    elif [ "${t_cr:-0}" -eq 0 ]; then
                        # THE RESIDUAL IS TWO CLASSES, and the ledger already
                        # carried the discriminator. Measured 2026-08-13 over ten
                        # cold rows, perfect separation both ways: all 7 rows with
                        # cr == 0 had a null API cause, all 3 with cr > 0 had a
                        # real one. The absence is real, not a reader failure —
                        # the identical reader over the identical file returned
                        # three populated causes in the same run.
                        #
                        # So cr == 0 is not "cause unknown": no cached prefix
                        # matched at all and the whole context was re-written,
                        # which is a different event from a partial miss where a
                        # prefix hit and only the remainder was re-billed. Calling
                        # both "other" put a label over two different bodies.
                        #
                        # The name asserts an OBSERVABLE and no mechanism. WHY a
                        # total miss happens is unsettled — the leading hypothesis
                        # (breakpoint collapse) was measured and REFUTED
                        # 2026-08-13 — so a name implying a cause would be exactly
                        # the label-over-body drift this split exists to end.
                        #
                        # Deliberately BELOW the diagnostic leg: a row that has a
                        # real cache_miss_reason keeps it. This splits the
                        # residual only, and the late-bind upgrade path is
                        # untouched by construction — it gates on "other", so a
                        # no-prefix row is never upgraded, which is correct: there
                        # was no cause to arrive late.
                        cs_lastcause="no-prefix"
                    else
                        cs_lastcause="other"
                    fi
                    # previous_message_not_found is a resume/fork/compact
                    # artifact — a REAL miss the user should see (feedback:
                    # what did my action cost?), but never a bust. It books
                    # k:"cost" below with an honest label (compact when a
                    # compact_boundary newer than the last real turn explains
                    # it, else resume) and advances the ❄ display, while the
                    # bust count and `--cold`'s default hit history stay a
                    # record of prevention targets only.
                    if [ "$cs_lastcause" = "previous_message_not_found" ]; then
                        cold_cost=1
                        cs_lastcause="resume"
                        if [ -n "${tp_path:-}" ] && [ -r "$tp_path" ]; then
                            local _cw_bi _cw_bep _cw_btr
                            _cw_bi=$(_cw_compact_boundary_info "$tp_path")
                            _cw_bep=${_cw_bi%% *}; _cw_btr=${_cw_bi##* }
                            if [ "$_cw_bep" -gt "$cs_prev_t" ]; then
                                cs_lastcause="compact"
                                [ "$_cw_btr" = "auto" ] && cs_lastcause="auto-compact"
                            fi
                        fi
                        cs_lastcc=${t_cc:-0}
                        cs_lasthit_t=$now
                    else
                        cs_count=$(( cs_count + 1 ))
                        cold_hit=1
                        cs_lastcc=${t_cc:-0}
                        cs_lasthit_t=$now
                    fi
                elif [ "$cs_prev_t" -gt 0 ] && [ "${ctx_tok:-0}" -gt 0 ] \
                    && [ -n "${tp_path:-}" ] && [ -r "$tp_path" ]; then
                    # Post-compact first write with the hit predicate NOT met
                    # (prev ctx much larger than the compacted context): a real
                    # miss the user (or the auto-compact ceiling) caused —
                    # displayed as compact/auto-compact cost, never booked as a
                    # hit. Evidenced by a compact_boundary newer than the last
                    # real turn; without that evidence this shape stays silent
                    # (no speculation).
                    #
                    # THE BOUNDARY IS THE WHOLE DISCRIMINATOR — no ratio test.
                    # This branch used to also demand a full fresh write
                    # (cc >= 0.6*ctx, cr <= 0.2*ctx), inherited from the hit
                    # predicate above. That silently narrowed it to compaction
                    # ON A DEAD CACHE, which is the rarer half. The cache key is
                    # a PREFIX: the system prompt and tool definitions sit ahead
                    # of the messages and a compact leaves them byte-identical,
                    # so while the cache is still live the provider serves that
                    # prefix from cache and writes only the summary. Measured
                    # 2026-08-14T15:42:40Z: prev ctx 713031, first post-compact
                    # write cr=105164 cc=8040 — 8040 is nowhere near 0.6*113206,
                    # so two manual compacts booked NOTHING and the ❄ token went
                    # on showing a 294k bust from 6h56m earlier (confirmed
                    # against the operator's rendered statusline). The session
                    # that DID book at 2026-08-14T15:41:04Z (cr=0 cc=77475) had
                    # gone 3h03m without an upstream call, so its prefix was
                    # gone too — the ratio test was passing on a dead cache,
                    # not on compaction. NOT "idle" in the user sense: that
                    # session was working the whole time, just on local tools
                    # (reported by the session itself, 2026-08-14). The gap
                    # this code measures is time since the last TOKENS entry,
                    # i.e. since the last API call, which is the quantity the
                    # cache TTL actually runs against — a session can be busy
                    # for hours and still let its cache die.
                    #
                    # Dropping it is safe because the boundary already answers
                    # the question exactly once: cs_prev_t advances to THIS
                    # turn's clock as soon as the write is logged, so the next
                    # turn's boundary is no longer newer and cannot re-book.
                    # A ratio test cannot bound what a boundary already bounds.
                    local _cw_bi2 _cw_bep2 _cw_btr2
                    _cw_bi2=$(_cw_compact_boundary_info "$tp_path")
                    _cw_bep2=${_cw_bi2%% *}; _cw_btr2=${_cw_bi2##* }
                    if [ "$_cw_bep2" -gt "$cs_prev_t" ]; then
                        cold_cost=1
                        cold_gap=$(( now - cs_prev_t ))
                        cs_lastcause="compact"
                        [ "$_cw_btr2" = "auto" ] && cs_lastcause="auto-compact"
                        cs_lastcc=${t_cc:-0}
                        cs_lasthit_t=$now
                    fi
                fi
                # Late-binding upgrade for a raced read.
                #
                # CC writes the assistant transcript entry AFTER the API
                # response returns, and this hook fires on that same response,
                # so the entry carrying cache_miss_reason routinely lands
                # milliseconds later. Measured 2026-07-27: a bust at
                # 19:04:57.321 persisted cause=other at 19:04:57 while the
                # transcript held tools_changed(49153) all along — a knowable
                # cause frozen as "unknown", which then misled an
                # investigation and put a wrong claim in a threat matrix.
                #
                # A genuine no-diagnostics bust and a raced read are
                # indistinguishable at write time, so this does not guess:
                # "other" simply stays re-checkable for a bounded window, and
                # a cause found later replaces it. A settled cause is never
                # rewritten. Genuinely causeless busts stay "other" forever,
                # which is correct — no sentinel promises an upgrade that
                # cannot come.
                #
                # Window-bounded (COLD_LATE_BIND_SECS, default 120s) because
                # the diagnostics reads are otherwise gated behind the hit
                # branch so the common path never pays for them; the race
                # closes in seconds, so a couple of minutes covers it without
                # putting a jq on every render for the rest of the session.
                local _cw_lb=${COLD_LATE_BIND_SECS:-120}
                if [ "$cs_lastcause" = "other" ] && [ -z "$cold_hit" ] \
                    && [ "$cs_lasthit_t" -gt 0 ] \
                    && [ $(( now - cs_lasthit_t )) -le "$_cw_lb" ] \
                    && [ -n "${tp_path:-}" ] && [ -r "$tp_path" ]; then
                    local _cw_late
                    # Anchored to the busting turn by its cache-creation count
                    # (cs_lastcc, persisted when the hit was booked) — same
                    # reason as the read above: the newest assistant entry is
                    # frequently a DIFFERENT turn, and copying its cause is how
                    # ❄ #9 came to read "unavailable" for a messages_changed
                    # bust. Waiting for the right entry is correct; adopting the
                    # wrong one is not.
                    _cw_late=$(jq -c --argjson cc "${cs_lastcc:-0}" \
                        'select(.type == "assistant")
                         | select((.message.usage | not)
                                  or (.message.usage.cache_creation_input_tokens == $cc))' \
                        "$tp_path" 2>/dev/null | tail -n 1)
                    if [ -n "$_cw_late" ]; then
                        local _cw_late_cause
                        _cw_late_cause=$(jq -r '.message.diagnostics.cache_miss_reason.type // empty' <<< "$_cw_late" 2>/dev/null)
                        # Retraction is destructive (the one state decrement
                        # in this path), so it demands PROOF the entry IS the
                        # booked turn: usage matching cs_lastcc. The anchor
                        # above also admits usage-less entries — kept loose
                        # for cause adoption — but an unproven resume cause
                        # takes no action at all: no retract, and no adoption
                        # either (the split forbids displaying it). Cause
                        # stays "other", re-checkable within the window.
                        local _cw_late_cc
                        _cw_late_cc=$(jq -r '.message.usage.cache_creation_input_tokens // empty' <<< "$_cw_late" 2>/dev/null)
                        if [ "$_cw_late_cause" = "previous_message_not_found" ] \
                            && [ "$_cw_late_cc" != "${cs_lastcc:-0}" ]; then
                            :   # unproven resume cause — leave "other" standing
                        elif [ "$_cw_late_cause" = "previous_message_not_found" ]; then
                            # The resume-split, applied late. The booking-time
                            # split (change 2) only sees causes available at
                            # write time; a raced read books the hit as "other"
                            # first, and adopting this cause here would render
                            # it in the ❄ token — the exact display the split
                            # forbids (measured 2026-07-31, capture since rotated: a
                            # post-/compact first write shown as a 51k bust).
                            # Retract instead: un-inflate the count, and
                            # append a k:"cost" record for the audit trail
                            # plus a k:"hit-retract" marker keyed (s, hit_t)
                            # so the append-only ledger self-corrects and
                            # every k:"hit" reader can drop the matching
                            # record. The DISPLAY stays (lastcc/lasthit_t
                            # kept): the event was a real miss the user should
                            # still see — relabeled as its cost class. compact
                            # only when the boundary sits inside the booked
                            # hit's OWN idle gap (read from its ledger record;
                            # a boundary outside that gap belongs to an
                            # earlier, unrelated compact), else resume. Gap
                            # unreadable -> 2h fallback window.
                            local _cw_rt_t=$cs_lasthit_t _cw_rt_cc=$cs_lastcc
                            [ "$cs_count" -gt 0 ] && cs_count=$(( cs_count - 1 ))
                            cs_lastcause="resume"
                            local _cw_hit_gap
                            _cw_hit_gap=$(grep "\"s\":\"${sid}\"" "$LOGFILE" 2>/dev/null \
                                | grep '"k":"hit"' \
                                | jq -r --argjson ht "$_cw_rt_t" 'select(.t == $ht) | .gap // empty' 2>/dev/null | tail -n 1)
                            case "${_cw_hit_gap:-}" in ''|*[!0-9]*) _cw_hit_gap=7200 ;; esac
                            local _cw_bi3 _cw_bnd _cw_btr3
                            _cw_bi3=$(_cw_compact_boundary_info "$tp_path")
                            _cw_bnd=${_cw_bi3%% *}; _cw_btr3=${_cw_bi3##* }
                            if [ "$_cw_bnd" -gt $(( _cw_rt_t - _cw_hit_gap - 60 )) ] && [ "$_cw_bnd" -le $(( now + 60 )) ]; then
                                cs_lastcause="compact"
                                [ "$_cw_btr3" = "auto" ] && cs_lastcause="auto-compact"
                            fi
                            (
                                flock -w 2 9 2>/dev/null || true
                                printf '{"type":"cold","t":%d,"s":"%s","k":"cost","gap":0,"ctx":%d,"cc":%d,"cause":"%s","mdl":"%s"}\n' \
                                    "$now" "$sid" "${ctx_tok:-0}" "$_cw_rt_cc" "$cs_lastcause" "$cur_model" >> "$LOGFILE"
                                printf '{"type":"cold","t":%d,"s":"%s","k":"hit-retract","hit_t":%d,"cc":%d}\n' \
                                    "$now" "$sid" "$_cw_rt_t" "$_cw_rt_cc" >> "$LOGFILE"
                            ) 9>"${LOGFILE}.lock"
                        elif [ -n "$_cw_late_cause" ]; then
                            cs_lastcause="$_cw_late_cause"
                            # The upgrade must reach the LEDGER, not only the
                            # display state written below. Until it did, the
                            # raced-read cause was corrected on screen while the
                            # record kept "other" forever — and the record is
                            # the artifact every later analysis reads (measured:
                            # a messages_changed bust displayed correctly and
                            # booked as "other", the ❄ token and `--cold`
                            # disagreeing about the same event). "other" is a
                            # degraded default meaning "no cause available";
                            # left standing it reads as a genuinely causeless
                            # bust and silently under-reports every knowable
                            # class. Append-only, same shape as the retract
                            # marker above: k:"hit-cause" keyed (s, hit_t) so
                            # k:"hit" readers apply it without the ledger ever
                            # being rewritten in place. The outer guard
                            # (cs_lastcause = "other") is what makes this fire
                            # exactly once — the next render sees the adopted
                            # cause and skips the whole branch.
                            local _cw_late_mtok
                            _cw_late_mtok=$(jq -r '.message.diagnostics.cache_miss_reason.cache_missed_input_tokens // 0' <<< "$_cw_late" 2>/dev/null)
                            case "${_cw_late_mtok:-}" in ''|*[!0-9]*) _cw_late_mtok=0 ;; esac
                            (
                                flock -w 2 9 2>/dev/null || true
                                printf '{"type":"cold","t":%d,"s":"%s","k":"hit-cause","hit_t":%d,"cc":%d,"cause":"%s","mtok":%d}\n' \
                                    "$now" "$sid" "$cs_lasthit_t" "${cs_lastcc:-0}" "$_cw_late_cause" "$_cw_late_mtok" >> "$LOGFILE"
                            ) 9>"${LOGFILE}.lock"
                        fi
                    fi
                fi
                echo "${cs_count} ${ctx_tok} ${now} ${cs_lastcc} ${cs_lasthit_t} ${cs_lastcause} ${cur_model}" > "$cold_state" 2>/dev/null
                # The hit record is written inside the lock below; the desktop
                # notification is then derived FROM that record rather than
                # re-rendered from live variables. Single source: if the append
                # doesn't land, no notification fires, so a popup can never
                # describe an event the ledger lacks (they were previously two
                # independent renderings that could silently disagree — the
                # ledger being the one nobody checks). The subshell reports the
                # bytes it committed on stdout; empty means nothing was logged.
                local _cw_committed=""
                _cw_committed=$(
                    flock -w 2 9 2>/dev/null || true
                    printf '{"type":"tokens","t":%d,"s":"%s","cr":%d,"cc":%d,"ui":%d,"out":%d,"pct":%s,"cst":%s,"ctx":%s,"ci":%s,"co":%s,"w":%s}\n' \
                        "$now" "$sid" "$t_cr" "$t_cc" "$t_ui" "$t_out" "${r5h:-0}" "${cst:-0}" "${ctx:-0}" "${cum_input:-0}" "${cum_output:-0}" "${r5h_reset:-0}" >> "$LOGFILE"
                    # Cold events persist 90 days across rotation (tokens don't)
                    # cc = tokens actually re-written this event (the reactivation
                    # size); ctx = full context after it. On a hit cc dominates
                    # ctx, but logging it explicitly avoids the cr+ui overcount.
                    # cause = idle|model|<API cache_miss_reason.type>|other; mdl =
                    # model id at the rewrite — together they let `--cold` and
                    # later analysis separate the knowable causes from the
                    # residual. mtok = cache_missed_input_tokens as reported by
                    # the API (0 when no diagnostics were available). Forensic
                    # fields (additive, self-analyzing rather than requiring a
                    # fresh forensic pass next time): pblk = content-block types
                    # of the preceding assistant turn; flight = true when that
                    # turn's stop_reason was tool_use (still mid-flight when the
                    # bust landed); ubytes = byte size of the newest user-role
                    # transcript entry before the busting turn; concur = other
                    # transcript files in the same project dir touched in the
                    # last 5 minutes (concurrent-subagent proxy). None of these
                    # correlated in the n=6 2026-07-26 sample; logged so the next
                    # occurrences are self-analyzing.
                    if [ -n "$cold_hit" ]; then
                        local _cw_flight="null"
                        case "$_cw_prev_stop" in
                            (tool_use) _cw_flight="true" ;;
                            (end_turn) _cw_flight="false" ;;
                        esac
                        local _cw_rec
                        _cw_rec=$(printf '{"type":"cold","t":%d,"s":"%s","k":"hit","gap":%d,"ctx":%d,"cc":%d,"cause":"%s","mdl":"%s","mtok":%d,"pblk":%s,"flight":%s,"ubytes":%d,"concur":%d}' \
                            "$now" "$sid" "$cold_gap" "$ctx_tok" "${t_cc:-0}" "$cs_lastcause" "$cur_model" \
                            "${_cw_miss_tok:-0}" "$_cw_prev_blocks" "$_cw_flight" "${_cw_user_bytes:-0}" "${_cw_concur:-0}")
                        # Emit on stdout ONLY if the append succeeded — this is
                        # what the parent notifies from.
                        printf '%s\n' "$_cw_rec" >> "$LOGFILE" && printf '%s' "$_cw_rec"
                    fi
                    # Controlled-cost classes (compact/resume): real misses,
                    # never busts — logged under k:"cost" so `--cold` keeps a
                    # bust-only default history; `--cold --all` includes them.
                    [ -n "$cold_cost" ] && printf '{"type":"cold","t":%d,"s":"%s","k":"cost","gap":%d,"ctx":%d,"cc":%d,"cause":"%s","mdl":"%s"}\n' \
                        "$now" "$sid" "$cold_gap" "$ctx_tok" "${t_cc:-0}" "$cs_lastcause" "$cur_model" >> "$LOGFILE"
                    :
                ) 9>"${LOGFILE}.lock"

                # Desktop notification on a real hit only (never on a resume
                # artifact) — pointer to the runbook, not the forensics
                # themselves; keeping the message static means it works
                # whether or not the runbook has been installed yet. Outside
                # the flock (fire-and-forget must never hold the log lock
                # open), backgrounded so a slow/hung notification daemon can't
                # delay the statusline, and silently skipped when notify-send
                # isn't installed — this must never block or fail the render.
                # Gated on _cw_committed (the record the ledger actually took),
                # NOT on cold_hit: a notification that isn't backed by a log
                # line is a claim nobody can audit, and the audit trail is the
                # point. Numbers are parsed back out of that record so popup and
                # ledger cannot drift.
                # COLD_NOTIFY=false suppresses the popup entirely. The test
                # suites drive this same code path with synthetic fixtures,
                # and without an opt-out they fire REAL desktop
                # notifications indistinguishable from live busts — two
                # were mistaken for unexplained production events on
                # 2026-07-27 and sent an investigation after a phantom
                # "160k bust" that was only ever a fixture value.
                if [ "${COLD_NOTIFY:-true}" != "false" ] \
                   && [ -n "$_cw_committed" ] && command -v notify-send >/dev/null 2>&1; then
                    local _cw_n_cc _cw_n_cause _cw_n_sid
                    _cw_n_cc=${_cw_committed##*\"cc\":}; _cw_n_cc=${_cw_n_cc%%,*}
                    case "${_cw_n_cc:-}" in ''|*[!0-9]*) _cw_n_cc=0 ;; esac
                    _cw_n_cause=${_cw_committed##*\"cause\":\"}; _cw_n_cause=${_cw_n_cause%%\"*}
                    _cw_n_sid=${_cw_committed##*\"s\":\"}; _cw_n_sid=${_cw_n_sid%%\"*}
                    # Session tag: three concurrent sessions produced three
                    # popups reading 40k/47k/263k with no way to tell two of
                    # them belonged elsewhere (2026-07-27). The short id is what
                    # `--cold` and the snapshot filenames key on, so the popup
                    # now joins up with the forensics instead of floating free.
                    local _cw_notify_k=$(( (_cw_n_cc + 500) / 1000 ))
                    ( notify-send --expire-time=10000 \
                        "Cache bust: ${_cw_notify_k}k re-cached (${_cw_n_cause})" \
                        "Session ${_cw_n_sid%%-*} — see ~/.claude/cachebust-runbook.md or run: claude-worktime --cold" \
                        >/dev/null 2>&1 & ) 2>/dev/null
                fi
            fi

            # Compute token and cost totals from log for current 5h window
            # Source of truth: all token entries from all sessions in this window
            # Only {cost_budget} shows these; without it nothing is added up.
            if [ -n "$r5h_reset" ] && [[ "$all_formats" == *"{cost_budget}"* ]]; then
                local window_start=$(( r5h_reset - 18000 ))
                local token_sums
                # Reads only current LOGFILE. Rotation preserves token entries from
                # the current 5h window (including cross-midnight windows via budget state).
                token_sums=$(jq -Rc 'fromjson? // empty' "$LOGFILE" 2>/dev/null \
                    | jq -sr --argjson since "$window_start" '
                    [.[] | select(.type == "tokens" and .t >= $since)]
                    | {
                        cr: (map(.cr) | add // 0), cc: (map(.cc) | add // 0),
                        ui: (map(.ui) | add // 0), out: (map(.out) | add // 0),
                        cost_cents: ([group_by(.s)[] | ((last.cst) - (first.cst))] | add // 0) * 100 | round
                      }
                    | [.cr, .cc, .ui, .out, .cost_cents] | map(tostring) | join(" ")
                ' 2>/dev/null || true)

                local ts_cr=0 ts_cc=0 ts_ui=0 ts_out=0 ts_cost_cents=0
                [ -n "$token_sums" ] && read -r ts_cr ts_cc ts_ui ts_out ts_cost_cents <<< "$token_sums"

                # token_budget removed: weighted tokens (input-equivalent via API pricing
                # ratios) only tracked main conversation, missing subagent/tool costs
                # (1.1-2.4x underestimate). {cost_budget} uses cost.total_cost_usd which
                # includes everything. Weighted computation and _fmt_tokens_v removed.

                local r5h_int="${r5h%%.*}"

                # Budget inference: two-zone approach for stable display.
                # Raw estimate (window_cost/pct) is a structural lower bound — server-side
                # pct advances ahead of client-visible cost (in-flight agent calls not yet
                # reported). Estimates only become reliable around pct=65.
                # Zone 1 (pct < STABLE_PCT): show prior from last window unchanged.
                # Zone 2 (pct >= STABLE_PCT): EMA(α=0.3) anchored to prior, converges to
                # actual budget. Prior carried across window resets (not zeroed) so the
                # display is immediately meaningful at the start of each new window.
                # cost.total_cost_usd is API-equivalent pricing (~$40 per 5h window on Max/Opus).
                local stable_pct=65  # below this, raw estimates are unreliable (cost lag)
                local budget_state="${LOGDIR}/.budget"
                local bs_reset=0 bs_pct=0 bs_cost_budget=0
                if [ -f "$budget_state" ]; then
                    read -r bs_reset bs_pct bs_cost_budget < "$budget_state" 2>/dev/null || true
                fi
                # Window changed: reset pct counter but carry cost budget as prior
                if [ "${bs_reset:-0}" != "${r5h_reset:-0}" ]; then
                    bs_pct=0
                fi
                # Recompute if percentage ticked and in stable zone
                if [ -n "$r5h_int" ] && [ "$r5h_int" -gt 0 ] && [ "$r5h_int" != "$bs_pct" ]; then
                    local prev_pct="$bs_pct"
                    bs_pct="$r5h_int"
                    # Zone 2: skip on first tick after window reset (prev_pct=0) because
                    # ts_cost_cents may only capture a fraction of actual window cost so far,
                    # causing EMA to drag the budget down from the prior. Next tick is fine.
                    if [ "$r5h_int" -ge "$stable_pct" ] && [ "${prev_pct:-0}" -gt 0 ]; then
                        # Zone 2: update via EMA — estimates now reliable
                        if [ "$ts_cost_cents" -gt 0 ]; then
                            local new_cost_budget=$(( ts_cost_cents * 100 / r5h_int ))
                            if [ "${bs_cost_budget:-0}" -gt 0 ]; then
                                # EMA: 30% new + 70% prior
                                bs_cost_budget=$(( (new_cost_budget * 30 + bs_cost_budget * 70) / 100 ))
                            else
                                bs_cost_budget=$new_cost_budget
                            fi
                        fi
                    fi
                    # Zone 1 (pct < stable_pct) or first tick after reset: prior unchanged
                fi
                echo "${r5h_reset:-0} $bs_pct ${bs_cost_budget:-0}" > "$budget_state" 2>/dev/null

                # {cost_budget} — actual session cost / inferred budget
                # Budget: prior from last window until pct >= stable_pct, then EMA(α=0.3)
                if [ "$ts_cost_cents" -gt 0 ]; then
                    local cost_used_str="$(( ts_cost_cents / 100 )).$(printf '%02d' $(( ts_cost_cents % 100 )))"
                    if [ "${bs_cost_budget:-0}" -gt 0 ]; then
                        local cost_budget_str="≈\$$(( bs_cost_budget / 100 ))"
                        tok_cost_budget="\$${cost_used_str}/${cost_budget_str}"
                    else
                        tok_cost_budget="\$${cost_used_str}"
                    fi
                fi
            fi
        fi
    fi

    # Log cost snapshot when THIS session's cost changed (skip if no valid
    # session context). Keyed per session, like .cold_<sid>: a single global
    # .last_cost was flipped by every other session's render, so alternating
    # sessions re-logged unchanged costs on each render — about half of one
    # day's cost records (tests/cost-record-per-session.sh).
    if [ -n "${cst:-}" ] && [ -n "${project:-}" ] && [ "${sid:-}" != "" ]; then
        local cost_state="${LOGDIR}/.last_cost_${sid}"
        local last_cost=""
        [ -f "$cost_state" ] && last_cost=$(cat "$cost_state" 2>/dev/null)
        if [ "$last_cost" != "$cst" ]; then
            echo "$cst" > "$cost_state" 2>/dev/null
            (
                flock -w 2 9 2>/dev/null || true
                if [ -n "${branch:-}" ]; then
                    printf '{"type":"cost","t":%d,"p":"%s","b":"%s","s":"%s","cost":%s}\n' \
                        "$now" "$project" "$branch" "$sid" "$cst" >> "$LOGFILE"
                else
                    printf '{"type":"cost","t":%d,"p":"%s","s":"%s","cost":%s}\n' \
                        "$now" "$project" "$sid" "$cst" >> "$LOGFILE"
                fi
            ) 9>"${LOGFILE}.lock"
        fi
    fi

    local tok_status="⏱"

    # {peer_name} — this session's OWN address in Claude Code's live-session
    # registry. The CLI shows every OTHER session's peer name (a peer's
    # ListAgents) and never the one you are typing into, so without this an
    # operator cannot deliberately target their own session for cross-session
    # messaging.
    #
    # The registry is one <pid>.json per live session (schema observed at CC
    # 2.1.229, peerProtocol 1). It is undocumented and free to change under any
    # CLI update, which is why EVERY failure here is silent: missing dir, no
    # files, no match, unparseable file, missing field — each leaves the token
    # empty, its group hidden, and the rest of the line untouched. A
    # convenience segment must never break the display it rides on.
    #
    # Read with bash pattern matching rather than jq: the directory holds one
    # file per LIVE session, so a jq spawn per refresh would put a process on
    # the hot path for a handful of small reads. Both key patterns are anchored
    # at `{` or `,`, so `bridgeSessionId` cannot satisfy `sessionId` and
    # `nameSource` cannot satisfy `name` — an unanchored substring test would
    # read the neighbouring key's value.
    # sessionId does NOT identify a live session on its own: resuming one while
    # its first process still runs leaves two registry files carrying the same
    # sessionId and different names (measured 2026-08-20 — two `claude` pids,
    # one id). The registry's key is the PID in the filename, so a match on
    # sessionId alone is ambiguous, and taking the first hit gave BOTH
    # processes the same address while the other became unreachable — the
    # token exists to be typed at, so a name that may be the neighbour's is
    # worse than none. Collect every candidate, then disambiguate by pid.
    local tok_peer_name=""
    if [[ "$all_formats" == *"{peer_name}"* ]] && [ -n "$sid" ]; then
        local _pf _pc _pname _pstem
        local _peer_re_sid='[{,][[:space:]]*"sessionId"[[:space:]]*:[[:space:]]*"([^"]*)"'
        local _peer_re_name='[{,][[:space:]]*"name"[[:space:]]*:[[:space:]]*"([^"]*)"'
        # Counted by hand rather than with ${#arr[@]}: under `set -u` (line 49)
        # bash 3.2 — the vanilla macOS shell this repo supports — errors on an
        # empty array's expansion, and "no candidates" is the ordinary case.
        local -a _peer_pids _peer_names
        local _peer_n=0
        for _pf in "$CLAUDE_SESSIONS_DIR"/*.json; do
            [ -f "$_pf" ] && [ -r "$_pf" ] || continue
            _pc=$(<"$_pf")
            [[ "$_pc" =~ $_peer_re_sid ]] || continue
            [ "${BASH_REMATCH[1]}" = "$sid" ] || continue
            [[ "$_pc" =~ $_peer_re_name ]] || continue
            # Read out of BASH_REMATCH before anything else matches over it.
            _pname="${BASH_REMATCH[1]}"
            _pstem="${_pf##*/}"; _pstem="${_pstem%.json}"
            case "$_pstem" in ""|*[!0-9]*) continue ;; esac
            _peer_pids[$_peer_n]="$((10#$_pstem))"
            _peer_names[$_peer_n]="$_pname"
            _peer_n=$(( _peer_n + 1 ))
        done
        # "@" marks it as an address (SendMessage handle); added only on a
        # found name so the fail-soft empty stays empty, never a bare @.
        if [ "$_peer_n" -eq 1 ]; then
            _clip_v "${_peer_names[0]}" "${SESSION_NAME_MAX:-24}"; tok_peer_name="@$_V"
        elif [ "$_peer_n" -gt 1 ]; then
            # Ambiguous, so pay for the ancestry walk — and only here, which is
            # what keeps the single-session hot path exactly as cheap as it was.
            # We are a child of our own session's process, so the candidate that
            # is an ancestor of this script is ours. Unresolvable stays empty.
            local _wp="$$" _hop=0 _i
            while [ -n "$_wp" ] && [ "$_wp" -gt 1 ] && [ "$_hop" -lt 12 ]; do
                for (( _i = 0; _i < _peer_n; _i++ )); do
                    if [ "${_peer_pids[$_i]}" -eq "$_wp" ]; then
                        _clip_v "${_peer_names[$_i]}" "${SESSION_NAME_MAX:-24}"; tok_peer_name="@$_V"
                        break 2
                    fi
                done
                _wp="$(_ppid_of "$_wp")" || break
                _hop=$(( _hop + 1 ))
            done
        fi
    fi
    # Claude Code gives most sessions one name for both: shown once is enough.
    if [[ "$all_formats" == *"{session_name}"* ]] && [ "$tok_peer_name" = "@${tok_session_name:-}" ]; then
        tok_peer_name=""
    fi

    # {agents} — this session's subagents that are working now, each named with
    # how long it has been quiet, then a count of idle teammates:
    #   "lane-a 12s, lane-b ⚠14m +2 more, 3 idle"
    # The statusline stdin carries no task list, but the harness keeps one log
    # per subagent beside the transcript:
    #   <transcript dir>/<session id>/subagents/agent-<id>.jsonl (+ .meta.json)
    # An undocumented internal format, so — as with {peer_name} — every failure
    # is silent and leaves the token empty.
    #
    # State is the LAST user/assistant record of each log (attachments
    # skipped): assistant tool_use or thinking-only, or any user record = busy;
    # assistant text = idle for a teammate (taskKind in_process_teammate), done
    # for an Agent-tool agent (not shown, its result already reached the
    # parent); a user record carrying Claude Code's interruption marker =
    # stopped (not shown). The log line has no structured flag for that; the
    # marker is the harness's own signal, matched with the harness's own
    # pattern (2.1.263 binary). The measured basis is in
    # tests/statusline-agents.sh.
    #
    # Cost: `find -mmin` bounds the read to logs written inside the window, at
    # most 24 of the newest, each read as an 8-line tail — over 1179 real logs
    # the last conversation record was the final line in all but one (3 lines
    # up there); tails of 6 and 12 lines measured ~21KB and ~47KB at the
    # median. One jq reads them all.
    local tok_agents=""
    if [[ "$all_formats" == *"{agents}"* ]] && [ -n "${tp_path:-}" ] \
       && [ -d "${tp_path%.jsonl}/subagents" ]; then
        local _ag_dir="${tp_path%.jsonl}/subagents"
        local _ag_win="${AGENTS_WINDOW_SECS:-}" _ag_warn="${AGENTS_QUIET_WARN_SECS:-}" _ag_max="${AGENTS_MAX_SHOWN:-}"
        case "$_ag_win" in ""|*[!0-9]*) _ag_win=3600 ;; esac
        case "$_ag_warn" in ""|*[!0-9]*) _ag_warn=600 ;; esac
        case "$_ag_max" in ""|*[!0-9]*) _ag_max=3 ;; esac
        local _ag_list _ag_rows
        # Newest first, so the 24-log cap drops the oldest.
        _ag_list=$(find "$_ag_dir" -maxdepth 1 -type f -name 'agent-*.jsonl' \
            -mmin "-$(( (_ag_win + 59) / 60 + 1 ))" -exec ls -t {} + 2>/dev/null)
        if [ -n "$_ag_list" ]; then
            # One stream for jq: per log a \036<file> line, its meta as a
            # \035<json> line (meta files carry no trailing newline, and any
            # inner newline is JSON whitespace), then the tail. The marker is
            # preceded by a newline so a half-written last line cannot swallow it.
            _ag_rows=$(
                _ag_n=0
                while IFS= read -r _ag_f; do
                    case "$_ag_f" in ("$_ag_dir"/agent-*.jsonl) ;; (*) continue ;; esac
                    [ "$_ag_n" -ge 24 ] && break
                    _ag_n=$((_ag_n + 1))
                    printf '\n\036%s\n' "${_ag_f##*/}"
                    _ag_m="${_ag_f%.jsonl}.meta.json"
                    if [ -r "$_ag_m" ]; then
                        _ag_mc=$(<"$_ag_m")
                        printf '\035%s\n' "${_ag_mc//$'\n'/ }"
                    fi
                    tail -n 8 "$_ag_f" 2>/dev/null
                done <<< "$_ag_list" | jq -n -R -r --argjson now "$now" --argjson win "$_ag_win" '
                    def clean: tostring | gsub("[[:cntrl:]]"; "");
                    def epoch: .timestamp as $ts
                        | if ($ts | type) == "string"
                          then ($ts | sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch null)
                          else null end;
                    def shape:
                        if .type == "assistant" then
                            [.message.content[]? | .type?] as $t
                            | if any($t[]; . == "tool_use") then
                                  # SubagentHandback is how a background agent
                                  # returns its result: its last act, so done.
                                  (if any(.message.content[]? | select(.type? == "tool_use") | .name?;
                                          . == "SubagentHandback")
                                   then "done" else "busy" end)
                              elif any($t[]; . == "text") then "idle"
                              else "busy" end
                        elif .type == "user" then
                            .message.content as $c
                            | if any((if ($c | type) == "string" then $c
                                      else ($c[]? | select(.type? == "text") | .text) end)
                                     | tostring; test("^\\[Request interrupted by user[^\\]]*\\]"))
                              then "stopped" else "busy" end
                        else null end;
                    reduce inputs as $l ({cur: null, a: {}};
                        if ($l | startswith("\u001e")) then
                            .cur = $l[1:] | .a[.cur] = {m: {}, st: null, t: null}
                        elif .cur == null or $l == "" then .
                        elif ($l | startswith("\u001d")) then
                            .a[.cur].m = ((try ($l[1:] | fromjson) catch null)
                                          | if type == "object" then . else {} end)
                        else
                            (try ($l | fromjson) catch null) as $r
                            | if ($r | type) != "object" then .
                              else ($r | epoch) as $e
                                | (if $e != null and $e > (.a[.cur].t // 0)
                                   then .a[.cur].t = $e else . end)
                                | ($r | shape) as $s
                                # The tool_result answering a handback is
                                # the harness closing the call, not new work.
                                | (if $s == null then .
                                   elif .a[.cur].st == "done" and $r.type == "user"
                                        and ($r.message.content | type) == "array"
                                        and ($r.message.content | length) > 0
                                        and all($r.message.content[]; .type? == "tool_result")
                                   then .
                                   else .a[.cur].st = $s end)
                              end
                        end)
                    | [ .a[] | select(.t != null)
                        | (($now - .t) | if . < 0 then 0 else floor end) as $age
                        | select($age <= $win)
                        | .m as $m
                        | ([$m.name, $m.description, $m.agentType, "agent"]
                           | map(select(type == "string") | clean | select(length > 0))
                           | .[0]) as $label
                        | {age: $age, st: (.st // "busy"),
                           mate: ($m.taskKind == "in_process_teammate"),
                           label: (if ($label | length) > 20 then $label[0:19] + "…" else $label end)} ]
                    | (map(select(.st == "busy")) | sort_by(-.age) | .[] | "B\t\(.age)\t\(.label)"),
                      "I\t\(map(select(.st == "idle" and .mate)) | length)"
                ' 2>/dev/null
            )
            local _ag_k _ag_age _ag_label _ag_dur _ag_out="" _ag_shown=0 _ag_more=0 _ag_idle=0
            while IFS=$'\t' read -r _ag_k _ag_age _ag_label; do
                case "$_ag_age" in ""|*[!0-9]*) continue ;; esac
                if [ "$_ag_k" = "I" ]; then
                    _ag_idle="$_ag_age"
                elif [ "$_ag_k" = "B" ] && [ -n "$_ag_label" ]; then
                    if [ "$_ag_shown" -ge "$_ag_max" ]; then
                        _ag_more=$((_ag_more + 1))
                        continue
                    fi
                    if [ "$_ag_age" -lt 60 ]; then _ag_dur="${_ag_age}s"
                    elif [ "$_ag_age" -lt 3600 ]; then _ag_dur="$((_ag_age / 60))m"
                    else _fmt_short_v "$_ag_age"; _ag_dur="$_V"
                    fi
                    if [ "$_ag_age" -ge "$_ag_warn" ]; then _ag_dur="⚠${_ag_dur}"; fi
                    _ag_out="${_ag_out:+${_ag_out}, }${_ag_label} ${_ag_dur}"
                    _ag_shown=$((_ag_shown + 1))
                fi
            done <<< "${_ag_rows:-}"
            if [ "$_ag_more" -gt 0 ]; then _ag_out="${_ag_out} +${_ag_more} more"; fi
            if [ "$_ag_idle" -gt 0 ]; then _ag_out="${_ag_out:+${_ag_out}, }${_ag_idle} idle"; fi
            tok_agents="$_ag_out"
        fi
    fi

    # {attention} — sessions on THIS machine the harness reports as WAITING for
    # the operator, longest wait first:
    #   "⚠ waiting on you: cachyos-setup-36 14m, aller-27 3m +2 more"
    #
    # WHY THIS EXISTS: a session blocked on an approval is invisible from every
    # other terminal. A desktop toast is a moment; the statusline is the
    # standing surface, rendered in whichever terminal the operator is actually
    # looking at. Measured incident: a session sat >30 min holding a prompt and
    # was never noticed.
    #
    # Source is the same registry {peer_name} reads, so the same contract
    # applies: an UNDOCUMENTED internal format, every failure silent, the token
    # left empty. Read with bash pattern matching rather than jq for the same
    # reason — no process on the hot path.
    #
    # `statusUpdatedAt` CONTAINS the string `status`, so both key patterns are
    # anchored at `{` or `,` AND closed by the quote before the colon; an
    # unanchored test would read the timestamp as the state.
    #
    # ATTENTION_MIN_SECS exists because routine approvals resolve in seconds
    # (measured: 4s, 16s, 12s waits during ordinary cross-session traffic).
    # Showing those makes the line flicker constantly, and a line that usually
    # says nothing trains the reader to stop reading it — which is precisely
    # the day it matters. The threshold is what makes the line mean "stuck".
    #
    # Only sessions whose pid is ALIVE are shown: a registry file outlives its
    # process (measured: an entry idle 21h still present), so file presence is
    # not liveness and a crashed session must never show as waiting forever.
    # A resolved prompt clears on its own — the harness rewrites `status`.
    local tok_attention=""
    if [[ "$all_formats" == *"{attention}"* ]]; then
        local _at_f _at_c _at_pid _at_name _at_upd _at_age _at_dur _at_i _at_j
        local _at_re_st='[{,][[:space:]]*"status"[[:space:]]*:[[:space:]]*"([^"]*)"'
        local _at_re_up='[{,][[:space:]]*"statusUpdatedAt"[[:space:]]*:[[:space:]]*([0-9]+)'
        local _at_re_nm='[{,][[:space:]]*"name"[[:space:]]*:[[:space:]]*"([^"]*)"'
        # This session must not list itself: if the terminal you are reading is
        # the one waiting, its dialog is already on screen. The statusline runs
        # as a descendant of its own session process, so our session's pid is an
        # ancestor of this script.
        local -a _at_self
        local _at_selfn=0 _at_wp="$$" _at_hop=0
        while [ -n "$_at_wp" ] && [ "$_at_wp" -gt 1 ] && [ "$_at_hop" -lt 12 ]; do
            _at_self[$_at_selfn]="$_at_wp"; _at_selfn=$(( _at_selfn + 1 ))
            _at_wp="$(_ppid_of "$_at_wp")" || break
            _at_hop=$(( _at_hop + 1 ))
        done
        local _at_now_ms; _at_now_ms="$(_epoch_ms)"
        # Counted by hand, as in {peer_name}: under `set -u`, bash 3.2 errors on
        # an empty array's expansion, and "nobody is waiting" is the ordinary case.
        local -a _at_ages _at_names
        local _at_n=0 _at_waits=""
        for _at_f in "$CLAUDE_SESSIONS_DIR"/*.json; do
            [ -f "$_at_f" ] && [ -r "$_at_f" ] || continue
            _at_pid="${_at_f##*/}"; _at_pid="${_at_pid%.json}"
            case "$_at_pid" in ""|*[!0-9]*) continue ;; esac
            _at_pid=$(( 10#$_at_pid ))
            # Own session — skip before any parsing.
            for (( _at_i = 0; _at_i < _at_selfn; _at_i++ )); do
                [ "${_at_self[$_at_i]}" -eq "$_at_pid" ] && continue 2
            done
            # A registry file outlives its process; only a live pid counts.
            kill -0 "$_at_pid" 2>/dev/null || continue
            _at_c=$(<"$_at_f")
            [[ "$_at_c" =~ $_at_re_st ]] || continue
            [ "${BASH_REMATCH[1]}" = "waiting" ] || continue
            [[ "$_at_c" =~ $_at_re_up ]] || continue
            _at_upd="${BASH_REMATCH[1]}"
            _at_age=$(( ( _at_now_ms - _at_upd ) / 1000 ))
            # A clock skew or a future stamp must not render as a huge wait.
            [ "$_at_age" -ge "$ATTENTION_MIN_SECS" ] || continue
            [[ "$_at_c" =~ $_at_re_nm ]] || continue
            _at_names[$_at_n]="${BASH_REMATCH[1]}"
            _at_ages[$_at_n]="$_at_age"
            _at_waits="${_at_waits}${_at_pid}_${_at_upd} "
            _at_n=$(( _at_n + 1 ))
        done
        if [ -n "$_at_waits" ] && _sound_is_on; then _ring_new_waits "$_at_waits"; fi
        if [ "$_at_n" -gt 0 ]; then
            # Longest wait first — that is the one most likely forgotten.
            # Selection sort in-shell: N is a handful, and sorting here keeps
            # the spawn count at zero even in the rare non-empty case.
            for (( _at_i = 0; _at_i < _at_n - 1; _at_i++ )); do
                for (( _at_j = _at_i + 1; _at_j < _at_n; _at_j++ )); do
                    if [ "${_at_ages[$_at_j]}" -gt "${_at_ages[$_at_i]}" ]; then
                        _at_age="${_at_ages[$_at_i]}"; _at_ages[$_at_i]="${_at_ages[$_at_j]}"; _at_ages[$_at_j]="$_at_age"
                        _at_name="${_at_names[$_at_i]}"; _at_names[$_at_i]="${_at_names[$_at_j]}"; _at_names[$_at_j]="$_at_name"
                    fi
                done
            done
            local _at_out="" _at_shown=0
            for (( _at_i = 0; _at_i < _at_n; _at_i++ )); do
                if [ "$_at_shown" -ge "$ATTENTION_MAX_SHOWN" ]; then break; fi
                _at_age="${_at_ages[$_at_i]}"
                if [ "$_at_age" -lt 60 ]; then _at_dur="${_at_age}s"
                elif [ "$_at_age" -lt 3600 ]; then _at_dur="$(( _at_age / 60 ))m"
                else _fmt_short_v "$_at_age"; _at_dur="$_V"
                fi
                _at_out="${_at_out:+${_at_out}, }${_at_names[$_at_i]} ${_at_dur}"
                _at_shown=$(( _at_shown + 1 ))
            done
            if [ "$_at_n" -gt "$_at_shown" ]; then
                _at_out="${_at_out} +$(( _at_n - _at_shown )) more"
            fi
            tok_attention="⚠ waiting on you: ${_at_out}"
        fi
    fi

    # Colorize timeline blocks if colors are configured
    # Colorize timeline blocks using actual ANSI escape bytes
    if [ -n "${tok_timeline:-}" ]; then
        # Usage per slot, from the rises: half height is the pace that lasts exactly
        # five hours. Slots before the first rise on file keep the plain glyphs.
        if [ "${TIMELINE_USAGE:-true}" = true ] && [ "${#_rise_t[@]}" -gt 1 ]; then
            local _slot="${TIMELINE_SLOT:-1800}" _i _s _d _len _lvl _rest="$tok_timeline" _bars="" _blank=$'\xc2\xa0'
            local -a _use=() _heights=( '' ▁ ▂ ▃ ▄ ▅ ▆ ▇ █ )
            for (( _i = 1; _i < ${#_rise_t[@]}; _i++ )); do
                _s=$(( _rise_t[_i] / _slot - _tl_slot0 ))
                _d=$(( _rise_r[_i] - _rise_r[_i-1] ))
                if [ "${_d#-}" -lt 600 ]; then _d=$(( _rise_u[_i] - _rise_u[_i-1] )); else _d=${_rise_u[_i]}; fi
                [ "$_s" -ge 0 ] && [ "$_d" -gt 0 ] && _use[_s]=$(( ${_use[_s]:-0} + _d ))
            done
            _s=0
            while [ -n "$_rest" ]; do
                local _here=true _glyph="$_tl_work" _col="$COLOR_TIMELINE_WORK"
                case "$_rest" in
                    "$_tl_work"*) _rest="${_rest#"$_tl_work"}" ;;
                    "$_tl_away"*) _rest="${_rest#"$_tl_away"}"; _here=false; _glyph="$_tl_away"; _col="$COLOR_TIMELINE_BREAK" ;;
                    *) break ;;
                esac
                if [ $(( (_tl_slot0 + _s + 1) * _slot )) -gt "${_rise_t[0]}" ]; then
                    _len=$(( now - (_tl_slot0 + _s) * _slot ))
                    [ "$_len" -gt "$_slot" ] && _len=$_slot
                    _lvl=$(( (${_use[_s]:-0} * 1440 / _len + 1) / 2 ))
                    [ "$_lvl" -gt 8 ] && _lvl=8
                    [ "$_lvl" -lt 1 ] && { $_here || [ "${_use[_s]:-0}" -gt 0 ]; } && _lvl=1
                    if [ "$_lvl" -gt 0 ]; then
                        _glyph="${_heights[_lvl]}"
                        $_here || _col="$COLOR_TIMELINE_ALONE"
                    else
                        # Nothing happened: a gap among bars. A no-break space, since a
                        # plain one could be trimmed. A glyph set in the config is kept.
                        _glyph="${TIMELINE_CHAR_AWAY:-$_blank}"
                    fi
                fi
                if [ -n "$_col" ]; then _bars="${_bars}${_col}${_glyph}${COLOR_DEFAULT}"; else _bars="${_bars}${_glyph}"; fi
                _s=$(( _s + 1 ))
            done
            tok_timeline="$_bars"
        else
        # Colorize timeline: work glyph = present, away glyph = break
        [ -n "$COLOR_TIMELINE_WORK" ] && tok_timeline="${tok_timeline//"$_tl_work"/${COLOR_TIMELINE_WORK}${_tl_work}${COLOR_DEFAULT}}"
        [ -n "$COLOR_TIMELINE_BREAK" ] && tok_timeline="${tok_timeline//"$_tl_away"/${COLOR_TIMELINE_BREAK}${_tl_away}${COLOR_DEFAULT}}"
        fi
    fi

    # Token arrays (constant per statusline refresh, shared by all groups)
    local -a _atokens=( '{session}' '{session_wall}' '{today}' '{today_wall}' '{today_start}' '{today_now}' '{today_project}' '{today_claude}' '{today_you}' '{project_total}' '{total_claude}' '{total_you}' '{project}' '{branch}' '{status}' '{git}' '{timeline}' )
    local -a _avalues=( "$tok_session" "$tok_session_wall" "$tok_today" "$tok_today_wall" "$tok_today_start" "$tok_today_now" "$tok_today_project" "$tok_today_claude" "$tok_today_you" "$tok_project_total" "$tok_total_claude" "$tok_total_you" "$tok_project" "$tok_branch" "$tok_status" "$tok_git" "$tok_timeline" )
    local -a opt_tokens=( '{last_break}' '{since_break}' '{rate_5h}' '{rate_5h_reset}' '{rate_5h_proj}' '{rate_7d}' '{rate_7d_reset}' '{rate_7d_day}' '{rate_7d_proj}' '{rate_7d_scoped_name}' '{rate_7d_scoped_proj}' '{rate_7d_scoped}' '{context}' '{cold}' '{compacted}' '{cost_budget}' '{cost}' '{model}' '{session_name}' '{effort}' '{peer_name}' '{agents}' '{attention}' '{week_project}' '{month_project}' )
    local -a opt_values=( "$tok_last_break" "$tok_since_break" "$tok_rate_5h" "$tok_rate_5h_reset" "$tok_rate_5h_proj" "$tok_rate_7d" "$tok_rate_7d_reset" "$tok_rate_7d_day" "$tok_rate_7d_proj" "$tok_rate_7d_scoped_name" "$tok_rate_7d_scoped_proj" "$tok_rate_7d_scoped" "$tok_context" "$tok_cold" "$tok_compacted" "$tok_cost_budget" "$tok_cost" "$tok_model" "$tok_session_name" "$tok_effort" "$tok_peer_name" "$tok_agents" "$tok_attention" "$tok_week_project" "$tok_month_project" )

    # Substitute all tokens in a group template.
    # Variable-setting: sets _SUBST_NONEMPTY (0/1) and _SUBST_RESULT
    _subst_tokens_v() {
        local output="$1"
        # Fast path: no token placeholders at all
        if [[ "$output" != *"{"* ]]; then
            _SUBST_NONEMPTY=1; _SUBST_RESULT="$output"; return
        fi
        local nonempty=0 i

        # Always-available tokens
        for i in "${!_atokens[@]}"; do
            [[ "$output" != *"${_atokens[$i]}"* ]] && continue
            [ -n "${_avalues[$i]}" ] && nonempty=1
            output="${output//${_atokens[$i]}/${_avalues[$i]}}"
        done

        # Optional tokens
        for i in "${!opt_tokens[@]}"; do
            [[ "$output" != *"${opt_tokens[$i]}"* ]] && continue
            if [ -n "${opt_values[$i]}" ]; then
                nonempty=1
                output="${output//${opt_tokens[$i]}/${opt_values[$i]}}"
            else
                output="${output//${opt_tokens[$i]}/}"
            fi
        done

        # Clean up artifacts (pure bash, no sed/subshell)
        output="${output// ()/}"; output="${output//()/}"
        # Trim leading/trailing whitespace
        output="${output#"${output%%[![:space:]]*}"}"
        output="${output%"${output##*[![:space:]]}"}"
        _SUBST_NONEMPTY="$nonempty"
        _SUBST_RESULT="$output"
    }

    # Render a line from space-separated group names.
    # Variable-setting: sets _RENDER_RESULT
    _render_groups_v() {
        local group_names="$1"
        local divider="${GROUP_DIVIDER:- · }"
        local result="" name var_name color_var_name grp_color template rendered

        for name in $group_names; do
            var_name="GROUP_${name}"
            template="${!var_name:-}"
            [ -z "$template" ] && continue

            _subst_tokens_v "$template"
            if [ "$_SUBST_NONEMPTY" = "1" ] && [ -n "$_SUBST_RESULT" ]; then
                rendered="$_SUBST_RESULT"
                # Per-group color: GROUP_<NAME>_COLOR, falls back to line color
                # "none" = no wrapping (for groups with inline ANSI codes)
                color_var_name="GROUP_${name}_COLOR"
                if [ -n "${!color_var_name+set}" ]; then
                    _resolve_color_v "${!color_var_name}"; grp_color="$_V"
                else
                    grp_color="$color"
                fi
                # Replace bare COLOR_DEFAULT with reset+group_color so item colors
                # (projections, timeline) restore to the group color, not default
                rendered="${rendered//${COLOR_DEFAULT}/${COLOR_DEFAULT}${grp_color}}"
                rendered="${grp_color}${rendered}"
                if [ -n "$result" ]; then
                    result="${result}${COLOR_DEFAULT}${divider}${rendered}"
                else
                    result="$rendered"
                fi
            fi
        done
        _RENDER_RESULT="$result"
    }

    # Output (no subshells)
    _render_groups_v "$STATUSLINE_1"
    printf '%s' "${_RENDER_RESULT}${COLOR_DEFAULT}"
    local _sl_extra
    for _sl_extra in "${STATUSLINE_2:-}" "${STATUSLINE_3:-}"; do
        [ -z "$_sl_extra" ] && continue
        _render_groups_v "$_sl_extra"
        [ -n "$_RENDER_RESULT" ] && printf '\n%s' "${_RENDER_RESULT}${COLOR_DEFAULT}"
    done

    # Line 4: LINE4_CMD, a user-supplied command instead of a built-in token.
    # Fails open unconditionally — see the LINE4_CMD default's comment above
    # for the full contract. Every failure path (unset, cd failure, nonzero
    # exit, empty stdout, timeout) falls through to printing nothing, which
    # leaves the three lines above exactly as they were.
    if [ -n "${LINE4_CMD:-}" ]; then
        local _l4_cwd="${_proot:-$HOME}" _l4_out="" _l4_rc
        if command -v timeout &>/dev/null; then
            _l4_out=$(cd "$_l4_cwd" 2>/dev/null && timeout 1 bash -c "$LINE4_CMD" 2>/dev/null)
        else
            _l4_out=$(cd "$_l4_cwd" 2>/dev/null && bash -c "$LINE4_CMD" 2>/dev/null)
        fi
        _l4_rc=$?
        # A nonzero exit (the command itself, a timeout kill, or the `cd`
        # failing) discards whatever text was already written to stdout
        # before the failure — printing it would be exactly the "error text
        # on the statusline" the contract forbids, and a command that
        # echoes a message before failing is the case that would leak it.
        if [ "$_l4_rc" -eq 0 ]; then
            # First stdout line only, then trim leading/trailing whitespace.
            _l4_out="${_l4_out%%$'\n'*}"
            _l4_out="${_l4_out#"${_l4_out%%[![:space:]]*}"}"
            _l4_out="${_l4_out%"${_l4_out##*[![:space:]]}"}"
            # Plain `if`, deliberately: `[ -n ] && printf` as the last
            # statement makes a succeeds-but-silent command the FUNCTION's
            # exit status (1), and Claude Code hides the whole statusline
            # on a nonzero exit — a total outage from the one branch whose
            # output is nothing (measured live 2026-08-19).
            if [ -n "$_l4_out" ]; then
                printf '\n%s' "$_l4_out"
            fi
        fi
    fi
}

# ============================================================
# CLI query modes
# ============================================================

# The events of a report -> _report JQ [jq options]: runs JQ over them, with the
# definitions of JQ_REPORT. One session is counted by itself (its events only, like
# {session}); path and branch pick from the whole, see JQ_REPORT. Nothing comes out
# where there are no events; an error stays one and is not "no activity".
_report() { # since, path filter, branch filter, session filter, jq program, jq options...
    local since=$1 fp=$2 fb=$3 session=$4 prog=$5; shift 5
    _entries "$since" "" "" "$session" \
        | jq -s --arg fp "$fp" --arg fb "$fb" --argjson pause "$PAUSE_THRESHOLD" --argjson silent "$SILENT_WORK_MAX" "$@" \
            "${JQ_REPORT} ${prog}"
}

mode_session() {
    local raw=$1
    local sid; sid=$(_current_session_id)
    [ -z "$sid" ] && {
        if $raw; then echo '{"active":0,"wall":0,"paused":0,"started":"","project":"","session_id":""}';
        else echo "No session activity recorded"; fi; return; }
    mode_range "$raw" 0 "" "" "$sid" "$sid"
}

mode_range() { # ... , id of the one session shown
    local raw=$1 since=$2 filter=$3 branch_filter=$4 session_filter=${5:-} sid=${6:-}
    local info
    info=$(_report "$since" "$filter" "$branch_filter" "$session_filter" '
        report_stretches($pause; $silent) as $st
        | sort_by(.t) | map(select(kept)) | select(length > 0) | {
            first: (.[0].t), last: (.[-1].t),
            project: ([.[] | .p] | last),
            branch: ([.[] | .b // empty] | if length > 0 then last else "" end),
            session_id: $sid,
            active: ($st | figures.active)
        }' --arg sid "$sid")

    if [ -z "$info" ]; then
        if $raw; then echo '{"active":0,"wall":0,"paused":0,"started":"","project":""}';
        else echo "No activity recorded for this filter/range"; fi; return; fi
    _output_info "$info" "$raw"
}

_output_info() {
    local info=$1 raw=$2

    local active first_ts project branch session_id
    local parsed
    parsed=$(echo "$info" | jq -r '[.active, .first, .project, .branch, (.session_id // "")] | @tsv')
    IFS=$'\t' read -r active first_ts project branch session_id <<< "$parsed"

    local now=$(date +%s)
    local wall=$(( now - ${first_ts:-$now} ))
    local paused=$(( wall - active ))
    local started; started=$(_date_at "$first_ts" "%H:%M" || echo "?")
    local proj_short; proj_short=$(_short_project "$project")
    [ -n "$branch" ] && proj_short="$proj_short ($branch)"

    if $raw; then
        jq -n --argjson a "$active" --argjson w "$wall" --argjson p "$paused" \
            --arg s "$started" --arg proj "$proj_short" --arg br "$branch" \
            --arg sid "$session_id" \
            '{active:$a,wall:$w,paused:$p,started:$s,project:$proj,branch:$br,session_id:$sid}'
    else
        echo "Active: $(_fmt $active)  |  Wall: $(_fmt $wall)  |  Paused: $(_fmt $paused)  |  Started: $started  |  Project: $proj_short"
    fi
}

mode_breakdown() {
    local raw=$1 since=$2 filter=$3 branch_filter=$4 session_filter=${5:-}

    # Claude, You and Active are the figures of the line; the rest says when you
    # were not there, so Away can lie over time in which Claude worked.
    local result
    local _credit="${CLAUDE_CREDIT:-0}"
    [ "$_credit" -le 0 ] 2>/dev/null && _credit=$(( PAUSE_THRESHOLD / 3 ))
    result=$(_report "$since" "$filter" "$branch_filter" "$session_filter" "${JQ_BREAKDOWN}"'
        report_stretches($pause; $silent) as $st
        | sort_by(.t) | map(select(kept)) | select(length > 0)
        | [away_spans($pause; $credit)[] | [.from_t, .to_t]] as $away
        | [$st[] | select(.[2] == "c") | [.[0], .[1]]] as $c
        | (($c | sort | union) + ($away | union) - ($c + $away | sort | union)) as $both
        | {breakdown: (calc_breakdown($pause; $credit) + ($st | figures)
             | . + {away_claude: $both, away_idle: (.away - $both)})}
        | .active = .breakdown.active' --argjson credit "$_credit")

    if [ -z "$result" ]; then
        if $raw; then echo '{"claude":0,"user":0,"away":0,"away_count":0,"away_claude":0,"away_idle":0,"breaks":0,"break_count":0,"downtime":0,"downtime_count":0,"active":0}';
        else echo "No activity recorded"; fi; return; fi

    local claude_time user_time away away_count breaks break_count downtime downtime_count active
    local bd_parsed
    bd_parsed=$(echo "$result" | jq -r '[.breakdown.claude, .breakdown.user, .breakdown.away, .breakdown.away_count, .breakdown.breaks, .breakdown.break_count, .breakdown.downtime, .breakdown.downtime_count, .active] | @tsv')
    IFS=$'\t' read -r claude_time user_time away away_count breaks break_count downtime downtime_count active <<< "$bd_parsed"

    if $raw; then
        echo "$result" | jq '{claude: .breakdown.claude, user: .breakdown.user, away: .breakdown.away, away_count: .breakdown.away_count, away_claude: .breakdown.away_claude, away_idle: .breakdown.away_idle, breaks: .breakdown.breaks, break_count: .breakdown.break_count, downtime: .breakdown.downtime, downtime_count: .breakdown.downtime_count, active: .active}'
    else
        local pct_claude=0 pct_user=0
        if [ "$active" -gt 0 ]; then
            pct_claude=$(( claude_time * 100 / active ))
            pct_user=$(( user_time * 100 / active ))
        fi

        printf "  Claude:     %-12s %d%%\n" "$(_fmt $claude_time)" "$pct_claude"
        printf "  You:        %-12s %d%%\n" "$(_fmt $user_time)" "$pct_user"
        echo "  ─────────────────────────"
        printf "  Active:     %s%s\n" "$(_fmt $active)" "$([ $(( claude_time + user_time - active )) -lt 60 ] || echo "   (Claude and you at the same time: counted once)")"
        if [ "${away:-0}" -gt 0 ]; then
            printf "  Away:       %-12s (%d)\n" "$(_fmt $away)" "$away_count"
        fi
        if [ "$breaks" -gt 0 ]; then
            printf "  Breaks:     %-12s (%d)\n" "$(_fmt $breaks)" "$break_count"
        fi
        if [ "$downtime" -gt 0 ]; then
            printf "  Downtime:   %-12s (%d)\n" "$(_fmt $downtime)" "$downtime_count"
        fi
    fi
}

mode_summary() {
    local raw=$1 since=$2 filter=$3 branch_filter=$4 session_filter=${5:-}
    # the paths of one repository are counted together, as on the line
    local groups='{}'
    [ "${PROJECT_GIT_ANCHOR:-false}" = true ] \
        && groups=$(_entries "$since" "$filter" "$branch_filter" "$session_filter" | jq -r '.p // empty' | sort -u | _path_groups)

    local result
    result=$(_report "$since" "$filter" "$branch_filter" "$session_filter" '
        select(any(.[]; kept))
        | {clock: (report_stretches($pause; $silent) | figures.active),
           rows: ([by_day | split_rule($pause; $silent; $groups; kept)] | group_by(.p)
             | map({project: (.[0].p | short), active: (map(.active) | add)}) | sort_by(-.active))}' \
        --argjson groups "${groups:-null}")

    if [ -z "$result" ]; then
        if $raw; then echo '{}'; else echo "No activity recorded"; fi; return; fi

    if $raw; then
        # `+=`, not `. + {…}`: the key is a TWO-SEGMENT LABEL, so two distinct
        # raw paths can share one — /one/dev/proj and /two/dev/proj both render
        # dev/proj — and object `+` overwrites, dropping one project's whole
        # total. Measured on the live log 2026-08-08: 190 keys for 197 distinct
        # raw paths, the sum reading 958h20m against a true 967h31m.
        # Pre-existing; the non-raw branch below never lost it, since it prints
        # one row per raw path.
        echo "$result" | jq 'reduce .rows[] as $x ({}; .[$x.project] += $x.active)'
    else
        echo "$result" | jq -r '
            def hm: if . >= 3600 then "\(. / 3600 | floor)h \((. % 3600) / 60 | floor)min" else "\(. / 60 | floor)min" end;
            (.rows[] | "  \(.project)  \(.active | hm)"),
            (if ((.rows | map(.active) | add) - .clock) >= 60
             then "  (projects side by side each count in full; by the clock \(.clock | hm))" else empty end)'
    fi
}

mode_cost() {
    local raw=$1 since=$2 filter=$3 branch_filter=$4 session_filter=${5:-}

    # Get cost entries from all relevant log files
    local files
    mapfile -t files < <(_log_files "$since")
    local cost_filter='. | select(.type == "cost")'
    [ "$since" -gt 0 ] && cost_filter="$cost_filter | select(.t >= $since)"
    [ -n "$filter" ] && cost_filter="$cost_filter | select(.p | test(\"$filter\"))"
    [ -n "$branch_filter" ] && cost_filter="$cost_filter | select(.b // \"\" | test(\"$branch_filter\"))"

    # A record holds the session's total so far. Each becomes what was added since
    # the one before it, over all files, then the filters pick: what a window
    # holds is what was added inside it. A total under half the one before
    # started over; a smaller drop is two draws written out of order.
    local cost_entries
    cost_entries=$(cat "${files[@]}" 2>/dev/null | jq -Rc 'fromjson? // empty | select(.type == "cost")' 2>/dev/null \
        | jq -sc 'group_by(.s)[] | sort_by([.t, .cost])
            | foreach .[] as $r ({top: 0};
                if $r.cost >= .top then {top: $r.cost, add: ($r.cost - .top)}
                elif $r.cost < .top / 2 then {top: $r.cost, add: $r.cost}
                else {top: .top, add: 0} end;
                $r + {cost: .add})' 2>/dev/null \
        | jq -c "$cost_filter" 2>/dev/null || true)

    if [ -z "$cost_entries" ]; then
        if $raw; then echo '{"total":0,"sessions":{}}'
        else echo "No cost data recorded"; fi
        return
    fi

    if $raw; then
        echo "$cost_entries" | jq -s '
            group_by(.s) | map({
                session: .[0].s,
                project: ([.[] | .p] | last | split("/") | if length >= 2 then [.[-2], .[-1]] | join("/") else last end),
                branch: ([.[] | .b // empty] | if length > 0 then last else "" end),
                cost: ([.[].cost] | add)
            }) | {
                total: (map(.cost) | add // 0),
                by_project: (group_by(.project) | map({project: .[0].project, cost: ([.[].cost] | add)}) | sort_by(-.cost))
            }'
    else
        local result
        result=$(echo "$cost_entries" | jq -s '
            group_by(.s) | map({
                session: .[0].s[:12],
                project: ([.[] | .p] | last | split("/") | if length >= 2 then [.[-2], .[-1]] | join("/") else last end),
                branch: ([.[] | .b // empty] | if length > 0 then last else "" end),
                cost: ([.[].cost] | add)
            }) | sort_by(-.cost)
        ')

        local total
        total=$(echo "$result" | jq '[.[].cost] | add // 0')

        # Per-project summary
        echo "Cost by project:"
        echo "$result" | jq -r '
            group_by(.project) | map({
                project: .[0].project,
                cost: ([.[].cost] | add)
            }) | sort_by(-.cost) | .[]
            | "  \(.project)  $\(.cost | . * 100 | round / 100)"
        '

        echo ""
        printf "  Total: $%.2f\n" "$total"
    fi
}

# One row per session, path and block of work; a new block after a silence longer
# than PAUSE_THRESHOLD and at midnight.
mode_csv() {
    local since=$1 filter=$2 branch_filter=$3 session_filter=${4:-}
    echo "date,start,end,active_min,wall_min,project,session_id"
    local rows
    rows=$(_report "$since" "$filter" "$branch_filter" "$session_filter" '
        def day: strflocaltime("%Y-%m-%d");
        def mins: (. + 30) / 60 | floor;
        report_stretches($pause; $silent) as $st
        | [ $st | group_by([.[4], .[3]])[] | sort
            | foreach (.[], null) as $x ({b: null, out: null};
                .out = null
                | if .b != null and $x != null and $x[0] - .b.end <= $pause and ($x[0] | day) == .b.day
                  then .b.end = ([.b.end, $x[1]] | max) | .b.active += $x[1] - $x[0]
                  else .out = .b
                       | .b = (if $x == null then null else {day: ($x[0] | day), start: $x[0], end: $x[1],
                               active: ($x[1] - $x[0]), p: $x[3], s: $x[4]} end)
                  end;
                .out // empty) ]
        | (sort_by(.start)[] | "\(.day),\(.start | strflocaltime("%H:%M")),\(.end | strflocaltime("%H:%M")),\(.active | mins),\(.end - .start | mins),\(.p | short),\(.s)"),
          "#\((map(.active) | add // 0) - ($st | figures.active) | mins)"' -r)
    [ -n "$rows" ] || return 0
    local twice="${rows##*#}"
    printf '%s\n' "$rows" | sed '$d'
    # beside the table, not in it: a spreadsheet reads that
    if [ "$twice" -gt 0 ]; then
        echo "claude-worktime: sessions side by side each count in full, ${twice} min more than by the clock" >&2
    fi
}

mode_gaps() {
    local raw=$1 since=$2 filter=$3 branch_filter=$4 session_filter=${5:-}
    local entries; entries=$(_entries "$since" "$filter" "$branch_filter" "$session_filter")

    if [ -z "$entries" ]; then
        if $raw; then echo '{}'; else echo "No activity recorded"; fi; return; fi

    local buckets_jq="[${GAP_BUCKETS}]"

    local result
    result=$(echo "$entries" | jq -sr --argjson pause "$PAUSE_THRESHOLD" --argjson buckets "$buckets_jq" "
        ${JQ_PREDICATES}
        def bucket_gaps(\$gaps; \$bounds; \$pause):
            [range(0; \$bounds | length) as \$i |
                (if \$i == 0 then 0 else \$bounds[\$i-1] end) as \$lo | \$bounds[\$i] as \$hi
                | {
                    label: (if \$i == 0 then \"< \(\$bounds[0] / 60 | floor)min\"
                            elif \$i == (\$bounds | length) - 1 then \"> \(\$bounds[\$i-1] / 60 | floor)min\"
                            else \"\(\$lo / 60 | floor)-\(\$hi / 60 | floor)min\" end),
                    count: ([\$gaps[] | select(. >= \$lo and . < \$hi)] | length),
                    total: ([\$gaps[] | select(. >= \$lo and . < \$hi)] | add // 0),
                    is_active: (\$lo < \$pause)
                }];
        sort_by(.t) | . as \$a
        | (\$buckets + [99999999]) as \$bounds
        # Collect user-turn gaps, labeled as break or downtime (Layer 3)
        | [range(1; length)
            | select(is_user_turn(\$a; .) and \$a[.].e != \"auto\")
            | {gap: (\$a[.].t - \$a[.-1].t), is_downtime: (\$a[.].e == \"start\")}]
        | {
            breaks: bucket_gaps([.[] | select(.is_downtime | not) | .gap]; \$bounds; \$pause),
            downtime: [.[] | select(.is_downtime) | .gap],
            near_threshold: ([.[] | select(.is_downtime | not) | .gap | select(. >= (\$pause * 0.67) and . < \$pause)] | length),
            threshold: \$pause
          }
    ")

    if $raw; then
        echo "$result"
    else
        local thresh_min=$(( PAUSE_THRESHOLD / 60 ))

        echo "Within sessions (threshold: ${thresh_min}min):"
        echo ""
        echo "$result" | jq -r '
            .breaks[] | select(.count > 0)
            | "  \(if .is_active then "✓" else "⏸" end) \(.label | . + " " * (12 - length))  \(.count | tostring | . + " " * (4 - length)) \(.total / 60 | floor)min"
        '

        local dt_count dt_total
        dt_count=$(echo "$result" | jq '[.downtime[]] | length')
        dt_total=$(echo "$result" | jq '[.downtime[]] | add // 0')
        if [ "$dt_count" -gt 0 ]; then
            echo ""
            echo "Between sessions (downtime):"
            echo "  $dt_count gaps  $(_fmt $dt_total)"
        fi

        echo ""
        local near; near=$(echo "$result" | jq -r '.near_threshold')
        echo "  $near gaps within 2/3 of threshold"
        if [ "$near" -gt 3 ]; then
            echo "  ⚠ Many gaps near threshold — consider lowering PAUSE_THRESHOLD"
        fi
    fi
}

# Compute the cutoff timestamp and archive suffix for the current rotation interval
_rotate_boundaries() {
    case "$ROTATE_INTERVAL" in
        daily)
            ROTATE_CUTOFF=$(date -d "today 00:00" +%s 2>/dev/null || date -j -f "%Y-%m-%d %H:%M:%S" "$(date +%Y-%m-%d) 00:00:00" +%s 2>/dev/null)
            ROTATE_SUFFIX=$(date -d "yesterday" +%Y-%m-%d 2>/dev/null || date -j -v-1d +%Y-%m-%d 2>/dev/null)
            ;;
        weekly)
            local dow; dow=$(date +%u)
            if [ "$dow" = "1" ]; then
                ROTATE_CUTOFF=$(date -d "today 00:00" +%s 2>/dev/null || date -j -f "%Y-%m-%d %H:%M:%S" "$(date +%Y-%m-%d) 00:00:00" +%s 2>/dev/null)
            else
                ROTATE_CUTOFF=$(date -d "last monday" +%s 2>/dev/null || date -j -v-monday -v0H -v0M -v0S +%s 2>/dev/null)
            fi
            # %G, not %Y: %V is the ISO week NUMBER and its companion year is the
            # ISO week-YEAR. For the first days of January that belong to the
            # previous year's final ISO week, %Y-W%V names a period that does not
            # exist (2027-01-01 -> "2027-W53"), and worse, it breaks the
            # lexicographic ordering this repo treats as chronological — "2027-W53"
            # sorts after "2027-W01", so a New Year archive reads as newer than
            # every archive for the rest of that year. tests/rotate-suffix-iso-week.sh
            ROTATE_SUFFIX=$(date -d "@$((ROTATE_CUTOFF - 1))" +%G-W%V 2>/dev/null || date -r "$((ROTATE_CUTOFF - 1))" +%G-W%V 2>/dev/null)
            ;;
        monthly|*)
            ROTATE_CUTOFF=$(date -d "$(date +%Y-%m-01)" +%s 2>/dev/null || date -j -f "%Y-%m-%d %H:%M:%S" "$(date +%Y-%m-01) 00:00:00" +%s 2>/dev/null)
            ROTATE_SUFFIX=$(date -d "last month" +%Y-%m 2>/dev/null || date -j -v-1m +%Y-%m 2>/dev/null)
            ;;
    esac
}

# --- Replacing the log while hooks write to it ------------------------------
#
# Rotation and --repair replace the log file. One of them runs at a time
# (_rotate_lock), and the log's own lock, the one writers take, is held only for
# the two short moments of reading it and swapping it: hooks are never kept
# waiting for the work in between.
#
# The old file stays open on fd 8. What is written during the work is read from
# there and carried into the new file, once before the swap and once after it,
# so a writer that got no lock (none on macOS, or a timeout) loses nothing
# either.
_rotate_lock() {
    if command -v flock >/dev/null 2>&1; then
        exec 7>>"${LOGFILE}.rotate.lock" || return 1
        flock -n 7 2>/dev/null && return 0
        exec 7>&-
        return 1
    fi
    # no flock (macOS): a directory, which only one can create
    local d="${LOGFILE}.rotating"
    mkdir "$d" 2>/dev/null && return 0
    _mtime_v "$d"
    [ $(( $(date +%s) - _V )) -ge 600 ] || return 1
    # its holder died. Only one of us can move it away, and whoever finds a
    # fresh one in the hand (another was faster) puts it back.
    mv "$d" "$d.$$" 2>/dev/null || return 1
    _mtime_v "$d.$$"
    if [ $(( $(date +%s) - _V )) -lt 600 ]; then mv "$d.$$" "$d" 2>/dev/null; return 1; fi
    rmdir "$d.$$" 2>/dev/null
    mkdir "$d" 2>/dev/null
}

_rotate_unlock() {
    if command -v flock >/dev/null 2>&1; then exec 7>&-
    else rmdir "${LOGFILE}.rotating" 2>/dev/null || true; fi
}

# Copy the log as it is now to $1; fd 8 stays at the end of what was copied.
_log_open_copy() {
    # left over from a run that was killed; we hold the lock, so nobody uses them
    rm -f "${LOGFILE}".snap.* "${LOGFILE}".tmp.* 2>/dev/null
    exec 8<"$LOGFILE" || return 1
    ( flock -w 5 9 2>/dev/null || true; cat <&8 > "$1" ) 9>"${LOGFILE}.lock"
}

# Put $1 in the log's place, with everything written since _log_open_copy.
_log_swap() {
    (
        flock -w 5 9 2>/dev/null || true
        cat <&8 >> "$1" && mv "$1" "$LOGFILE" && cat <&8 >> "$LOGFILE"
    ) 9>"${LOGFILE}.lock"
}

_do_rotate() {
    local quiet=${1:-false}
    [ ! -f "$LOGFILE" ] && return

    # Whoever holds the lock is doing exactly this; what is old is looked up
    # only after getting it, so a second start cannot book the same day again.
    if ! _rotate_lock; then
        ! $quiet && echo "Another rotation or repair is running, nothing done"
        return 0
    fi
    local snap="${LOGFILE}.snap.$$"
    if _log_open_copy "$snap"; then _do_rotate_copy "$quiet" "$snap"; fi
    rm -f "$snap" "${LOGFILE}.tmp.$$" 2>/dev/null
    exec 8<&-
    _rotate_unlock
}

# The rotation itself, reading only the copy $2.
_do_rotate_copy() {
    local quiet=$1 snap=$2

    _rotate_boundaries

    # Every read below goes through _safe_log. The log is append-only from
    # concurrent hooks, so a malformed line is expected, not exceptional — and a
    # plain `jq` over the whole file turns one bad line into a dead rotation.
    # Measured 2026-08-08: 46 malformed lines from one 13-minute window on
    # 2026-04-01 had jammed every rotation since (1,052 identical entries in
    # .rotation_errors, last archive activity-2026-03-31.jsonl, live log 83 MB).
    # Unconditional rather than the read path's fast-path-then-fall-back shape
    # (:1159): the first read here ends in `head -1`, and under `pipefail` the
    # resulting SIGPIPE makes jq exit 141 on a CLEAN file too, so a failure
    # signal there cannot be told from normal operation.

    # Check if there are old event entries (skip summaries)
    local first_event_ts
    first_event_ts=$(_safe_log "$snap" | jq -r 'select((.type // null) == null) | .t' 2>/dev/null | head -1 || true)
    [ -z "$first_event_ts" ] || [ "$first_event_ts" -ge "$ROTATE_CUTOFF" ] && return

    # Collect old event entries to archive
    local old_entries collect_error=""
    old_entries=$(_safe_log "$snap" | jq -c --argjson since "$ROTATE_CUTOFF" 'select((.type // null) == null and .t < $since)' 2>/dev/null) || collect_error="true"

    if [ -n "$collect_error" ]; then
        # This read used to end in `|| true`. A dying reader emits everything up
        # to the failure and then exits non-zero; `|| true` discarded that, the
        # emptiness guard below accepted the prefix as the whole set, and the
        # append at the archive step would have written it. Measured against the
        # real log: 3,964 records against 351,753 valid ones. A read failure is
        # now a refusal to archive, not a silent partial.
        echo "WARNING: rotation could not read the entries to archive, skipping archive" >> "${LOGDIR}/.rotation_errors" 2>/dev/null
        ! $quiet && echo "Warning: failed to read entries to archive, rotation skipped (data preserved)"
        return
    fi
    [ -z "$old_entries" ] && return

    # Generate per-project summaries BEFORE archiving: they REPLACE the events,
    # so what they miss or double cannot be repaired later.
    #
    # By split_rule, the rule of the project's figures on the line. Summaries
    # stored by an earlier version (the shared clock) stay as they are.
    #
    # The `select(.t < $since)` prefix is a TIME prefix, not a slice by project:
    # events adjacent in it are adjacent in time.
    #
    # The key stays the raw `.p`, exactly as the event records carry it — the
    # read path folds keys by path containment at read time (in_project).
    local summaries summary_error="" groups
    groups=$(echo "$old_entries" | jq -r '.p // empty' 2>/dev/null | sort -u | _path_groups)
    summaries=$(_safe_log "$snap" | jq -sc --argjson since "$ROTATE_CUTOFF" --argjson pause "$PAUSE_THRESHOLD" --argjson silent "$SILENT_WORK_MAX" --argjson groups "${groups:-null}" "
        ${JQ_CALC}
        [.[] | select((.type // null) == null) | select(.t < \$since)]
        | sort_by(.t)
        | split_rule(\$pause; \$silent; \$groups // {})
        | {
            type: \"summary\",
            p: .p,
            active: .active,
            claude: .claude,
            user: .user,
            period: \"$ROTATE_SUFFIX\",
            v: 2
        }
    " 2>/dev/null) || summary_error="true"

    # Safety: validate summaries before proceeding
    # Count distinct projects in old entries vs summaries
    local project_count summary_count
    project_count=$(echo "$old_entries" | jq -r '.p' 2>/dev/null | sort -u | wc -l)
    summary_count=$(echo "$summaries" | grep -c '"type":"summary"' 2>/dev/null || echo 0)

    if [ -n "$summary_error" ] || [ -z "$summaries" ]; then
        # Summary generation failed — do NOT archive, data stays in active log
        echo "WARNING: rotation summary generation failed, skipping archive" >> "${LOGDIR}/.rotation_errors" 2>/dev/null
        ! $quiet && echo "Warning: summary generation failed, rotation skipped (data preserved)"
        return
    fi

    if [ "$summary_count" -lt "$project_count" ]; then
        # Fewer summaries than projects — something went wrong
        echo "WARNING: rotation produced $summary_count summaries for $project_count projects" >> "${LOGDIR}/.rotation_errors" 2>/dev/null
        ! $quiet && echo "Warning: summary count mismatch ($summary_count/$project_count), rotation skipped"
        return
    fi

    # Safe to proceed: archive old entries
    local archive="${LOGDIR}/activity-${ROTATE_SUFFIX}.jsonl"
    echo "$old_entries" >> "$archive"
    # cost records go with their day, so --cost can look further back than today
    _safe_log "$snap" | jq -c --argjson since "$ROTATE_CUTOFF" 'select(.type == "cost" and .t < $since)' >> "$archive" 2>/dev/null || true

    # Token entry cutoff: normally ROTATE_CUTOFF (midnight), but if the current 5h
    # window started before midnight we must keep those earlier entries too.
    local token_cutoff=$ROTATE_CUTOFF
    local budget_state="${LOGDIR}/.budget"
    if [ -f "$budget_state" ]; then
        local bs_reset
        read -r bs_reset _ _ < "$budget_state" 2>/dev/null || true
        if [ "${bs_reset:-0}" -gt 0 ]; then
            local ws=$(( bs_reset - 18000 ))
            # only a window that reaches over this cutoff: the state is not
            # renewed while {cost_budget} is off, and an old one would keep
            # every token record since then
            [ "$ws" -lt "$token_cutoff" ] && [ "$ws" -ge $(( ROTATE_CUTOFF - 18000 )) ] && token_cutoff=$ws
        fi
    fi

    # Rewrite active log: existing summaries + new summaries + current entries + token entries
    # Token entries are not archived (budget state carries the cross-window prior instead).
    local existing_summaries current_entries token_entries cold_entries cost_entries rewrite_error=""
    existing_summaries=$(_safe_log "$snap" | jq -c 'select(.type == "summary")' 2>/dev/null) || rewrite_error="summaries"
    current_entries=$(_safe_log "$snap" | jq -c --argjson since "$ROTATE_CUTOFF" 'select((.type // null) == null and .t >= $since)' 2>/dev/null) || rewrite_error="current entries"
    cost_entries=$(_safe_log "$snap" | jq -c --argjson since "$ROTATE_CUTOFF" 'select(.type == "cost" and .t >= $since)' 2>/dev/null) || rewrite_error="cost entries"
    token_entries=$(_safe_log "$snap" | jq -c --argjson since "$token_cutoff" 'select(.type == "tokens" and .t >= $since)' 2>/dev/null) || rewrite_error="token entries"
    # Cold-cache events: rare, kept 90 days for longitudinal TTL analysis
    cold_entries=$(_safe_log "$snap" | jq -c --argjson since "$(( ROTATE_CUTOFF - 7776000 ))" 'select(.type == "cold" and .t >= $since)' 2>/dev/null) || rewrite_error="cold entries"

    if [ -n "$rewrite_error" ]; then
        # jq failed to read existing data — don't rewrite, archive already done
        # The archived entries will be duplicated on next rotation but no data is lost
        echo "WARNING: rotation rewrite failed reading $rewrite_error, log not rewritten" >> "${LOGDIR}/.rotation_errors" 2>/dev/null
        ! $quiet && echo "Warning: failed to read $rewrite_error, log not rewritten (archive saved)"
        return
    fi

    { [ -n "$existing_summaries" ] && echo "$existing_summaries"
      [ -n "$summaries" ] && echo "$summaries"
      [ -n "$current_entries" ] && echo "$current_entries"
      [ -n "$cost_entries" ] && echo "$cost_entries"
      [ -n "$token_entries" ] && echo "$token_entries"
      [ -n "$cold_entries" ] && echo "$cold_entries"
      :  # group must exit 0 — an empty last entry class would skip the swap
    } > "${LOGFILE}.tmp.$$" && _log_swap "${LOGFILE}.tmp.$$"

    # Prune per-session state files (cold counters, cost markers) of sessions
    # idle for over a week
    find "$LOGDIR" -maxdepth 1 \( -name '.cold_*' -o -name '.last_cost_*' -o -name '.token_prev_*' \) -mtime +7 -delete 2>/dev/null

    # Prune archives past the retention horizon. The active log is bounded by
    # the rewrite above, but archives were appended and never removed — growth
    # was linear and unbounded by construction (~15MB over the first two
    # months). Default 730 days: long enough that year-over-year comparison
    # still works, finite so the directory cannot grow forever. Set
    # ARCHIVE_RETAIN_DAYS=0 to keep everything.
    if [ "${ARCHIVE_RETAIN_DAYS:-730}" -gt 0 ] 2>/dev/null; then
        find "$LOGDIR" -maxdepth 1 -name 'activity-*.jsonl' \
            -mtime "+${ARCHIVE_RETAIN_DAYS:-730}" -delete 2>/dev/null
    fi

    if ! $quiet; then
        local old_count
        old_count=$(echo "$old_entries" | wc -l)
        echo "Rotated $old_count entries ($summary_count projects) to $archive"
    fi
}

# The timestamp of the oldest event-type entry in the live log, read through
# _safe_log so a malformed line costs one record rather than the whole read
# (the same failure _do_rotate's own copy of this guard was fixed for, and
# mode_rotate's independent plain-jq copy of it drifted from before it was
# caught — see BACKLOG.md). A third hand-rolled copy would repeat exactly
# that drift, so callers needing "does the live log hold anything from
# before the current rotation period" share this one.
_rotate_first_event_ts() {
    _safe_log "$LOGFILE" | jq -r 'select((.type // null) == null) | .t' 2>/dev/null | head -1 || true
}

# The archive-filename SUFFIX (YYYY-MM-DD / YYYY-Www / YYYY-MM, matching
# ROTATE_SUFFIX's own format for the current ROTATE_INTERVAL) that N rotation
# periods ago would have produced. A string, not an epoch: --doctor's
# staleness verdict compares this lexicographically against an archive's own
# filename suffix rather than its mtime, which a touch/cp/restore can move
# without the archive having rotated (BACKLOG.md).
_rotate_periods_ago_suffix() {
    local n="$1"
    case "$ROTATE_INTERVAL" in
        daily)
            date -d "$n days ago" +%Y-%m-%d 2>/dev/null || date -v-"${n}"d +%Y-%m-%d 2>/dev/null
            ;;
        weekly)
            # %G-W%V, matching _rotate_boundaries byte-for-byte — the threshold
            # suffix is COMPARED against a real archive suffix, so a format
            # mismatch between the two sites would silently misorder them.
            date -d "$(( n * 7 )) days ago" +%G-W%V 2>/dev/null || date -v-"$(( n * 7 ))"d +%G-W%V 2>/dev/null
            ;;
        monthly|*)
            date -d "$n months ago" +%Y-%m 2>/dev/null || date -v-"${n}"m +%Y-%m 2>/dev/null
            ;;
    esac
}

# List cold-cache rewrites (type=cold, k=hit) — the history behind the ❄
# statusline token, which only shows the most recent one. Defaults to the
# current session; --today/--week/--since/--session widen or retarget.
# Read the activity log LINE-TOLERANTLY.
#
# `jq FILTER file` parses the whole file as one stream: a single malformed
# line aborts it and every later record is lost. The log is append-only from
# concurrent hooks, so partial writes happen — 46 of 423,106 lines were
# corrupt on 2026-07-28.
#
# That is not a hypothetical. `--cold` used the whole-file form with stderr
# sent to /dev/null, so a parse error at line 6326 produced an empty result
# and it printed "No cold rewrites recorded" while 26 real cold-rewrite
# records sat in the file — including the 484k event being investigated at
# that very moment. Absence of evidence rendered as evidence of absence, in
# the instrument used to check everything else.
#
# `-R` reads raw lines and `fromjson? // empty` drops only the lines that
# fail, so one bad line costs one record instead of the rest of the file.
# The idiom was already used in seven other places in this file; the readers
# that mattered most did not have it.
_log_json() {
    jq -Rc 'fromjson? // empty' "$LOGFILE" 2>/dev/null
}

# "epoch trigger" of the newest compact_boundary entry in a transcript
# ("0 -" if none). CC writes {"type":"system","subtype":"compact_boundary",
# "timestamp":ISO,"compactMetadata":{"trigger":"manual"|"auto",…}} at each
# compaction; a boundary newer than the last real turn is the evidence that
# a following full fresh write is compaction cost, not a bust, and the
# trigger tells the operator's /compact from an auto-compact at the context
# ceiling — different feedback, different label.
_cw_compact_boundary_info() {
    local _l _e
    # grep first: a long transcript is 70 MB, and jq over all of it takes seconds.
    _l=$(grep '"subtype":"compact_boundary"' "$1" 2>/dev/null | tail -n 1 | jq -r 'select(.type == "system" and .subtype == "compact_boundary")
                | ((.timestamp | sub("\\.[0-9]+Z$"; "Z") | fromdate | tostring)
                   + " " + (.compactMetadata.trigger // "manual"))' 2>/dev/null)
    _e=${_l%% *}
    case "${_e:-}" in ''|*[!0-9]*) _l="0 -" ;; esac
    printf '%s' "$_l"
}

# How many lines the reader had to skip. Callers that report a "none" result
# use this to say "none, and N lines were unreadable" rather than a bare none.
_log_corrupt_count() {
    local total valid
    [ -f "$LOGFILE" ] || { echo 0; return; }
    total=$(wc -l < "$LOGFILE")
    valid=$(_log_json | wc -l)
    echo $(( total - valid ))
}

mode_cold() {
    local raw=$1 since=$2 session_filter=${3:-} include_cost=${4:-false}
    local _all_json=false
    [ "$include_cost" = "true" ] && _all_json=true
    # Scope: an explicit --session wins; otherwise, with no time filter, the
    # current session; a time filter alone means "all sessions since then".
    local scope_sid=""
    if [ -n "$session_filter" ]; then scope_sid="$session_filter"
    elif [ "$since" -eq 0 ]; then scope_sid="$(_current_session_id)"; fi

    # Retract-aware: a k:"hit-retract" record (keyed s + hit_t, appended when
    # the late-bind read finds previous_message_not_found after the hit was
    # already booked from a raced "other") cancels its matching k:"hit" —
    # the append-only ledger self-corrects, so readers must honor it.
    # Cause-aware, same principle: a k:"hit-cause" record (also keyed
    # s + hit_t) carries the cause the late-bind read recovered after the hit
    # was booked "other", and overrides it here. Without this the display and
    # the ledger disagreed about the same event — the screen showing the real
    # cause, the record keeping the degraded default that every later analysis
    # reads. Last marker wins, so a repeated append is harmless.
    # --all additionally lists controlled-cost events (k:"cost", plus legacy
    # k:"resume" records) — the full cost picture; default stays busts-only.
    local rows
    rows=$(_log_json | jq -src --argjson since "$since" --arg sid "$scope_sid" --argjson all "$_all_json" '
        ([.[] | select((.type // "") == "cold" and .k == "hit-retract") | "\(.s)#\(.hit_t)"]) as $rt
        | (reduce (.[] | select((.type // "") == "cold" and .k == "hit-cause"))
             as $c ({}; .["\($c.s)#\($c.hit_t)"] = $c.cause)) as $cu
        | .[]
        | select((.type // "") == "cold"
                 and (.k == "hit" or ($all and (.k == "cost" or .k == "resume"))))
        | select("\(.s)#\(.t)" as $key | ($rt | index($key)) | not)
        | select($since == 0 or .t >= $since)
        | select($sid == "" or .s == $sid)
        | [.t, (.cc // .ctx // 0), ($cu["\(.s)#\(.t)"] // .cause // "-"), (.gap // 0), (.mdl // "-"), (.s[0:8])]
        | @tsv' 2>/dev/null | sort -n) || rows=""

    if [ -z "$rows" ]; then
        # "none" must be distinguishable from "could not read". A silent empty
        # result is what hid 26 real records on 2026-07-28.
        #
        # --debug, not --info: there is no --info arm, so that hint fell through
        # the argument loop's `*) ;;` and ran the default session mode — a no-op
        # aimed at a user who has just been told their log is unreadable.
        # --debug prints the count of corrupt lines and chains on to --repair,
        # which is the right order: --repair rewrites the log, and nobody should
        # be sent to a mutation before they have seen what is wrong.
        # tests/printed-flags-are-handled.sh keeps the class shut.
        local _corrupt; _corrupt=$(_log_corrupt_count)
        local _note=""
        [ "${_corrupt:-0}" -gt 0 ] && _note=" (${_corrupt} unreadable line(s) skipped — run: claude-worktime --debug)"
        if $raw; then echo '[]'
        elif [ -n "$scope_sid" ]; then echo "No cold rewrites recorded for this session${_note}"
        else echo "No cold rewrites recorded${_note}"; fi
        return
    fi

    if $raw; then
        # Emit a JSON array of the filtered events straight from the log
        # Same tolerant read as the table branch — a --raw consumer must not
        # get [] because of one malformed line elsewhere in the file.
        _log_json | jq -sc --argjson since "$since" --arg sid "$scope_sid" --argjson all "$_all_json" '
            ([.[] | select((.type // "") == "cold" and .k == "hit-retract") | "\(.s)#\(.hit_t)"]) as $rt
            | (reduce (.[] | select((.type // "") == "cold" and .k == "hit-cause"))
                 as $c ({}; .["\($c.s)#\($c.hit_t)"] = {cause: $c.cause, mtok: $c.mtok})) as $cu
            | map(select((.type // "") == "cold"
                         and (.k == "hit" or ($all and (.k == "cost" or .k == "resume"))))
                | select("\(.s)#\(.t)" as $key | ($rt | index($key)) | not)
                | select($since == 0 or .t >= $since)
                | select($sid == "" or .s == $sid)
                | ("\(.s)#\(.t)") as $key
                | if $cu[$key] then .cause = $cu[$key].cause | .mtok = ($cu[$key].mtok // .mtok) else . end)
            | sort_by(.t)' 2>/dev/null
        return
    fi

    # cause is idle|model (worktime's own pre-classification) or, for the
    # residual, the API's cache_miss_reason.type verbatim (messages_changed /
    # tools_changed / system_changed / unavailable / other when no diagnostics
    # were available) — widened to 17 to fit "messages_changed" unquoted.
    # UTC on purpose: every downstream forensic source (snapshot ledgers,
    # transcripts, journalctl --utc per the runbook) timestamps in UTC, and
    # a local-time column here forces an error-prone conversion at exactly
    # the moment someone is hunting a bust (2026-07-28: a "00:13 local"
    # bust was hunted in the 22:13Z ledger rows).
    printf '%-19s %8s  %-17s %8s  %s\n' "when (UTC)" "size" "cause" "idle" "model"
    local t cc cause gap mdl s total=0 sum=0
    while IFS=$'\t' read -r t cc cause gap mdl s; do
        [ -z "$t" ] && continue
        local when; when=$(date -u -d "@$t" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -u -r "$t" '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
        local k=$(( (cc + 500) / 1000 ))
        # Idle gap as compact duration
        local gtxt
        if [ "$gap" -lt 60 ]; then gtxt="${gap}s"
        elif [ "$gap" -lt 3600 ]; then gtxt="$(( gap / 60 ))m"
        else gtxt="$(( gap / 3600 ))h$(( (gap % 3600) / 60 ))m"; fi
        # Trim the "claude-" prefix from the model id for width
        local mshort="${mdl#claude-}"
        printf '%-19s %7dk  %-17s %8s  %s\n' "$when" "$k" "$cause" "$gtxt" "$mshort"
        total=$(( total + 1 )); sum=$(( sum + k ))
    done <<< "$rows"
    printf '%-19s %7dk  (%d rewrite%s)\n' "total" "$sum" "$total" "$([ "$total" -eq 1 ] || echo s)"
}

mode_rotate() {
    [ ! -f "$LOGFILE" ] && { echo "No log file to rotate"; return; }
    _rotate_boundaries
    # Through _safe_log, identically to _do_rotate's copy of this guard. A plain
    # `jq FILTER "$LOGFILE"` parses the whole file as one stream and dies on the
    # first malformed line — and the log is append-only from concurrent hooks,
    # so a malformed line is expected, not exceptional.
    #
    # It was tolerant BY ACCIDENT: streaming jq emits every record it parsed
    # before dying, so a corrupt line in the MIDDLE still yields a first
    # timestamp. It failed only where the corrupt line PRECEDES every valid
    # event record — nothing is emitted, the read comes back empty, and the
    # guard below reads that as "the log holds no events" and prints "Nothing to
    # rotate" over a log full of rotatable entries. An unreadable log rendered
    # as an empty one: the could-not-verify answer in a pass's clothes.
    local first_event_ts
    first_event_ts=$(_safe_log "$LOGFILE" | jq -r 'select((.type // null) == null) | .t' 2>/dev/null | head -1 || true)
    if [ -z "$first_event_ts" ] || [ "$first_event_ts" -ge "$ROTATE_CUTOFF" ]; then
        echo "Nothing to rotate (all entries are from current $ROTATE_INTERVAL period)"
        return
    fi
    _do_rotate false
}

# ============================================================
# Sound for {attention}
# ============================================================

ATTENTION_SOUNDS="/usr/share/sounds/freedesktop/stereo/message-new-instant.oga
/usr/share/sounds/freedesktop/stereo/message.oga
/usr/share/sounds/freedesktop/stereo/bell.oga
/System/Library/Sounds/Glass.aiff"

# What `--sound on|off` wrote wins over the config. No process is started: this
# runs at each redraw while somebody waits.
_sound_is_on() {
    local v="$ATTENTION_SOUND"
    if [ -r "${DATADIR}/.sound" ]; then read -r v < "${DATADIR}/.sound" || true; fi
    case "$v" in true|on) return 0 ;; esac
    return 1
}

# Play the sound in the background, cut off after ten seconds at the latest
# where `timeout` exists. No player or no file: silence, and status 1.
_play_sound() {
    local file="$ATTENTION_SOUND_FILE" f p cut=""
    if [ -z "$file" ]; then
        while IFS= read -r f; do
            if [ -r "$f" ]; then file="$f"; break; fi
        done <<< "$ATTENTION_SOUNDS"
    fi
    [ -n "$file" ] && [ -r "$file" ] || return 1
    if command -v timeout >/dev/null 2>&1; then cut="timeout 10"; fi
    for p in paplay pw-play afplay; do
        if command -v "$p" >/dev/null 2>&1; then
            ( $cut "$p" "$file" </dev/null >/dev/null 2>&1 & )
            return 0
        fi
    done
    return 1
}

# $1: the waits on show, "<pid>_<since> ..." each. Every open terminal draws this
# line, so a wait is claimed by creating its file with noclobber: one terminal
# succeeds and rings, for all others and all later redraws the file is there.
# A claim that cannot be written rings nothing, or it would ring for ever.
_ring_new_waits() {
    local w f pid new=""
    for w in $1; do
        f="${DATADIR}/.rang_${w}"
        [ -e "$f" ] && continue
        if ( set -C; : > "$f" ) 2>/dev/null; then new="$new $w"; fi
    done
    [ -n "$new" ] || return 0
    # A claim goes when its session is gone or waits anew. Not when it is merely
    # missing in $1: a terminal leaves out its own session, so two waiting ones
    # would keep removing each other's claim and ring in turns.
    for f in "${DATADIR}"/.rang_*; do
        w="${f##*/.rang_}"; pid="${w%%_*}"
        case "$new " in *" $w "*) continue ;; *" ${pid}_"*) rm -f "$f" 2>/dev/null || true; continue ;; esac
        kill -0 "$pid" 2>/dev/null || rm -f "$f" 2>/dev/null || true
    done
    _play_sound || true
}

cmd_sound() {
    case "${1:-}" in
        on|off)
            mkdir -p "$DATADIR" && printf '%s\n' "$1" > "${DATADIR}/.sound" || return 1
            echo "Sound when another session waits for you: $1" ;;
        test)
            _play_sound || { echo "No sound: no player (paplay, pw-play, afplay) or no sound file" >&2; return 1; } ;;
        "")
            if _sound_is_on; then echo "Sound when another session waits for you: on"
            else echo "Sound when another session waits for you: off"; fi ;;
        *)  echo "claude-worktime: --sound takes on, off or test" >&2; return 2 ;;
    esac
}

# ============================================================
# Main
# ============================================================

case "${1:-}" in
    log)  shift; cmd_log "$@"; exit 0 ;;
    -h|--help|help)
        sed -n '2,/^$/{ s/^# //; s/^#//; p }' "$0"
        exit 0
        ;;
    --check) cmd_check; exit $? ;;
    --sound) cmd_sound "${2:-}"; exit $? ;;
    --debug) cmd_debug; exit $? ;;
    --doctor) cmd_doctor; exit $? ;;
    --tokens)
        cat << 'TOKENS'
Statusline token reference:

  Time (from activity log)
    ⏱              status icon
    today 2h32m    today's time in which a session of this project or you in
                   it were at work, overlapping time once
    🤖55m           today's time in which at least one session of this project
                   was at work (side by side counted once)
    👤1h37m         today's your active time for this project
    total 8h30m    all-time total for this project
    🤖 total       all-time Claude work for this project
    👤 total       all-time your work for this project
    {week_project} {month_project}   this week (from Monday) and this month for
                   this project, today included (not in any default group)
    08:22 ▄▂  █▅ 17:30  day timeline (height = 5h limit used, gray = without you, gap = nothing) between today's
                   first event and the {today_now} render stamp
    17:30          clock time at the last statusline render — the staleness
                   anchor. The statusline only re-renders on activity, so an
                   idle CLI freezes every duration on the line; how far this
                   lags your actual clock is how old the rest of it is.
                   Ships inside TIMELINE; give it GROUP_NOW="{today_now}"
                   to place it elsewhere (e.g. line 3, beside ❄ and ctx)
    ▶1h12m         presence streak since last break (yellow >1.5h, red >2.5h)
    ⏸ 20m          last break duration (after first break)
    45m            current session active time

  Rate limits (from Claude Code)
    ⧗50%           5h rate limit usage (⧗ = short/hourly window)
    ↻3h21m         time until 5h window resets
    →51%           projected 5h usage at reset (yellow ≥90%, red ≥100%), from
                   the mean since the window began
    ↘51%  ↗51%     the same, but the last 30 min were much slower (probably
                   less) or much faster (mostly a burst; keep an eye on it)
    ➐5%            7-day rate limit usage
    ↻Sat           7-day reset weekday; its clock time (↻15:00) in the last 24 hours
    →12%           projected 7d usage at reset (→… while insufficient data)

  Context (from Claude Code)
    ctx 77%        context window fullness (auto-compacts at ~95%)
    ❄ 397k other (2m) size, cause and (age) of the most recent cold rewrite
                   this session (the {cold} token, hidden until the first):
                   that many tokens were re-written at the cache-write premium.
                   cause = idle (cache TTL passed), model (model switch), or
                   other (same model, no idle; +:msg / :hook when a cross-session
                   message or Stop-hook summary co-occurred). Cyan when recent,
                   grey once older than COLD_FRESH_SECS

  Cost budget (tracked per 5h window)
    $12.34/≈$40   cost used / inferred budget (cost_budget)
                   Uses actual API-equivalent session costs (includes
                   agents, tools). Two-zone: prior from last window
                   until pct=65%, then EMA(α=0.3) converges to actual.
                   Max/Opus ≈ $40 per 5h window.

  Other
    main ✓         git branch + status (✓=clean ✗=dirty +=staged ?=untracked)
    $1.23          session cost
    Opus 4.6 (local)  active model + config source:
                      local  = .claude/settings.local.json
                      project = .claude/settings.json
                      global = ~/.claude/settings.json
                      session = /model override or --model flag
                      default = no model configured anywhere
    high              reasoning effort level (low/medium/high/xhigh/max).
                      Reflects live session value, including /effort changes.
                      Hidden when the active model doesn't support effort.

All tokens auto-hide when data is unavailable.
TOKENS
        exit 0
        ;;
    --restore-sums)
        _restore_sums; exit $? ;;
    --repair)
        [ ! -f "$LOGFILE" ] && { echo "No log file"; exit 0; }
        _try=0
        until _rotate_lock; do
            _try=$(( _try + 1 ))
            [ "$_try" -lt 50 ] || { echo "A rotation is running, try again"; exit 1; }
            sleep 0.2
        done
        _snap="${LOGFILE}.snap.$$"
        _log_open_copy "$_snap" || exit 1
        _before=$(wc -l < "$_snap")
        _safe_log "$_snap" > "${LOGFILE}.tmp.$$" || exit 1
        _after=$(wc -l < "${LOGFILE}.tmp.$$")
        _log_swap "${LOGFILE}.tmp.$$" || exit 1
        rm -f "$_snap"
        _rotate_unlock
        echo "Removed $((_before - _after)) corrupt lines ($_before → $_after)"
        exit 0
        ;;
esac

_require_jq

MODE="session"
RAW=false
FILTER_PATH=""
FILTER_BRANCH=""
FILTER_SESSION=""
SINCE_TS=0
COLD_ALL=false

while [ $# -gt 0 ]; do
    case "$1" in
        --raw) RAW=true ;;
        --all) COLD_ALL=true ;;
        --summary) MODE="summary" ;;
        --breakdown) MODE="breakdown" ;;
        --gaps) MODE="gaps" ;;
        --cost) MODE="cost" ;;
        --cold) MODE="cold" ;;
        --csv) MODE="csv" ;;
        --statusline) MODE="statusline" ;;
        --rotate) MODE="rotate" ;;
        --filter) shift; FILTER_PATH="${1:-}"; [ "$MODE" = "session" ] && MODE="range" ;;
        --branch) shift; FILTER_BRANCH="${1:-}"; [ "$MODE" = "session" ] && MODE="range" ;;
        --session) shift; FILTER_SESSION="${1:-}"; [ "$MODE" = "session" ] && MODE="range" ;;
        --today) SINCE_TS=$(_today_start); [ "$MODE" = "session" ] && MODE="range" ;;
        --week) SINCE_TS=$(_week_start); [ "$MODE" = "session" ] && MODE="range" ;;
        --since) shift; SINCE_TS=$(_date_parse "${1:-}")
                 if [ "$SINCE_TS" = 0 ]; then printf 'claude-worktime: not a date: %s\n' "${1:-}" >&2; exit 2; fi
                 [ "$MODE" = "session" ] && MODE="range" ;;
        *)
            # A typo used to answer a DIFFERENT question in silence: `*) ;;`
            # discarded anything unrecognised and the tool fell through to the
            # default session summary, exit 0. `claude-worktime --tody` printed
            # a plausible report and nothing distinguished it from the run the
            # user meant — the failure mode this repo keeps finding, where being
            # wrong looks exactly like being right.
            #
            # Safe for the six harness hook call sites, checked before this
            # landed: they pass `log --start|--prompt|--response|--tool-start|
            # --tool-end` and `--statusline`. `log` is caught by the top-level
            # dispatch, which shifts and exits before this loop ever runs, and
            # `--statusline` has its own arm above. The value-taking flags
            # (--filter/--branch/--session/--since) consume their argument with
            # `shift`, so a VALUE can never arrive here and be read as a flag.
            # tests/unknown-flags-error.sh pins all of that as false-fire
            # controls — the risk in this change is rejecting something
            # legitimate, not failing to reject a typo.
            printf 'claude-worktime: unknown option: %s\n' "$1" >&2
            printf 'Run `claude-worktime --help` for the available flags.\n' >&2
            exit 2
            ;;
    esac
    shift
done

# a line of its own under the status line, only when there is something to say
_trouble_line() {
    _trouble_v
    [ -z "$_V" ] || printf '\n%s⚠ %s%s' "${COLOR_RATE_WARNING:-}" "$_V" "${COLOR_DEFAULT:-}"
}
if [ "$MODE" != statusline ]; then
    _trouble_v
    [ -z "$_V" ] || printf 'claude-worktime: %s\n' "$_V" >&2
fi

if [ ! -f "$LOGFILE" ]; then
    if [ "$MODE" = "statusline" ]; then printf '%s' "${COLOR_NORMAL}⏱ --${COLOR_DEFAULT}"; _trouble_line
    elif $RAW; then echo '{"active":0,"wall":0,"paused":0,"started":"","project":""}';
    else echo "No session activity recorded"; fi
    exit 0
fi

case "$MODE" in
    session)    mode_session "$RAW" ;;
    range)      mode_range "$RAW" "$SINCE_TS" "$FILTER_PATH" "$FILTER_BRANCH" "$FILTER_SESSION" ;;
    breakdown)  mode_breakdown "$RAW" "$SINCE_TS" "$FILTER_PATH" "$FILTER_BRANCH" "$FILTER_SESSION" ;;
    gaps)       mode_gaps "$RAW" "$SINCE_TS" "$FILTER_PATH" "$FILTER_BRANCH" "$FILTER_SESSION" ;;
    cost)       mode_cost "$RAW" "$SINCE_TS" "$FILTER_PATH" "$FILTER_BRANCH" "$FILTER_SESSION" ;;
    cold)       mode_cold "$RAW" "$SINCE_TS" "$FILTER_SESSION" "$COLD_ALL" ;;
    summary)    mode_summary "$RAW" "$SINCE_TS" "$FILTER_PATH" "$FILTER_BRANCH" "$FILTER_SESSION" ;;
    csv)        mode_csv "$SINCE_TS" "$FILTER_PATH" "$FILTER_BRANCH" "$FILTER_SESSION" ;;
    statusline) mode_statusline; _trouble_line ;;
    rotate)     mode_rotate ;;
esac
