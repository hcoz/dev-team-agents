#!/usr/bin/env bash
# run-state.sh: deterministic bookkeeping for a dev-team run (Orchestrator only).
#
#   run-state.sh new PROJECT SLUG                 Create .team/runs/<run-id>/ with state.md and logs/; fill in
#                                                 Default branch and Run base if the repo has commits.
#   run-state.sh base RUN_DIR                     Fill in Default branch and Run base (after git init).
#   run-state.sh exclude PROJECT                  Keep .claude/worktrees/ out of git status (after git init).
#   run-state.sh files RUN_DIR NAME...            Add run files from templates if missing
#                                                 (requirements design tasks test-report).
#   run-state.sh active PROJECT                   List unfinished runs (active, waiting-for-owner, blocked).
#   run-state.sh budget RUN_DIR SIZE [SOFT HARD]  Set the run's budgets: explicit values, else the profile's
#                                                 Budget overrides, else DEV_TEAM_BUDGET_<SIZE>_SOFT|HARD,
#                                                 else built-in defaults.
#   run-state.sh usage RUN_DIR AGENT_ID AGENT STEP ROUND STATUS
#                                                 Add a usage-log row for one finished agent call, from the
#                                                 subagent transcript; then print the budget check.
#   run-state.sh check RUN_DIR                    Print the budget check.
#
# The Orchestrator's own spend is counted too. Every budget, usage, check and ack-soft call adds the
# new requests of the calling session (CLAUDE_CODE_SESSION_ID) made since the run started, to one
# usage-log row per session. Set DEV_TEAM_COUNT_SESSION=0 to skip this (e.g. when running the script
# by hand from a session that is not the run's Orchestrator).
#   run-state.sh ack-soft RUN_DIR                 Record that the owner chose to continue past the soft budget.
#   run-state.sh rework RUN_DIR TASK [--force]    Start a rework round for TASK if both caps allow it.
#
# Bookkeeping (run-state.sh owns the tables in state.md; each prints one line):
#   run-state.sh prep RUN_DIR STEP [FILE...]      Budget check, create run files, Current step = STEP · running.
#                                                 At level hard it changes nothing: do not launch.
#   run-state.sh after RUN_DIR AGENT_ID AGENT STEP ROUND STATUS [--task T --worktree W --branch B
#                 --base SHA --head SHA]          Usage row (skipped if a repeat), Current step, and the Code
#                                                 row: a developer adds or updates the row for W (head read
#                                                 from W); any other agent updates only W's Head.
#   run-state.sh gate RUN_DIR GATE RESULT [NOTES] GATE 0|1|2|3|1+2|plan. RESULT waiting (Status
#                                                 waiting-for-owner) or approved|changed|changes-requested|
#                                                 aborted|n/a: Gates row, Owner decisions row, Status, and
#                                                 Status: approved in requirements.md / design.md (plan:
#                                                 also stack-decision.md; rows 0-2 "merged into Plan").
#   run-state.sh decision RUN_DIR ASKED_BY QUESTION ANSWER    Owner decisions row.
#   run-state.sh learn RUN_DIR FROM LEARNING      Candidate learnings row.
#   run-state.sh status RUN_DIR                   Compact summary of state.md, for briefs and resume.
#
# Budget check output: "spent: N", "subagents: N", "orchestrator: N", "soft: N", "hard: N",
#   "level: ok|soft|hard". spent = subagents + orchestrator.
#   soft = soft budget reached and not yet acknowledged; hard = hard budget reached.
# Tokens are input-token equivalents: input + 1.25 x cache writes + 0.1 x cache reads + 5 x output,
# summed over every API request in a transcript that was not counted before.
#
# Exit codes: 0 ok, 2 usage or input error, 3 rework cap reached, 4 `after` did not write the Code row
# (head or first-task base mismatch, or no row for the worktree). Works with macOS bash 3.2.
# Needs jq or python3 to count tokens (usage, and the Orchestrator's spend in budget, check, ack-soft).

set -euo pipefail
export LC_ALL=C

CFG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
TEMPLATES="${DEV_TEAM_HOME:-$CFG/dev-team}/templates/team"
TASK_CAP="${DEV_TEAM_REWORK_TASK_CAP:-3}"
RUN_CAP="${DEV_TEAM_REWORK_RUN_CAP:-8}"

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

