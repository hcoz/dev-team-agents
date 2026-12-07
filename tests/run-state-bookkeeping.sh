#!/usr/bin/env bash
# run-state-bookkeeping.sh: regression test for the state.md bookkeeping commands in run-state.sh
# (base, prep, after, gate, decision, learn, status).
#
#   tests/run-state-bookkeeping.sh
#
# Builds a throwaway Claude config dir and a git project with a Developer worktree, creates a run from
# the real templates, and checks each command on it: one row per fact, idempotent repeats, a bad
# worktree path, a head mismatch, a first-task base mismatch, the hard-budget stop, the status
# summary after a full sequence, and the Plan gate of greenfield M.
# Exit code 0 when every check passes. Works with macOS bash 3.2.

set -u
export LC_ALL=C

REPO=$(cd -P "$(dirname "$0")/.." && pwd -P)
RUN_STATE="$REPO/skills/team-handoff/scripts/run-state.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/run-state-bk.XXXXXX")
TMP=$(cd -P "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT

FAILS=0
check() { # check NAME EXPECTED ACTUAL
  if [ "$2" = "$3" ]; then echo "  ok   $1"
  else echo "  FAIL $1: expected '$2', got '$3'"; FAILS=$((FAILS + 1)); fi
}
contains() { # contains NAME NEEDLE HAYSTACK
  case "$3" in *"$2"*) echo "  ok   $1" ;; *) echo "  FAIL $1: '$2' not in: $3"; FAILS=$((FAILS + 1)) ;; esac
}
# One-line output: "key: value · key: value". Print the value of KEY.
f1() { printf '%s\n' "$2" | awk -v k="$1: " '{ n = split($0, a, " · "); for (i = 1; i <= n; i++) { p = index(a[i], k); if (p) { print substr(a[i], p + length(k)); exit } } }'; }
# Data rows of the table under SECTION whose first header cell is HEADER.
rows() {
  awk -v sec="$2" -v hdr="$3" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == sec); intable = 0; next }
    !insec { next }
    /^\|/ { if (!intable) { intable = 1; target = (trim($2) == hdr); skip = 2 } if (target) { if (skip > 0) skip--; else n++ } next }
    { intable = 0 }
    END { print n + 0 }' "$1"
}
cellof() { # cellof FILE SECTION FIRST_CELL COL
  awk -v sec="$2" -v key="$3" -v col="$(( $4 + 1 ))" -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { insec = ($0 == sec); next }
    insec && /^\|/ && trim($2) == key { print trim($col); exit }' "$1"
}
header() { awk -v key="$2" -F'|' '/^## / { exit } { gsub(/^[ \t]+|[ \t]+$/, "", $2); gsub(/^[ \t]+|[ \t]+$/, "", $3) } $2 == key { print $3; exit }' "$1"; }

CFG="$TMP/cfg"; PROJECT="$TMP/project"; SID="11111111-2222-3333-4444-555555555555"
DEV="a0123456789abcdef"; TESTER="b0123456789abcdef"
mkdir -p "$CFG/projects/p/$SID/subagents" "$PROJECT"
rs() { CLAUDE_CONFIG_DIR="$CFG" DEV_TEAM_HOME="$REPO" DEV_TEAM_COUNT_SESSION=0 "$RUN_STATE" "$@"; }
gitq() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }

(cd "$PROJECT" && git init -q -b main && echo one > a.txt && git add a.txt && gitq commit -q -m init)
BASE_SHA=$(cd "$PROJECT" && git rev-parse HEAD)

NOW=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
rec() { printf '{"type":"assistant","isSidechain":true,"timestamp":"%s","message":{"id":"%s","model":"claude-test","usage":{"input_tokens":%s,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":%s}}}\n' "$NOW" "$1" "$2" "$3"; }
rec msg_d 100 10 > "$CFG/projects/p/$SID/subagents/agent-$DEV.jsonl"      # 100 + 5*10 = 150
rec msg_t 20 2 > "$CFG/projects/p/$SID/subagents/agent-$TESTER.jsonl"     # 20 + 5*2 = 30

echo "new and base"
out=$(rs new "$PROJECT" bookkeeping)
RUN=$(printf '%s\n' "$out" | awk '$1 == "run_dir:" { print $2 }')
STATE="$RUN/state.md"
check "new fills Run base" "$BASE_SHA" "$(cellof "$STATE" "## Code" "Run base" 2)"
check "new fills Default branch" main "$(cellof "$STATE" "## Code" "Default branch" 2)"
out=$(rs base "$RUN")
check "base reports the branch and head" "base: main $BASE_SHA" "$out"

