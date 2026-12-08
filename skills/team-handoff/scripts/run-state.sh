#!/usr/bin/env bash
# run-state.sh: deterministic bookkeeping for a dev-team run (Orchestrator only).
#
#   run-state.sh new PROJECT SLUG [--request TEXT] [--mode MODE] [--milestone M]
#                                                 Create .team/runs/<run-id>/ with state.md and logs/; fill in
#                                                 Request, Mode, Milestone (default n/a), and Default branch
#                                                 and Run base if the repo has commits.
#   run-state.sh base RUN_DIR                     Fill in Default branch and Run base (after git init).
#   run-state.sh exclude PROJECT                  Keep .team/worktrees/ out of git status (after git init).
#   run-state.sh worktree PROJECT TASK [START_FROM]
#                                                 Create (or reuse) an isolated git worktree under
#                                                 .team/worktrees/<slug> on branch dev-team/<slug>, starting
#                                                 from START_FROM (default HEAD). Prints worktree, branch, base.
#   run-state.sh files RUN_DIR NAME...            Add run files from templates if missing
#                                                 (requirements design tasks test-report).
#   run-state.sh active PROJECT                   List unfinished runs (active, waiting-for-owner, blocked).
#   run-state.sh budget RUN_DIR SIZE [SOFT HARD] [--note TEXT]
#                                                 Set Size ("SIZE (TEXT)") and the run's budgets: explicit
#                                                 values, else the profile's Budget overrides, else
#                                                 DEV_TEAM_BUDGET_<SIZE>_SOFT|HARD, else built-in defaults.
#   run-state.sh usage RUN_DIR AGENT_ID AGENT STEP ROUND STATUS
#                                                 Add a usage-log row for one finished agent call, from
#                                                 `opencode session export <AGENT_ID>`; then print the budget check.
#   run-state.sh check RUN_DIR                    Print the budget check.
#
# The Orchestrator's own spend is counted too. Every budget, usage, check and ack-soft call adds the
# new requests of the calling session (DEV_TEAM_SESSION_ID, injected by dev-team-guard) made since
# the run started, to one usage-log row per session. A session exported from another directory is
# not counted. Set DEV_TEAM_COUNT_SESSION=0 to skip this (e.g. when running the script by hand).
# Set DEV_TEAM_CACHE_INCLUDED_IN_INPUT=1 if a provider includes cache.read in tokens.input.
# Set DEV_TEAM_EXPORT_CMD=/path/to/cmd to override `opencode session export` (used by tests).
#   run-state.sh ack-soft RUN_DIR                 Record that the owner chose to continue past the soft budget.
#   run-state.sh rework RUN_DIR TASK [--force]    Start a rework round for TASK if both caps allow it; the
#                                                 task's Status in tasks.md becomes rework.
#
# Bookkeeping (run-state.sh owns the tables in state.md; each prints one line):
#   run-state.sh prep RUN_DIR STEP [FILE...] [--task T]
#                                                 Budget check, create run files, Current step = STEP · running,
#                                                 T's Status in tasks.md = in-progress.
#                                                 At level hard it changes nothing: do not launch.
#   run-state.sh after RUN_DIR AGENT_ID AGENT STEP ROUND STATUS [--task T --worktree W --branch B
#                 --base SHA --head SHA]          Usage row (skipped if a repeat), Current step, and the Code
#                                                 row: a developer adds or updates the row for W (head read
#                                                 from W; base = Run base for the first task, else the
#                                                 previous row's Head, corrected if the reported base is
#                                                 wrong); any other agent updates only W's Head. tasks.md:
#                                                 developer DONE -> T in-test, BLOCKED -> T blocked;
#                                                 tester DONE -> every in-test task done.
#   run-state.sh gate RUN_DIR GATE RESULT [NOTES] GATE 0|1|2|3|1+2|plan. RESULT waiting (Status
#                                                 waiting-for-owner) or approved|changed|changes-requested|
#                                                 aborted|n/a: Gates row, Owner decisions row, Status, and
#                                                 Status: approved in requirements.md / design.md (plan:
#                                                 also stack-decision.md, the profile draft -> planned;
#                                                 rows 0-2 "merged into Plan").
#   run-state.sh decision RUN_DIR ASKED_BY QUESTION ANSWER [QUESTION ANSWER ...]
#                                                 One Owner decisions row per pair.
#   run-state.sh learn RUN_DIR FROM LEARNING [LEARNING ...]
#                                                 One Candidate learnings row per learning.
#   run-state.sh mark RUN_DIR waiting|active|blocked|done|aborted [STEP]
#                                                 Set Status (and Current step); print the budget line.
#   run-state.sh profile-results RUN_DIR [--verified]
#                                                 Copy Result and Duration from test-report.md's Commands run
#                                                 into the profile's Commands table; --verified also sets
#                                                 the profile's Status to verified if no command failed.
#   run-state.sh status RUN_DIR                   Compact summary of state.md, for briefs and resume.
#
# Budget check output: "spent: N", "subagents: N", "orchestrator: N", "cost: X.XXXX", "soft: N",
#   "hard: N", "level: ok|soft|hard". spent = subagents + orchestrator.
#   soft = soft budget reached and not yet acknowledged; hard = hard budget reached.
# Tokens are input-token equivalents: non-cached input + 1.25 x cache writes + 0.1 x cache reads
#   + 5 x (output + reasoning), summed over every assistant message in an export not counted before.
#
# Exit codes: 0 ok, 2 usage or input error, 3 rework cap reached, 4 `after` did not write the Code row
# (head mismatch, a base the worktree does not contain, or no row for the worktree). Works with macOS bash 3.2.
# Needs jq or python3 to count tokens (usage, and the Orchestrator's spend in budget, check, ack-soft).

set -euo pipefail
export LC_ALL=C

OPENCODE_DIR="${OPENCODE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/opencode}"
DEV_TEAM_HOME="${DEV_TEAM_HOME:-$OPENCODE_DIR/dev-team}"
TEMPLATES="$DEV_TEAM_HOME/templates/team"
TASK_CAP="${DEV_TEAM_REWORK_TASK_CAP:-3}"
RUN_CAP="${DEV_TEAM_REWORK_RUN_CAP:-8}"

TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/run-state.XXXXXX")
trap 'rm -rf "$TMP_DIR"' EXIT

die() { echo "error: $*" >&2; exit 2; }

state_of() {
  [ -f "$1/state.md" ] || die "no state.md in $1"
  printf '%s/state.md' "$1"
}

# --- Markdown table helpers (operate on one "## Section" of a file) -------------------------------

# table_get FILE SECTION KEY: print the second cell of the row whose first cell is KEY.
table_get() {
  awk -v sec="$2" -v key="$3" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == sec); next }
    insec && /^\|/ && trim($2) == key { print trim($3); exit }
  ' "$1"
}

# table_set FILE SECTION KEY VALUE: replace the second cell of the row whose first cell is KEY.
table_set() {
  local tmp="$1.tmp.$$"
  VAL="$4" awk -v sec="$2" -v key="$3" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    BEGIN { val = ENVIRON["VAL"] }
    /^## / { insec = ($0 == sec) }
    insec && !done && /^\|/ && trim($2) == key {
      out = "|"
      for (i = 2; i < NF; i++) out = out " " (i == 3 ? val : trim($i)) " |"
      print out; done = 1; next
    }
    { print }
  ' "$1" > "$tmp" && mv "$tmp" "$1"
}

