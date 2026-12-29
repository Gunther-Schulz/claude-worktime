# claude-worktime configuration
# Uncomment and modify only the settings you want to change.
# All values shown are the built-in defaults from the script.
#
# Format tokens for statusline:
#
#   Time tokens (computed from activity log):
#   {status}      — ⏱ icon
#   {session}        — active time in current session (by session ID)
#   {session_wall}   — wall clock time since session started
#   {today}          — today's total active time (all sessions, all projects)
#   {today_wall}     — wall clock span of today (first event to now)
#   {today_project}  — today's total for current project (Claude or you at work)
#   {week_project}   — this week (Monday on) for this project, today included
#   {month_project}  — this month for this project, today included
#   {today_claude}   — today's time with at least one session of this project at
#                      work (side by side counted once)
#   {today_you}      — today's time you read and wrote for this project, also
#                      while Claude worked (up to 15 min before each message)
#   {project_total}  — all-time total for current project (across all days)
#   {total_claude}   — all-time Claude work time for current project
#   {total_you}      — the same as {today_you}, for all days
#   {last_break}     — last break duration with ⏸ icon (empty if none)
#   {since_break}    — presence time since last break with ▶ icon
#   {timeline}       — ▪▪··▪▪▪ day timeline (▪=present, ·=away)
#   {today_start}    — start time today (e.g. "08:22")
#   {today_now}      — clock time at the last render (e.g. "19:25") — the
#                      staleness anchor: compare it against your actual clock
#                      to see how old every other duration on the line is
#
#   Project tokens:
#   {project}        — project name (last 2 path segments)
#   {branch}         — git branch name
#   {git}            — branch + state: "main ✓" clean, "main ✗" dirty,
#                      "main +" staged, "main ?" untracked, "main ↑2" ahead,
#                      "main ↓1" behind (combines: "main +✗↑2")
#
#   Claude Code tokens (from statusline stdin JSON):
#   {rate_5h}        — 5-hour rate limit usage (e.g. "23%")
#   {rate_5h_reset}  — time until the 5h window resets
#   {rate_5h_proj}   — projected 5h usage at reset (yellow ≥90%, red ≥100%)
#   {rate_7d}        — 7-day rate limit usage (e.g. "5%")
#   {rate_7d_reset}  — time until the 7d window resets
#   {rate_7d_day}    — reset weekday (e.g. "Sat"), in the last 24 hours its time (15:00)
#   {rate_7d_proj}   — projected 7d usage ("→…" while data is insufficient)
#   {rate_7d_scoped}      — model-scoped weekly limit usage (e.g. Fable on
#                           Max plans: "36%"); fetched from the usage API
#                           in the background (see USAGE_FETCH_INTERVAL)
#   {rate_7d_scoped_name} — name of the scoped model (e.g. "Fable")
#   {rate_7d_scoped_proj} — projected scoped usage at week's end
#   {context}        — how full on the way to auto-compaction, and where that is (e.g. "51% of 367k")
#   {compacted}      — how long ago this session was last compacted (17m)
#   {cold}           — last cold-cache rewrite as ❄ 397k other (2m): size, cause,
#                      (age); own group GROUP_COLD, empty until the first rewrite
#   {cost}           — session cost (e.g. "$1.23")
#   {cost_budget}    — actual cost / inferred 5h budget (e.g. "$19.65/≈$40")
#   {model}          — model name + source (e.g. "Opus 4.6 (local)")
#   {session_name}   — this session's slug/name, when the statusline stdin
#                      JSON carries a `session_name` field (a payload missing
#                      the key, or carrying an empty string, renders the
#                      segment out — no empty separator, no "null")
#   {effort}         — reasoning effort level: low / medium / high / xhigh / max
#                      (hidden when active model doesn't support effort)
#   {peer_name}      — THIS session's own peer name (e.g. "my-project-ab"), the
#                      address other sessions reach it by. Claude Code shows you
#                      every other session's name and never your own, so without
#                      it you cannot deliberately target the session you are
#                      typing in. Looked up by matching the statusline's own
#                      session id against Claude Code's live-session registry
#                      (see CLAUDE_SESSIONS_DIR); silently absent whenever that
#                      lookup does not resolve.
#   {agents}         — this session's subagents that are working now, each with
#                      how long it has been quiet: "lane-a 12s, lane-b ⚠14m
#                      +2 more, 3 idle". Idle teammates are counted; finished
#                      and interrupted agents are not shown. Read from the
#                      subagent logs beside the transcript; silently absent
#                      when nothing is working or they cannot be read.
#   {attention}      — OTHER sessions on this machine that the harness reports
#                      as waiting for YOU, longest wait first:
#                      "⚠ waiting on you: my-other-session 14m, third-one 3m".
#                      A session blocked on an approval is invisible from every
#                      other terminal, and a desktop toast is a moment rather
#                      than a state; this is the standing surface. Nothing
#                      waiting less than ATTENTION_MIN_SECS is shown, because
#                      routine approvals clear in seconds and a line that
#                      flickers on those is one you stop reading. Only live
#                      pids are listed, so a crashed session cannot show as
#                      waiting forever, and a resolved prompt clears itself.
#                      This session is never listed: if the terminal you are
#                      reading is the one waiting, you can already see it.
#                      Read from the same registry as {peer_name}
#                      (see CLAUDE_SESSIONS_DIR); silently absent whenever that
#                      read does not resolve. It shows what the harness reports
#                      as waiting — which classes of wait it reports is the
#                      harness's business, not this tool's.

