#!/usr/bin/env bash
# model-smoke.sh: opt-in live smoke test verifying dev-team-agents with any real model in OpenCode.
#
#   tests/model-smoke.sh --model <provider/model> [--keep]
#
# Example:
#   tests/model-smoke.sh --model google/gemini-2.5-flash
#   tests/model-smoke.sh --model deepseek/deepseek-chat
#   tests/model-smoke.sh --model openrouter/moonshotai/kimi-k2.5
#   tests/model-smoke.sh --model ollama/qwen2.5-coder:14b
#
# Runs in a throwaway OpenCode config dir and a throwaway git repo (never touches your real
# ~/.config/opencode). Requires `opencode` on PATH and valid credentials for the chosen provider.
# Pass --keep to preserve the temp directory for inspection. Works with macOS bash 3.2.

set -euo pipefail
export LC_ALL=C

REPO=$(cd -P "$(dirname "$0")/.." && pwd -P)
MODEL=""; KEEP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --model) [ $# -ge 2 ] || { echo "error: --model needs <provider/model>" >&2; exit 2; }; MODEL="$2"; shift ;;
    --model=*) MODEL="${1#--model=}" ;;
    --keep) KEEP=1 ;;
    -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

[ -n "$MODEL" ] || { echo "error: pass --model <provider/model> (see --help)" >&2; exit 2; }
case "$MODEL" in */*) ;; *) echo "error: --model must be in provider/model format (e.g. google/gemini-2.5-flash)" >&2; exit 2 ;; esac
command -v opencode >/dev/null 2>&1 || { echo "error: opencode not found on PATH (install from https://opencode.ai)" >&2; exit 1; }
command -v git >/dev/null 2>&1 || { echo "error: git not found on PATH" >&2; exit 1; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/model-smoke.XXXXXX")
TMP=$(cd -P "$TMP" && pwd -P)
cleanup() { [ "$KEEP" = 1 ] || rm -rf "$TMP"; }
trap cleanup EXIT

CFG="$TMP/opencode-config"
PROJECT="$TMP/project"
MODELS_JSON="$TMP/models.json"
HOOK_LOG="$TMP/guard.jsonl"
OUT_LOG="$TMP/run.out"

cat > "$MODELS_JSON" <<JSON
{
  "default": "$MODEL"
}
JSON

echo "Installing dev-team-agents into isolated config ($CFG) with model $MODEL..."
OPENCODE_CONFIG_DIR="$CFG" "$REPO/scripts/install.sh" --models "$MODELS_JSON" >/dev/null

mkdir -p "$PROJECT"
cat > "$PROJECT/README.md" <<'MD'
# Smoke Repo
MD
cat > "$PROJECT/greet.js" <<'JS'
export function greet(name) {
  return `Hello, ${name}`
}
JS
cat > "$PROJECT/package.json" <<'JSON'
{
  "name": "smoke-repo",
  "version": "1.0.0",
  "type": "module",
  "scripts": {
    "test": "node -e \"import('./greet.js').then(m => { if (m.greet('world') !== 'Hello, world') process.exit(1) })\""
  }
}
JSON

(cd "$PROJECT" && git init -q -b main && git add -A && \
 git -c user.name=smoke -c user.email=smoke@example.invalid -c commit.gpgsign=false commit -q -m "chore: initial commit")

# Pre-seed a verified profile so the smoke test exercises an established S run directly to Gate 1+2.
mkdir -p "$PROJECT/.team"
cp "$REPO/templates/team/project-profile.md" "$PROJECT/.team/project-profile.md"
awk '
  /^\| Status \|/ && !s { print "| Status | verified |"; s = 1; next }
  /^\| Test \(unit\) \|/ { print "| Test (unit) | `npm test` | `.` | yes 2026-01-01 | 0.2 s | |"; next }
  { print }
' "$PROJECT/.team/project-profile.md" > "$PROJECT/.team/project-profile.md.tmp"
mv "$PROJECT/.team/project-profile.md.tmp" "$PROJECT/.team/project-profile.md"
"$REPO/skills/project-discovery/scripts/stack-scan.sh" write "$PROJECT/.team/project-profile.md" "$PROJECT" >/dev/null
(cd "$PROJECT" && git add .team/project-profile.md && \
 git -c user.name=smoke -c user.email=smoke@example.invalid -c commit.gpgsign=false commit -q -m "chore: add profile")

echo "Running headless Orchestrator turn with $MODEL..."
(
  cd "$PROJECT" || exit 1
  OPENCODE_CONFIG_DIR="$CFG" \
  DEV_TEAM_HOME="$CFG/dev-team" \
  DEV_TEAM_HOOK_LOG="$HOOK_LOG" \
  OPENCODE_DISABLE_CLAUDE_CODE_SKILLS=1 \
  opencode run --agent orchestrator \
    "Add an exclamation mark to greet() in greet.js and update the test. This is a small S change; prepare the scope note and stop at Gate 1+2." \
    </dev/null
) > "$OUT_LOG" 2>&1 || true

FAILS=0
check() {
  if [ "$2" = "$3" ]; then echo "  ok   $1"
  else echo "  FAIL $1: expected '$2', got '$3'"; FAILS=$((FAILS + 1)); fi
}

STATE=""
for f in "$PROJECT"/.team/runs/*/state.md; do
  if [ -f "$f" ]; then STATE="$f"; break; fi
done
check "run folder and state.md created" yes "$([ -n "$STATE" ] && [ -f "$STATE" ] && echo yes || echo no)"
check "guard plugin logged tool calls" yes "$([ -s "$HOOK_LOG" ] && echo yes || echo no)"
if [ -n "$STATE" ] && [ -f "$STATE" ]; then
  STATUS=$(awk -F'|' '/^\| Status \|/ { gsub(/^[ \t]+|[ \t]+$/, "", $3); print $3; exit }' "$STATE")
  check "run paused at waiting-for-owner" waiting-for-owner "$STATUS"
fi

echo ""
echo "Temp workspace: $TMP $([ "$KEEP" = 1 ] && echo '(kept)' || echo '(will be cleaned up)')"
if [ "$FAILS" -gt 0 ]; then
  echo "$FAILS check(s) failed. Last 30 lines of opencode output:"
  tail -n 30 "$OUT_LOG"
  exit 1
fi
echo "smoke test passed for $MODEL"
