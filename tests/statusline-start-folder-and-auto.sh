#!/usr/bin/env bash
# 1. The line stays on the repo the session was started in, whatever the cwd.
# 2. A message nobody typed ("auto") does not count as the user being there.
# 3. `log --prompt` tells the two apart from the transcript.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${CW_SCRIPT:-$HERE/../claude-worktime.sh}"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_WORKTIME_DATA CLAUDE_WORKTIME_CONFIG CLAUDE_WORKTIME_SKIP_LOG
export XDG_DATA_HOME="$TMP/data" XDG_CONFIG_HOME="$TMP/config"
D="$XDG_DATA_HOME/claude-worktime"; F="$XDG_CONFIG_HOME/claude-worktime"
mkdir -p "$D" "$F" "$TMP/wsp/home-repo" "$TMP/wsp/other-repo"
LOG="$D/activity.jsonl"
cat > "$F/config.sh" <<'EOF'
PAUSE_THRESHOLD=900
PROJECT_GIT_ANCHOR=true
HOME_ORG=""
AUTO_ROTATE=false
GROUP_X="{project} {project_total} you {total_you}"
STATUSLINE_1="X"
STATUSLINE_2=""
STATUSLINE_3=""
EOF
for r in home-repo other-repo; do git -C "$TMP/wsp/$r" init -q; done
SID=s1; A="$TMP/wsp/home-repo"; B="$TMP/wsp/other-repo"
fails=0
check() { # name, wanted substring, actual
  case "$3" in
    *"$2"*) printf '  ok   %-52s\n' "$1" ;;
    *) printf '  FAIL %-52s wanted "%s" in "%s"\n' "$1" "$2" "$3"; fails=$((fails + 1)) ;;
  esac
}
T=$(( $(date -d "today 00:00" +%s) - 80000 ))
ev() { printf '{"t":%d,"p":"%s","b":"main","s":"s1","e":"%s"}\n' $(( T + $1 * 60 )) "$2" "$3" >> "$LOG"; }
line() { # cwd project_dir
  printf '{"session_id":"s1","cwd":"%s","workspace":{"current_dir":"%s"%s}}\n' "$1" "$1" "${2:+,\"project_dir\":\"$2\"}" \
    | bash "$SCRIPT" --statusline | sed 's/\x1b\[[0-9;]*m//g'
}

: > "$LOG"
ev 0 "$A" prompt; ev 10 "$A" tool_end; ev 20 "$A" response; ev 21 "$B" prompt; ev 24 "$B" response
check "in the start folder" "home-repo 21m" "$(line "$A" "$A")"
check "moved to another repo, the line stays" "home-repo 21m" "$(line "$B" "$A")"
check "no start folder given: follows the cwd" "other-repo 3m" "$(line "$B")"
check "started above the repos: follows the cwd" "other-repo 3m" "$(line "$B" "$TMP/wsp")"

# Away for the night while messages arrive every ten minutes.
: > "$LOG"
ev 0 "$A" prompt; ev 2 "$A" response
for i in 1 2 3 4 5; do ev $(( i * 10 + 2 )) "$A" auto; ev $(( i * 10 + 4 )) "$A" response; done
check "messages nobody typed are no user time" "you 0m" "$(line "$A" "$A")"
check "Claude's work on them counts" "home-repo 12m" "$(line "$A" "$A")"
# You write at 0 and 10; a message nobody typed arrives in between.
: > "$LOG"
ev 0 "$A" prompt; ev 2 "$A" response; ev 6 "$A" auto; ev 7 "$A" response; ev 10 "$A" prompt; ev 11 "$A" response
check "a message in between takes nothing away" "you 10m" "$(line "$A" "$A")"
# The same without any; the message after half an hour adds nothing.
: > "$LOG"
ev 0 "$A" prompt; ev 2 "$A" response; ev 10 "$A" prompt; ev 11 "$A" response; ev 40 "$A" prompt
check "only typed messages: the same" "you 10m" "$(line "$A" "$A")"

# Who sent it: the record is written after the hook, so it is appended late.
TR="$TMP/transcript.jsonl"
sent() { # name, wanted event, record that lands after the hook
  : > "$LOG"; printf '%s\n' '{"type":"user","promptSource":"system","old":1}' > "$TR"
  printf '{"session_id":"s1","cwd":"%s","transcript_path":"%s","prompt":"x"}\n' "$A" "$TR" \
    | PROMPT_SENDER_TRIES=4 bash "$SCRIPT" log --prompt
  sleep 0.2; [ -n "$3" ] && printf '%s\n' "$3" >> "$TR"
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do [ -s "$LOG" ] && break; sleep 0.3; done
  check "$1" "\"e\":\"$2\"" "$(cat "$LOG")"
}
sent "typed" prompt '{"type":"user","origin":{"kind":"human"},"promptSource":"typed"}'
sent "a timer" auto '{"type":"user","isMeta":true,"promptSource":"system"}'
sent "typed during a turn" prompt '{"type":"attachment","attachment":{"type":"queued_command","origin":{"kind":"human"}}}'
sent "another session during a turn" auto '{"type":"attachment","attachment":{"type":"queued_command","origin":{"kind":"peer"}}}'
sent "the words inside a text do not count" prompt '{"type":"user","text":"\\"promptSource\\":\\"system\\""}'
sent "nothing found: a person, as before" prompt ''

# The last compaction has its own part; ❄ is left for what was not planned.
printf 'STATUSLINE_1="COMPACTED COLD"\nCOLD_HIDE_CAUSES="compact auto-compact"\n' >> "$F/config.sh"
printf '{"type":"system","subtype":"compact_boundary","timestamp":"%s","compactMetadata":{"trigger":"auto"}}\n' \
  "$(date -u -d "-1025 seconds" +%Y-%m-%dT%H:%M:%S.123Z)" > "$TR"
cold() { # cause of the last rewrite
  printf '2 0 0 104000 %d %s 0\n' "$(( $(date +%s) - 305 ))" "$1" > "$D/.cold_$SID"
  printf '{"session_id":"s1","cwd":"%s","transcript_path":"%s","model":{"id":"m","display_name":"M"},"context_window":{"total_input_tokens":50000,"context_window_size":200000,"used_percentage":25}}' "$A" "$TR" \
    | bash "$SCRIPT" --statusline | sed 's/\x1b\[[0-9;]*m//g'
}
check "a compaction, no ❄" "[compacted 17m ago]" "[$(cold auto-compact)]"
check "an unplanned rewrite after it" "[compacted 17m ago · ❄ #2 104k idle (5m)]" "[$(cold idle)]"

[ "$fails" -eq 0 ] && echo "all ok" || { echo "$fails failed"; exit 1; }