# table_add FILE SECTION HEADER ROW [BEFORE]: add ROW to the table whose first header cell is HEADER,
# as its last row, or before the row whose first cell is BEFORE.
table_add() {
  local tmp="$1.tmp.$$"
  ROW="$4" awk -v sec="$2" -v hdr="$3" -v before="${5:-}" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    BEGIN { row = ENVIRON["ROW"] }
    { line[NR] = $0; first[NR] = trim($2) }
    END {
      insec = 0; intable = 0; target = 0; at = 0
      for (i = 1; i <= NR; i++) {
        if (line[i] ~ /^## /) { insec = (line[i] == sec); intable = 0; continue }
        if (!insec) continue
        if (line[i] ~ /^\|/) {
          if (!intable) { intable = 1; target = (first[i] == hdr) }
          if (target) {
            if (before != "" && first[i] == before) { at = i - 1; break }
            at = i
          }
        } else if (intable) {
          intable = 0
          if (target) break
        }
      }
      if (!at) { print "error: table \"" hdr "\" not found in " sec > "/dev/stderr"; exit 2 }
      for (i = 1; i <= NR; i++) { print line[i]; if (i == at) print row }
    }
  ' "$1" > "$tmp" && mv "$tmp" "$1"
}

# Count the data rows of the table whose first header cell is HEADER.
table_rows() {
  awk -v sec="$2" -v hdr="$3" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == sec); intable = 0; next }
    !insec { next }
    /^\|/ {
      if (!intable) { intable = 1; target = (trim($2) == hdr); skip = 2 }
      if (target) { if (skip > 0) skip--; else n++ }
      next
    }
    { intable = 0 }
    END { print n + 0 }
  ' "$1"
}

# log_get FILE AGENT ID: print the Tokens cell of the usage-log row for AGENT and ID.
log_get() {
  awk -v a="$2" -v id="$3" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == "## Usage log"); next }
    insec && /^\|/ && trim($4) == a && trim($5) == id { print trim($8); exit }
  ' "$1"
}

# log_set FILE AGENT ID ROW: replace the usage-log row for AGENT and ID with ROW.
log_set() {
  local tmp="$1.tmp.$$"
  ROW="$4" awk -v a="$2" -v id="$3" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    BEGIN { row = ENVIRON["ROW"] }
    /^## / { insec = ($0 == "## Usage log") }
    insec && !done && /^\|/ && trim($4) == a && trim($5) == id { print row; done = 1; next }
    { print }
  ' "$1" > "$tmp" && mv "$tmp" "$1"
}

is_number() { case "${1:-}" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

# --- Commands -----------------------------------------------------------------------------------

# Agent worktrees live in .team/worktrees/: keep them out of git status, locally only
# (.git/info/exclude, in addition to .team/.gitignore). No-op outside a git repo.
exclude_worktrees() {
  local exclude
  exclude=$(cd "$1" && git rev-parse --git-path info/exclude 2>/dev/null) || return 0
  case "$exclude" in /*) ;; *) exclude="$1/$exclude" ;; esac
  mkdir -p "$(dirname "$exclude")"
  grep -qx '/.team/worktrees/' "$exclude" 2>/dev/null || echo '/.team/worktrees/' >> "$exclude"
}

cmd_exclude() {
  [ -d "${1:-}" ] || die "usage: exclude PROJECT"
  exclude_worktrees "$1"
  echo "excluded: /.team/worktrees/"
}

cmd_worktree() {
  local project="${1:-}" task="${2:-}" start_from="${3:-}" slug start_sha
  [ -d "$project" ] && [ -n "$task" ] || die "usage: worktree PROJECT TASK [START_FROM]"
  project=$(cd -P "$project" && pwd -P)
  git -C "$project" rev-parse --verify -q HEAD >/dev/null 2>&1 || \
    die "project has no git commits yet: $project"
  slug=$(printf '%s' "$task" | tr 'A-Z' 'a-z' | tr -cs 'a-z0-9' '-' | sed 's/^-*//; s/-*$//' | cut -c1-40)
  [ -n "$slug" ] || die "usage: worktree PROJECT TASK [START_FROM] (TASK must contain letters or digits)"
  if [ -n "$start_from" ]; then
    start_sha=$(git -C "$project" rev-parse --verify -q "${start_from}^{commit}" 2>/dev/null) || \
      die "START_FROM is not a commit in $project: $start_from"
  else
    start_sha=$(git -C "$project" rev-parse --verify -q HEAD 2>/dev/null)
  fi

  local team="$project/.team" wt_root="$project/.team/worktrees"
  mkdir -p "$wt_root"
  if ! grep -qx 'worktrees/' "$team/.gitignore" 2>/dev/null; then
    echo 'worktrees/' >> "$team/.gitignore"
  fi
  exclude_worktrees "$project"

  # Idempotent reuse when the exact worktree and branch already exist and contain start_sha.
  local wt="$wt_root/$slug" branch="dev-team/$slug" cur_branch wt_head
  if [ -d "$wt" ] && git -C "$wt" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    cur_branch=$(git -C "$wt" branch --show-current 2>/dev/null || true)
    wt_head=$(git -C "$wt" rev-parse --verify -q HEAD 2>/dev/null || true)
    if [ "$cur_branch" = "$branch" ] && [ -n "$wt_head" ] && \
       git -C "$wt" merge-base --is-ancestor "$start_sha" "$wt_head" 2>/dev/null; then
      echo "worktree: $wt"
      echo "branch: $branch"
      echo "base: $start_sha"
      return 0
    fi
  fi

  # Avoid colliding with an existing directory or branch (e.g. from an earlier run).
  local cand="$slug" n=2
  while [ -e "$wt_root/$cand" ] || git -C "$project" show-ref --verify --quiet "refs/heads/dev-team/$cand"; do
    cand="$slug-$n"
    n=$((n + 1))
  done
  wt="$wt_root/$cand"
  branch="dev-team/$cand"
  git -C "$project" worktree add -q -b "$branch" "$wt" "$start_sha"
  echo "worktree: $wt"
  echo "branch: $branch"
  echo "base: $start_sha"
}

cmd_new() {
  local project="${1:-}" slug="${2:-}" request="" mode="" milestone="n/a"
  [ -d "$project" ] || die "usage: new PROJECT SLUG [--request TEXT] [--mode MODE] [--milestone M]"
  shift 2 || true
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || die "$1 needs a value"
    case "$1" in
      --request) request="$2" ;;
      --mode) case "$2" in greenfield|brownfield|established) mode="$2" ;; *) die "MODE must be greenfield, brownfield or established" ;; esac ;;
      --milestone) milestone="$2" ;;
      *) die "unknown option: $1" ;;
    esac
    shift 2
  done
  slug=$(printf '%s' "$slug" | tr 'A-Z' 'a-z' | tr -cs 'a-z0-9' '-' | sed 's/^-*//; s/-*$//' | cut -c1-40)
  [ -n "$slug" ] || die "usage: new PROJECT SLUG (SLUG must contain letters or digits)"
  [ -f "$TEMPLATES/state.md" ] || die "templates not found in $TEMPLATES"
  project=$(cd -P "$project" && pwd -P)

  local team="$project/.team" base id n=2
  base="$(date +%Y-%m-%d)-$slug"
  id="$base"
  while [ -e "$team/runs/$id" ]; do id="$base-$n"; n=$((n + 1)); done
  local run="$team/runs/$id"
  mkdir -p "$run/logs" "$run/.usage"
  date +%s > "$run/.usage/started"

  sed -e "s/<run-id>/$id/g" -e "s/<YYYY-MM-DD-slug>/$id/g" "$TEMPLATES/state.md" > "$run/state.md"
  # The header table sits above the first "##": set Created and Status directly.
  local tmp="$run/state.md.tmp.$$"
  awk -v now="$(date '+%Y-%m-%d %H:%M')" '
    /^\| Created \|/ && !c { print "| Created | " now " |"; c = 1; next }
    /^\| Status \|/ && !s { print "| Status | active |"; s = 1; next }
    { print }
  ' "$run/state.md" > "$tmp" && mv "$tmp" "$run/state.md"
  [ -n "$request" ] && header_set "$run/state.md" Request "$(cell "$request")"
  [ -n "$mode" ] && header_set "$run/state.md" Mode "$mode"
  header_set "$run/state.md" Milestone "$(cell "$milestone")"
  header_set "$run/state.md" "Current step" "start"

  if [ ! -f "$team/learnings.md" ]; then
    sed "s/<project name>/${project##*/}/g" "$TEMPLATES/learnings.md" > "$team/learnings.md"
  fi
  if ! grep -qx 'runs/' "$team/.gitignore" 2>/dev/null; then
    echo 'runs/' >> "$team/.gitignore"
  fi
  if ! grep -qx 'worktrees/' "$team/.gitignore" 2>/dev/null; then
    echo 'worktrees/' >> "$team/.gitignore"
  fi
  exclude_worktrees "$project"

  echo "run_id: $id"
  echo "run_dir: $run"
  local base
  if base=$(fill_base "$run" "$run/state.md"); then echo "base: $base"; fi
}

