#!/usr/bin/env bash
# stack-scan.sh: regression test for skills/project-discovery/scripts/stack-scan.sh
# (mode, fingerprint, write, check).
#
#   tests/stack-scan.sh
#
# Exit code 0 when every check passes. Works with macOS bash 3.2.

set -u
export LC_ALL=C

REPO=$(cd -P "$(dirname "$0")/.." && pwd -P)
SCAN="$REPO/skills/project-discovery/scripts/stack-scan.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/stack-scan-test.XXXXXX")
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
field() { printf '%s\n' "$2" | awk -v k="$1:" '$1 == k { sub(/^[^:]+: /, ""); print; exit }'; }
gitq() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }

echo "mode: greenfield (docs + .opencode + .vscode, no git)"
GF="$TMP/greenfield"
mkdir -p "$GF/.opencode" "$GF/.vscode"
echo "# My App" > "$GF/README.md"
echo '{}' > "$GF/.opencode/config.json"
echo '{}' > "$GF/.vscode/settings.json"
out=$("$SCAN" mode "$GF")
check "greenfield git none" none "$(field git "$out")"
check "greenfield profile none" none "$(field profile "$out")"
check "greenfield mode" greenfield "$(field mode "$out")"

echo "mode: greenfield with git init (no commits)"
(cd "$GF" && git init -q -b main)
out=$("$SCAN" mode "$GF")
check "greenfield git no-commits" no-commits "$(field git "$out")"
check "greenfield mode with empty git" greenfield "$(field mode "$out")"

echo "mode: ambiguous (non-doc code file, no manifest)"
AMB="$TMP/ambiguous"
mkdir -p "$AMB"
echo "print('hi')" > "$AMB/script.py"
out=$("$SCAN" mode "$AMB")
check "ambiguous mode" ambiguous "$(field mode "$out")"
contains "ambiguous lists script.py" "file: script.py" "$out"

echo "mode: brownfield and parent-repo"
BF="$TMP/brownfield"
mkdir -p "$BF/sub" "$BF/node_modules/fake" "$BF/.github/workflows"
echo '{"name":"app","version":"1.0.0"}' > "$BF/package.json"
echo '{"lockfileVersion":3}' > "$BF/package-lock.json"
echo 'name: ci' > "$BF/.github/workflows/ci.yml"
echo '{"name":"ignored"}' > "$BF/node_modules/fake/package.json"
(cd "$BF" && git init -q -b main && git add package.json package-lock.json .github/workflows/ci.yml && gitq commit -q -m init)
out=$("$SCAN" mode "$BF")
check "brownfield git ok" ok "$(field git "$out")"
check "brownfield mode" brownfield "$(field mode "$out")"
contains "brownfield reason mentions package.json" "package.json" "$out"

out_sub=$("$SCAN" mode "$BF/sub")
check "subdir detects parent-repo" "parent-repo $BF" "$(field git "$out_sub")"

echo "fingerprint, write and check"
fp=$("$SCAN" fingerprint "$BF")
contains "fingerprint header" "fingerprint v1" "$fp"
contains "fingerprint includes manifest" "package.json" "$fp"
contains "fingerprint includes lock" "package-lock.json" "$fp"
contains "fingerprint includes ci" ".github/workflows/ci.yml" "$fp"
case "$fp" in
  *node_modules*) echo "  FAIL fingerprint should exclude node_modules"; FAILS=$((FAILS + 1)) ;;
  *) echo "  ok   fingerprint excludes node_modules" ;;
esac

mkdir -p "$BF/.team"
PROFILE="$BF/.team/project-profile.md"
cp "$REPO/templates/team/project-profile.md" "$PROFILE"

# draft profile -> mode resume
out=$("$SCAN" mode "$BF")
check "draft profile mode is resume" resume "$(field mode "$out")"

# planned profile -> mode greenfield
awk '!d && /^\| Status \|/ { print "| Status | planned |"; d=1; next } { print }' "$PROFILE" > "$PROFILE.tmp" && mv "$PROFILE.tmp" "$PROFILE"
out=$("$SCAN" mode "$BF")
check "planned profile mode is greenfield" greenfield "$(field mode "$out")"

# check before write -> missing
out=$("$SCAN" check "$PROFILE" "$BF")
check "check before write is missing" missing "$(field status "$out")"

# write fingerprint and set Status: verified -> established + fresh
out=$("$SCAN" write "$PROFILE" "$BF")
contains "write reports 3 files" "wrote fingerprint: 3 files" "$out"
awk '!d && /^\| Status \|/ { print "| Status | verified |"; d=1; next } { print }' "$PROFILE" > "$PROFILE.tmp" && mv "$PROFILE.tmp" "$PROFILE"
out=$("$SCAN" mode "$BF")
check "verified profile mode is established" established "$(field mode "$out")"
check "verified profile check is fresh" fresh "$(field status "$out")"

# modify lockfile only -> lock-only
echo '{"lockfileVersion":3,"packages":{}}' > "$BF/package-lock.json"
out=$("$SCAN" check "$PROFILE" "$BF")
check "lockfile edit is lock-only" lock-only "$(field status "$out")"
check "lock-only areas is lock" lock "$(field areas "$out")"

# modify manifest -> stale
echo '{"name":"app","version":"2.0.0"}' > "$BF/package.json"
out=$("$SCAN" check "$PROFILE" "$BF")
check "manifest edit is stale" stale "$(field status "$out")"
contains "stale areas includes manifest" "manifest" "$(field areas "$out")"

# add new top-level manifest -> layout
echo '[package]' > "$BF/Cargo.toml"
out=$("$SCAN" check "$PROFILE" "$BF")
check "new top-level manifest is layout" layout "$(field status "$out")"

if [ "$FAILS" -gt 0 ]; then echo "$FAILS check(s) failed"; exit 1; fi
echo "all checks passed"