# Agent worktrees live in .claude/worktrees/: keep them out of git status, locally only
# (.git/info/exclude, not the project's .gitignore). No-op outside a git repo.
exclude_worktrees() {
  local exclude
  exclude=$(cd "$1" && git rev-parse --git-path info/exclude 2>/dev/null) || return 0
  case "$exclude" in /*) ;; *) exclude="$1/$exclude" ;; esac
  mkdir -p "$(dirname "$exclude")"
  grep -qx '/.claude/worktrees/' "$exclude" 2>/dev/null || echo '/.claude/worktrees/' >> "$exclude"
}

cmd_exclude() {
  [ -d "${1:-}" ] || die "usage: exclude PROJECT"
  exclude_worktrees "$1"
  echo "excluded: /.claude/worktrees/"
}

cmd_new() {
  local project="${1:-}" slug="${2:-}"
  [ -d "$project" ] || die "usage: new PROJECT SLUG (PROJECT must exist)"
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

  if [ ! -f "$team/learnings.md" ]; then
    sed "s/<project name>/${project##*/}/g" "$TEMPLATES/learnings.md" > "$team/learnings.md"
  fi
  if ! grep -qx 'runs/' "$team/.gitignore" 2>/dev/null; then
    echo 'runs/' >> "$team/.gitignore"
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