echo "prep"
rs budget "$RUN" M >/dev/null
out=$(rs prep "$RUN" "implement T1" requirements design tasks)
check "prep level" ok "$(f1 level "$out")"
contains "prep creates the files" "created [ requirements design tasks ]" "$out"
check "prep sets Current step" "implement T1 · running" "$(header "$STATE" "Current step")"
out=$(rs prep "$RUN" "implement T1" design)
contains "prep is idempotent" "created [ ] existing [ design ]" "$out"
out=$(rs prep "$RUN" "x" bogus 2>&1); rc=$?
check "prep rejects an unknown file" 2 "$rc"

echo "after: developer"
WT="$PROJECT/.claude/worktrees/t1"
(cd "$PROJECT" && git worktree add -q -b dev-team/t1 "$WT" && cd "$WT" && echo two >> a.txt && gitq commit -q -am t1)
HEAD1=$(cd "$WT" && git rev-parse HEAD)
out=$(rs after "$RUN" "$DEV" developer "implement T1" 0 DONE --task T1 --worktree "$WT" --base "$BASE_SHA")
check "developer tokens" 150 "$(f1 tokens "$out")"
check "code row written" "T1 head ${HEAD1:0:7}" "$(f1 code "$out")"
check "one Code row" 1 "$(rows "$STATE" "## Code" "Task")"
check "branch read from the worktree" dev-team/t1 "$(cellof "$STATE" "## Code" T1 4)"
check "head read from the worktree" "$HEAD1" "$(cellof "$STATE" "## Code" T1 6)"
check "Current step after" "implement T1 · developer $DEV DONE" "$(header "$STATE" "Current step")"
check "one usage row" 1 "$(rows "$STATE" "## Usage log" "#")"

out=$(rs after "$RUN" "$DEV" developer "implement T1" 0 DONE --task T1 --worktree "$WT" --base "$BASE_SHA")
contains "repeat is reported" "(already logged)" "$out"
check "repeat adds no usage row" 1 "$(rows "$STATE" "## Usage log" "#")"
check "repeat adds no Code row" 1 "$(rows "$STATE" "## Code" "Task")"
check "spent counted once" 150 "$(cellof "$STATE" "## Budget" "Spent so far" 2)"

out=$(rs after "$RUN" "$DEV" developer "implement T1" 0 DONE --task T1 --worktree "$TMP/nope" --base "$BASE_SHA" 2>&1); rc=$?
check "bad worktree path exits 2" 2 "$rc"
check "bad worktree path writes nothing" 1 "$(rows "$STATE" "## Usage log" "#")"

out=$(rs after "$RUN" "$DEV" developer "rework T1 r1" 1 DONE --task T1 --worktree "$WT" --base "$BASE_SHA" --head deadbeef); rc=$?
check "head mismatch exits 4" 4 "$rc"
contains "head mismatch is reported" "head-mismatch" "$out"
check "head mismatch keeps the old head" "$HEAD1" "$(cellof "$STATE" "## Code" T1 6)"

echo "after: tester updates the head"
(cd "$WT" && echo test > t.txt && git add t.txt && gitq commit -q -m test)
HEAD2=$(cd "$WT" && git rev-parse HEAD)
out=$(rs after "$RUN" "$TESTER" tester "targeted T1 round 0" 0 DONE --worktree "$WT" --head "${HEAD2:0:7}")
check "tester head update" "T1 head ${HEAD1:0:7} -> ${HEAD2:0:7}" "$(f1 code "$out")"
check "tester keeps the developer ID" "$DEV" "$(cellof "$STATE" "## Code" T1 2)"
check "tester tokens" 30 "$(f1 tokens "$out")"
check "spent" 180 "$(cellof "$STATE" "## Budget" "Spent so far" 2)"
mkdir -p "$TMP/other" && (cd "$TMP/other" && git init -q && echo x > x && git add x && gitq commit -q -m x)
out=$(rs after "$RUN" "$TESTER" tester "targeted T9" 0 DONE --worktree "$TMP/other"); rc=$?
check "tester on an unknown worktree exits 4" 4 "$rc"

