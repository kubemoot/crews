#!/usr/bin/env bash
# Prints the public surface of the crew charts, sorted, one tab-separated line each:
#   chart-value<TAB><chart><TAB><dotted.path>    every key path of values.yaml
#   chart-value<TAB><chart>/<file><TAB><path>    the same for any other values*.yaml of the chart
#   chart-schema<TAB><chart><TAB><dotted.path>   every property path of values.schema.json, if present
# A chart is a directory with a Chart.yaml. List items count as "[]". A key that holds a dot is
# written as a JSON string ("a.b"), so it cannot collide with the nested path a -> b.
# Committed as scripts/surface-inventory.txt and guarded on pull requests by the release-actions
# no-silent-removal action: a removed line needs a feat! commit or a Removes: line.
# Exits non-zero when a values file cannot be parsed.
# Usage: scripts/surface-inventory.sh [ROOT]
set -euo pipefail

root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "${root}"

# value_paths FILE LABEL: the key paths of a YAML values file.
value_paths() {
  yq -o=json '.' "$1" |
    jq -r '[paths | map(if type == "number" then "[]" elif contains(".") then @json else . end) | join(".")] | unique[]' |
    sed "s|^|chart-value\t$2\t|"
}

# schema_paths FILE CHART: the property paths of a JSON schema.
schema_paths() {
  jq -r 'def props($p): (.properties // {}) | to_entries[] | ($p + [.key]) as $q | ($q | map(if contains(".") then @json else . end) | join(".")), (.value | props($q)); props([])' "$1" |
    sort -u | sed "s|^|chart-schema\t$2\t|"
}

chart_lines() {
  local chart="$1" file name
  for file in "${chart}"/values*.yaml; do
    [ -e "${file}" ] || continue
    name="${file##*/}"
    if [ "${name}" = values.yaml ]; then value_paths "${file}" "${chart}"; else value_paths "${file}" "${chart}/${name}"; fi
  done
  if [ -e "${chart}/values.schema.json" ]; then schema_paths "${chart}/values.schema.json" "${chart}"; fi
}

for chart_file in */Chart.yaml; do
  chart_lines "${chart_file%/Chart.yaml}"
done | LC_ALL=C sort -u