# Older state.md files have only "Spent so far": add the Subagents and Orchestrator rows.
ensure_budget_rows() {
  local state="$1" spent
  if [ -z "$(table_get "$state" "## Budget" "Subagents")" ]; then
    spent=$(num_or_zero "$(table_get "$state" "## Budget" "Spent so far")")
    table_add "$state" "## Budget" "" "| Subagents | $spent |" "Soft budget acknowledged"
  fi
  if [ -z "$(table_get "$state" "## Budget" "Orchestrator")" ]; then
    table_add "$state" "## Budget" "" "| Orchestrator | 0 |" "Soft budget acknowledged"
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

budget_check() {
  local state="$1" spent sub orch soft hard ack level=ok
  spent=$(num_or_zero "$(table_get "$state" "## Budget" "Spent so far")")
  sub=$(num_or_zero "$(table_get "$state" "## Budget" "Subagents")")
  orch=$(num_or_zero "$(table_get "$state" "## Budget" "Orchestrator")")
  soft=$(table_get "$state" "## Budget" "Soft budget")
  hard=$(table_get "$state" "## Budget" "Hard budget")
  ack=$(table_get "$state" "## Budget" "Soft budget acknowledged")
  echo "spent: $spent"; echo "subagents: $sub"; echo "orchestrator: $orch"
  if ! is_number "$soft" || ! is_number "$hard"; then
    echo "soft: unset"; echo "hard: unset"; echo "level: unset"
    return
  fi
  if [ "$spent" -ge "$hard" ]; then level=hard
  elif [ "$spent" -ge "$soft" ] && [ "$ack" != yes ]; then level=soft
  fi
  echo "soft: $soft"; echo "hard: $hard"; echo "level: $level"
}

# count_new KIND TRANSCRIPT SEEN_FILE SINCE: sum the requests in TRANSCRIPT that SEEN_FILE does not
# list and that started at or after epoch SINCE, and add their ids to SEEN_FILE. KIND is session or
# subagent (see transcript_requests).
# Prints: tokens <TAB> duration <TAB> model <TAB> requests.
count_new() {
  touch "$3"
  transcript_requests "$1" "$2" | awk -F'\t' -v seen="$3" -v since="${4:-0}" '
    BEGIN { while ((getline l < seen) > 0) done[l] = 1; close(seen) }
    !($1 in done) && $3 >= since {
      n++; model = $2
      if (t0 == "" || $3 < t0) t0 = $3
      if ($4 > t1) t1 = $4
      tok += $5 + 1.25 * $6 + 0.1 * $7 + 5 * $8
      print $1 >> seen
    }
    END {
      d = (n ? t1 - t0 : 0)
      printf "%d\t%dm%02ds\t%s\t%d\n", tok + 0.5, int(d / 60), d % 60, (model == "" ? "?" : model), n + 0
    }'
}

# Count the calling session's (the Orchestrator's) new requests since the run started, into one
# usage-log row per session and the Budget's Orchestrator row. Warns once per session if it cannot.
sync_orchestrator() {
  local run="$1" state="$2" sid="${CLAUDE_CODE_SESSION_ID:-}" transcript="" f since result tokens model n
  [ "${DEV_TEAM_COUNT_SESSION:-1}" != 0 ] || return 0
  mkdir -p "$run/.usage"
  if [ -z "$sid" ]; then
    if [ ! -f "$run/.usage/no-session.warned" ]; then
      echo "warning: CLAUDE_CODE_SESSION_ID is not set; the Orchestrator's own spend is not counted" >&2
      touch "$run/.usage/no-session.warned"
    fi
    return 0
  fi
  case "$sid" in *[!A-Za-z0-9_-]*) echo "warning: bad session id; Orchestrator spend not counted" >&2; return 0 ;; esac
  for f in "$CFG"/projects/*/"$sid".jsonl; do
    [ -f "$f" ] && transcript="$f"
  done
  if [ -z "$transcript" ]; then
    if [ ! -f "$run/.usage/$sid.warned" ]; then
      echo "warning: no transcript for session $sid under $CFG/projects; Orchestrator spend not counted" >&2
      touch "$run/.usage/$sid.warned"
    fi
    return 0
  fi
  since=$(num_or_zero "$(cat "$run/.usage/started" 2>/dev/null || true)")
  # One seen file for all sessions: a resumed or forked session repeats the earlier message ids.
  result=$(count_new session "$transcript" "$run/.usage/orchestrator.seen" "$since")
  tokens=$(printf '%s' "$result" | cut -f1)
  model=$(printf '%s' "$result" | cut -f3)
  n=$(printf '%s' "$result" | cut -f4)
  [ "$n" -gt 0 ] || return 0

  local short="${sid:0:8}" old row
  old=$(log_get "$state" orchestrator "$short")
  if is_number "$old"; then
    row="| $(log_row_number "$state" "$short") | $(date +%H:%M) | orchestrator | $short | own turns (session) | $model | $((old + tokens)) | — | — | session |"
    log_set "$state" orchestrator "$short" "$row"
  else
    row="| $(( $(table_rows "$state" "## Usage log" "#") + 1 )) | $(date +%H:%M) | orchestrator | $short | own turns (session) | $model | $tokens | — | — | session |"
    table_add "$state" "## Usage log" "#" "$row"
  fi
  add_spend "$state" Orchestrator "$tokens"
}

# Print the # cell of the Orchestrator's usage-log row for session SHORT.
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
  local run="${1:-}" size="${2:-}" soft="${3:-}" hard="${4:-}" state
  state=$(state_of "$run")
  case "$size" in S|M|L) ;; *) die "usage: budget RUN_DIR S|M|L [SOFT HARD]" ;; esac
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

# transcript_requests KIND TRANSCRIPT: print one TSV line per API request: message id, model, first
# epoch, last epoch, in, cache write, cache read, out. Transcripts repeat a request once per content
# block, so group by message id.
# KIND session: the Orchestrator's own transcript; sidechain records are skipped, so subagent work
#   is not counted twice if a transcript holds any.
# KIND subagent: a subagent's own transcript (.../subagents/agent-<id>.jsonl), where every record is
#   a sidechain record, so all of them count.
transcript_requests() {
  case "$1" in session|subagent) ;; *) die "transcript_requests: bad kind '$1'" ;; esac
  if command -v jq >/dev/null 2>&1; then
    jq -rs --arg kind "$1" '
      def epoch: sub("\\.[0-9]+"; "") | sub("Z$"; "Z") | fromdateiso8601;
      [ .[] | select(.type == "assistant" and ($kind == "subagent" or .isSidechain != true)
                     and .message.id != null and .message.usage != null) ]
      | group_by(.message.id)[]
      | [ .[0].message.id,
          (.[-1].message.model // "?"),
          (map(.timestamp | epoch) | min),
          (map(.timestamp | epoch) | max),
          (.[-1].message.usage.input_tokens // 0),
          (.[-1].message.usage.cache_creation_input_tokens // 0),
          (.[-1].message.usage.cache_read_input_tokens // 0),
          (map(.message.usage.output_tokens // 0) | max) ]
      | @tsv' "$2"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -I - "$1" "$2" <<'PY'
import json, sys
from datetime import datetime
kind = sys.argv[1]
reqs = {}
order = []
for line in open(sys.argv[2], encoding="utf-8"):
    try:
        d = json.loads(line)
    except ValueError:
        continue
    m = d.get("message") or {}
    if d.get("type") != "assistant" or (kind != "subagent" and d.get("isSidechain")) \
            or not m.get("id") or not m.get("usage"):
        continue
    ts = datetime.fromisoformat(d["timestamp"].replace("Z", "+00:00")).timestamp()
    r = reqs.get(m["id"])
    if r is None:
        r = reqs[m["id"]] = {"t0": ts, "t1": ts, "out": 0}
        order.append(m["id"])
    u = m["usage"]
    r.update(model=m.get("model") or "?", t1=max(r["t1"], ts), t0=min(r["t0"], ts),
             inp=u.get("input_tokens") or 0, cw=u.get("cache_creation_input_tokens") or 0,
             cr=u.get("cache_read_input_tokens") or 0, out=max(r["out"], u.get("output_tokens") or 0))
for i in order:
    r = reqs[i]
    print("\t".join(str(x) for x in (i, r["model"], int(r["t0"]), int(r["t1"]), r["inp"], r["cw"], r["cr"], r["out"])))
PY
  else
    die "usage needs jq or python3"
  fi
}

# log_agent_usage RUN STATE ID AGENT STEP ROUND STATUS DEDUPE: add a usage-log row for one agent call,
# counted from the subagent transcript, and count the Orchestrator's new requests. With DEDUPE=1 the
# row is skipped when nothing new was counted and the same agent, step and status are already logged
# (a repeated `after`). Sets U_TOKENS, U_DURATION, U_MODEL, U_LOGGED (yes|no).
log_agent_usage() {
  local run="$1" state="$2" id="$3" agent="$4" step="$5" round="$6" status="$7" dedupe="$8"
  case "$id" in ''|*[!A-Za-z0-9_-]*) die "bad agent id: $id" ;; esac
  [ -n "$round" ] || round=0

  local transcript="" f
  for f in "$CFG"/projects/*/*/subagents/agent-"$id".jsonl; do
    [ -f "$f" ] && transcript="$f"
  done

  U_TOKENS="?"; U_DURATION="?"; U_MODEL="?"; U_LOGGED=yes
  mkdir -p "$run/.usage"
  ensure_budget_rows "$state"
  if [ -n "$transcript" ]; then
    local result
    result=$(count_new subagent "$transcript" "$run/.usage/$id.seen" 0)
    U_TOKENS=$(printf '%s' "$result" | cut -f1)
    U_DURATION=$(printf '%s' "$result" | cut -f2)
    U_MODEL=$(printf '%s' "$result" | cut -f3)
  else
    echo "warning: no transcript found for agent $id under $CFG/projects; tokens not counted" >&2
  fi

  if [ "$dedupe" = 1 ] && { [ "$U_TOKENS" = 0 ] || [ "$U_TOKENS" = "?" ]; } && \
     [ -n "$(log_find "$state" "$id" "$(cell "$step")" "$status")" ]; then
    U_LOGGED=no
  else
    local n
    n=$(( $(table_rows "$state" "## Usage log" "#") + 1 ))
    table_add "$state" "## Usage log" "#" \
      "| $n | $(date +%H:%M) | $agent | $id | $(cell "$step") | $U_MODEL | $U_TOKENS | $U_DURATION | $round | $status |"
    is_number "$U_TOKENS" && add_spend "$state" Subagents "$U_TOKENS"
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

# budget_line STATE: the budget check on one line.
budget_line() {
  budget_check "$1" | awk -F': ' '
    { v[$1] = $2 }
    END { printf "spent: %s (subagents %s, orchestrator %s) · soft: %s · hard: %s · level: %s", \
          v["spent"], v["subagents"], v["orchestrator"], v["soft"], v["hard"], v["level"] }'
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
  local run="${1:-}" step="${2:-}" state level name created="" existing=""
  state=$(state_of "$run")
  [ -n "$step" ] || die "usage: prep RUN_DIR STEP [FILE...]"
  shift 2
  for name in "$@"; do
    case "$name" in
      requirements|design|tasks|test-report) ;;
      *) die "unknown run file: $name (requirements, design, tasks, test-report)" ;;
    esac
  done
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
  printf 'prep: %s · files: created [%s ] existing [%s ] · %s\n' \
    "$(cell "$step")" "$created" "$existing" "$(budget_line "$state")"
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

  local rc=0 runbase
  if [ -n "$wt" ]; then
    if [ -n "$reported" ] && [ "$reported" != "$head" ] && [ "${head#"$reported"}" = "$head" ]; then
      code="head-mismatch (reported $reported, worktree $head; row not written)"; rc=4
    elif [ "$agent" = developer ]; then
      runbase=$(table_get "$state" "## Code" "Run base")
      if [ "$(table_rows "$state" "## Code" "Task")" = 0 ] && [ -z "$(row_get "$state" "## Code" 3 "$wt" 3)" ] && \
         [ "$base" != "$runbase" ] && [ "${runbase#"$base"}" = "$runbase" ]; then
        code="base-mismatch (first task base $base, run base $runbase; row not written)"; rc=4
      else
        local row="| $(cell "$task") | $id | $wt | $(cell "$branch") | $base | $head |"
        if [ -n "$(row_get "$state" "## Code" 3 "$wt" 3)" ]; then row_put "$state" "## Code" 3 "$wt" "$row"
        else table_add "$state" "## Code" "Task" "$row"; fi
        code="$task head ${head:0:7}"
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

  local logged=""
  [ "$U_LOGGED" = yes ] || logged=" (already logged)"
  echo "after: tokens: $U_TOKENS$logged · duration: $U_DURATION · model: $U_MODEL · code: $code · $(budget_line "$state")"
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
  local run="${1:-}" gate="${2:-}" result="${3:-}" notes="${4:-}" state today rows key docs="" doc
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
  fi
  echo "gate: $gate $result · status: $(header_get "$state" Status) · approved docs: [${docs} ]"
}

cmd_decision() {
  local run="${1:-}" by="${2:-}" q="${3:-}" a="${4:-}" state n
  state=$(state_of "$run")
  [ -n "$by" ] && [ -n "$q" ] && [ -n "$a" ] || die "usage: decision RUN_DIR ASKED_BY QUESTION ANSWER"
  if [ -n "$(row_get "$state" "## Owner decisions" 3 "$(cell "$q")" 4 | grep -Fx -- "$(cell "$a")")" ] && \
     [ "$(row_get "$state" "## Owner decisions" 3 "$(cell "$q")" 2)" = "$(cell "$by")" ]; then
    echo "decision: already recorded"; return 0
  fi
  n=$(( $(table_rows "$state" "## Owner decisions" "#") + 1 ))
  table_add "$state" "## Owner decisions" "#" "| $n | $(cell "$by") | $(cell "$q") | $(cell "$a") |"
  echo "decision: #$n"
}

cmd_learn() {
  local run="${1:-}" from="${2:-}" text="${3:-}" state n
  state=$(state_of "$run")
  [ -n "$from" ] && [ -n "$text" ] || die "usage: learn RUN_DIR FROM LEARNING"
  if [ "$(row_get "$state" "## Candidate learnings" 3 "$(cell "$text")" 2)" = "$(cell "$from")" ]; then
    echo "learning: already recorded"; return 0
  fi
  n=$(( $(table_rows "$state" "## Candidate learnings" "#") + 1 ))
  table_add "$state" "## Candidate learnings" "#" "| $n | $(cell "$from") | $(cell "$text") | |"
  echo "learning: #$n"
}

cmd_status() {
  local run="${1:-}" state
  state=$(state_of "$run")
  refresh "$run" "$state"
  printf 'run: %s · mode: %s · size: %s · milestone: %s · status: %s\n' \
    "$(header_get "$state" "Run ID")" "$(header_get "$state" Mode)" "$(header_get "$state" Size)" \
    "$(header_get "$state" Milestone)" "$(header_get "$state" Status)"
  printf 'request: %s\n' "$(header_get "$state" Request)"
  printf 'step: %s\n' "$(header_get "$state" "Current step")"
  printf 'git: default %s · run base %s\n' "$(table_get "$state" "## Code" "Default branch")" \
    "$(table_get "$state" "## Code" "Run base")"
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
    insec && /^\|/ && trim($2) != "Gate" && trim($2) !~ /^-+$/ { out = out sep trim($2) " " trim($3); sep = " · " }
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
  *) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 2 ;;
esac