cmd_files() {
  local run="${1:-}"; shift || true
  state_of "$run" >/dev/null
  local id="${run##*/}" name
  [ $# -gt 0 ] || die "usage: files RUN_DIR NAME..."
  for name in "$@"; do
    case "$name" in
      requirements|design|tasks|test-report) ;;
      *) die "unknown run file: $name (requirements, design, tasks, test-report)" ;;
    esac
    if [ -f "$run/$name.md" ]; then
      echo "exists: $run/$name.md"
    else
      sed "s/<run-id>/$id/g" "$TEMPLATES/$name.md" > "$run/$name.md"
      echo "created: $run/$name.md"
    fi
  done
}

cmd_active() {
  local project="${1:-}" f status
  [ -d "$project" ] || die "usage: active PROJECT"
  for f in "$project"/.team/runs/*/state.md; do
    [ -f "$f" ] || continue
    status=$(awk -F'|' '/^\| Status \|/ { gsub(/^[ \t]+|[ \t]+$/, "", $3); print $3; exit }' "$f")
    case "$status" in
      active|waiting-for-owner|blocked)
        printf 'run: %s\tstatus: %s\tstep: %s\n' "$(dirname "$f")" "$status" \
          "$(awk -F'|' '/^\| Current step \|/ { gsub(/^[ \t]+|[ \t]+$/, "", $3); print $3; exit }' "$f")" ;;
    esac
  done
}

default_budget() {
  case "$1-$2" in
    S-soft) echo 750000 ;;  S-hard) echo 1500000 ;;
    M-soft) echo 1800000 ;; M-hard) echo 3600000 ;;
    L-soft) echo 4000000 ;; L-hard) echo 8000000 ;;
  esac
}

# Budget for SIZE and KIND (soft|hard): project profile override, then env, then default.
resolve_budget() {
  local run="$1" size="$2" kind="$3" profile value col var
  profile="$(dirname "$(dirname "$run")")/project-profile.md"
  if [ -f "$profile" ]; then
    [ "$kind" = soft ] && col=3 || col=4
    value=$(awk -v size="$size" -v col="$col" -F'|' '
      function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
      /^## / { insec = ($0 == "## Budget overrides"); next }
      insec && /^\|/ && trim($2) == size { print trim($col); exit }
    ' "$profile" | tr -d ' _,')
    if is_number "$value"; then echo "$value"; return; fi
  fi
  var="DEV_TEAM_BUDGET_${size}_$(printf '%s' "$kind" | tr 'a-z' 'A-Z')"
  value="${!var:-}"
  if is_number "$value"; then echo "$value"; return; fi
  default_budget "$size" "$kind"
}

num_or_zero() { if is_number "${1:-}"; then echo "$1"; else echo 0; fi; }

# Older state.md files may omit Subagents, Orchestrator or Cost (USD): add them before ack row.
ensure_budget_rows() {
  local state="$1" spent
  if [ -z "$(table_get "$state" "## Budget" "Subagents")" ]; then
    spent=$(num_or_zero "$(table_get "$state" "## Budget" "Spent so far")")
    table_add "$state" "## Budget" "" "| Subagents | $spent |" "Soft budget acknowledged"
  fi
  if [ -z "$(table_get "$state" "## Budget" "Orchestrator")" ]; then
    table_add "$state" "## Budget" "" "| Orchestrator | 0 |" "Soft budget acknowledged"
  fi
  if [ -z "$(table_get "$state" "## Budget" "Cost (USD)")" ]; then
    table_add "$state" "## Budget" "" "| Cost (USD) | 0.0000 |" "Soft budget acknowledged"
  fi
}

# add_spend STATE ROW TOKENS: add TOKENS to the Budget row ROW (Subagents|Orchestrator), then set
# Spent so far = Subagents + Orchestrator.
add_spend() {
  local state="$1" sub orch
  local cur; cur=$(num_or_zero "$(table_get "$state" "## Budget" "$2")")
  table_set "$state" "## Budget" "$2" "$((cur + $3))"
  sub=$(num_or_zero "$(table_get "$state" "## Budget" "Subagents")")
  orch=$(num_or_zero "$(table_get "$state" "## Budget" "Orchestrator")")
  table_set "$state" "## Budget" "Spent so far" "$((sub + orch))"
}

# add_cost STATE DELTA: add floating-point USD DELTA to the Budget's Cost (USD) row.
add_cost() {
  local state="$1" delta="$2" cur next
  cur=$(table_get "$state" "## Budget" "Cost (USD)")
  next=$(awk -v a="${cur:-0}" -v b="${delta:-0}" 'BEGIN { printf "%.4f\n", (a + 0) + (b + 0) }')
  table_set "$state" "## Budget" "Cost (USD)" "$next"
}

budget_check() {
  local state="$1" spent sub orch cost soft hard ack level=ok
  spent=$(num_or_zero "$(table_get "$state" "## Budget" "Spent so far")")
  sub=$(num_or_zero "$(table_get "$state" "## Budget" "Subagents")")
  orch=$(num_or_zero "$(table_get "$state" "## Budget" "Orchestrator")")
  cost=$(table_get "$state" "## Budget" "Cost (USD)")
  cost=$(awk -v c="${cost:-0}" 'BEGIN { printf "%.4f\n", c + 0 }')
  soft=$(table_get "$state" "## Budget" "Soft budget")
  hard=$(table_get "$state" "## Budget" "Hard budget")
  ack=$(table_get "$state" "## Budget" "Soft budget acknowledged")
  echo "spent: $spent"; echo "subagents: $sub"; echo "orchestrator: $orch"; echo "cost: $cost"
  if ! is_number "$soft" || ! is_number "$hard"; then
    echo "soft: unset"; echo "hard: unset"; echo "level: unset"
    return
  fi
  if [ "$spent" -ge "$hard" ]; then level=hard
  elif [ "$spent" -ge "$soft" ] && [ "$ack" != yes ]; then level=soft
  fi
  echo "soft: $soft"; echo "hard: $hard"; echo "level: $level"
}

# export_session_json SID OUTFILE: export an OpenCode session as JSON into OUTFILE.
# Supports OpenCode v2 (`opencode session export`) with fallback to v1 (`opencode export`).
export_session_json() {
  local sid="$1" out="$2"
  if [ -n "${DEV_TEAM_EXPORT_CMD:-}" ]; then
    "$DEV_TEAM_EXPORT_CMD" "$sid" > "$out" 2>/dev/null || return 1
  elif command -v opencode >/dev/null 2>&1; then
    opencode session export "$sid" > "$out" 2>/dev/null </dev/null \
      || opencode export "$sid" > "$out" 2>/dev/null </dev/null \
      || return 1
  else
    return 1
  fi
  [ -s "$out" ] || return 1
}

# session_directory JSON_FILE: print .info.directory from an OpenCode session export, or empty.
session_directory() {
  if command -v jq >/dev/null 2>&1; then
    jq -r '.info.directory // ""' "$1" 2>/dev/null || true
  elif command -v python3 >/dev/null 2>&1; then
    python3 -I - "$1" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
    print((d.get("info") or {}).get("directory") or "")
except (OSError, ValueError):
    pass
PY
  else
    die "usage needs jq or python3"
  fi
}

# count_new JSON_FILE SEEN_FILE SINCE: sum assistant messages in an OpenCode session export that
# SEEN_FILE does not list and that started at or after epoch SINCE, adding their ids to SEEN_FILE.
# Prints: tokens <TAB> duration <TAB> model <TAB> requests <TAB> cost.
count_new() {
  touch "$2"
  session_requests "$1" | awk -F'\t' -v seen="$2" -v since="${3:-0}" \
    -v cache_in="${DEV_TEAM_CACHE_INCLUDED_IN_INPUT:-0}" '
    BEGIN { while ((getline l < seen) > 0) done[l] = 1; close(seen) }
    !($1 in done) && $3 >= since {
      n++; model = $2
      if (t0 == "" || $3 < t0) t0 = $3
      if ($4 > t1) t1 = $4
      inp = $5
      if (cache_in == 1) { inp = inp - $7; if (inp < 0) inp = 0 }
      tok += inp + 1.25 * $6 + 0.1 * $7 + 5 * ($8 + $9)
      cost += $10
      print $1 >> seen
    }
    END {
      d = (n ? t1 - t0 : 0)
      printf "%d\t%dm%02ds\t%s\t%d\t%.6f\n", tok + 0.5, int(d / 60), d % 60, (model == "" ? "?" : model), n + 0, cost + 0
    }'
}

# Count the calling session's (the Orchestrator's) new requests since the run started, into one
# usage-log row per session and the Budget's Orchestrator row. Warns once per session if it cannot.
sync_orchestrator() {
  local run="$1" state="$2" sid="${DEV_TEAM_SESSION_ID:-}" exp="$TMP_DIR/orch.json" since result tokens model n cost
  [ "${DEV_TEAM_COUNT_SESSION:-1}" != 0 ] || return 0
  mkdir -p "$run/.usage"
  if [ -z "$sid" ]; then
    if [ ! -f "$run/.usage/no-session.warned" ]; then
      echo "warning: DEV_TEAM_SESSION_ID is not set; the Orchestrator's own spend is not counted" >&2
      touch "$run/.usage/no-session.warned"
    fi
    return 0
  fi
  case "$sid" in *[!A-Za-z0-9_-]*) echo "warning: bad session id; Orchestrator spend not counted" >&2; return 0 ;; esac

  if ! export_session_json "$sid" "$exp"; then
    if [ ! -f "$run/.usage/$sid.warned" ]; then
      echo "warning: could not export session $sid; Orchestrator spend not counted" >&2
      touch "$run/.usage/$sid.warned"
    fi
    return 0
  fi

  # Only a session working in this project counts.
  local project cwd
  project=$(project_of "$run")
  cwd=$(session_directory "$exp")
  if [ -n "$cwd" ]; then
    [ -d "$cwd" ] && cwd=$(cd -P "$cwd" && pwd -P)
    case "$cwd" in
      "$project"|"$project"/*) ;;
      *)
        if [ ! -f "$run/.usage/$sid.warned" ]; then
          echo "warning: session $sid works in $cwd, not in $project; Orchestrator spend not counted" >&2
          touch "$run/.usage/$sid.warned"
        fi
        return 0 ;;
    esac
  fi

  since=$(num_or_zero "$(cat "$run/.usage/started" 2>/dev/null || true)")
  # One seen file for all sessions: a resumed or forked session repeats the earlier message ids.
  result=$(count_new "$exp" "$run/.usage/orchestrator.seen" "$since")
  tokens=$(printf '%s' "$result" | cut -f1)
  model=$(printf '%s' "$result" | cut -f3)
  n=$(printf '%s' "$result" | cut -f4)
  cost=$(printf '%s' "$result" | cut -f5)
  [ "$n" -gt 0 ] || return 0

  local old row
  old=$(log_get "$state" orchestrator "$sid")
  if is_number "$old"; then
    row="| $(log_row_number "$state" "$sid") | $(date +%H:%M) | orchestrator | $sid | own turns (session) | $model | $((old + tokens)) | — | — | session |"
    log_set "$state" orchestrator "$sid" "$row"
  else
    row="| $(( $(table_rows "$state" "## Usage log" "#") + 1 )) | $(date +%H:%M) | orchestrator | $sid | own turns (session) | $model | $tokens | — | — | session |"
    table_add "$state" "## Usage log" "#" "$row"
  fi
  add_spend "$state" Orchestrator "$tokens"
  add_cost "$state" "$cost"
}

# Print the # cell of the Orchestrator's usage-log row for session ID.
log_row_number() {
  awk -v id="$2" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == "## Usage log"); next }
    insec && /^\|/ && trim($4) == "orchestrator" && trim($5) == id { print trim($2); exit }
  ' "$1"
}

# Bring the Budget section up to date: migrate old rows, count the Orchestrator's new requests.
refresh() {
  ensure_budget_rows "$2"
  sync_orchestrator "$1" "$2"
}

cmd_budget() {
  local run="${1:-}" size="${2:-}" soft="" hard="" note="" state
  state=$(state_of "$run")
  case "$size" in S|M|L) ;; *) die "usage: budget RUN_DIR S|M|L [SOFT HARD] [--note TEXT]" ;; esac
  shift 2
  if [ $# -ge 2 ] && [ "$1" != --note ]; then soft="$1"; hard="$2"; shift 2; fi
  if [ $# -gt 0 ]; then
    [ "$1" = --note ] && [ $# -eq 2 ] || die "usage: budget RUN_DIR S|M|L [SOFT HARD] [--note TEXT]"
    note="$2"
  fi
  if [ -n "$note" ]; then header_set "$state" Size "$size ($(cell "$note"))"
  else header_set "$state" Size "$size"; fi
  if [ -n "$soft" ] || [ -n "$hard" ]; then
    is_number "$soft" && is_number "$hard" || die "SOFT and HARD must be whole numbers"
  else
    soft=$(resolve_budget "$run" "$size" soft)
    hard=$(resolve_budget "$run" "$size" hard)
  fi
  [ "$soft" -le "$hard" ] || die "soft budget ($soft) is above hard budget ($hard)"
  table_set "$state" "## Budget" "Soft budget" "$soft"
  table_set "$state" "## Budget" "Hard budget" "$hard"
  refresh "$run" "$state"
  budget_check "$state"
}

cmd_ack_soft() {
  local state; state=$(state_of "${1:-}")
  table_set "$state" "## Budget" "Soft budget acknowledged" "yes"
  refresh "$1" "$state"
  budget_check "$state"
}

cmd_check() {
  local state; state=$(state_of "${1:-}")
  refresh "$1" "$state"
  budget_check "$state"
}

# session_requests JSON_FILE: print one TSV line per completed/non-zero assistant message in an
# OpenCode session export: message id, model, start epoch (s), end epoch (s), input, cache write,
# cache read, output, reasoning, cost.
session_requests() {
  if command -v jq >/dev/null 2>&1; then
    jq -r '
      def to_sec:
        if . == null then 0
        elif . > 100000000000 then (. / 1000 | floor)
        else (. | floor) end;
      def fmt_model($p; $m):
        if ($m // "") == "" then "?"
        elif ($p // "") != "" and (($m | startswith($p + "/")) | not) then "\($p)/\($m)"
        else $m end;
      [ (.messages // [])[]
        | .info? // empty
        | select(.role == "assistant" and .id != null and .tokens != null)
        | {
            id: .id,
            model: fmt_model(.providerID; .modelID),
            t0: ((.time.created // 0) | to_sec),
            t1: ((.time.completed // .time.created // 0) | to_sec),
            inp: (.tokens.input // 0),
            cw: (.tokens.cache.write // 0),
            cr: (.tokens.cache.read // 0),
            out: (.tokens.output // 0),
            reas: (.tokens.reasoning // 0),
            cost: (.cost // 0)
          }
        | select((.inp + .cw + .cr + .out + .reas) > 0 or .cost > 0)
      ]
      | group_by(.id)
      | map(.[-1])
      | sort_by(.t0, .id)[]
      | [ .id, .model, .t0, (if .t1 < .t0 then .t0 else .t1 end),
          .inp, .cw, .cr, .out, .reas, .cost ]
      | @tsv' "$1"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -I - "$1" <<'PY'
import json, sys

def to_sec(v):
    if v is None:
        return 0
    try:
        f = float(v)
    except (TypeError, ValueError):
        return 0
    return int(f // 1000) if f > 100_000_000_000 else int(f)

def fmt_model(p, m):
    if not m:
        return "?"
    if p and not m.startswith(p + "/"):
        return f"{p}/{m}"
    return m

try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except (OSError, ValueError):
    sys.exit(0)

by_id = {}
for msg in (data.get("messages") or []):
    info = msg.get("info") if isinstance(msg, dict) else None
    if not isinstance(info, dict):
        continue
    if info.get("role") != "assistant" or not info.get("id") or not isinstance(info.get("tokens"), dict):
        continue
    tok = info["tokens"]
    cache = tok.get("cache") if isinstance(tok.get("cache"), dict) else {}
    inp = tok.get("input") or 0
    cw = cache.get("write") or 0
    cr = cache.get("read") or 0
    out = tok.get("output") or 0
    reas = tok.get("reasoning") or 0
    cost = info.get("cost") or 0
    if (inp + cw + cr + out + reas) <= 0 and cost <= 0:
        continue
    tm = info.get("time") if isinstance(info.get("time"), dict) else {}
    t0 = to_sec(tm.get("created"))
    t1 = to_sec(tm.get("completed") if tm.get("completed") is not None else tm.get("created"))
    if t1 < t0:
        t1 = t0
    by_id[info["id"]] = (
        info["id"],
        fmt_model(info.get("providerID"), info.get("modelID")),
        t0, t1, inp, cw, cr, out, reas, cost,
    )

for row in sorted(by_id.values(), key=lambda r: (r[2], r[0])):
    print("\t".join(str(x) for x in row))
PY
  else
    die "usage needs jq or python3"
  fi
}

# log_agent_usage RUN STATE ID AGENT STEP ROUND STATUS DEDUPE: add a usage-log row for one agent call,
# counted from `opencode session export <ID>`, and count the Orchestrator's new requests. With DEDUPE=1 the
# row is skipped when nothing new was counted and the same agent, step and status are already logged
# (a repeated `after`). Sets U_TOKENS, U_DURATION, U_MODEL, U_COST, U_LOGGED (yes|no).
log_agent_usage() {
  local run="$1" state="$2" id="$3" agent="$4" step="$5" round="$6" status="$7" dedupe="$8"
  case "$id" in ''|*[!A-Za-z0-9_-]*) die "bad agent id: $id" ;; esac
  [ -n "$round" ] || round=0

  local exp="$TMP_DIR/sub.json"
  U_TOKENS="?"; U_DURATION="?"; U_MODEL="?"; U_COST="0.000000"; U_LOGGED=yes
  mkdir -p "$run/.usage"
  ensure_budget_rows "$state"
  if export_session_json "$id" "$exp"; then
    local result
    result=$(count_new "$exp" "$run/.usage/$id.seen" 0)
    U_TOKENS=$(printf '%s' "$result" | cut -f1)
    U_DURATION=$(printf '%s' "$result" | cut -f2)
    U_MODEL=$(printf '%s' "$result" | cut -f3)
    U_COST=$(printf '%s' "$result" | cut -f5)
  else
    echo "warning: could not export session $id; tokens not counted" >&2
  fi

  if [ "$dedupe" = 1 ] && { [ "$U_TOKENS" = 0 ] || [ "$U_TOKENS" = "?" ]; } && \
     [ -n "$(log_find "$state" "$id" "$(cell "$step")" "$status")" ]; then
    U_LOGGED=no
  else
    local n
    n=$(( $(table_rows "$state" "## Usage log" "#") + 1 ))
    table_add "$state" "## Usage log" "#" \
      "| $n | $(date +%H:%M) | $agent | $id | $(cell "$step") | $U_MODEL | $U_TOKENS | $U_DURATION | $round | $status |"
    if is_number "$U_TOKENS"; then
      add_spend "$state" Subagents "$U_TOKENS"
      add_cost "$state" "$U_COST"
    fi
  fi
  sync_orchestrator "$run" "$state"
}

# log_find STATE ID STEP STATUS: print the # of the usage-log row with that agent ID, step and status.
log_find() {
  awk -v id="$2" -v step="$3" -v st="$4" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == "## Usage log"); next }
    insec && /^\|/ && trim($5) == id && trim($6) == step && trim($11) == st { print trim($2); exit }
  ' "$1"
}

cmd_usage() {
  local run="${1:-}" id="${2:-}" agent="${3:-}" step="${4:-}" round="${5:-}" status="${6:-}" state
  state=$(state_of "$run")
  [ -n "$id" ] && [ -n "$agent" ] && [ -n "$step" ] && [ -n "$status" ] || \
    die "usage: usage RUN_DIR AGENT_ID AGENT STEP ROUND STATUS"
  log_agent_usage "$run" "$state" "$id" "$agent" "$step" "$round" "$status" 0
  echo "tokens: $U_TOKENS"
  echo "cost: $(awk -v c="${U_COST:-0}" 'BEGIN { printf "%.4f\n", c + 0 }')"
  echo "duration: $U_DURATION"
  echo "model: $U_MODEL"
  budget_check "$state"
}

cmd_rework() {
  local run="${1:-}" task="${2:-}" force="${3:-}" state rounds total
  state=$(state_of "$run")
  [ -n "$task" ] || die "usage: rework RUN_DIR TASK [--force]"
  rounds=$(table_get "$state" "## Rework counters" "$task")
  total=$(table_get "$state" "## Rework counters" "**Run total**")
  is_number "$total" || total=0
  if ! is_number "$rounds"; then
    rounds=0
    table_add "$state" "## Rework counters" "Task" "| $task | 0 |" "**Run total**"
  fi
  if [ "$force" != --force ]; then
    if [ "$rounds" -ge "$TASK_CAP" ]; then
      echo "task: $task rounds: $rounds/$TASK_CAP run: $total/$RUN_CAP cap: task"; exit 3
    fi
    if [ "$total" -ge "$RUN_CAP" ]; then
      echo "task: $task rounds: $rounds/$TASK_CAP run: $total/$RUN_CAP cap: run"; exit 3
    fi
  fi
  rounds=$((rounds + 1)); total=$((total + 1))
  table_set "$state" "## Rework counters" "$task" "$rounds"
  table_set "$state" "## Rework counters" "**Run total**" "$total"
  task_status "$run" "$task" rework >/dev/null
  echo "task: $task rounds: $rounds/$TASK_CAP run: $total/$RUN_CAP cap: ok"
}

# --- Bookkeeping: run-state.sh owns the tables in state.md (DD-12) -------------------------------

# cell TEXT: make TEXT safe for one Markdown table cell (one line, pipes escaped).
cell() { printf '%s' "$1" | tr '\n\r\t' '   ' | sed 's/|/\\|/g'; }

# header_get / header_set FILE KEY [VALUE]: the Field/Value table above the first "## ".
header_get() {
  awk -v key="$2" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { exit }
    /^\|/ && trim($2) == key { print trim($3); exit }
  ' "$1"
}
header_set() {
  local tmp="$1.tmp.$$"
  VAL="$3" awk -v key="$2" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    BEGIN { val = ENVIRON["VAL"] }
    /^## / { past = 1 }
    !past && !done && /^\|/ && trim($2) == key { print "| " key " | " val " |"; done = 1; next }
    { print }
  ' "$1" > "$tmp" && mv "$tmp" "$1"
}

# task_status RUN TASK|- NEW [ONLY_FROM]: set the Status cell of TASK's row in RUN/tasks.md (TASK "-":
# every row), only where the status is ONLY_FROM if given. The column is found from the header row and
# counted from the end, so an escaped pipe in a title does not shift it. Prints the tasks changed.
task_status() {
  local f="$1/tasks.md" tmp
  [ -f "$f" ] || return 0
  tmp="$f.tmp.$$"
  awk -v task="$2" -v new="$3" -v from="${4:-}" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    BEGIN { OFS = "|" }
    /^## / { past = 1 }
    !past && /^\|/ && trim($2) == "ID" {
      for (i = 2; i < NF; i++) if (trim($i) == "Status") back = NF - i
      print; next
    }
    !past && back && /^\|/ && trim($2) ~ /^T[0-9]+$/ && (task == "-" || trim($2) == task) {
      i = NF - back
      if (from == "" || trim($i) == from) {
        if (trim($i) != new) { changed = changed sep trim($2); sep = "," }
        $i = " " new " "
      }
    }
    { print }
    END { if (changed != "") print changed > "/dev/stderr" }
  ' "$f" 2> "$tmp.changed" > "$tmp" && mv "$tmp" "$f"
  cat "$tmp.changed"; rm -f "$tmp.changed"
}

# row_get FILE SECTION COL VALUE OUTCOL: print cell OUTCOL of the first row in SECTION whose cell COL
# equals VALUE. Cells count from 1 (the first cell after the leading pipe).
row_get() {
  awk -v sec="$2" -v col="$(( $3 + 1 ))" -v val="$4" -v out="$(( $5 + 1 ))" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == sec); next }
    insec && /^\|/ && trim($col) == val { print trim($out); exit }
  ' "$1"
}

# row_put FILE SECTION COL VALUE ROW: replace the first row in SECTION whose cell COL equals VALUE.
row_put() {
  local tmp="$1.tmp.$$"
  ROW="$5" awk -v sec="$2" -v col="$(( $3 + 1 ))" -v val="$4" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    BEGIN { row = ENVIRON["ROW"] }
    /^## / { insec = ($0 == sec) }
    insec && !done && /^\|/ && trim($col) == val { print row; done = 1; next }
    { print }
  ' "$1" > "$tmp" && mv "$tmp" "$1"
}

# code_last_head STATE: the Head of the last row in the Code table.
code_last_head() {
  awk -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == "## Code"); next }
    insec && /^\|/ {
      if (trim($2) == "Task") { intable = 1; next }
      if (intable && trim($2) !~ /^-+$/) last = trim($7)
    }
    END { print last }
  ' "$1"
}

# budget_line STATE: the budget check on one line.
budget_line() {
  budget_check "$1" | awk -F': ' '
    { v[$1] = $2 }
    END { printf "spent: %s (subagents %s, orchestrator %s) · cost: $%s · soft: %s · hard: %s · level: %s", \
          v["spent"], v["subagents"], v["orchestrator"], v["cost"], v["soft"], v["hard"], v["level"] }'
}

project_of() { (cd "$1/../../.." && pwd -P); }

# fill_base RUN STATE: set Default branch and Run base from the project's git repo, if it has commits.
fill_base() {
  local project branch head
  project=$(project_of "$1")
  head=$(cd "$project" && git rev-parse --verify -q HEAD 2>/dev/null) || return 1
  branch=$(cd "$project" && git branch --show-current 2>/dev/null)
  [ -n "$branch" ] || return 1
  table_set "$2" "## Code" "Default branch" "$branch"
  table_set "$2" "## Code" "Run base" "$head"
  echo "$branch $head"
}

cmd_base() {
  local run="${1:-}" state result
  state=$(state_of "$run")
  if result=$(fill_base "$run" "$state"); then
    echo "base: ${result%% *} ${result#* }"
  else
    echo "base: none (no git repo, no commits, or a detached HEAD)"
  fi
}

cmd_prep() {
  local run="${1:-}" step="${2:-}" state level name created="" existing="" task="" files=""
  state=$(state_of "$run")
  [ -n "$step" ] || die "usage: prep RUN_DIR STEP [FILE...] [--task T]"
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --task) [ $# -ge 2 ] || die "--task needs a value"; task="$2"; shift 2; continue ;;
      requirements|design|tasks|test-report) files="$files $1" ;;
      *) die "unknown run file: $1 (requirements, design, tasks, test-report)" ;;
    esac
    shift
  done
  # shellcheck disable=SC2086
  set -- $files
  refresh "$run" "$state"
  level=$(budget_check "$state" | awk -F': ' '$1 == "level" { print $2 }')
  if [ "$level" = hard ]; then
    echo "prep: not started (hard budget) · $(budget_line "$state")"
    return 0
  fi
  for name in "$@"; do
    if [ -f "$run/$name.md" ]; then existing="$existing $name"
    else
      sed "s/<run-id>/${run##*/}/g" "$TEMPLATES/$name.md" > "$run/$name.md"
      created="$created $name"
    fi
  done
  header_set "$state" "Current step" "$(cell "$step") · running"
  local tasks=""
  if [ -n "$task" ]; then
    task_status "$run" "$task" in-progress >/dev/null
    tasks=" · task: $task in-progress"
  fi
  printf 'prep: %s · files: created [%s ] existing [%s ]%s · %s\n' \
    "$(cell "$step")" "$created" "$existing" "$tasks" "$(budget_line "$state")"
}

