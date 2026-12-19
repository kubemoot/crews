#!/usr/bin/env bash
# Prints the public surface of the crew charts: every values.yaml key path of every chart
# (a directory with a Chart.yaml), as `chart-value<TAB><chart><TAB><dotted.path>`, sorted.
# List items count as "[]". Committed as scripts/surface-inventory.txt and guarded on pull
# requests by the release-actions no-silent-removal action: a removed line needs a feat!
# commit or a Removes: line.
# Usage: scripts/surface-inventory.sh [ROOT]
set -euo pipefail

root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "${root}"
for chart_file in */Chart.yaml; do
  chart="${chart_file%/Chart.yaml}"
  values="${chart}/values.yaml"
  [ -e "${values}" ] || continue
  yq -o=json '.' "${values}" |
    jq -r '[paths | map(if type == "number" then "[]" else . end) | join(".")] | unique[]' |
    sed "s|^|chart-value\t${chart}\t|"
done | LC_ALL=C sort -u
