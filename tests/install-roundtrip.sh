#!/usr/bin/env bash
# install-roundtrip.sh: regression test for scripts/install.sh and scripts/uninstall.sh.
#
#   tests/install-roundtrip.sh
#
# Tests:
#   - --list-presets (with jq and python3-only);
#   - --dry-run changes nothing;
#   - default symlink install + foreign file backup + idempotent re-run;
#   - upgrading symlink install to --models gemini (no bogus restorable backups of our own symlinks);
#   - idempotent --models re-run;
#   - custom JSON file (--models config/models.example.json);
#   - python3-only --models kimi and --models local (jq hidden from PATH);
#   - switching back from pinned copies to default unpinned symlinks;
#   - unknown preset exits 2;
#   - --copy install;
#   - uninstall.sh removes symlinks, stashes copies, restores original foreign files, and preserves
#     user memory under dev-team/memory/.
# Exit code 0 when every check passes. Works with macOS bash 3.2.

set -u
export LC_ALL=C

REPO=$(cd -P "$(dirname "$0")/.." && pwd -P)
INSTALL="$REPO/scripts/install.sh"
UNINSTALL="$REPO/scripts/uninstall.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/install-rt.XXXXXX")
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

# Build a jq-free PATH for testing the python3 fallback path too.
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

echo "list-presets (jq and python3-only)"
out=$("$INSTALL" --list-presets)
for p in default gemini deepseek kimi minimax openai anthropic mixed local; do
  contains "list-presets includes $p" "$p" "$out"
done
if ! PATH="$NOJQ_PATH" command -v jq >/dev/null 2>&1 && PATH="$NOJQ_PATH" command -v python3 >/dev/null 2>&1; then
  out_py=$(PATH="$NOJQ_PATH" "$INSTALL" --list-presets)
  contains "python3-only list-presets includes gemini" "gemini" "$out_py"
  contains "python3-only list-presets includes kimi" "kimi" "$out_py"
  contains "python3-only list-presets includes local" "local" "$out_py"
fi

echo "dry-run"
CFG1="$TMP/cfg1"
out=$(OPENCODE_CONFIG_DIR="$CFG1" "$INSTALL" --dry-run 2>&1)
contains "dry-run summary" "(dry run) installed" "$out"
check "dry-run creates no config dir" no "$([ -e "$CFG1" ] && echo yes || echo no)"

echo "default symlink install + foreign backup + idempotency"
mkdir -p "$CFG1/agents"
echo "my custom ba agent" > "$CFG1/agents/ba.md"
out=$(OPENCODE_CONFIG_DIR="$CFG1" "$INSTALL" 2>&1)
check "agents/architect.md is symlink" yes "$([ -L "$CFG1/agents/architect.md" ] && echo yes || echo no)"
check "agents/architect.md target" "$REPO/agents/architect.md" "$(readlink "$CFG1/agents/architect.md")"
check "agents/architect.md has no pinned model" 0 "$(grep -c '^model:' "$CFG1/agents/architect.md")"
check "plugins/dev-team-guard.ts is symlink" yes "$([ -L "$CFG1/plugins/dev-team-guard.ts" ] && echo yes || echo no)"
check "skills/team-handoff is symlink" yes "$([ -L "$CFG1/skills/team-handoff" ] && echo yes || echo no)"
check "dev-team/lib is symlink" yes "$([ -L "$CFG1/dev-team/lib" ] && echo yes || echo no)"
check "dev-team/templates is symlink" yes "$([ -L "$CFG1/dev-team/templates" ] && echo yes || echo no)"
check "dev-team/playbooks is symlink" yes "$([ -L "$CFG1/dev-team/playbooks" ] && echo yes || echo no)"
check "memory/orchestrator dir created" yes "$([ -d "$CFG1/dev-team/memory/orchestrator" ] && echo yes || echo no)"
check "one restorable backup recorded" 1 "$(grep -c '^backup	' "$CFG1/dev-team/.install-manifest")"

# Idempotent re-run
out2=$(OPENCODE_CONFIG_DIR="$CFG1" "$INSTALL" 2>&1)
contains "re-run installs nothing new" "new or replaced: 0" "$out2"
contains "re-run backs up nothing" "backed up: 0" "$out2"

echo "upgrade symlink install -> --models gemini (no bogus backups)"
out=$(OPENCODE_CONFIG_DIR="$CFG1" "$INSTALL" --models gemini 2>&1)
contains "models summary mentions gemini" "models: gemini (5 agent(s) pinned)" "$out"
contains "zero new foreign backups on upgrade" "backed up: 0" "$out"
check "manifest still has only the 1 original foreign backup" 1 "$(grep -c '^backup	' "$CFG1/dev-team/.install-manifest")"
check "architect.md is now a regular file copy" yes "$([ -f "$CFG1/agents/architect.md" ] && [ ! -L "$CFG1/agents/architect.md" ] && echo yes || echo no)"
check "architect pinned to gemini-2.5-pro" "model: google/gemini-2.5-pro" "$(grep -m1 '^model:' "$CFG1/agents/architect.md")"
check "developer pinned to gemini-2.5-flash" "model: google/gemini-2.5-flash" "$(grep -m1 '^model:' "$CFG1/agents/developer.md")"
check "orchestrator pinned to gemini-2.5-flash" "model: google/gemini-2.5-flash" "$(grep -m1 '^model:' "$CFG1/agents/orchestrator.md")"
check "plugin stays symlinked" yes "$([ -L "$CFG1/plugins/dev-team-guard.ts" ] && echo yes || echo no)"