cmd_after() {
  [ $# -ge 6 ] || die "usage: after RUN_DIR AGENT_ID AGENT STEP ROUND STATUS [--task T --worktree W --branch B --base SHA --head SHA]"
  local run="$1" id="$2" agent="$3" step="$4" round="$5" status="$6" state
  state=$(state_of "$run")
  shift 6
  case "$status" in DONE|NEEDS_HUMAN|BLOCKED|NEEDS_REWORK) ;; *) die "STATUS must be DONE, NEEDS_HUMAN, BLOCKED or NEEDS_REWORK" ;; esac
  local task="" wt="" branch="" base="" reported=""
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || die "$1 needs a value"
    case "$1" in
      --task) task="$2" ;; --worktree) wt="$2" ;; --branch) branch="$2" ;;
      --base) base="$2" ;; --head) reported="$2" ;;
      *) die "unknown option: $1" ;;
    esac
    shift 2
  done

  # Validate the code facts before writing anything.
  local head="" code="none"
  if [ -n "$wt" ]; then
    [ -d "$wt" ] || die "worktree not found: $wt"
    head=$(cd "$wt" && git rev-parse --verify -q HEAD 2>/dev/null) || die "not a git worktree: $wt"
    if [ "$agent" = developer ]; then
      [ -n "$task" ] && [ -n "$base" ] || die "a developer row needs --task and --base"
      [ -n "$branch" ] || branch=$(cd "$wt" && git branch --show-current)
    fi
  fi

  log_agent_usage "$run" "$state" "$id" "$agent" "$step" "$round" "$status" 1
  header_set "$state" "Current step" "$(cell "$step") · $agent $id $status"

  local rc=0
  if [ -n "$wt" ]; then
    if [ -n "$reported" ] && [ "$reported" != "$head" ] && [ "${head#"$reported"}" = "$head" ]; then
      code="head-mismatch (reported $reported, worktree $head; row not written)"; rc=4
    elif [ "$agent" = developer ]; then
      # The base the row must have: this worktree's recorded base on a repeat, the Run base for the
      # first task, else the previous task's head (START_FROM). A wrong reported base is corrected
      # when the expected commit is in the worktree's history; otherwise the row is not written.
      local expected label note=""
      expected=$(row_get "$state" "## Code" 3 "$wt" 5); label="recorded base"
      if [ -z "$expected" ]; then
        if [ "$(table_rows "$state" "## Code" "Task")" = 0 ]; then
          expected=$(table_get "$state" "## Code" "Run base"); label="run base"
        else
          expected=$(code_last_head "$state"); label="previous task's head"
        fi
      fi
      case "$expected" in ''|*[!0-9a-f]*) expected="" ;; esac
      if [ -n "$expected" ] && [ "${expected#"$base"}" = "$expected" ] && [ "${base#"$expected"}" = "$base" ]; then
        if (cd "$wt" && git merge-base --is-ancestor "$expected" "$head" 2>/dev/null); then
          note=" (base corrected: reported ${base:0:7}, recorded ${expected:0:7}, the $label)"
          base="$expected"
        else
          code="base-mismatch (reported ${base:0:7}; the $label ${expected:0:7} is not in the worktree's history; row not written)"; rc=4
        fi
      elif [ -n "$expected" ]; then
        base="$expected"
      fi
      if [ "$rc" = 0 ]; then
        local row
        row="| $(cell "$task") | $id | $wt | $(cell "$branch") | $base | $head |"
        if [ -n "$(row_get "$state" "## Code" 3 "$wt" 3)" ]; then row_put "$state" "## Code" 3 "$wt" "$row"
        else table_add "$state" "## Code" "Task" "$row"; fi
        code="$task head ${head:0:7}$note"
      fi
    else
      local old
      old=$(row_get "$state" "## Code" 3 "$wt" 6)
      if [ -z "$old" ]; then
        code="no-row (no Code row for $wt)"; rc=4
      else
        local r_task r_id r_branch r_base
        r_task=$(row_get "$state" "## Code" 3 "$wt" 1); r_id=$(row_get "$state" "## Code" 3 "$wt" 2)
        r_branch=$(row_get "$state" "## Code" 3 "$wt" 4); r_base=$(row_get "$state" "## Code" 3 "$wt" 5)
        row_put "$state" "## Code" 3 "$wt" "| $r_task | $r_id | $wt | $r_branch | $r_base | $head |"
        if [ "$old" = "$head" ]; then code="$r_task head ${head:0:7} (unchanged)"
        else code="$r_task head ${old:0:7} -> ${head:0:7}"; fi
      fi
    fi
  fi

  # Task status in tasks.md: a developer's task goes to in-test when DONE, blocked when BLOCKED;
  # a Tester's DONE moves every in-test task to done.
  local changed="" tasks=""
  if [ "$rc" = 0 ]; then
    case "$agent-$status" in
      developer-DONE) [ -n "$task" ] && changed=$(task_status "$run" "$task" in-test) && tasks="$task in-test" ;;
      developer-BLOCKED) [ -n "$task" ] && changed=$(task_status "$run" "$task" blocked) && tasks="$task blocked" ;;
      tester-DONE) changed=$(task_status "$run" - "done" in-test); [ -n "$changed" ] && tasks="$changed done" ;;
    esac
  fi
  [ -n "$tasks" ] && tasks=" · task: $tasks"

  local logged=""
  [ "$U_LOGGED" = yes ] || logged=" (already logged)"
  echo "after: tokens: $U_TOKENS$logged · duration: $U_DURATION · model: $U_MODEL · code: $code$tasks · $(budget_line "$state")"
  return "$rc"
}

