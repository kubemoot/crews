#!/usr/bin/env bash
# Render tests for the shell reader: the shell-reader-mcp server (the code-sandbox image in reader
# mode, as the read-only Kubernetes ServiceAccount, under the configured runtime class), its egress
# policy (DNS, the API server, Prometheus), and the refusals: the render fails for write access,
# Secret read, no route to the API server and a Prometheus URL the egress rule cannot name a
# namespace for. Needs helm and yq.
# Run from anywhere: homelab-shell-crew/tests/test-shell-reader.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

gvisor=(--set shellReader.runtimeClassName=gvisor)
out="$(render "${gvisor[@]}")"
server() { doc "$1" MCPServer shell-reader-mcp "$2"; }
env_of() { yq -N "select(.kind == \"MCPServer\") | .spec.env[] | select(.name == \"$2\") | .value" <<<"$1"; }

# The server.
check "the server renders once" shell-reader-mcp "$(server "$out" .metadata.name)"
check "the server runs the code-sandbox image from the chart's registry" "ghcr.io/kubemoot/code-sandbox:0.0.0" "$(server "$out" .spec.image)"
check "the image follows the shellReader.image value" "ghcr.io/example/sandbox:9" \
  "$(server "$(render --set shellReader.image=ghcr.io/example/sandbox:9)" .spec.image)"