# ---------------------------------------------------------------------------
# Idle detection
# ---------------------------------------------------------------------------
# A gap is idle ONLY when: Claude finished responding (response event) and the
# user hasn't sent the next prompt within this threshold. All other gaps
# (tool execution, Claude thinking) are always counted as active work.
#PAUSE_THRESHOLD=900  # 15 minutes
#SILENT_WORK_MAX=7200 # {today_claude} and the project's figures: the longest
                      # silence a finished tool or answer still counts as work.
                      # Longer ones are mostly a machine asleep or a question
                      # left open over night. Stored totals keep the value they
                      # were counted with.
#CLAUDE_CREDIT=0      # 0 = auto (PAUSE_THRESHOLD / 3, ~5min at default)
                      # How long to assume you'd watch Claude work before
                      # stepping away. Beyond this, time counts toward absence.

# ---------------------------------------------------------------------------
# Project label ({project})
# ---------------------------------------------------------------------------
#HOME_ORG=""              # drop a leading "org/" from {project} (e.g. your code-host
                          # user dir, where it's redundant); empty = keep full label
#PROJECT_GIT_ANCHOR=false # anchor {project} to the git repo root, so subdirs and
                          # worktrees show the repo name instead of the cwd's folder

# ---------------------------------------------------------------------------
# Statusline format — group-based
# ---------------------------------------------------------------------------
# Define named groups, then compose lines by listing group names.
# Divider (GROUP_DIVIDER) is inserted automatically between non-empty groups.
# Empty groups (all tokens unavailable) are hidden automatically.

#GROUP_PROJECT="{project} ({git})"
#GROUP_TODAY="{status} today {today_project} 🤖{today_claude} 👤{today_you}"
#GROUP_TOTAL="total {project_total}"
#GROUP_TIMELINE="{today_start} {timeline} {today_now}"
#GROUP_BREAKS="{since_break} {last_break}"
#GROUP_RATE_5H="⧗{rate_5h} ↻{rate_5h_reset} {rate_5h_proj}"
#GROUP_RATE_7D="➐ {rate_7d} ↻{rate_7d_day} {rate_7d_proj}"
#GROUP_RATE_SCOPED="{rate_7d_scoped_name} {rate_7d_scoped} {rate_7d_scoped_proj}"
#GROUP_CONTEXT="ctx {context}"
#GROUP_COMPACTED="compacted {compacted} ago"
#GROUP_COLD="{cold}"
#GROUP_MODEL="{model}"
#GROUP_SESSION_NAME="{session_name}"
#GROUP_EFFORT="{effort}"
#GROUP_PEER="{peer_name}"
#GROUP_AGENTS="agents {agents}"
#GROUP_ATTENTION="{attention}"
#GROUP_ATTENTION_COLOR="yellow"
# GROUP_TOKENS removed — weighted tokens missed subagent costs; use {cost_budget} instead

#STATUSLINE_1="PROJECT TODAY TOTAL"
#STATUSLINE_2="ATTENTION TIMELINE BREAKS AGENTS"
# For a line of its OWN, put ATTENTION alone in one of the three. A line whose
# groups are all empty is not rendered at all, so it costs no blank row when
# nobody is waiting and appears only when someone is:
#STATUSLINE_2="ATTENTION"
#STATUSLINE_3="MODEL SESSION_NAME RATE_5H RATE_7D RATE_SCOPED CONTEXT COMPACTED COLD PEER"
#GROUP_DIVIDER=" · "

