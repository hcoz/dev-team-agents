#!/usr/bin/env bash
# run-state-tokens.sh: regression test for OpenCode usage/cost counting in run-state.sh.
#
#   tests/run-state-tokens.sh
#
# Uses a mock DEV_TEAM_EXPORT_CMD serving OpenCode `opencode session export <id>` JSON fixtures and checks:
#   - subagent token weighting (input + 1.25*cache_write + 0.1*cache_read + 5*(output + reasoning));
#   - USD cost accumulation across subagents and the Orchestrator;
#   - providerID/modelID formatting (without duplicating a provider prefix);
#   - ignoring user messages and zero-token in-flight assistant messages;
#   - Orchestrator session spend via DEV_TEAM_SESSION_ID (only messages at/after run start);
#   - resume deduplication (existing messages never counted twice; new messages counted incrementally);
#   - DEV_TEAM_CACHE_INCLUDED_IN_INPUT=1 avoids double-counting cached input tokens;
#   - a session exported from another directory is warned about and not counted.
# Runs once with jq and once with python3 only (jq hidden from PATH).
# Exit code 0 when every check passes. Works with macOS bash 3.2.

set -u
export LC_ALL=C

REPO=$(cd -P "$(dirname "$0")/.." && pwd -P)
RUN_STATE="$REPO/skills/team-handoff/scripts/run-state.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/run-state-test.XXXXXX")
TMP=$(cd -P "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT

FAILS=0
check() { # check NAME EXPECTED ACTUAL
  if [ "$2" = "$3" ]; then echo "  ok   $1"
  else echo "  FAIL $1: expected '$2', got '$3'"; FAILS=$((FAILS + 1)); fi
}
field() { printf '%s\n' "$2" | awk -v k="$1:" '$1 == k { print $2; exit }'; }

run_case() { # run_case LABEL PATH_VALUE
  local label="$1" path="$2" expdir="$TMP/$1/exports" project="$TMP/$1/project"
  local sid="ses_orch_111122223333" agent="ses_dev_a0123456789ab"
  local mock="$TMP/$1/mock-export.sh" out run now_ms old_ms
  echo "$label"
  mkdir -p "$expdir" "$project"
  (cd "$project" && git init -q)

  cat > "$mock" <<MOCK
#!/usr/bin/env bash
f="$expdir/\$1.json"
[ -f "\$f" ] || exit 1
cat "\$f"
MOCK
  chmod +x "$mock"

  out=$(PATH="$path" DEV_TEAM_HOME="$REPO" DEV_TEAM_EXPORT_CMD="$mock" DEV_TEAM_COUNT_SESSION=0 \
        "$RUN_STATE" new "$project" test-run) || { echo "  FAIL run-state new"; FAILS=$((FAILS + 1)); return; }
  run=$(field run_dir "$out")
  now_ms=$(( $(date +%s) * 1000 + 500 ))
  old_ms=$(( now_ms - 600000 ))

  # Subagent export:
  # - user message: ignored
  # - msg_inflight: 0 tokens & 0 cost -> ignored (not recorded in .seen)
  # - msg_a: input=10, cache.write=100, cache.read=1000, output=20, reasoning=10, cost=0.0125
  #          weighted = 10 + 1.25*100 + 0.1*1000 + 5*(20+10) = 10 + 125 + 100 + 150 = 385
  # - msg_b: input=2, output=10, reasoning=0, cost=0.0025
  #          weighted = 2 + 5*10 = 52
  # Total subagent tokens = 437, cost = 0.0150, duration = 65s -> 1m05s
  cat > "$expdir/$agent.json" <<JSON
{
  "info": { "id": "$agent", "directory": "$project" },
  "messages": [
    { "info": { "id": "msg_u1", "role": "user", "time": { "created": $now_ms } } },
    { "info": { "id": "msg_inflight", "role": "assistant", "providerID": "google", "modelID": "gemini-2.5-pro",
                "time": { "created": $now_ms }, "tokens": { "input": 0, "output": 0, "reasoning": 0, "cache": { "read": 0, "write": 0 } }, "cost": 0 } },
    { "info": { "id": "msg_a", "role": "assistant", "providerID": "google", "modelID": "gemini-2.5-pro",
                "time": { "created": $now_ms, "completed": $((now_ms + 30000)) },
                "tokens": { "input": 10, "output": 20, "reasoning": 10, "cache": { "read": 1000, "write": 100 } }, "cost": 0.0125 } },
    { "info": { "id": "msg_b", "role": "assistant", "providerID": "google", "modelID": "gemini-2.5-pro",
                "time": { "created": $((now_ms + 35000)), "completed": $((now_ms + 65000)) },
                "tokens": { "input": 2, "output": 10, "reasoning": 0, "cache": { "read": 0, "write": 0 } }, "cost": 0.0025 } }
  ]
}
JSON

  # Orchestrator export:
  # - msg_old: created before run started -> skipped
  # - msg_o1: input=100, output=10, reasoning=4, cost=0.0050 -> 100 + 5*(10+4) = 170
  # Note modelID already starts with providerID/ -> no duplicate prefix.
  cat > "$expdir/$sid.json" <<JSON
{
  "info": { "id": "$sid", "directory": "$project" },
  "messages": [
    { "info": { "id": "msg_old", "role": "assistant", "providerID": "deepseek", "modelID": "deepseek/deepseek-chat",
                "time": { "created": $old_ms, "completed": $((old_ms + 1000)) },
                "tokens": { "input": 9000, "output": 500 }, "cost": 1.0 } },
    { "info": { "id": "msg_o1", "role": "assistant", "providerID": "deepseek", "modelID": "deepseek/deepseek-chat",
                "time": { "created": $now_ms, "completed": $((now_ms + 2000)) },
                "tokens": { "input": 100, "output": 10, "reasoning": 4, "cache": { "read": 0, "write": 0 } }, "cost": 0.005 } }
  ]
}
JSON

  out=$(PATH="$path" DEV_TEAM_HOME="$REPO" DEV_TEAM_EXPORT_CMD="$mock" DEV_TEAM_SESSION_ID="$sid" \
        "$RUN_STATE" usage "$run" "$agent" developer "implement T1" 0 DONE 2>&1)
  check "subagent tokens (with reasoning)" 437 "$(field tokens "$out")"
  check "subagent duration" 1m05s "$(field duration "$out")"
  check "subagent model (provider/model)" google/gemini-2.5-pro "$(field model "$out")"
  check "subagents total" 437 "$(field subagents "$out")"
  check "orchestrator tokens (old msg skipped)" 170 "$(field orchestrator "$out")"
  check "spent" 607 "$(field spent "$out")"
  check "total cost (USD)" 0.0200 "$(field cost "$(printf '%s\n' "$out" | tail -n +5)")"
  check "orchestrator model no duplicate prefix" 1 "$(grep -c '| deepseek/deepseek-chat |' "$run/state.md")"

  # A second usage call for the same agent adds nothing when no new messages exist.
  out=$(PATH="$path" DEV_TEAM_HOME="$REPO" DEV_TEAM_EXPORT_CMD="$mock" DEV_TEAM_SESSION_ID="$sid" \
        "$RUN_STATE" usage "$run" "$agent" developer "implement T1 (resume)" 0 DONE 2>&1)
  check "resume counts nothing twice" 0 "$(field tokens "$out")"
  check "spent unchanged after resume" 607 "$(field spent "$out")"

  # Now msg_inflight finishes with real tokens: because it wasn't prematurely marked seen, it counts now!
  cat > "$expdir/$agent.json" <<JSON
{
  "info": { "id": "$agent", "directory": "$project" },
  "messages": [
    { "info": { "id": "msg_inflight", "role": "assistant", "providerID": "google", "modelID": "gemini-2.5-pro",
                "time": { "created": $now_ms, "completed": $((now_ms + 5000)) },
                "tokens": { "input": 50, "output": 10, "reasoning": 0, "cache": { "read": 0, "write": 0 } }, "cost": 0.003 } },
    { "info": { "id": "msg_a", "role": "assistant", "providerID": "google", "modelID": "gemini-2.5-pro",
                "time": { "created": $now_ms, "completed": $((now_ms + 30000)) },
                "tokens": { "input": 10, "output": 20, "reasoning": 10, "cache": { "read": 1000, "write": 100 } }, "cost": 0.0125 } },
    { "info": { "id": "msg_b", "role": "assistant", "providerID": "google", "modelID": "gemini-2.5-pro",
                "time": { "created": $((now_ms + 35000)), "completed": $((now_ms + 65000)) },
                "tokens": { "input": 2, "output": 10, "reasoning": 0, "cache": { "read": 0, "write": 0 } }, "cost": 0.0025 } }
  ]
}
JSON
  out=$(PATH="$path" DEV_TEAM_HOME="$REPO" DEV_TEAM_EXPORT_CMD="$mock" DEV_TEAM_SESSION_ID="$sid" \
        "$RUN_STATE" usage "$run" "$agent" developer "implement T1 (completed)" 0 DONE 2>&1)
  check "formerly in-flight message counts once finished" 100 "$(field tokens "$out")"
  check "spent after incremental message" 707 "$(field spent "$out")"
  check "cost after incremental message" 0.0230 "$(field cost "$(printf '%s\n' "$out" | tail -n +5)")"

  # DEV_TEAM_CACHE_INCLUDED_IN_INPUT=1: input=1200 includes cache.read=1000 -> non-cached=200.
  # Weighted: 200 + 0.1*1000 + 5*10 = 200 + 100 + 50 = 350 (instead of 1350).
  local agent2="ses_cache_provider"
  cat > "$expdir/$agent2.json" <<JSON
{
  "info": { "id": "$agent2", "directory": "$project" },
  "messages": [
    { "info": { "id": "msg_c1", "role": "assistant", "providerID": "openai", "modelID": "gpt-4o",
                "time": { "created": $now_ms, "completed": $((now_ms + 1000)) },
                "tokens": { "input": 1200, "output": 10, "cache": { "read": 1000, "write": 0 } }, "cost": 0.001 } }
  ]
}
JSON
  out=$(PATH="$path" DEV_TEAM_HOME="$REPO" DEV_TEAM_EXPORT_CMD="$mock" DEV_TEAM_COUNT_SESSION=0 \
        DEV_TEAM_CACHE_INCLUDED_IN_INPUT=1 \
        "$RUN_STATE" usage "$run" "$agent2" architect "design" 0 DONE 2>&1)
  check "cache-included-in-input subtracts cache.read" 350 "$(field tokens "$out")"

  # A session exported from another directory: warned about, not counted.
  local other="ses_other_999988887777"
  mkdir -p "$TMP/$label/elsewhere"
  cat > "$expdir/$other.json" <<JSON
{
  "info": { "id": "$other", "directory": "$TMP/$label/elsewhere" },
  "messages": [
    { "info": { "id": "msg_x", "role": "assistant", "providerID": "openai", "modelID": "gpt-4o",
                "time": { "created": $now_ms, "completed": $((now_ms + 1000)) },
                "tokens": { "input": 5000, "output": 0 }, "cost": 0.5 } }
  ]
}
JSON
  out=$(PATH="$path" DEV_TEAM_HOME="$REPO" DEV_TEAM_EXPORT_CMD="$mock" DEV_TEAM_SESSION_ID="$other" \
        "$RUN_STATE" check "$run" 2>&1)
  check "other project's session not counted" 170 "$(field orchestrator "$out")"
  check "other project's session warned about" 1 "$(printf '%s\n' "$out" | grep -c 'not counted')"

  # Missing session export: warns cleanly and marks tokens as '?'.
  out=$(PATH="$path" DEV_TEAM_HOME="$REPO" DEV_TEAM_EXPORT_CMD="$mock" DEV_TEAM_COUNT_SESSION=0 \
        "$RUN_STATE" usage "$run" "ses_missing_000" tester "full" 0 DONE 2>&1)
  check "missing export yields ?" "?" "$(field tokens "$out")"
  check "missing export warns" 1 "$(printf '%s\n' "$out" | grep -c 'could not export')"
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
