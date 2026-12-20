#!/usr/bin/env bash
# Render tests for crew.qualityBias: the defaults render unchanged, an override renders as a
# string, and a value outside 0.0 to 1.0, a non-number, a missing default or a non-map fails the
# render. Needs helm and yq. Run from anywhere: homelab-pilot-crew/tests/test-quality-bias.sh
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }
bias() {
  helm template t "$chart" --set ragSources.enabled=false "$@" |
    yq -N -o=json -I=0 'select(.kind == "CrewSchedulingPolicy") | .spec.qualityBias'
}
refused() {
  if helm template t "$chart" --set ragSources.enabled=false "$@" >/dev/null 2>&1; then
    fail "rendered, but should refuse: $*"
  fi
}

expected='{"default":"0.4","kubernetes":"0.4","observability":"0.4","reasoning":"0.7","tool-calling":"0.5"}'
[ "$(bias)" = "$expected" ] || fail "the default qualityBias changed: $(bias)"
over="$(bias --set crew.qualityBias.default=0.9 --set crew.qualityBias.tool-calling=1)"
[ "$(yq -r '.default' <<<"$over")" = "0.9" ] || fail "an overridden default did not render: $over"
[ "$(yq -r '.["tool-calling"]' <<<"$over")" = "1" ] || fail "an overridden capability did not render: $over"
[ "$(yq -r '.default | type' <<<"$over")" = "!!str" ] || fail "values must render as strings: $over"
[ "$(yq -r '.default' <<<"$(bias --set crew.qualityBias.default=0)")" = "0" ] || fail "0 must be allowed"
[ "$(yq -r '.default' <<<"$(bias --set-string crew.qualityBias.default=1.0)")" = "1.0" ] || fail "1.0 must render as written"
[ "$(yq -r '.default' <<<"$(bias --set-string crew.qualityBias.default=0.10)")" = "0.10" ] || fail "0.10 must render as written"
echo "PASS: qualityBias renders the defaults and overrides"

refused --set crew.qualityBias.default=1.5
refused --set crew.qualityBias.default=-0.1
refused --set-string crew.qualityBias.default=01
refused --set-string crew.qualityBias.default=1.01
refused --set-string crew.qualityBias.default=
refused --set-string crew.qualityBias.default=1e-1
refused --set-string crew.qualityBias.default=high
refused --set-string crew.qualityBias.reasoning=0.9x
refused --set crew.qualityBias.default=null
refused --set crew.qualityBias=0.9
echo "PASS: qualityBias refuses a bad value, a missing default and a non-map"