echo "gate"
out=$(rs gate "$RUN" 1+2 waiting)
check "gate waiting sets Status" waiting-for-owner "$(header "$STATE" Status)"
check "gate waiting sets Current step" "gate 1+2" "$(header "$STATE" "Current step")"
out=$(rs gate "$RUN" 1+2 approved "scope ok | no auth")
check "gate 1 row" approved "$(cellof "$STATE" "## Gates" "1 Requirements" 2)"
check "gate 2 row" "merged into 1" "$(cellof "$STATE" "## Gates" "2 Design" 2)"
check "gate sets Status active" active "$(header "$STATE" Status)"
check "requirements approved" "Status: approved" "$(grep '^Status:' "$RUN/requirements.md")"
check "design approved" "Status: approved" "$(grep '^Status:' "$RUN/design.md")"
check "pipe in notes is escaped" 'scope ok \| no auth' "$(grep -o 'scope ok .| no auth' "$STATE" | head -1)"
check "gate adds an Owner decisions row" 1 "$(rows "$STATE" "## Owner decisions" "#")"
out=$(rs gate "$RUN" 5 approved 2>&1); rc=$?
check "unknown gate exits 2" 2 "$rc"

echo "decision and learn"
rs decision "$RUN" architect "Store in localStorage?" "yes" >/dev/null
out=$(rs decision "$RUN" architect "Store in localStorage?" "yes")
check "repeated decision is skipped" "decision: already recorded" "$out"
check "decision rows" 2 "$(rows "$STATE" "## Owner decisions" "#")"
rs learn "$RUN" developer "Vitest needs --run in CI" >/dev/null
out=$(rs learn "$RUN" developer "Vitest needs --run in CI")
check "repeated learning is skipped" "learning: already recorded" "$out"
check "learning rows" 1 "$(rows "$STATE" "## Candidate learnings" "#")"

echo "status"
out=$(rs status "$RUN")
contains "status: code row" "code: T1 · dev $DEV · $WT · dev-team/t1 · ${BASE_SHA:0:7}..${HEAD2:0:7}" "$out"
contains "status: gates" "1 Requirements approved · 2 Design merged into 1" "$out"
contains "status: budget" "spent: 180 (subagents 180, orchestrator 0) · soft: 1800000 · hard: 3600000 · level: ok" "$out"
contains "status: counts" "decisions: 2 · learnings: 1" "$out"

echo "hard budget"
rs budget "$RUN" M 10 100 >/dev/null
out=$(rs prep "$RUN" "implement T2" test-report)
contains "prep stops at hard" "prep: not started (hard budget)" "$out"
check "hard: Current step unchanged" "gate 1+2" "$(header "$STATE" "Current step")"
check "hard: no file created" no "$([ -f "$RUN/test-report.md" ] && echo yes || echo no)"

echo "first-task base mismatch"
out=$(rs new "$PROJECT" second)
RUN2=$(printf '%s\n' "$out" | awk '$1 == "run_dir:" { print $2 }')
out=$(rs after "$RUN2" "$DEV" developer "implement T1" 0 DONE --task T1 --worktree "$WT" --base "$HEAD1"); rc=$?
check "base mismatch exits 4" 4 "$rc"
contains "base mismatch is reported" "base-mismatch" "$out"
check "base mismatch writes no Code row" 0 "$(rows "$RUN2/state.md" "## Code" "Task")"

echo "gate plan (greenfield M)"
sed "s/<project name>/project/g" "$REPO/templates/team/stack-decision.md" > "$PROJECT/.team/stack-decision.md"
rs files "$RUN2" requirements design >/dev/null
out=$(rs gate "$RUN2" plan changed "use alternative B")
contains "plan approves all three documents" "approved docs: [ requirements.md design.md stack-decision.md ]" "$out"
check "Plan row added" changed "$(cellof "$RUN2/state.md" "## Gates" "Plan" 2)"
check "Plan row notes" "use alternative B" "$(cellof "$RUN2/state.md" "## Gates" "Plan" 4)"
check "gate 0 merged into Plan" "merged into Plan" "$(cellof "$RUN2/state.md" "## Gates" "0 Stack" 2)"
check "gate 2 merged into Plan" "merged into Plan" "$(cellof "$RUN2/state.md" "## Gates" "2 Design" 2)"
check "gate 3 still pending" pending "$(cellof "$RUN2/state.md" "## Gates" "3 Merge" 2)"
check "stack decision approved" "| Status | approved |" "$(grep -m1 '^| Status |' "$PROJECT/.team/stack-decision.md")"

if [ "$FAILS" -gt 0 ]; then echo "$FAILS check(s) failed"; exit 1; fi
echo "all checks passed"
