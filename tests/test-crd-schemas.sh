#!/usr/bin/env bash
# The CRD schema check (scripts/check-crd-schemas.sh) against fixture manifests
# (tests/fixtures/crd-schema): it passes a Crew whose archetype is an object, and fails, naming
# the field, a Crew whose archetype is a string where the CRD wants an object, a Crew with an unknown field (strict mode) and a kubemoot.ai kind that has no CRD;
# it skips core kinds; it fails closed (exit 2) on a download whose sha256 differs, an unsupported
# platform, a repository without a chart and an unreachable pinned commit (saying to bump the pin);
# it fails (exit 1) on a chart that does not render and on a line of the renders file that renders
# an invalid object; and every `enabled: false` toggle of a chart has a line in the renders file.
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

# A download whose sha256 differs from the pin fails closed: exit 2 and nothing in the cache.
mkdir -p "$work/mirror"
echo 'not the release archive' >"$work/mirror/kubeconform.tar.gz"
rc=0
err="$(XDG_CACHE_HOME="$work/cache-mismatch" CRD_CHECK_KUBECONFORM_URL="file://$work/mirror/kubeconform.tar.gz" bash "$check_script" "$fixtures/crew-archetype-object.yaml" 2>&1)" || rc=$?
check "a download that does not match its sha256 exits 2" 2 "$rc"
check "the mismatch is named" 1 "$(has "$err" 'does not match its pinned sha256')"
check "a mismatch leaves no kubeconform in the cache" 0 "$(find "$work/cache-mismatch" -name 'kubeconform*' | grep -c . || true)"
check "a mismatch leaves no work directory behind" 0 "$(find "$work/cache-mismatch" -name 'work.*' | grep -c . || true)"

# A platform with no pinned kubeconform exits 2.
rc=0
err="$(XDG_CACHE_HOME="$work/cache-platform" CRD_CHECK_PLATFORM=plan9-mips bash "$check_script" "$fixtures/crew-archetype-object.yaml" 2>&1)" || rc=$?
check "an unsupported platform exits 2" 2 "$rc"
check "the platform is named" 1 "$(has "$err" 'no pinned kubeconform for plan9-mips')"

# fake_repo NAME: a repository root with a chart that renders a Crew from .Values.archetype
# (an object by default) and a renders file taking its lines from stdin.
fake_repo() {
  local dir="$work/$1"
  mkdir -p "$dir/scripts" "$dir/demo-crew/templates"
  printf 'name: demo-crew\nversion: 0.0.0\napiVersion: v2\n' >"$dir/demo-crew/Chart.yaml"
  printf 'archetype:\n  name: panel\n' >"$dir/demo-crew/values.yaml"
  printf 'apiVersion: kubemoot.ai/v1alpha1\nkind: Crew\nmetadata:\n  name: demo\nspec:\n  archetype: {{ toJson .Values.archetype }}\n' >"$dir/demo-crew/templates/crew.yaml"
  cat >"$dir/scripts/crd-schema-renders.txt"
  echo "$dir"
}
crews_run() { local rc=0 out; out="$(CREWS_ROOT="$1" bash "$check_script" 2>&1)" || rc=$?; echo "$rc"; echo "$out"; }

out="$(crews_run "$(fake_repo ok </dev/null)")"
check "a chart that renders valid objects passes" 0 "$(rc_of "$out")"

out="$(crews_run "$(fake_repo renders <<<'demo-crew --set archetype=panel')")"
check "a line of the renders file that renders an invalid object fails" 1 "$(rc_of "$out")"
check "the failing render is named with its helm arguments" 1 "$(has "$out" 'FAIL demo-crew --set archetype=panel')"

repo="$(fake_repo broken </dev/null)"
printf '{{ fail "boom" }}\n' >"$repo/demo-crew/templates/crew.yaml"
out="$(crews_run "$repo")"
check "a chart that does not render fails" 1 "$(rc_of "$out")"
check "the render failure is reported" 1 "$(has "$out" 'helm template failed')"

mkdir -p "$work/nochart/scripts"
: >"$work/nochart/scripts/crd-schema-renders.txt"
out="$(crews_run "$work/nochart")"
check "a repository with no chart exits 2" 2 "$(rc_of "$out")"

# Every `enabled: false` toggle of a chart's values.yaml has a --set line in the renders file.
for values in "$root"/*/values.yaml; do
  chart="$(basename "$(dirname "$values")")"
  while IFS= read -r toggle; do
    [ -n "$toggle" ] || continue
    check "$chart: the renders file turns on $toggle.enabled" yes \
      "$(grep -q -- "^$chart .*--set $toggle\.enabled=true" "$root/scripts/crd-schema-renders.txt" && echo yes || echo no)"
  done < <(yq '.. | select(tag == "!!map" and has("enabled") and .enabled == false) | path | join(".")' "$values")
done

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
echo "all passed"