# Re-running --models gemini must be idempotent
out=$(OPENCODE_CONFIG_DIR="$CFG1" "$INSTALL" --models gemini 2>&1)
contains "models re-run installs nothing new" "new or replaced: 0" "$out"
contains "models re-run backs up nothing" "backed up: 0" "$out"

echo "custom JSON file (--models config/models.example.json)"
out=$(OPENCODE_CONFIG_DIR="$CFG1" "$INSTALL" --models "$REPO/config/models.example.json" 2>&1)
check "custom file pins developer to deepseek" "model: deepseek/deepseek-chat" "$(grep -m1 '^model:' "$CFG1/agents/developer.md")"
check "custom file pins architect to gemini-2.5-pro" "model: google/gemini-2.5-pro" "$(grep -m1 '^model:' "$CFG1/agents/architect.md")"
check "manifest still has only the 1 original foreign backup" 1 "$(grep -c '^backup	' "$CFG1/dev-team/.install-manifest")"

if ! PATH="$NOJQ_PATH" command -v jq >/dev/null 2>&1 && PATH="$NOJQ_PATH" command -v python3 >/dev/null 2>&1; then
  echo "python3-only --models kimi and --models local"
  out=$(PATH="$NOJQ_PATH" OPENCODE_CONFIG_DIR="$CFG1" "$INSTALL" --models kimi 2>&1)
  check "python3-only kimi pins developer" "model: openrouter/moonshotai/kimi-k2.5" "$(grep -m1 '^model:' "$CFG1/agents/developer.md")"
  out=$(PATH="$NOJQ_PATH" OPENCODE_CONFIG_DIR="$CFG1" "$INSTALL" --models local 2>&1)
  check "python3-only local pins architect" "model: ollama/qwen2.5-coder:32b" "$(grep -m1 '^model:' "$CFG1/agents/architect.md")"
  check "python3-only local pins developer" "model: ollama/qwen2.5-coder:14b" "$(grep -m1 '^model:' "$CFG1/agents/developer.md")"
fi

echo "unknown preset exits 2"
out=$(OPENCODE_CONFIG_DIR="$CFG1" "$INSTALL" --models does-not-exist 2>&1); rc=$?
check "unknown preset exits 2" 2 "$rc"
contains "unknown preset error message" "unknown model preset" "$out"

echo "uninstall restores original foreign file and keeps user memory"
echo "- always run tests" > "$CFG1/dev-team/memory/orchestrator/rules.md"
out=$(OPENCODE_CONFIG_DIR="$CFG1" "$UNINSTALL" 2>&1)
check "original foreign ba.md restored" "my custom ba agent" "$(cat "$CFG1/agents/ba.md")"
check "architect.md removed/stashed" no "$([ -e "$CFG1/agents/architect.md" ] || [ -L "$CFG1/agents/architect.md" ] && echo yes || echo no)"
check "plugin removed" no "$([ -e "$CFG1/plugins/dev-team-guard.ts" ] || [ -L "$CFG1/plugins/dev-team-guard.ts" ] && echo yes || echo no)"
check "manifest removed" no "$([ -e "$CFG1/dev-team/.install-manifest" ] && echo yes || echo no)"
check "user memory preserved" "- always run tests" "$(cat "$CFG1/dev-team/memory/orchestrator/rules.md")"

out2=$(OPENCODE_CONFIG_DIR="$CFG1" "$UNINSTALL" 2>&1); rc=$?
check "second uninstall exits 0" 0 "$rc"
contains "second uninstall says Nothing to do" "Nothing to do" "$out2"

echo "switch pinned -> default symlink and --copy mode"
CFG2="$TMP/cfg2"
OPENCODE_CONFIG_DIR="$CFG2" "$INSTALL" --models deepseek >/dev/null 2>&1
check "deepseek pins architect to deepseek-reasoner" "model: deepseek/deepseek-reasoner" "$(grep -m1 '^model:' "$CFG2/agents/architect.md")"
OPENCODE_CONFIG_DIR="$CFG2" "$INSTALL" >/dev/null 2>&1
check "switched back to symlink" yes "$([ -L "$CFG2/agents/architect.md" ] && echo yes || echo no)"
check "unpinned again" 0 "$(grep -c '^model:' "$CFG2/agents/architect.md")"
OPENCODE_CONFIG_DIR="$CFG2" "$UNINSTALL" >/dev/null 2>&1
check "cfg2 dev-team dir removed when empty" no "$([ -e "$CFG2/dev-team" ] && echo yes || echo no)"

CFG3="$TMP/cfg3"
OPENCODE_CONFIG_DIR="$CFG3" "$INSTALL" --copy >/dev/null 2>&1
check "--copy creates regular file for plugin" yes "$([ -f "$CFG3/plugins/dev-team-guard.ts" ] && [ ! -L "$CFG3/plugins/dev-team-guard.ts" ] && echo yes || echo no)"
check "--copy copies lib/guards.mjs" yes "$([ -f "$CFG3/dev-team/lib/guards.mjs" ] && [ ! -L "$CFG3/dev-team/lib" ] && echo yes || echo no)"
OPENCODE_CONFIG_DIR="$CFG3" "$UNINSTALL" >/dev/null 2>&1
check "--copy uninstall removes plugin" no "$([ -e "$CFG3/plugins/dev-team-guard.ts" ] && echo yes || echo no)"

if [ "$FAILS" -gt 0 ]; then echo "$FAILS check(s) failed"; exit 1; fi
echo "all checks passed"
