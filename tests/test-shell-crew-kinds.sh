#!/usr/bin/env bash
# The shell crew reads every Kubemoot kind: each CRD of the operator chart at the commit pinned in
# scripts/kubemoot-chart.ref is listed in the ClusterRole of its scope that homelab-shell-crew
# renders (cluster-scoped kinds in <release>-kubernetes-mcp, namespaced ones in
# <release>-kubernetes-mcp-read). A missing kind fails with its name. Kinds the roles list that
# the pinned chart has no CRD for are allowed. KUBEMOOT_CHART_DIR names a local operator chart.
# Needs helm, yq and git (the CRDs are fetched once into the cache).
# Run from anywhere: tests/test-shell-crew-kinds.sh   (exit 0 = all passed)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/../scripts/kubemoot-chart-lib.sh
. "$root/scripts/kubemoot-chart-lib.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}

# listed RENDER ROLE: the kubemoot.ai resources of one ClusterRole of a render, one a line.
listed() {
  yq -N "select(.kind == \"ClusterRole\" and .metadata.name == \"$2\") | .rules[] | select(.apiGroups[] == \"kubemoot.ai\") | .resources[]" <<<"$1"
}

# missing_kinds RENDER CRD_DIR: one line for each CRD whose kind the role of its scope lacks.
# Fails when the directory holds no CRD, so an empty fetch never passes.
missing_kinds() {
  local render="$1" crds="$2" file plural scope role
  for file in "$crds"/*.yaml; do
    [ -f "$file" ] || { echo "no CRD found in $crds"; return 1; }
    read -r plural scope <<<"$(yq -r '.spec.names.plural + " " + .spec.scope' "$file")"
    role=t-kubernetes-mcp-read
    [ "$scope" = Cluster ] && role=t-kubernetes-mcp
    grep -q -x -F -- "$plural" <<<"$(listed "$render" "$role")" ||
      echo "the $scope kubemoot.ai kind $plural is missing from the shell crew's role $role: add it to homelab-shell-crew.kubemootKinds in homelab-shell-crew/templates/_helpers.tpl"
  done
}

render="$(helm template t "$root/homelab-shell-crew")"
chart="$(chart_dir)"
check "every Kubemoot kind is in the role of its scope" "" "$(missing_kinds "$render" "$chart/crds")"

# fake_crd DIR PLURAL SCOPE
fake_crd() {
  mkdir -p "$1"
  printf 'spec:\n  scope: %s\n  names:\n    plural: %s\n' "$3" "$2" >"$1/$2.yaml"
}
fake_crd "$work/new" newthings Namespaced
check "a new kind is named" 1 "$(missing_kinds "$render" "$work/new" | grep -c 'kind newthings is missing' || true)"
fake_crd "$work/scope" moots Namespaced
check "a kind listed only in the other scope's role is named" 1 "$(missing_kinds "$render" "$work/scope" | grep -c 'kind moots is missing' || true)"
fake_crd "$work/listed" crews Namespaced
check "a listed kind passes" "" "$(missing_kinds "$render" "$work/listed")"
mkdir -p "$work/empty"
empty_rc=0
missing_kinds "$render" "$work/empty" >/dev/null || empty_rc=$?
check "a directory with no CRD fails" 1 "$empty_rc"

[ "$failures" = 0 ] || exit 1
echo "all passed"