gate_row_key() {
  case "$1" in
    0) echo "0 Stack" ;; 1) echo "1 Requirements" ;; 2) echo "2 Design" ;; 3) echo "3 Merge" ;;
    plan) echo "Plan" ;;
  esac
}

# set_doc_status FILE: set a document's status to approved: its "Status:" line, or else its
# "| Status |" field (stack-decision.md).
set_doc_status() {
  [ -f "$1" ] || return 1
  local tmp="$1.tmp.$$"
  awk '
    !done && /^Status: / { print "Status: approved"; done = 1; next }
    !done && /^\| Status \|/ { print "| Status | approved |"; done = 1; next }
    { print }' "$1" > "$tmp" && mv "$tmp" "$1"
}

cmd_gate() {
  local run="${1:-}" gate="${2:-}" result="${3:-}" notes="${4:-}" state today rows key docs=""
  state=$(state_of "$run")
  case "$gate" in 0|1|2|3|1+2|plan) ;; *) die "usage: gate RUN_DIR 0|1|2|3|1+2|plan waiting|approved|changed|changes-requested|aborted|n/a [NOTES]" ;; esac
  case "$result" in waiting|approved|changed|changes-requested|aborted|n/a) ;;
    *) die "RESULT must be waiting, approved, changed, changes-requested, aborted or n/a" ;; esac

  if [ "$result" = waiting ]; then
    header_set "$state" "Status" "waiting-for-owner"
    header_set "$state" "Current step" "gate $gate"
    echo "gate: $gate waiting · status: waiting-for-owner"
    return 0
  fi

  today=$(date +%Y-%m-%d)
  case "$gate" in
    1+2) rows="1 2" ;;
    plan) rows="plan 0 1 2" ;;
    *) rows="$gate" ;;
  esac
  for key in $rows; do
    local label value note
    label=$(gate_row_key "$key")
    [ -n "$(row_get "$state" "## Gates" 1 "$label" 1)" ] || \
      table_add "$state" "## Gates" "Gate" "| $label | pending | | |"
    value="$result"; note="$notes"
    [ "$gate" = 1+2 ] && [ "$key" = 2 ] && { value="merged into 1"; note=""; }
    [ "$gate" = plan ] && [ "$key" != plan ] && { value="merged into Plan"; note=""; }
    row_put "$state" "## Gates" 1 "$label" "| $label | $value | $today | $(cell "$note") |"
  done

  local n answer="$result"
  [ -n "$notes" ] && answer="$result: $notes"
  n=$(( $(table_rows "$state" "## Owner decisions" "#") + 1 ))
  table_add "$state" "## Owner decisions" "#" "| $n | gate $gate | Gate $gate | $(cell "$answer") |"

  if [ "$result" = aborted ]; then header_set "$state" "Status" "aborted"
  else header_set "$state" "Status" "active"; fi

  if [ "$result" = approved ] || [ "$result" = changed ]; then
    case "$gate" in 1|1+2|plan) set_doc_status "$run/requirements.md" && docs="$docs requirements.md" ;; esac
    case "$gate" in 2|1+2|plan) set_doc_status "$run/design.md" && docs="$docs design.md" ;; esac
    [ "$gate" = plan ] && set_doc_status "$run/../../stack-decision.md" && docs="$docs stack-decision.md"
    # Greenfield M: the approved plan makes the Architect's draft profile the planned one.
    if [ "$gate" = plan ] && [ -f "$run/../../project-profile.md" ]; then
      local ptmp="$run/../../project-profile.md.tmp.$$"
      awk '!done && /^\| Status \|/ { done = 1; if ($0 ~ /\| *draft *\|/) { print "| Status | planned |"; next } } { print }' \
        "$run/../../project-profile.md" > "$ptmp" && mv "$ptmp" "$run/../../project-profile.md"
      grep -q '^| Status | planned |' "$run/../../project-profile.md" && docs="$docs project-profile.md (planned)"
    fi
  fi
  echo "gate: $gate $result · status: $(header_get "$state" Status) · approved docs: [${docs} ]"
}