check "transport http" http "$(server "$out" .spec.transport)"
check "mode reader" reader "$(env_of "$out" SANDBOX_MODE)"
check "execution timeout 25" 25 "$(env_of "$out" EXECUTION_TIMEOUT)"
check "runs under the configured runtime class" gvisor "$(server "$out" .spec.runtimeClassName)"
check "no runtime class when none is set" null "$(server "$(render)" .spec.runtimeClassName)"
check "the read-only Kubernetes ServiceAccount" t-kubernetes-mcp "$(server "$out" .spec.serviceAccountName)"
check "that account exists" t-kubernetes-mcp "$(doc "$out" ServiceAccount t-kubernetes-mcp .metadata.name)"
check "Prometheus is shellReader.prometheusUrl" "http://kube-prometheus-stack-prometheus.monitoring:9090" "$(env_of "$out" PROMETHEUS_URL)"
check "shellReader.prometheusUrl overrides it" "http://prom.obs:9091" \
  "$(env_of "$(render --set shellReader.prometheusUrl=http://prom.obs:9091)" PROMETHEUS_URL)"
check "programs run in their own container, which alone gets the token" true "$(server "$out" .spec.isolatedExecution.clusterAccess)"
check "resource requests and limits are set" "100m 256Mi 2 1Gi" \
  "$(server "$out" '.spec.resources | [.requests.cpu, .requests.memory, .limits.cpu, .limits.memory] | join(" ")')"
check "runs non-root as 1000" "true 1000 1000" \
  "$(server "$out" '.spec.securityContext | [.runAsNonRoot, .runAsUser, .runAsGroup] | join(" ")')"
check "no Secret mounted, no sidecar, no bus credential" "0 0 0" \
  "$(server "$out" '[(.spec.secretVolumes // [] | length), (.spec.sidecars // [] | length), (.metadata.annotations // {} | keys | map(select(test("nats"))) | length)] | join(" ")')"

# The egress policy is DNS, Prometheus and the API server, and nothing else.
policy() { doc "$1" NetworkPolicy shell-reader-egress "${2:-.}"; }
cidr=(--set shellReader.apiServer.cilium=false --set 'shellReader.apiServer.cidrs={10.0.0.0/24}')
check "policy: selects the shell reader pod, egress only" "shell-reader-mcp Egress" \
  "$(policy "$out" '[.spec.podSelector.matchLabels."app.kubernetes.io/name", (.spec.policyTypes | join(","))] | join(" ")')"
check "policy: DNS and Prometheus by default" "kube-system monitoring" \
  "$(policy "$out" '[.spec.egress[].to[].namespaceSelector.matchLabels."kubernetes.io/metadata.name"] | join(" ")')"
check "policy: Prometheus port follows the URL" 9091 \
  "$(policy "$(render --set shellReader.prometheusUrl=http://prom.obs:9091)" '.spec.egress[1].ports[0].port')"
check "policy: Prometheus namespace follows the URL" obs \
  "$(policy "$(render --set shellReader.prometheusUrl=http://prom.obs.svc:9091)" '.spec.egress[1].to[0].namespaceSelector.matchLabels."kubernetes.io/metadata.name"')"
check "policy: no rule allows every destination" 0 \
  "$(policy "$(render "${cidr[@]}")" '.spec.egress[].to[] | select(.ipBlock.cidr == "0.0.0.0/0")' | count)"
check "policy: API server ranges are allowed on 443 and 6443" "10.0.0.0/24 443,6443" \
  "$(policy "$(render "${cidr[@]}")" '.spec.egress[2] | [.to[0].ipBlock.cidr, ([.ports[].port] | join(","))] | join(" ")')"
check "policy: https with no port reads 443" 443 \
  "$(policy "$(render --set shellReader.prometheusUrl=https://prom.obs)" '.spec.egress[1].ports[0].port')"
check "policy: service.namespace.svc.cluster.local reads its namespace" obs \
  "$(policy "$(render --set shellReader.prometheusUrl=http://prom.obs.svc.cluster.local:9090)" '.spec.egress[1].to[0].namespaceSelector.matchLabels."kubernetes.io/metadata.name"')"
check "policy: DNS only to CoreDNS pods" "k8s-app=kube-dns" \
  "$(policy "$out" '.spec.egress[0].to[0].podSelector.matchLabels | to_entries | .[] | .key + "=" + .value')"
check "policy: Prometheus only to its pods, by default labels" "app.kubernetes.io/name=prometheus" \
  "$(policy "$out" '.spec.egress[1].to[0].podSelector.matchLabels | to_entries | .[] | .key + "=" + .value')"
check "policy: the Prometheus pod labels follow shellReader.prometheusPodSelector" "app=prom" \
  "$(policy "$(render --set shellReader.prometheusPodSelector.app=prom --set 'shellReader.prometheusPodSelector.app\.kubernetes\.io/name=null')" '.spec.egress[1].to[0].podSelector.matchLabels | to_entries | .[] | .key + "=" + .value')"
cilium() { doc "$1" CiliumNetworkPolicy shell-reader-apiserver "${2:-.}"; }
check "cilium: allows the kube-apiserver entity by default" kube-apiserver "$(cilium "$out" '.spec.egress[0].toEntities[0]')"
check "cilium: on the same pod" shell-reader-mcp "$(cilium "$out" '.spec.endpointSelector.matchLabels."app.kubernetes.io/name"')"
check "cilium: not rendered when only cidrs are set" 0 "$(cilium "$(render "${cidr[@]}")" | count)"
check "both set: the NetworkPolicy and the CiliumNetworkPolicy render" "1 1" \
  "$(b="$(render --set 'shellReader.apiServer.cidrs={10.0.0.0/24}')"; echo "$(policy "$b" | grep -c 'cidr: ') $(cilium "$b" | grep -c toEntities)")"

# The render refuses a setup that would hand the shell write or Secret access, leave it with no
# route to the API server, or give the egress rule a Prometheus URL it cannot name a namespace for.
refused() { has "$(failure "$@")" "$REFUSAL"; }
none=(--set shellReader.apiServer.cilium=false)
REFUSAL='kubernetesAccess.write.namespaces empty'
check "refused: write access (kubernetesAccess.write.namespaces)" yes "$(refused --set 'kubernetesAccess.write.namespaces={apps}')"
check "refused: write access in the RBAC release too" yes "$(refused --set rbac.render=cluster --set 'kubernetesAccess.write.namespaces={apps}')"
REFUSAL='kubernetesAccess.secretRead off'
check "refused: Secret read in a namespace" yes "$(refused --set 'kubernetesAccess.secretRead.namespaces={kube-system}')"
check "refused: Secret read cluster-wide" yes "$(refused --set kubernetesAccess.secretRead.clusterWide=true)"
check "refused: Secret read in the RBAC release too" yes "$(refused --set rbac.render=cluster --set kubernetesAccess.secretRead.clusterWide=true)"
REFUSAL='shellReader.apiServer.cilium=true or shellReader.apiServer.cidrs'
check "refused: no rule to the API server" yes "$(refused "${none[@]}")"
empty_list="$(mktemp)"; trap 'rm -f "$empty_list"' EXIT
printf 'shellReader:\n  apiServer:\n    cilium: false\n    cidrs: []\n' >"$empty_list"
check "refused: an empty cidrs list and no Cilium" yes "$(refused -f "$empty_list")"
REFUSAL='entries must be CIDR ranges'
check "refused: a cidrs entry that is not a CIDR" yes "$(refused --set 'shellReader.apiServer.cidrs={not-a-cidr}')"
for c in 0.0.0.0/0 ::/0 10.0.0.0/33 999.1.1.1/24 10.0.0.0/0 ::1/129 fe80:::1/64 10.0.0.0; do
  check "refused: cidrs entry $c" yes "$(refused "${none[@]}" --set "shellReader.apiServer.cidrs={$c}")"
done
for c in 10.0.0.0/24 192.168.1.0/32 fd00::/8 2001:db8::1/128; do
  check "accepted: cidrs entry $c" no "$(refused "${none[@]}" --set "shellReader.apiServer.cidrs={$c}")"
done
REFUSAL='cidrs must be a list'
check "refused: cidrs that is not a list" yes "$(refused --set shellReader.apiServer.cidrs=10.0.0.0/24)"
REFUSAL='shellReader.apiServer.cilium=true or shellReader.apiServer.cidrs'
check "accepted: cidrs alone" no "$(refused "${cidr[@]}")"
check "accepted: both Cilium and cidrs" no "$(refused --set 'shellReader.apiServer.cidrs={10.0.0.0/24}')"
REFUSAL='the Prometheus URL'
for url in http://10.0.0.5:9090 http://prom:9090 http://prom.obs:9090/api http://prom.obs:9090/ ftp://prom.obs:9090 prom.obs:9090 'http://prom.obs:x'; do
  check "refused: Prometheus URL $url" yes "$(refused --set "shellReader.prometheusUrl=$url")"
done
check "refused: an empty Prometheus URL" yes "$(refused --set shellReader.prometheusUrl=)"
REFUSAL='must be a string'
check "refused: a Prometheus URL that is not a string" yes "$(refused --set shellReader.prometheusUrl=9090)"

# The crew's own programs: an image pinned by digest, mounted read-only, first on PATH.
digest="sha256:$(printf 'a%.0s' $(seq 1 64))"
toolbox() { render "${gvisor[@]}" --set "shellReader.toolbox.image=$1"; }
tb="$(toolbox "ghcr.io/example/toolbox@$digest")"
check "toolbox: none by default, and the tools directory is the image's" "null 0" \
  "$(server "$out" .spec.imageVolumes) $(env_of "$out" SANDBOX_TOOLS_DIR | count)"
check "toolbox: mounted at /toolbox by digest" "1 ghcr.io/example/toolbox@$digest /toolbox" \
  "$(server "$tb" '.spec.imageVolumes | [length, .[0].image, .[0].mountPath] | join(" ")')"
check "toolbox: its programs come first" "/toolbox/bin:/workspace/reader-bin" "$(env_of "$tb" SANDBOX_TOOLS_DIR)"
for image in ghcr.io/example/toolbox:1.0 ghcr.io/example/toolbox "ghcr.io/example/toolbox@sha256:abc" "@$digest" 5; do
  check "refused: toolbox image $image" yes \
    "$(has "$(failure "${gvisor[@]}" --set "shellReader.toolbox.image=$image")" 'must be pinned by digest')"
done

# The egress the operator enforces on the pod, declared by the server itself.
egress_of() { yq -N -o=json -I=0 'select(.kind == "MCPServer" and .metadata.name == "shell-reader-mcp") | .spec.egress' <<<"$1" | sed '/^$/d;/^null$/d'; }
check "egress: the shell reader declares Prometheus" \
  '{"allowedServices":[{"name":"prom","namespace":"obs","ports":[9091]}]}' \
  "$(egress_of "$(render "${gvisor[@]}" --set shellReader.prometheusUrl=http://prom.obs:9091)")"
check "egress: a values entry replaces it" '{"allowedHosts":["api.example.com"]}' \
  "$(egress_of "$(render "${gvisor[@]}" --set 'egress.mcpServers.shell-reader-mcp.allowedHosts[0]=api.example.com')")"

[ "$failures" = 0 ] || exit 1
echo "all passed"
