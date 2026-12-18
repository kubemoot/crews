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

# Discovery is asked of a crew too: the gateway names no agent address.
gw() { yq -N "select(.kind == \"MCPGateway\") | .spec.metaTools.discovery | $1" <<<"$2"; }
out="$(render --set mcpGateway.metaTools.discovery.enabled=true --set mcpGateway.metaTools.discovery.crewRef.name=scout)"
check "discovery asks the named crew" "scout" "$(gw .crewRef.name "$out")"
check "discovery names no agent address" "null" "$(gw .agentEndpoint "$out")"
out="$(render)"
check "discovery by default is off and names no crew" "false null" "$(gw .enabled "$out") $(gw .crewRef "$out")"

# The crew grants the askers it admits: get on this Crew only, bound to the operator's account for the
# quality policy and the gateway's for discovery.
role() { yq -N "select(.kind == \"ClusterRole\" and .metadata.name == \"t-crew-asker\") | $1" <<<"$2"; }
subjects() { yq -N 'select(.kind == "RoleBinding" and .metadata.name == "t-crew-asker") | .subjects[] | .namespace + "/" + .name' <<<"$1" | paste -sd, -; }
out="$(render)"
check "the ClusterRole names this Crew and nothing else" "homelab-pilot" "$(role '.rules[0].resourceNames[0]' "$out")"
check "the ClusterRole grants get only" "get" "$(role '.rules[0].verbs | join(",")' "$out")"
check "the ClusterRole has no wildcard" "0" "$(role '.rules[] | [.resources[], .verbs[], .apiGroups[], .resourceNames[]] | join(" ")' "$out" | grep -c '\*' || true)"
check "the quality policy admits the operator" "kubemoot-system/kubemoot-operator" "$(subjects "$out")"
out="$(render --set askers.operator.namespace=ops --set askers.operator.serviceAccount=op)"
check "the operator's account is a value" "ops/op" "$(subjects "$out")"
out="$(render --set mcpGateway.metaTools.discovery.enabled=true --set mcpGateway.metaTools.discovery.crewRef.name=homelab-pilot --set askers.gateway.namespace=crew-ns)"
check "discovery of this crew admits the gateway's own accounts, not the namespace default" "kubemoot-system/kubemoot-operator,crew-ns/homelab-pilot-gateway,crew-ns/homelab-pilot-gateway-credential-broker" "$(subjects "$out")"
out="$(render --set mcpGateway.metaTools.discovery.enabled=true --set mcpGateway.metaTools.discovery.crewRef.name=homelab-pilot --set mcpGateway.name=gw1 --set askers.gateway.namespace=crew-ns)"
check "the gateway's accounts follow its name" "kubemoot-system/kubemoot-operator,crew-ns/gw1,crew-ns/gw1-credential-broker" "$(subjects "$out")"
check "no asker is the default account" "0" "$(subjects "$out" | tr ',' '\n' | grep -c '/default$' || true)"
out="$(render --set mcpGateway.metaTools.discovery.enabled=true --set mcpGateway.metaTools.discovery.crewRef.name=homelab-pilot --set 'askers.gateway.serviceAccounts={other-gw}' --set askers.gateway.namespace=crew-ns)"
check "named gateway accounts replace the defaults" "kubemoot-system/kubemoot-operator,crew-ns/other-gw" "$(subjects "$out")"
out="$(render --set mcpGateway.metaTools.discovery.enabled=true --set mcpGateway.metaTools.discovery.crewRef.name=other)"
check "discovery of another crew binds no gateway here" "kubemoot-system/kubemoot-operator" "$(subjects "$out")"
out="$(render --set mcpQualityPolicy.enabled=false)"
check "no asker, no ClusterRole" "0" "$(grep -c 'name: t-crew-asker' <<<"$out" || true)"

[ "$failures" -eq 0 ] || exit 1
echo "PASS: quality policy render tests"
