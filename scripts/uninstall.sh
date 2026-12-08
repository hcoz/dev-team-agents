#!/usr/bin/env bash
# uninstall.sh: remove what scripts/install.sh installed, using its manifest.
#
#   scripts/uninstall.sh [--dry-run]
#
#   --dry-run        Print what would change, change nothing.
#
# Symlinks that still point into this repo are removed. Copies are never deleted: they are moved
# to <config>/dev-team-backups/<timestamp>-uninstall/ (copied playbooks or pinned agents may hold
# edits). Files that install.sh moved aside are restored. User memory (<config>/dev-team/memory/)
# and the .team/ folders in your projects are left untouched.

set -euo pipefail
export LC_ALL=C

DEFAULT_CFG="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"
CFG="${OPENCODE_CONFIG_DIR:-$DEFAULT_CFG}"
HOME_DIR="$CFG/dev-team"
MANIFEST="$HOME_DIR/.install-manifest"
OUT_DIR="$CFG/dev-team-backups/$(date +%Y%m%d-%H%M%S)-uninstall"

DRY=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=1 ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $arg (see --help)" >&2; exit 2 ;;
  esac
done

say() { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
run() { if [ "$DRY" = 1 ]; then say "  would: $*"; else "$@"; fi; }

[ -f "$MANIFEST" ] || { echo "Nothing to do: no install manifest at $MANIFEST" >&2; exit 0; }

removed=0; moved=0; restored=0; skipped=0

stash() { # move TARGET to the uninstall backup dir
  local rel="${1#"$CFG"/}"
  run mkdir -p "$(dirname "$OUT_DIR/$rel")"
  run mv "$1" "$OUT_DIR/$rel"
  moved=$((moved + 1))
}

# Pass 1: remove installed items.
while IFS="	" read -r kind target src; do
  case "$kind" in
    link)
      if [ -L "$target" ] && [ "$(readlink "$target")" = "$src" ]; then
        run unlink "$target"; removed=$((removed + 1))
      elif [ -e "$target" ] || [ -L "$target" ]; then
        warn "$target changed since install; left in place"; skipped=$((skipped + 1))
      fi ;;
    copy)
      if [ -e "$target" ] || [ -L "$target" ]; then stash "$target"; fi ;;
  esac
done < "$MANIFEST"

# Pass 2: restore what install.sh moved aside.
while IFS="	" read -r kind target backup; do
  [ "$kind" = backup ] || continue
  if [ ! -e "$backup" ] && [ ! -L "$backup" ]; then
    warn "backup $backup is gone; cannot restore $target"; continue
  fi
  if [ -e "$target" ] || [ -L "$target" ]; then
    warn "$target exists again; backup left at $backup"; continue
  fi
  run mkdir -p "$(dirname "$target")"
  run mv "$backup" "$target"
  restored=$((restored + 1))
done < "$MANIFEST"

run unlink "$MANIFEST"
if [ "$DRY" = 0 ]; then
  # Remove empty scaffolding dirs only; preserve user memory files if any exist.
  rmdir "$HOME_DIR/memory/orchestrator" 2>/dev/null || true
  rmdir "$HOME_DIR/memory" 2>/dev/null || true
  rmdir "$HOME_DIR" 2>/dev/null || say "  kept non-empty $HOME_DIR (user memory or custom files)"
fi

say ""
say "dev-team-agents $([ "$DRY" = 1 ] && echo '(dry run) ')uninstalled from $CFG"
say "  symlinks removed: $removed · copies moved aside: $moved · restored: $restored · left in place: $skipped"
[ "$moved" -gt 0 ] && say "  moved copies: $OUT_DIR"
exit 0
