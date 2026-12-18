#!/usr/bin/env bash
# The CRD schema check (scripts/check-crd-schemas.sh) against fixture manifests
# (tests/fixtures/crd-schema): it passes a Crew whose archetype is an object, and fails, naming
# the field, a Crew whose archetype is a string (the form crews #192 rendered and the cluster
# refused), a Crew with an unknown field (strict mode) and a kubemoot.ai kind that has no CRD;
# it skips core kinds; and it says to bump the pin when the pinned commit is unreachable.
# Needs helm, yq, curl and python3 (the CRD schemas and kubeconform are cached on first use).
# Run from anywhere: tests/test-crd-schemas.sh   (exit 0 = all passed)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
check_script="$root/scripts/check-crd-schemas.sh"
fixtures="$root/tests/fixtures/crd-schema"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}
# run FIXTURE: the exit code, then the output, of the check on one fixture.
run() {
  local rc=0 out
  out="$(bash "$check_script" "$fixtures/$1" 2>&1)" || rc=$?
  echo "$rc"
  echo "$out"
}
rc_of() { head -1 <<<"$1"; }
has() { grep -c -- "$2" <<<"$1" || true; }

out="$(run crew-archetype-object.yaml)"
check "archetype {name: panel} passes" 0 "$(rc_of "$out")"

out="$(run crew-archetype-string.yaml)"
check "archetype: panel (a string) fails" 1 "$(rc_of "$out")"
check "the failure names the field" 1 "$(has "$out" "at '/spec/archetype': got string, want object")"

out="$(run crew-archetype-unknown.yaml)"
check "an unknown field fails in strict mode" 1 "$(rc_of "$out")"
check "the failure names the unknown field" 1 "$(has "$out" "additional properties 'archtype' not allowed")"

out="$(run unknown-kind.yaml)"
check "a kubemoot.ai kind with no CRD fails" 1 "$(rc_of "$out")"
check "the failure names the kind" 1 "$(has "$out" 'could not find schema for NoSuchKind')"

out="$(run core-kind-skipped.yaml)"
check "a core kind is skipped and the Crew next to it is checked" 0 "$(rc_of "$out")"

# The pinned commit cannot be fetched: exit 2 with a message that says to bump the pin.
mkdir -p "$work/pinned/scripts"
cp "$check_script" "$root/scripts/kubemoot-chart-lib.sh" "$root/scripts/requirements-schema.txt" "$work/pinned/scripts/"
printf '%s\n' 0000000000000000000000000000000000000000 >"$work/pinned/scripts/kubemoot-chart.ref"
pin_rc=0
pin_err="$(XDG_CACHE_HOME="$work/cache" bash "$work/pinned/scripts/check-crd-schemas.sh" 2>&1)" || pin_rc=$?
check "an unreachable pinned commit exits 2" 2 "$pin_rc"
check "an unreachable pinned commit says to bump the pin" 1 "$(has "$pin_err" 'is unreachable; bump scripts/kubemoot-chart.ref')"

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
echo "all passed"