# ---------------------------------------------------------------------------
# Fourth line from your own command (LINE4_CMD)
# ---------------------------------------------------------------------------
# An extension point, not a built-in token: when set, this command runs on
# every render (via `bash -c`, in the same directory {project} resolves
# from) and its first stdout line — stripped — becomes a fourth statusline
# line. Wrapped in `timeout 1` where the `timeout` binary exists (stock
# macOS lacks it, so there it runs unguarded — no hard cap). Fails open,
# unconditionally: unset, empty stdout, a nonzero exit, or a timeout all
# fall back to exactly today's three lines, never error text on the
# statusline. Caching a slow command's result is the command's own job —
# this script does none.
#LINE4_CMD='printf "queue: 3 open"'

# Per-group colors (optional, falls back to COLOR_NORMAL)
# Mute secondary info for visual hierarchy
#GROUP_RATE_7D_COLOR="dark-gray"
#GROUP_RATE_SCOPED_COLOR="dark-gray"
#GROUP_CONTEXT_COLOR="dark-gray"
#GROUP_COMPACTED_COLOR="dark-gray"
#GROUP_BUDGET_COLOR="dark-gray"
#GROUP_PEER_COLOR="dark-gray"
#GROUP_COLD_COLOR="none"    # ❄ self-colours (cyan fresh / gray stale); "none"
                            # keeps the group wrapper from repainting it

# ---------------------------------------------------------------------------
# Own peer name ({peer_name})
# ---------------------------------------------------------------------------
# Claude Code's live-session registry: one <pid>.json per running session,
# each carrying that session's `sessionId` and peer `name`. {peer_name} finds
# this session's file by matching the statusline's own session id, and shows
# the name. Undocumented internal format, so every failure is silent — a
# missing directory, no match, an unreadable file or a changed schema simply
# leave the segment out; nothing else on the line moves. Point this elsewhere
# only if your Claude Code data root is not ~/.claude (the environment
# variable of the same name works too).
# Left out where it reads the same as {session_name} on the same statusline.
#CLAUDE_SESSIONS_DIR="$HOME/.claude/sessions"

# ---------------------------------------------------------------------------
# Running subagents ({agents})
# ---------------------------------------------------------------------------
# One log per subagent sits beside the session transcript; the LAST
# conversation record decides the state (busy: a tool call in flight, a
# thinking-only record, a tool result being answered; idle teammate: a closing
# reply; done / interrupted: not shown). A killed agent's log is never marked
# finished, so anything whose newest record is older than the window is not
# shown. Undocumented internal format: every failure leaves the segment out.
#AGENTS_WINDOW_SECS=3600     # hide agents whose newest record is older than this
#AGENTS_QUIET_WARN_SECS=600  # flag a busy agent quiet this long with ⚠
#AGENTS_MAX_SHOWN=3          # busy agents named; the rest counted as "+N more"

# {attention} — sessions waiting on you. Raise ATTENTION_MIN_SECS if ordinary
# approvals still make the line appear more often than you want to look at it;
# lower it only if you would rather see every brief wait than miss a long one.
#ATTENTION_MIN_SECS=30        # ignore waits shorter than this (seconds)
#ATTENTION_MAX_SHOWN=3        # sessions named; the rest counted as "+N more"
#ATTENTION_SOUND=false        # true: one sound when a session appears there.
                             # `claude-worktime --sound on|off` switches it
                             # any time and wins over this line.
#ATTENTION_SOUND_FILE=""      # your own sound file; empty = a system sound

