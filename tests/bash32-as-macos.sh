#!/usr/bin/env bash
# macOS ships bash 3.2 and BSD tools. There the script once did not even parse,
# and nothing here noticed. This runs it under a real bash 3.2 in docker, told
# it is on darwin, with stand-ins for BSD date, stat and tail and without flock:
# the syntax check, a draw, the hooks. Exits 77 (not checked) without docker.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMG=claude-worktime-test:bash3.2

if [ "${1:-}" != inside ]; then
  command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 \
    || { echo "NOT CHECKED: no docker, so nothing was run under bash 3.2"; exit 77; }
  docker image inspect "$IMG" >/dev/null 2>&1 \
    || printf 'FROM bash:3.2\nRUN apk add --no-cache jq coreutils\n' | docker build -q -t "$IMG" - >/dev/null \
    || { echo "NOT CHECKED: the bash 3.2 image could not be built (network?)"; exit 77; }
  exec docker run --rm --network none -v "$ROOT:/src:ro" "$IMG" bash /src/tests/bash32-as-macos.sh inside
fi

fails=0
ok() { if [[ $2 == $3 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }
case $BASH_VERSION in 3.2.*) ;; *) echo "FAIL: not bash 3.2 but $BASH_VERSION"; exit 1 ;; esac
for f in claude-worktime.sh install.sh uninstall.sh config.sh; do
  ok "$f parses" "$(bash -n "/src/$f" 2>&1 | head -2)" ""
done

# the Mac's tools
rm -f "$(command -v flock)"
mkdir -p /tmp/mac /tmp/home
cat > /tmp/mac/date <<'SH'
#!/bin/sh
D=/bin/date; [ -x /usr/bin/date ] && D=/usr/bin/date; utc=
[ -x /usr/local/bin/date ] && D=/usr/local/bin/date
[ "$1" = -u ] && { utc=-u; shift; }
case "$1" in
 -d) echo "date: illegal option -- d" >&2; exit 1;;
 -r) s=$2; shift 2; exec $D $utc -d "@$s" "$@";;
 -j) shift; w=now
   while [ $# -gt 0 ]; do case "$1" in
     -f) w="$3"; shift 3;; -v-1d) w=yesterday; shift;; -v*) shift;; *) break;; esac; done
   exec $D $utc -d "$w" "$@";;
esac
exec $D $utc "$@"
SH
printf '#!/bin/sh\n[ "$1" = -f ] && [ "$2" = %%m ] || { echo "stat: illegal option" >&2; exit 1; }\nexec %s -c %%Y "$3"\n' "$(command -v stat)" > /tmp/mac/stat
printf '#!/bin/sh\n[ "$1" = -r ] && { shift; exec %s "$@"; }\nexec %s "$@"\n' "$(command -v tac)" "$(command -v tail)" > /tmp/mac/tail
chmod +x /tmp/mac/*
export HOME=/tmp/home OSTYPE=darwin23 PATH="/tmp/mac:$PATH" CLAUDE_WORKTIME_DATA=/tmp/data CLAUDE_WORKTIME_CONFIG=/tmp/conf
mkdir -p /tmp/data /tmp/conf /tmp/project
printf '%s\n' 'USAGE_FETCH_INTERVAL=0' 'STATUSLINE_3="RATE_7D"' > /tmp/conf/config.sh
S=/src/claude-worktime.sh
hook() { printf '{"session_id":"m","cwd":"/tmp/project"}\n' | bash "$S" log "$1"; }

for e in --start --prompt --tool-start --tool-end --response; do
  hook $e >/dev/null 2>/tmp/err; ok "hook log $e ends with 0" "$? $(cat /tmp/err)" "0 "
done
ok "the five events are written" "$(grep -c '"s":"m"' /tmp/data/activity.jsonl)" 5
out=$(printf '{"session_id":"m","cwd":"/tmp/project","rate_limits":{"seven_day":{"used_percentage":40,"resets_at":%s}}}\n' "$(( $(date +%s) + 200000 ))" | bash "$S" --statusline 2>/tmp/err); rc=$?
ok "a draw ends with 0 and says nothing on stderr" "$rc $(cat /tmp/err)" "0 "
ok "the draw shows the project's day" "$out" '*today *'
ok "the weekly reset shows its day" "$out" '*↻[SMTWF][a-z][a-z]*'
bash "$S" --today >/dev/null 2>/tmp/err; ok "--today" "$? $(cat /tmp/err)" "0 "
# a slip in the settings file, and the reports beside the line
for t in settings-file-fault reports-follow-the-line you-while-claude-works; do
  if timeout 300 bash "/src/tests/$t.sh" >/tmp/t 2>&1; then echo "PASS: $t ($(grep -c '^PASS' /tmp/t) checks)"
  else grep -v '^PASS' /tmp/t | head -8; fails=$((fails + 1)); fi
done
# rotation and --repair beside writing sessions, with no flock on the machine
if ! timeout 90 bash /src/tests/rotation-concurrent.sh >/tmp/rot 2>&1; then grep -v '^PASS' /tmp/rot | head -5; fails=$((fails + 1))
else echo "PASS: rotation beside writers, without flock ($(grep -c '^PASS' /tmp/rot) checks)"; fi
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
