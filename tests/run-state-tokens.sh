#!/usr/bin/env bash
# run-state-tokens.sh: regression test for token counting in run-state.sh.
#
#   tests/run-state-tokens.sh
#
# Builds a throwaway Claude config dir with a fake Orchestrator session transcript and a fake
# subagent transcript, then checks `run-state.sh usage`:
#   - a subagent transcript counts in full, although every record in it is a sidechain record;
#   - the Orchestrator's transcript skips sidechain records;
#   - a request split over several records (one per content block) counts once;
#   - a session working in another directory (an inherited session id) is not counted.
# Runs once with jq and once with python3 only (jq hidden from PATH).
# Exit code 0 when every check passes. Works with macOS bash 3.2.

set -u
export LC_ALL=C

REPO=$(cd -P "$(dirname "$0")/.." && pwd -P)
RUN_STATE="$REPO/skills/team-handoff/scripts/run-state.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/run-state-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

FAILS=0
check() { # check NAME EXPECTED ACTUAL
  if [ "$2" = "$3" ]; then echo "  ok   $1"
  else echo "  FAIL $1: expected '$2', got '$3'"; FAILS=$((FAILS + 1)); fi
}
field() { printf '%s\n' "$2" | awk -v k="$1:" '$1 == k { print $2; exit }'; }

# One assistant record. rec SIDECHAIN MSG_ID INPUT CACHE_WRITE CACHE_READ OUTPUT
rec() {
  printf '{"type":"assistant","isSidechain":%s,"cwd":"%s","timestamp":"%s","message":{"id":"%s","model":"claude-test","usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"output_tokens":%s}}}\n' \
    "$1" "${CWD:-}" "$NOW" "$2" "$3" "$4" "$5" "$6"
}

run_case() { # run_case LABEL PATH_VALUE
  local label="$1" path="$2" cfg="$TMP/$1/cfg" project="$TMP/$1/project" sid="11111111-2222-3333-4444-555555555555"
  local agent="a0123456789abcdef" out run
  echo "$label"
  mkdir -p "$cfg/projects/p/$sid/subagents" "$project"
  (cd "$project" && git init -q)

  out=$(PATH="$path" CLAUDE_CONFIG_DIR="$cfg" DEV_TEAM_HOME="$REPO" DEV_TEAM_COUNT_SESSION=0 \
        "$RUN_STATE" new "$project" test-run) || { echo "  FAIL run-state new"; FAILS=$((FAILS + 1)); return; }
  run=$(field run_dir "$out")
  NOW=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)

  # Subagent: every record is a sidechain record. msg_a is split over two records (output grows).
  # msg_a: 10 + 1.25*100 + 0.1*1000 + 5*20 = 335.  msg_b: 2 + 5*10 = 52.  Total 387.
  { rec true msg_a 10 100 1000 5
    rec true msg_a 10 100 1000 20
    rec true msg_b 2 0 0 10
  } > "$cfg/projects/p/$sid/subagents/agent-$agent.jsonl"

  CWD="$project"
  # Orchestrator session: msg_o counts (100 + 5*10 = 150); the sidechain record must not.
  { rec false msg_o 100 0 0 10
    rec true msg_side 9999 0 0 9999
  } > "$cfg/projects/p/$sid.jsonl"

  out=$(PATH="$path" CLAUDE_CONFIG_DIR="$cfg" DEV_TEAM_HOME="$REPO" CLAUDE_CODE_SESSION_ID="$sid" \
        "$RUN_STATE" usage "$run" "$agent" developer "implement T1" 0 DONE 2>&1)
  check "subagent tokens (sidechain records count)" 387 "$(field tokens "$out")"
  check "subagent model" claude-test "$(field model "$out")"
  check "subagents total" 387 "$(field subagents "$out")"
  check "orchestrator tokens (sidechain records skipped)" 150 "$(field orchestrator "$out")"
  check "spent" 537 "$(field spent "$out")"

  # A second usage call for the same agent adds only new requests: none here.
  out=$(PATH="$path" CLAUDE_CONFIG_DIR="$cfg" DEV_TEAM_HOME="$REPO" CLAUDE_CODE_SESSION_ID="$sid" \
        "$RUN_STATE" usage "$run" "$agent" developer "implement T1 (resume)" 0 DONE 2>&1)
  check "resume counts nothing twice" 0 "$(field tokens "$out")"
  check "spent unchanged after resume" 537 "$(field spent "$out")"

  # A session id inherited from a session in another directory: warned about, not counted.
  local other="99999999-2222-3333-4444-555555555555"
  mkdir -p "$TMP/$label/elsewhere"
  CWD="$TMP/$label/elsewhere" rec false msg_x 5000 0 0 0 > "$cfg/projects/p/$other.jsonl"
  out=$(PATH="$path" CLAUDE_CONFIG_DIR="$cfg" DEV_TEAM_HOME="$REPO" CLAUDE_CODE_SESSION_ID="$other" \
        "$RUN_STATE" check "$run" 2>&1)
  check "other project's session not counted" 150 "$(field orchestrator "$out")"
  check "other project's session warned about" 1 "$(printf '%s\n' "$out" | grep -c 'not counted')"
}

run_case with-jq "$PATH"

# python3 only: the same PATH, with every directory that holds jq swapped for a copy without it.
NOJQ="$TMP/nojq-bin"
mkdir -p "$NOJQ"
NOJQ_PATH=""
IFS=: read -r -a DIRS <<< "$PATH"
for d in "${DIRS[@]}"; do
  [ -n "$d" ] || continue
  if [ -x "$d/jq" ]; then
    for f in "$d"/*; do
      [ "${f##*/}" = jq ] || [ -e "$NOJQ/${f##*/}" ] || ln -s "$f" "$NOJQ/${f##*/}"
    done
    d="$NOJQ"
  fi
  case ":$NOJQ_PATH:" in *":$d:"*) ;; *) NOJQ_PATH="${NOJQ_PATH:+$NOJQ_PATH:}$d" ;; esac
done
if PATH="$NOJQ_PATH" command -v jq >/dev/null 2>&1; then
  echo "python3-only: could not hide jq from PATH"; FAILS=$((FAILS + 1))
elif ! PATH="$NOJQ_PATH" command -v python3 >/dev/null 2>&1; then
  echo "python3-only: skipped (python3 not found)"
else
  run_case python3-only "$NOJQ_PATH"
fi

if [ "$FAILS" -gt 0 ]; then echo "$FAILS check(s) failed"; exit 1; fi
echo "all checks passed"