# ---------------------------------------------------------------------------
# Cold-cache counter (❄) & prompt-submit guard
# ---------------------------------------------------------------------------
# After an idle gap longer than the prompt-cache TTL (~1h on the main thread),
# the next request silently re-writes the whole conversation prefix at the
# cache-write premium. Two independent features:
#   ❄ 397k other (2m) — ALWAYS ON. The {cold} token shows the last rewrite:
#                size, cause, (age) — idle = cache TTL passed, model = model
#                switch, other = same model/no idle; cyan when recent, gray once
#                old. The "other" residual gains a :msg / :hook suffix when a
#                cross-session message or our Stop-hook summary co-occurred in
#                the transcript at the rewrite — a co-occurrence flag for later
#                analysis, not a proven cause. Passive display only — never
#                blocks. Tuned by COLD_MIN_CTX below.
#   cold guard — RECOMMENDED, but OFF by default (CACHE_GUARD_TTL=0): it is
#                the only feature here that ACTS rather than reports, and an
#                installer shouldn't hand you a hook that swallows a prompt you
#                just submitted. Uncomment CACHE_GUARD_TTL below to turn it on —
#                it's the one thing that can save a rewrite instead of telling
#                you about it afterwards. When enabled, the
#                UserPromptSubmit hook blocks the FIRST prompt after such a gap,
#                once, so you can /compact or /clear at the only moment it's
#                cheap; submitting the prompt a second time proceeds normally.
#                The blocked prompt is copied to the system clipboard
#                (wl-copy/pbcopy/xclip/xsel) so resending is paste-and-submit,
#                and also echoed back under the warning as a fallback. Text
#                only — a pasted image isn't in the hook payload, so re-attach
#                it by hand on resend.
# The TTL is hardcoded in the Claude Code CLI (no API to query it) — basis
# and re-verification commands: docs/cache-ttl-verification.md.
#CACHE_GUARD_TTL=3600       # cold-guard warning: 0 = off (the default). Set to
                            # the cache TTL in seconds to enable — it then warns
                            # at 0.9× that, the point the CLI treats it as cold.
                            # Recommended: uncomment this line as-is (3600 = the
                            # main thread's TTL). (The ❄ display stays on
                            # regardless of this.)
#CACHE_GUARD_MIN_CTX=50000  # don't warn below this context size (tokens)
#CACHE_GUARD_CLIPBOARD=true # copy the blocked prompt to the clipboard on a
                            # block (false = leave the clipboard untouched)
# The ❄ marker skips a session's first write structurally (no prior turn to
# re-write), so it never mistakes session-start for a cold rewrite while still
# catching a resume after the cache expired. COLD_MIN_CTX is only an optional
# cosmetic floor on top: raise it to hide small rewrites (0 = show all).
#COLD_MIN_CTX=0             # hide rewrites whose prior context was below this
#COLD_FRESH_SECS=900        # ❄ shows cyan this long after a rewrite, then greys
#COLD_HIDE_CAUSES=""        # causes not shown as ❄, e.g. "compact auto-compact"
#SCOPED_HIDE_ZERO=false      # hide the model-scoped weekly limit at 0%

# ---------------------------------------------------------------------------
# Model-scoped weekly limit (e.g. Fable on Max plans)
# ---------------------------------------------------------------------------
# Claude Code's statusline stdin only carries the all-models 5h/7d buckets.
# The per-model weekly bucket shown at claude.ai (e.g. "Fable — 36% used")
# is fetched from api.anthropic.com/api/oauth/usage using the OAuth token
# Claude Code already stores, cached on disk, and refreshed in the
# background — the statusline never waits on the network.
#USAGE_FETCH_INTERVAL=60   # seconds between fetches; 0 disables the fetch
                           # (and the {rate_7d_scoped*} tokens stay empty)
#USAGE_STALE_MAX=900       # max age of a cached figure that may still be
                           # displayed; past it the percentage renders "?%"
                           # so a fetch that keeps failing never leaves a
                           # stale number on screen looking current

# ---------------------------------------------------------------------------
# Per-model colors for {model}
# ---------------------------------------------------------------------------
# Comma-separated "substring=color" pairs, matched case-insensitively
# against the model id and display name. First match wins; models that
# match nothing keep the group color. Any preset or raw ANSI color works.
#MODEL_COLORS="fable=pink,opus=cyan"
# All families pinned:
#MODEL_COLORS="fable=pink,opus=purple,sonnet=cyan,haiku=blue"

# ---------------------------------------------------------------------------
# Colors — use preset names or raw ANSI codes
# ---------------------------------------------------------------------------
# Presets: black, red, green, yellow, blue, magenta, cyan, white, gray,
#          dark-gray, light-gray, orange, pink, purple, bright-green,
#          bright-red, bright-yellow, bright-blue, bright-white, dim, none
# Raw:     "\033[32m", "\033[38;5;208m", etc.
#COLOR_NORMAL="green"
#COLOR_RATE_WARNING="yellow"
#COLOR_RATE_CRITICAL="red"
#COLOR_TIMELINE_WORK="green"
#COLOR_TIMELINE_BREAK="green"
#COLOR_DEFAULT="dark-gray"

# ---------------------------------------------------------------------------
# Break reminder — work streak color warning
# ---------------------------------------------------------------------------
# The ▶ work streak indicator changes color when you've been working
# too long without a break (response→prompt gap > PAUSE_THRESHOLD).
#STREAK_WARNING=5400    # 1.5h — turns yellow
#STREAK_CRITICAL=9000   # 2.5h — turns red

