#!/usr/bin/env bash
# Render tests for the crew's MCPQualityPolicy: it asks a crew, never an Agent, so considering
# names this crew in crewRef (the operator asks it through the Moot's door) and sets no agentRef.
# Needs helm and yq.
# Run from anywhere: homelab-pilot-crew/tests/test-quality-policy.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

policy() { yq -N "select(.kind == \"MCPQualityPolicy\") | .spec.considering | $1" <<<"$2"; }

out="$(render)"
check "the policy asks the crew of this chart" "homelab-pilot" "$(policy .crewRef.name "$out")"
check "the crew's namespace is the policy's own" "null" "$(policy .crewRef.namespace "$out")"
check "the policy names no agent" "null" "$(policy .agentRef "$out")"
check "the safety net is five minutes" "300" "$(policy .timeoutSeconds "$out")"

out="$(render --set crew.name=night-shift)"
check "the policy follows the crew's name" "night-shift" "$(policy .crewRef.name "$out")"

out="$(render --set mcpQualityPolicy.enabled=false)"
check "no policy renders when it is off" "0" "$(grep -c 'kind: MCPQualityPolicy' <<<"$out" || true)"

[ "$failures" -eq 0 ] || exit 1
echo "PASS: quality policy render tests"