# decision RUN_DIR ASKED_BY QUESTION ANSWER [QUESTION ANSWER ...]: one row per pair; repeats skipped.
cmd_decision() {
  local run="${1:-}" by="${2:-}" state n q a out="" sep=""
  state=$(state_of "$run")
  [ -n "$by" ] && [ $# -ge 4 ] && [ $(( ($# - 2) % 2 )) = 0 ] || \
    die "usage: decision RUN_DIR ASKED_BY QUESTION ANSWER [QUESTION ANSWER ...]"
  shift 2
  while [ $# -gt 0 ]; do
    q="$1"; a="$2"; shift 2
    [ -n "$q" ] && [ -n "$a" ] || die "QUESTION and ANSWER must not be empty"
    if [ -n "$(row_get "$state" "## Owner decisions" 3 "$(cell "$q")" 4 | grep -Fx -- "$(cell "$a")")" ] && \
       [ "$(row_get "$state" "## Owner decisions" 3 "$(cell "$q")" 2)" = "$(cell "$by")" ]; then
      out="$out${sep}already recorded"
    else
      n=$(( $(table_rows "$state" "## Owner decisions" "#") + 1 ))
      table_add "$state" "## Owner decisions" "#" "| $n | $(cell "$by") | $(cell "$q") | $(cell "$a") |"
      out="$out$sep#$n"
    fi
    sep=", "
  done
  echo "decision: $out"
}

# learn RUN_DIR FROM LEARNING [LEARNING ...]: one row per learning; repeats skipped.
cmd_learn() {
  local run="${1:-}" from="${2:-}" state n text out="" sep=""
  state=$(state_of "$run")
  [ -n "$from" ] && [ $# -ge 3 ] || die "usage: learn RUN_DIR FROM LEARNING [LEARNING ...]"
  shift 2
  for text in "$@"; do
    [ -n "$text" ] || continue
    if [ "$(row_get "$state" "## Candidate learnings" 3 "$(cell "$text")" 2)" = "$(cell "$from")" ]; then
      out="$out${sep}already recorded"
    else
      n=$(( $(table_rows "$state" "## Candidate learnings" "#") + 1 ))
      table_add "$state" "## Candidate learnings" "#" "| $n | $(cell "$from") | $(cell "$text") | |"
      out="$out$sep#$n"
    fi
    sep=", "
  done
  echo "learning: $out"
}

cmd_mark() {
  local run="${1:-}" value="${2:-}" step="${3:-}" state
  state=$(state_of "$run")
  case "$value" in
    waiting) value=waiting-for-owner ;;
    active|blocked|done|aborted) ;;
    *) die "usage: mark RUN_DIR waiting|active|blocked|done|aborted [STEP]" ;;
  esac
  header_set "$state" Status "$value"
  [ -n "$step" ] && header_set "$state" "Current step" "$(cell "$step")"
  refresh "$run" "$state"
  echo "status: $value · step: $(header_get "$state" "Current step") · $(budget_line "$state")"
}

# profile-results RUN_DIR [--verified]: copy each command's result and duration from the Tester's
# "Commands run" table in test-report.md into the profile's Commands table (Verified, Duration),
# matching on the command text. pass -> "yes <date>", fail -> "failed"; other results are left alone.
# --verified also sets the profile's Status to verified (greenfield first milestone), unless a command
# failed.
cmd_profile_results() {
  local run="${1:-}" flag="${2:-}" profile report tmp out
  state_of "$run" >/dev/null
  case "$flag" in ''|--verified) ;; *) die "usage: profile-results RUN_DIR [--verified]" ;; esac
  report="$run/test-report.md"; profile="$run/../../project-profile.md"
  [ -f "$report" ] || die "no test-report.md in $run"
  [ -f "$profile" ] || die "no project-profile.md in $(cd "$run/../.." && pwd)"
  tmp="$profile.tmp.$$"
  awk -v today="$(date +%Y-%m-%d)" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function key(s) { s = trim(s); gsub(/`/, "", s); return trim(s) }
    BEGIN { OFS = "|" }
    FNR == NR {
      if (/^## /) { insec = ($0 == "## Commands run"); hdr = 0; next }
      if (!insec || !/^\|/) next
      if (!hdr) { for (i = 2; i < NF; i++) { h = trim($i); if (h == "Command") c = i; if (h == "Result") r = i; if (h == "Duration") d = i }; hdr = 1; next }
      if (trim($2) ~ /^-+$/ || !c || !r) next
      res[key($c)] = tolower(trim($r)); if (d) dur[key($c)] = trim($d)
      next
    }
    /^## / { insec = ($0 == "## Commands"); hdr = 0 }
    insec && /^\|/ {
      if (!hdr) { for (i = 2; i < NF; i++) { h = trim($i); if (h == "Command") pc = i; if (h == "Verified") pv = i; if (h == "Duration") pd = i }; hdr = 1; print; next }
      k = key($pc)
      if (trim($2) !~ /^-+$/ && pc && pv && k != "" && (k in res)) {
        if (res[k] ~ /^pass/) { $pv = " yes " today " "; pass++ }
        else if (res[k] ~ /^fail/) { $pv = " failed "; fail++ }
        else { skipped++; print; next }
        if (pd && dur[k] != "") $pd = " " dur[k] " "
      }
    }
    { print }
    END { printf "%d %d %d\n", pass, fail, skipped > "/dev/stderr" }
  ' "$report" "$profile" > "$tmp" 2> "$tmp.n" && mv "$tmp" "$profile"
  out=$(cat "$tmp.n"); rm -f "$tmp.n"
  local status=""
  # shellcheck disable=SC2086
  set -- $out
  if [ "$flag" = --verified ] && [ "${2:-0}" -gt 0 ]; then
    status=" · profile status: unchanged (a command failed)"
  elif [ "$flag" = --verified ]; then
    tmp="$profile.tmp.$$"
    awk '!done && /^\| Status \|/ { print "| Status | verified |"; done = 1; next } { print }' "$profile" > "$tmp" && mv "$tmp" "$profile"
    status=" · profile status: verified"
  fi
  echo "profile: ${1:-0} pass · ${2:-0} failed · ${3:-0} other (left as is)$status"
}

# shown VALUE: a template placeholder ("<…>" or an "a · b · c" option list) prints as "-".
shown() {
  case "$1" in *"<"*">"*|*" · "*|"") echo "-" ;; *) echo "$1" ;; esac
}

cmd_status() {
  local run="${1:-}" state
  state=$(state_of "$run")
  refresh "$run" "$state"
  printf 'run: %s · mode: %s · size: %s · milestone: %s · status: %s\n' \
    "$(header_get "$state" "Run ID")" "$(shown "$(header_get "$state" Mode)")" \
    "$(shown "$(header_get "$state" Size)")" "$(shown "$(header_get "$state" Milestone)")" \
    "$(header_get "$state" Status)"
  printf 'request: %s\n' "$(shown "$(header_get "$state" Request)")"
  printf 'step: %s\n' "$(shown "$(header_get "$state" "Current step")")"
  printf 'git: default %s · run base %s\n' "$(shown "$(table_get "$state" "## Code" "Default branch")")" \
    "$(shown "$(table_get "$state" "## Code" "Run base")")"
  awk -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == "## Code"); next }
    insec && /^\|/ {
      if (trim($2) == "Task") { intable = 1; next }
      if (intable && trim($2) !~ /^-+$/)
        printf "code: %s · dev %s · %s · %s · %s..%s\n", trim($2), trim($3), trim($4), trim($5), substr(trim($6), 1, 7), substr(trim($7), 1, 7)
    }
  ' "$state"
  awk -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == "## Gates"); next }
    insec && /^\|/ && trim($2) != "Gate" && trim($2) !~ /^-+$/ {
      v = trim($3); if (v ~ / · /) v = "pending"
      out = out sep trim($2) " " v; sep = " · "
    }
    END { print "gates: " out }
  ' "$state"
  awk -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == "## Rework counters"); next }
    insec && /^\|/ && trim($2) != "Task" && trim($2) !~ /^-+$/ { out = out sep trim($2) " " trim($3); sep = " · " }
    END { print "rework: " out }
  ' "$state"
  echo "budget: $(budget_line "$state")"
  printf 'decisions: %s · learnings: %s\n' "$(table_rows "$state" "## Owner decisions" "#")" \
    "$(table_rows "$state" "## Candidate learnings" "#")"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  new) cmd_new "$@" ;;
  exclude) cmd_exclude "$@" ;;
  worktree) cmd_worktree "$@" ;;
  files) cmd_files "$@" ;;
  active) cmd_active "$@" ;;
  budget) cmd_budget "$@" ;;
  check) cmd_check "$@" ;;
  ack-soft) cmd_ack_soft "$@" ;;
  usage) cmd_usage "$@" ;;
  rework) cmd_rework "$@" ;;
  base) cmd_base "$@" ;;
  prep) cmd_prep "$@" ;;
  after) cmd_after "$@" ;;
  gate) cmd_gate "$@" ;;
  decision) cmd_decision "$@" ;;
  learn) cmd_learn "$@" ;;
  status) cmd_status "$@" ;;
  mark) cmd_mark "$@" ;;
  profile-results) cmd_profile_results "$@" ;;
  *) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 2 ;;
esac
