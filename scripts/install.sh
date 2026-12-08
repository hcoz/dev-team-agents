#!/usr/bin/env bash
# install.sh: install dev-team-agents into OpenCode's config directory (default ~/.config/opencode).
#
#   scripts/install.sh [--copy] [--models <preset|file>] [--list-presets] [--dry-run]
#
#   --copy                   Copy files instead of symlinking them (symlinks are the default; a failed
#                            symlink falls back to a copy automatically).
#   --models <preset|file>   Stamp `model: <provider/model>` into installed agent copies, using a named
#                            preset from config/models.presets.json or a custom JSON file. By default
#                            no model is pinned and OpenCode uses your configured default model.
#   --list-presets           Show available model presets and exit.
#   --dry-run                Print what would change, change nothing.
#
# Installs:
#   agents/*.md              -> <config>/agents/<name>.md
#   skills/<name>/           -> <config>/skills/<name>
#   plugin/dev-team-guard.ts -> <config>/plugins/dev-team-guard.ts
#   lib/, templates/, playbooks/ -> <config>/dev-team/
#   memory/orchestrator/     -> <config>/dev-team/memory/orchestrator/
# Anything already at a target that is not this install is moved to
# <config>/dev-team-backups/<timestamp>/ first. Re-running is safe (idempotent).
# The install is recorded in <config>/dev-team/.install-manifest for uninstall.sh.

set -euo pipefail
export LC_ALL=C

REPO=$(cd -P "$(dirname "$0")/.." && pwd -P)
DEFAULT_CFG="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"
CFG="${OPENCODE_CONFIG_DIR:-$DEFAULT_CFG}"
HOME_DIR="$CFG/dev-team"
MANIFEST="$HOME_DIR/.install-manifest"
PRESETS_FILE="$REPO/config/models.presets.json"
STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_DIR="$CFG/dev-team-backups/$STAMP"

MODE="link"; MODELS_SPEC=""; LIST_PRESETS=0; DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --copy) MODE=copy ;;
    --models)
      [ $# -ge 2 ] || { echo "error: --models needs a preset name or JSON file path" >&2; exit 2; }
      MODELS_SPEC="$2"; shift ;;
    --models=*) MODELS_SPEC="${1#--models=}" ;;
    --list-presets) LIST_PRESETS=1 ;;
    --dry-run) DRY=1 ;;
    -h|--help) sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

say() { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
run() { if [ "$DRY" = 1 ]; then say "  would: $*"; else "$@"; fi; }

# --- Preset helpers (work with jq or python3) ----------------------------------------------------

list_presets() {
  [ -f "$PRESETS_FILE" ] || { echo "error: presets file not found at $PRESETS_FILE" >&2; exit 2; }
  if command -v jq >/dev/null 2>&1; then
    jq -r '
      .role_tiers as $rt
      | .presets | to_entries[]
      | .key as $name
      | .value as $p
      | ($p.roles.architect // $p.tiers[$rt.architect] // "unpinned") as $arch
      | ($p.roles.developer // $p.tiers[$rt.developer] // "unpinned") as $dev
      | ($p.roles.orchestrator // $p.tiers[$rt.orchestrator] // "unpinned") as $orch
      | if $arch == $dev and $dev == $orch then
          "\($name)\t\($p.description) [\($arch)]"
        elif $dev == $orch then
          "\($name)\t\($p.description) [architect=\($arch), others=\($dev)]"
        else
          "\($name)\t\($p.description) [architect=\($arch), developer=\($dev), others=\($orch)]"
        end' "$PRESETS_FILE" | awk -F'\t' '{ printf "  %-10s %s\n", $1, $2 }'
  elif command -v python3 >/dev/null 2>&1; then
    python3 -I - "$PRESETS_FILE" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
rt = data["role_tiers"]
for name, p in data["presets"].items():
    roles = p.get("roles") or {}
    tiers = p.get("tiers") or {}
    def get(r):
        return roles.get(r) or tiers.get(rt[r]) or "unpinned"
    arch, dev, orch = get("architect"), get("developer"), get("orchestrator")
    if arch == dev == orch:
        summary = f"[{arch}]"
    elif dev == orch:
        summary = f"[architect={arch}, others={dev}]"
    else:
        summary = f"[architect={arch}, developer={dev}, others={orch}]"
    print(f"  {name:<10} {p['description']} {summary}")
PY
  else
    echo "error: --list-presets needs jq or python3" >&2; exit 1
  fi
}

# resolve_models SPEC: print "<role>\t<model>" for each of the 5 roles (empty model = unpinned).
# Exits 2 on unknown preset or invalid JSON file.
resolve_models() {
  local spec="$1"
  [ -f "$PRESETS_FILE" ] || { echo "error: presets file not found at $PRESETS_FILE" >&2; exit 2; }
  if command -v jq >/dev/null 2>&1; then
    if [ -f "$spec" ]; then
      jq -r --slurpfile pf "$PRESETS_FILE" '
        $pf[0].role_tiers as $rt
        | if type != "object" then error("model config must be a JSON object") else . end
        | . as $cfg
        | ["orchestrator","ba","architect","developer","tester"][] as $r
        | ($cfg.roles[$r] // $cfg[$r] // ($cfg.tiers[$rt[$r]] // null) // $cfg.default // "") as $m
        | if ($m | type) != "string" then error("model for \($r) must be a string or null") else "\($r)\t\($m)" end
      ' "$spec" || { echo "error: invalid models file: $spec" >&2; exit 2; }
    else
      if ! jq -e --arg name "$spec" '.presets[$name] != null' "$PRESETS_FILE" >/dev/null 2>&1; then
        echo "error: unknown model preset '$spec' (and no file found at '$spec')" >&2
        echo "Available presets:" >&2
        list_presets >&2
        exit 2
      fi
      jq -r --arg name "$spec" '
        .role_tiers as $rt
        | .presets[$name] as $p
        | ["orchestrator","ba","architect","developer","tester"][] as $r
        | ($p.roles[$r] // $p.tiers[$rt[$r]] // "") as $m
        | "\($r)\t\($m)"
      ' "$PRESETS_FILE"
    fi
  elif command -v python3 >/dev/null 2>&1; then
    python3 -I - "$PRESETS_FILE" "$spec" <<'PY'
import json, os, sys
presets_path, spec = sys.argv[1], sys.argv[2]
pdata = json.load(open(presets_path, encoding="utf-8"))
rt = pdata["role_tiers"]
roles_order = ["orchestrator", "ba", "architect", "developer", "tester"]

if os.path.isfile(spec):
    try:
        cfg = json.load(open(spec, encoding="utf-8"))
    except ValueError as e:
        sys.stderr.write(f"error: invalid JSON in {spec}: {e}\n")
        sys.exit(2)
    if not isinstance(cfg, dict):
        sys.stderr.write(f"error: model config in {spec} must be a JSON object\n")
        sys.exit(2)
    roles_map = cfg.get("roles") if isinstance(cfg.get("roles"), dict) else {}
    tiers_map = cfg.get("tiers") if isinstance(cfg.get("tiers"), dict) else {}
    default_m = cfg.get("default")
    for r in roles_order:
        if r in roles_map:
            m = roles_map[r]
        elif r in cfg:
            m = cfg[r]
        elif rt[r] in tiers_map:
            m = tiers_map[rt[r]]
        else:
            m = default_m
        if m is None:
            m = ""
        if not isinstance(m, str):
            sys.stderr.write(f"error: model for {r} must be a string or null\n")
            sys.exit(2)
        print(f"{r}\t{m}")
else:
    p = pdata["presets"].get(spec)
    if p is None:
        sys.stderr.write(f"error: unknown model preset '{spec}' (and no file found at '{spec}')\n")
        sys.stderr.write("Available presets: " + ", ".join(pdata["presets"].keys()) + "\n")
        sys.exit(2)
    roles_map = p.get("roles") or {}
    tiers_map = p.get("tiers") or {}
    for r in roles_order:
        m = roles_map.get(r) if r in roles_map else tiers_map.get(rt[r])
        print(f"{r}\t{m or ''}")
PY
  else
    echo "error: --models needs jq or python3" >&2; exit 1
  fi
}

if [ "$LIST_PRESETS" = 1 ]; then
  say "Available model presets (config/models.presets.json):"
  list_presets
  exit 0
fi

# --- Checks --------------------------------------------------------------------------------------

command -v git >/dev/null 2>&1 || { echo "error: git is required" >&2; exit 1; }
if ! command -v jq >/dev/null 2>&1 && ! command -v python3 >/dev/null 2>&1; then
  echo "error: dev-team-agents needs jq or python3 (for run-state.sh and model presets); install one first" >&2
  exit 1
fi
if [ "$CFG" != "$DEFAULT_CFG" ]; then
  warn "installing into $CFG (non-default config dir). Set DEV_TEAM_HOME=$HOME_DIR if OpenCode runs with a different XDG_CONFIG_HOME."
fi
if ! command -v opencode >/dev/null 2>&1; then
  warn "opencode not found on PATH. Install OpenCode (https://opencode.ai) to run the team."
fi

STAGE=$(mktemp -d "${TMPDIR:-/tmp}/dev-team-install.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT

RESOLVED_MODELS=""
if [ -n "$MODELS_SPEC" ]; then
  RESOLVED_MODELS=$(resolve_models "$MODELS_SPEC")
fi

model_for_role() {
  [ -n "$RESOLVED_MODELS" ] || return 0
  printf '%s\n' "$RESOLVED_MODELS" | awk -F'\t' -v r="$1" '$1 == r { print $2; exit }'
}

# stamp_model SRC MODEL DEST: write SRC to DEST with `model: MODEL` set in YAML frontmatter.
stamp_model() {
  awk -v model="$2" '
    NR == 1 && /^---$/ { in_fm = 1; print; next }
    in_fm && /^---$/ {
      if (!done && model != "") { print "model: " model; done = 1 }
      in_fm = 0; print; next
    }
    in_fm && /^model:[[:space:]]*/ { next }
    in_fm && !done && /^mode:[[:space:]]*/ {
      print
      if (model != "") { print "model: " model; done = 1 }
      next
    }
    { print }
  ' "$1" > "$3"
}

# --- Install -------------------------------------------------------------------------------------

ITEMS=""   # "canon_src<TAB>actual_src<TAB>target<TAB>item_mode" lines
add_item() { ITEMS="$ITEMS$1	$2	$3	$4
"; }

pinned_count=0
for f in "$REPO"/agents/*.md; do
  name="${f##*/}"
  role="${name%.md}"
  m=$(model_for_role "$role")
  if [ -n "$m" ]; then
    stamp_model "$f" "$m" "$STAGE/$name"
    add_item "$f" "$STAGE/$name" "$CFG/agents/$name" copy
    pinned_count=$((pinned_count + 1))
  else
    add_item "$f" "$f" "$CFG/agents/$name" "$MODE"
  fi
done
for d in "$REPO"/skills/*/; do
  d="${d%/}"
  add_item "$d" "$d" "$CFG/skills/${d##*/}" "$MODE"
done
add_item "$REPO/plugin/dev-team-guard.ts" "$REPO/plugin/dev-team-guard.ts" "$CFG/plugins/dev-team-guard.ts" "$MODE"
for d in lib templates playbooks; do
  add_item "$REPO/$d" "$REPO/$d" "$HOME_DIR/$d" "$MODE"
done

# Make shipped scripts executable in the source (copies keep the mode).
for f in "$REPO"/skills/*/scripts/*.sh "$REPO"/scripts/*.sh; do
  [ -f "$f" ] && [ ! -x "$f" ] && run chmod +x "$f"
done

run mkdir -p "$CFG/agents" "$CFG/skills" "$CFG/plugins" "$HOME_DIR/memory/orchestrator"

NEW_MANIFEST=""
installed=0; unchanged=0; backed_up=0

# target_state CANON_SRC ACTUAL_SRC TARGET:
#   link       - symlink pointing to CANON_SRC
#   stale-link - an earlier symlink recorded in our manifest (unlink, never back up as foreign)
#   copy       - our earlier copy recorded in manifest, byte-identical to ACTUAL_SRC
#   stale      - our earlier copy recorded in manifest, out-of-date or different model preset
#   foreign    - anything else already at TARGET (backed up as restorable)
#   none       - nothing at TARGET
target_state() {
  local canon="$1" actual="$2" target="$3"
  if [ -L "$target" ]; then
    if [ "$(readlink "$target")" = "$canon" ]; then echo link
    elif grep -qF "$(printf 'link\t%s\t' "$target")" "$MANIFEST" 2>/dev/null; then echo stale-link
    else echo foreign
    fi
  elif [ -e "$target" ]; then
    if grep -qF "$(printf 'copy\t%s\t' "$target")" "$MANIFEST" 2>/dev/null; then
      if diff -rq "$actual" "$target" >/dev/null 2>&1; then echo copy; else echo stale; fi
    else
      echo foreign
    fi
  else
    echo none
  fi
}

# Move TARGET out of the way, keeping its path below CFG. Only foreign files are restorable:
# uninstall puts them back. Our own earlier copies go to replaced/, not restored.
backup() {
  local rel="${1#"$CFG"/}" dest
  dest="$BACKUP_DIR/$rel"
  [ "$2" = restorable ] || dest="$BACKUP_DIR/replaced/$rel"
  run mkdir -p "$(dirname "$dest")"
  run mv "$1" "$dest"
  if [ "$2" = restorable ]; then
    NEW_MANIFEST="${NEW_MANIFEST}backup	$1	$dest
"
    backed_up=$((backed_up + 1))
    warn "moved existing $1 to $dest"
  fi
}

USED=""
place() { # place ACTUAL_SRC TARGET ITEM_MODE; sets USED to link or copy
  if [ "$3" = link ]; then
    if [ "$DRY" = 1 ]; then say "  would: ln -s $1 $2"; USED="link"; return; fi
    if ln -s "$1" "$2" 2>/dev/null; then USED="link"; return; fi
    warn "symlink failed for $2; copying instead"
  fi
  run cp -R -p "$1" "$2"
  USED=copy
}

while IFS="	" read -r canon actual target item_mode; do
  [ -n "$canon" ] || continue
  state=$(target_state "$canon" "$actual" "$target")
  if [ "$state" = "$item_mode" ]; then
    USED="$item_mode"
    unchanged=$((unchanged + 1))
  else
    case "$state" in
      link|stale-link) run unlink "$target" ;;
      copy) backup "$target" replaced ;;
      stale) backup "$target" replaced
             warn "replaced the out-of-date copy at $target (old copy kept in $BACKUP_DIR/replaced/)" ;;
      foreign) backup "$target" restorable ;;
    esac
    place "$actual" "$target" "$item_mode"
    installed=$((installed + 1))
  fi
  NEW_MANIFEST="${NEW_MANIFEST}${USED}	$target	$canon
"
done <<EOF
$ITEMS
EOF

# Keep backup lines from earlier installs so uninstall can still restore original foreign files.
if [ -f "$MANIFEST" ]; then
  OLD_BACKUPS=$(grep '^backup	' "$MANIFEST" || true)
  if [ -n "$OLD_BACKUPS" ]; then
    NEW_MANIFEST="$NEW_MANIFEST$OLD_BACKUPS
"
  fi
fi

if [ "$DRY" = 0 ]; then
  {
    echo "# dev-team-agents install manifest. Used by scripts/uninstall.sh. Do not edit."
    echo "# repo: $REPO"
    echo "# installed: $STAMP"
    [ -n "$MODELS_SPEC" ] && echo "# models: $MODELS_SPEC"
    printf '%s' "$NEW_MANIFEST"
  } > "$MANIFEST"
fi

models_summary="unpinned (uses OpenCode default model)"
if [ "$pinned_count" -gt 0 ]; then
  models_summary="$MODELS_SPEC ($pinned_count agent(s) pinned)"
elif [ -n "$MODELS_SPEC" ]; then
  models_summary="$MODELS_SPEC (unpinned)"
fi

say ""
say "dev-team-agents $([ "$DRY" = 1 ] && echo '(dry run) ')installed into $CFG"
say "  mode: $MODE · models: $models_summary"
say "  new or replaced: $installed · unchanged: $unchanged · backed up: $backed_up"
[ "$backed_up" -gt 0 ] && say "  backups: $BACKUP_DIR"
say ""
say "Next: cd into a project and run:  opencode mini --agent orchestrator"
say "      (or start 'opencode' and switch to the orchestrator agent with Tab)"
exit 0