# Example: green work blocks, orange break blocks
#COLOR_TIMELINE_WORK="green"
#COLOR_TIMELINE_BREAK="green"

# ---------------------------------------------------------------------------
# Auto-rotation — archive old log entries on session start
# ---------------------------------------------------------------------------
#AUTO_ROTATE=true
#ROTATE_INTERVAL=daily    # daily, weekly, monthly
# How long archived activity-YYYY-MM-DD.jsonl files are kept. The active
# log is trimmed on every rotation, but archives are only ever appended —
# without a horizon the directory grows linearly forever (~15MB in the
# first two months). 730 days keeps year-over-year comparison possible;
# 0 disables pruning and keeps everything.
#ARCHIVE_RETAIN_DAYS=730

# Desktop notification on a cold-cache hit (needs notify-send). Set false
# to log busts silently. The test suites set this internally so a replay
# of synthetic fixtures cannot raise popups that look like live busts.
#COLD_NOTIFY=true

# ---------------------------------------------------------------------------
# Projections
# ---------------------------------------------------------------------------
# Minimum days elapsed before showing 7d rate limit projection.
# Below this threshold, →… is shown instead of a projected value.
#RATE_7D_PROJ_MIN_DAYS=1  # 1 day (needs a full work/sleep cycle)
# The 5h projection shows ↘ or ↗ instead of → when the last 30 minutes lead at
# least this many points lower or higher than the mean since the window began.
#RATE_5H_TREND_POINTS=25

# ---------------------------------------------------------------------------
# Gap analysis (--gaps)
# ---------------------------------------------------------------------------
# Bucket boundaries in seconds for response→prompt gap distribution.
# Helps you tune PAUSE_THRESHOLD by seeing where your gaps cluster.
#GAP_BUCKETS="60,300,600,900,1800"  # 1m, 5m, 10m, 15m, 30m
#TIMELINE_SLOT=1200  # seconds per timeline block (1200=20min, 1800=30min, 3600=1h)
# Timeline glyphs — single characters, must differ. Stick to non-ASCII block
# glyphs: the colorizer substitutes them into an already-escaped string, so an
# ASCII glyph could match inside an ANSI sequence. How heavy the bar reads is
# font-dependent — ▪ is a small square, ■ a full one, ▮ a narrow vertical bar.
#TIMELINE_CHAR_WORK="▪"   # alternatives: ■ █ ▮ ▬
#TIMELINE_CHAR_AWAY=""   # "" = · among the plain squares, blank among the usage bars; or your own: · □ ▫ ░ ▯ ‧
# Bar heights ▁ to █ by how much of the 5h limit each slot used; half height is
# the pace that lasts exactly five hours. Colored COLOR_TIMELINE_WORK while you
# were there, COLOR_TIMELINE_ALONE while Claude worked without you. false = only
# present or away. Without rate-limit figures the plain glyphs stay.
#TIMELINE_USAGE=true
#COLOR_TIMELINE_ALONE="gray"

# ============================= EXAMPLES ====================================
#
# --- Reorder groups (just move names around) ---
# STATUSLINE_2="TIMELINE BREAKS CONTEXT RATE_5H RATE_7D"
#
# --- Add cost budget to line 3 (stabilises after ~65% window usage) ---
# GROUP_BUDGET="{cost_budget}"
# STATUSLINE_3="MODEL RATE_5H BUDGET RATE_7D CONTEXT"
#
# --- Show reasoning effort next to the model ---
# STATUSLINE_3="MODEL EFFORT RATE_5H RATE_7D CONTEXT"
#
# --- Single-line compact ---
# GROUP_COMPACT="{project} · {status} {session} ({today}) · {rate_5h}"
# STATUSLINE_1="COMPACT"
# STATUSLINE_2=""
#
# --- Show Claude/You split ---
# GROUP_TODAY="{status} today {today_project} 🤖{today_claude} 👤{today_you}"
# GROUP_TOTAL="total {project_total} 🤖{total_claude} 👤{total_you}"
#
# --- Show the week beside the total ---
# GROUP_TOTAL="this week {week_project} · total {project_total}"
#
# --- Custom group with session wall time ---
# GROUP_WALL="{session}/{session_wall}"
# STATUSLINE_1="PROJECT TODAY TOTAL WALL"
#
# ===========================================================================
