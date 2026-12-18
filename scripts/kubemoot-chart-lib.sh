#!/usr/bin/env bash
# Shared by the checks that read the Kubemoot operator chart (check-shared-statements.sh,
# check-crd-schemas.sh). Source it; it defines chart_dir and sets chart_subdir.
#
# chart_dir prints the operator chart directory: KUBEMOOT_CHART_DIR when set, else the chart of
# kubemoot/kubemoot at the commit pinned in scripts/kubemoot-chart.ref, fetched by commit id (so
# git verifies the content) into a cache holding the archetypes, the prompts and the CRDs.
chart_subdir="operator/chart/kubemoot-operator"

chart_dir() {
  if [ -n "${KUBEMOOT_CHART_DIR:-}" ]; then echo "$KUBEMOOT_CHART_DIR"; return; fi
  local lib sha dir
  lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  sha="$(tr -d ' \n' <"$lib/kubemoot-chart.ref")"
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "scripts/kubemoot-chart.ref must hold a 40-character commit id" >&2; return 1; }
  dir="${XDG_CACHE_HOME:-$HOME/.cache}/kubemoot-verify/kubemoot-chart-$sha"
  if [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)" != "$sha" ] || [ ! -d "$dir/$chart_subdir/crds" ]; then
    rm -rf "$dir"
    mkdir -p "$dir"
    git -C "$dir" init -q
    if ! git -C "$dir" fetch -q --depth 1 --filter=blob:none https://github.com/kubemoot/kubemoot.git "$sha"; then
      echo "the pinned kubemoot commit $sha is unreachable; bump scripts/kubemoot-chart.ref to a commit on kubemoot main" >&2
      return 1
    fi
    git -C "$dir" sparse-checkout set "$chart_subdir/archetypes" "$chart_subdir/prompts" "$chart_subdir/crds"
    git -C "$dir" checkout -q FETCH_HEAD
  fi
  echo "$dir/$chart_subdir"
}
