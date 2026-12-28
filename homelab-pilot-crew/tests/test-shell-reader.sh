#!/usr/bin/env bash
# Render tests for the optional shell reader (shellReader.enabled): off renders none of it and
# leaves the compute agent as it was; on renders the shell-reader-mcp server (the code-sandbox
# image in reader mode, as the read-only Kubernetes ServiceAccount, under the sandbox's runtime
# class), its egress policy (DNS, the API server, Prometheus), the cluster-shell agent with the
# two sandbox tools, and a prompt that names no metric. Needs helm and yq.
# Run from anywhere: homelab-pilot-crew/tests/test-shell-reader.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

on=(--set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set mcpServers.codeSandbox.runtimeClassName=gvisor)
off="$(render)"
out="$(render "${on[@]}")"
server() { yq -N 'select(.kind == "MCPServer" and .metadata.name == "shell-reader-mcp")' <<<"$1" | sed '/^$/d'; }
agent() { yq -N "select(.kind == \"Agent\" and .metadata.name == \"$2\") | $3" <<<"$1" | sed '/^$/d'; }
# The first two tools of an agent, joined.
first_tools() { agent "$1" "$2" '[.spec.enabledTools[0], .spec.enabledTools[1]] | join(",")'; }
# The render's failure message, with the failure itself not ending the script.
# shellcheck disable=SC2069  # stderr is the point: it goes to the capture, stdout is dropped
failure() { helm template t "$chart" --set ragSources.enabled=false "$@" 2>&1 >/dev/null || true; }
env_of() { server "$1" | yq -N ".spec.env[] | select(.name == \"$2\") | .value"; }
count() { grep -c . || true; }

# Off by default: nothing of the shell reader renders, and no agent, tool or module of it.
check "off: no shell-reader MCPServer" 0 "$(server "$off" | count)"
check "off: no cluster-shell agent" 0 "$(agent "$off" cluster-shell .metadata.name | count)"
check "off: no cluster-shell prompt module" 0 "$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "cluster-shell")' <<<"$off" | count)"
check "off: no shell-reader network policy" 0 "$(yq -N 'select(.metadata.name | test("^shell-reader")) | .metadata.name' <<<"$off" | count)"
check "off: nothing in the render names the shell reader" 0 "$(grep -c -e 'shell-reader' -e 'cluster-shell' <<<"$off" || true)"
check "off: compute keeps the bare tool names" "execute_code,validate_code" \
  "$(first_tools "$off" compute)"
check "off: values.yaml says false" false "$(yq -N '.shellReader.enabled' "$chart/values.yaml")"

# On: the server.
check "on: the server renders once" shell-reader-mcp "$(server "$out" | yq -N '.metadata.name')"
check "on: the server runs the code-sandbox image" \
  "$(yq -N 'select(.kind == "MCPServer" and .metadata.name == "code-sandbox-mcp") | .spec.image' <<<"$out")" \
  "$(server "$out" | yq -N '.spec.image')"
check "on: the image follows the code-sandbox image value" "ghcr.io/example/sandbox:9" \
  "$(server "$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set mcpServers.codeSandbox.image=ghcr.io/example/sandbox:9)" | yq -N '.spec.image')"
check "on: transport http" http "$(server "$out" | yq -N '.spec.transport')"
check "on: mode reader" reader "$(env_of "$out" SANDBOX_MODE)"
check "on: execution timeout 25" 25 "$(env_of "$out" EXECUTION_TIMEOUT)"
check "on: runs under gvisor, from the code-sandbox value" gvisor "$(server "$out" | yq -N '.spec.runtimeClassName')"
check "on: no runtime class when the code sandbox has none" null "$(server "$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true)" | yq -N '.spec.runtimeClassName')"
check "on: the read-only Kubernetes ServiceAccount" t-kubernetes-mcp "$(server "$out" | yq -N '.spec.serviceAccountName')"
check "on: that account exists" t-kubernetes-mcp \
  "$(yq -N 'select(.kind == "ServiceAccount" and .metadata.name == "t-kubernetes-mcp") | .metadata.name' <<<"$out")"
check "on: Prometheus is the crew's Prometheus endpoint" \
  "$(yq -N '.mcpServers.prometheus.endpoint' "$chart/values.yaml")" "$(env_of "$out" PROMETHEUS_URL)"
check "on: shellReader.prometheusUrl overrides it" "http://prom.obs:9091" \
  "$(env_of "$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set shellReader.prometheusUrl=http://prom.obs:9091)" PROMETHEUS_URL)"
check "on: the code sandbox runs programs in a second container with no credential" '{}' \
  "$(yq -N -o=json -I=0 'select(.kind == "MCPServer" and .metadata.name == "code-sandbox-mcp") | .spec.isolatedExecution' <<<"$out" | sed '/^$/d;/^null$/d')"
# Its limits are its own: it lists the whole cluster as JSON and starts kubectl many times, which the code sandbox does not.
check "on: resource limits as the code sandbox" \
  "$(yq -N 'select(.kind == "MCPServer" and .metadata.name == "code-sandbox-mcp") | .spec.resources | [.requests.cpu, .requests.memory] | join(",")' <<<"$out" | sed '/^$/d')" \
  "$(server "$out" | yq -N '.spec.resources | [.requests.cpu, .requests.memory] | join(",")')"
check "on: CPU for a loop of kubectl calls" "2" "$(server "$out" | yq -N '.spec.resources.limits.cpu')"
check "on: memory for a listing of the whole cluster" "1Gi" "$(server "$out" | yq -N '.spec.resources.limits.memory')"
check "on: runs non-root as the sandbox does" "true 1000 1000" \
  "$(server "$out" | yq -N '.spec.securityContext | [.runAsNonRoot, .runAsUser, .runAsGroup] | join(" ")')"
check "on: no Secret mounted, no sidecar, no bus credential" "0 0 0" \
  "$(server "$out" | yq -N '[(.spec.secretVolumes // [] | length), (.spec.sidecars // [] | length), (.metadata.annotations // {} | keys | map(select(test("nats"))) | length)] | join(" ")')"
check "on: programs run in their own container, which alone gets the token" true "$(server "$out" | yq -N '.spec.isolatedExecution.clusterAccess')"
check "on: a Kubernetes MCP server is required" yes \
  "$(has "$(failure --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set mcpServers.kubernetes.enabled=false)" 'shellReader.enabled needs mcpServers.kubernetes.enabled')"

# On: no new RBAC. The account the shell runs as holds no Secret read unless kubernetesAccess.secretRead
# grants it, with the shell reader on or off.
rbac() { yq -N 'select(.kind == "ClusterRole" or .kind == "Role" or .kind == "ClusterRoleBinding" or .kind == "RoleBinding") | .metadata.name + " " + .kind' <<<"$1" | sort; }
check "on: the shell reader adds no Role, ClusterRole or binding" "$(rbac "$off")" "$(rbac "$out")"
check "on: no role grants Secret read, a wildcard resource, verb or apiGroup" 0 \
  "$(yq -N 'select(.kind == "ClusterRole" or .kind == "Role") | .rules[] | select((.resources // [] | contains(["secrets"])) or (.resources // [] | contains(["*"])) or (.verbs // [] | contains(["*"])) or (.apiGroups // [] | contains(["*"])))' <<<"$out" | count)"

# On: the egress policy is DNS, Prometheus and the API server, and nothing else.
policy() { yq -N 'select(.kind == "NetworkPolicy" and .metadata.name == "shell-reader-egress")' <<<"$1"; }
check "policy: selects the shell reader pod, egress only" "shell-reader-mcp Egress" \
  "$(policy "$out" | yq -N '[.spec.podSelector.matchLabels."app.kubernetes.io/name", (.spec.policyTypes | join(","))] | join(" ")')"
check "policy: DNS and Prometheus by default" "kube-system monitoring" \
  "$(policy "$out" | yq -N '[.spec.egress[].to[].namespaceSelector.matchLabels."kubernetes.io/metadata.name"] | join(" ")')"
check "policy: Prometheus port follows the URL" 9091 \
  "$(policy "$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set shellReader.prometheusUrl=http://prom.obs:9091)" | yq -N '.spec.egress[1].ports[0].port')"
check "policy: Prometheus namespace follows the URL" obs \
  "$(policy "$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set shellReader.prometheusUrl=http://prom.obs.svc:9091)" | yq -N '.spec.egress[1].to[0].namespaceSelector.matchLabels."kubernetes.io/metadata.name"')"
check "policy: no rule allows every destination" 0 \
  "$(policy "$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set 'shellReader.apiServer.cidrs={10.0.0.0/24}')" | yq -N '.spec.egress[].to[] | select(.ipBlock.cidr == "0.0.0.0/0")' | count)"
check "policy: API server ranges are allowed on 443 and 6443" "10.0.0.0/24 443,6443" \
  "$(policy "$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set 'shellReader.apiServer.cidrs={10.0.0.0/24}')" | yq -N '.spec.egress[2] | [.to[0].ipBlock.cidr, ([.ports[].port] | join(","))] | join(" ")')"
check "policy: a service name without a namespace fails the render" yes \
  "$(has "$(failure --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set shellReader.prometheusUrl=http://prom:9090)" 'service.namespace')"
check "policy: DNS only to CoreDNS pods" "k8s-app=kube-dns" \
  "$(policy "$out" | yq -N '.spec.egress[0].to[0].podSelector.matchLabels | to_entries | .[] | .key + "=" + .value')"
check "policy: Prometheus only to its pods, by default labels" "app.kubernetes.io/name=prometheus" \
  "$(policy "$out" | yq -N '.spec.egress[1].to[0].podSelector.matchLabels | to_entries | .[] | .key + "=" + .value')"
check "policy: the Prometheus pod labels follow shellReader.prometheusPodSelector" "app=prom" \
  "$(policy "$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set shellReader.prometheusPodSelector.app=prom --set 'shellReader.prometheusPodSelector.app\.kubernetes\.io/name=null')" | yq -N '.spec.egress[1].to[0].podSelector.matchLabels | to_entries | .[] | .key + "=" + .value')"
cilium() { yq -N 'select(.kind == "CiliumNetworkPolicy" and .metadata.name == "shell-reader-apiserver")' <<<"$1"; }
check "cilium: not rendered when only cidrs are set" 0 "$(cilium "$(render --set shellReader.enabled=true --set 'shellReader.apiServer.cidrs={10.0.0.0/24}')" | count)"
check "cilium: allows the kube-apiserver entity" kube-apiserver \
  "$(cilium "$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true)" | yq -N '.spec.egress[0].toEntities[0]')"

# On: the render refuses a setup that would hand the shell write or Secret access, leave it with no
# route to the API server, or give the egress rule a Prometheus URL it cannot name a namespace for.
refused() { has "$(failure --set shellReader.enabled=true "$@")" "$REFUSAL"; }
REFUSAL='kubernetesAccess.write.namespaces empty'
check "refused: write access (kubernetesAccess.write.namespaces)" yes \
  "$(refused --set shellReader.apiServer.cilium=true --set 'kubernetesAccess.write.namespaces={apps}')"
REFUSAL='kubernetesAccess.secretRead off'
check "refused: Secret read in a namespace" yes \
  "$(refused --set shellReader.apiServer.cilium=true --set 'kubernetesAccess.secretRead.namespaces={kube-system}')"
check "refused: Secret read cluster-wide" yes \
  "$(refused --set shellReader.apiServer.cilium=true --set kubernetesAccess.secretRead.clusterWide=true)"
REFUSAL='shellReader.apiServer.cilium=true or shellReader.apiServer.cidrs'
check "refused: no rule to the API server" yes "$(refused)"
empty_list="$(mktemp)"; trap 'rm -f "$empty_list"' EXIT
printf 'shellReader:\n  apiServer:\n    cidrs: []\n' >"$empty_list"
check "refused: an empty cidrs list and no Cilium" yes "$(refused -f "$empty_list")"
REFUSAL='entries must be CIDR ranges'
check "refused: a cidrs entry that is not a CIDR" yes "$(refused --set 'shellReader.apiServer.cidrs={not-a-cidr}')"
check "refused: an empty cidrs entry" yes "$(refused --set 'shellReader.apiServer.cidrs={}')"
REFUSAL='entries must be CIDR ranges'
for c in 0.0.0.0/0 ::/0 10.0.0.0/33 999.1.1.1/24 10.0.0.0/0 ::1/129 fe80:::1/64 10.0.0.0; do
  check "refused: cidrs entry $c" yes "$(refused --set "shellReader.apiServer.cidrs={$c}")"
done
for c in 10.0.0.0/24 192.168.1.0/32 fd00::/8 2001:db8::1/128; do
  check "accepted: cidrs entry $c" no "$(refused --set "shellReader.apiServer.cidrs={$c}")"
done
REFUSAL='shellReader.apiServer.cilium=true or shellReader.apiServer.cidrs'
check "accepted: cidrs alone" no "$(refused --set 'shellReader.apiServer.cidrs={10.0.0.0/24}')"
check "accepted: both Cilium and cidrs" no "$(refused --set shellReader.apiServer.cilium=true --set 'shellReader.apiServer.cidrs={10.0.0.0/24}')"
check "both set: the NetworkPolicy and the CiliumNetworkPolicy render" "1 1" \
  "$(b="$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set 'shellReader.apiServer.cidrs={10.0.0.0/24}')"; echo "$(policy "$b" | grep -c 'cidr: ') $(cilium "$b" | grep -c toEntities)")"
REFUSAL='cidrs must be a list'
check "refused: cidrs that is not a list" yes "$(refused --set shellReader.apiServer.cilium=true --set shellReader.apiServer.cidrs=10.0.0.0/24)"
REFUSAL='the Prometheus URL'
for url in http://10.0.0.5:9090 http://prom:9090 http://prom.obs:9090/api http://prom.obs:9090/ ftp://prom.obs:9090 prom.obs:9090 'http://prom.obs:x'; do
  check "refused: Prometheus URL $url" yes "$(refused --set shellReader.apiServer.cilium=true --set "shellReader.prometheusUrl=$url")"
done
check "refused: an empty Prometheus URL and an empty crew endpoint" yes \
  "$(refused --set shellReader.apiServer.cilium=true --set shellReader.prometheusUrl= --set mcpServers.prometheus.endpoint=)"
REFUSAL='must be a string'
check "refused: a Prometheus URL that is not a string" yes "$(refused --set shellReader.apiServer.cilium=true --set shellReader.prometheusUrl=9090)"
check "https with no port reads 443" 443 \
  "$(policy "$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set shellReader.prometheusUrl=https://prom.obs)" | yq -N '.spec.egress[1].ports[0].port')"
check "service.namespace.svc.cluster.local reads its namespace" obs \
  "$(policy "$(render --set shellReader.enabled=true --set shellReader.apiServer.cilium=true --set shellReader.prometheusUrl=http://prom.obs.svc.cluster.local:9090)" | yq -N '.spec.egress[1].to[0].namespaceSelector.matchLabels."kubernetes.io/metadata.name"')"
check "off: none of these refusals apply" no \
  "$(has "$(failure --set 'kubernetesAccess.write.namespaces={apps}' --set 'kubernetesAccess.secretRead.namespaces={kube-system}')" 'shellReader')"

# On: the agent.
check "agent: renders" cluster-shell "$(agent "$out" cluster-shell .metadata.name)"
check "agent: only execute_code and validate_code, on the shell reader" "shell-reader-mcp/execute_code,shell-reader-mcp/validate_code" \
  "$(agent "$out" cluster-shell '.spec.enabledTools | join(",")')"
check "agent: a tooler that gathers" "tooler gather" "$(agent "$out" cluster-shell '[.spec.discussRole, .spec.work] | join(" ")')"
check "agent: the description opens with what it reads" yes \
  "$(grep -q '^Reads ' <<<"$(agent "$out" cluster-shell .spec.description)" && echo yes || echo no)"
for phrase in 'shell programs' kubectl Prometheus jq grep; do
  check "agent: the description names $phrase" yes "$(has "$(agent "$out" cluster-shell .spec.description)" "$phrase")"
done
check "agent: loads the worker contracts and its own module" "homelab-pilot-crew,findings,worker,cluster-shell" \
  "$(agent "$out" cluster-shell '.spec.promptRefs | join(",")')"
check "on: compute names its server, since both servers offer the tools" "code-sandbox-mcp/execute_code,code-sandbox-mcp/validate_code" \
  "$(first_tools "$out" compute)"
check "on: only the shell, compute and the advisors hold execute_code" "cluster-shell compute k8s-advisor nvidia-gpu-advisor obs-advisor proxmox-advisor" \
  "$(yq -N 'select(.kind == "Agent") | select((.spec.enabledTools // []) | map(select(test("execute_code$"))) | length > 0) | .metadata.name' <<<"$out" | sort | paste -sd' ' -)"
# Each server has its own tool list: the fixture records the sandbox image both servers run.
check "on: every enabled tool is one a server lists" "" \
  "$(comm -23 <(agent_tools "$out" | sed 's|.*/||' | sort -u) <(yq -N '.servers[] | (.tools // []) + (.write // []) | .[]' "$chart/tests/server-tools.yaml" | sort -u) | paste -sd' ' -)"

# On: the prompt states a general method and holds nothing shaped to a question: no metric name,
# no query, no node or namespace, and it is under the same budget as every agent's.
prompt="$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "cluster-shell") | .spec.content' <<<"$out")"
check "prompt: renders, ADL" yes "$(grep -q '^DEFINE DOMAIN cluster-shell' <<<"$prompt" && echo yes || echo no)"
for word in temperature DCGM nvidia_smi nvidia gpu rig0 rig1 'sum(' 'rate(' 'up{' node_ kube_ container_ histogram_quantile; do
  check "prompt: holds no '$word'" 0 "$(grep -ci -F -- "$word" <<<"$prompt" || true)"
done
check "prompt: states what it could not verify" yes "$(has "$prompt" 'what you could not verify')"
check "prompt: looks first, lists before it asks by name" yes "$(has "$prompt" 'you look first')"
check "prompt: reads the error and changes the assumption" yes "$(has "$prompt" 'change the assumption')"
check "prompt: never hides a program's errors" yes "$(has "$prompt" 'never hides its errors')"
check "prompt: no dash characters" 0 "$(grep -c -e $'\xe2\x80\x94' -e $'\xe2\x80\x93' <<<"$prompt" || true)"
budget="$(sed -n 's/^prompt_budget=\([0-9]*\)$/\1/p' "$chart/tests/test-prompt-tools.sh")"
n=0
for m in $(agent "$out" cluster-shell '.spec.promptRefs[]'); do
  n=$((n + $(yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$m\") | .spec.content" <<<"$out" | wc -c)))
done
echo "     prompt size: cluster-shell $n of $budget, headroom $((budget - n))"
check "prompt: cluster-shell is under the prompt budget" yes "$([ "$n" -le "$budget" ] && echo yes || echo no)"

# The crew's own programs: an image pinned by digest, mounted read-only, first on PATH.
digest="sha256:$(printf 'a%.0s' $(seq 1 64))"
toolbox() { render "${on[@]}" --set "shellReader.toolbox.image=$1"; }
tb="$(toolbox "ghcr.io/example/toolbox@$digest")"
check "toolbox: none by default, and the tools directory is the image's" "null 0" \
  "$(server "$out" | yq -N .spec.imageVolumes) $(env_of "$out" SANDBOX_TOOLS_DIR | count)"
check "toolbox: mounted at /toolbox by digest" "1 ghcr.io/example/toolbox@$digest /toolbox" \
  "$(server "$tb" | yq -N '.spec.imageVolumes | [length, .[0].image, .[0].mountPath] | join(" ")')"
check "toolbox: its programs come first" "/toolbox/bin:/workspace/reader-bin" "$(env_of "$tb" SANDBOX_TOOLS_DIR)"
for image in ghcr.io/example/toolbox:1.0 ghcr.io/example/toolbox "ghcr.io/example/toolbox@sha256:abc" "@$digest" 5; do
  check "refused: toolbox image $image" yes \
    "$(has "$(failure "${on[@]}" --set "shellReader.toolbox.image=$image")" 'must be pinned by digest')"
done

# The egress the operator enforces on the two sandbox pods, declared by the servers themselves.
egress_of() { yq -N -o=json -I=0 "select(.kind == \"MCPServer\" and .metadata.name == \"$2\") | .spec.egress" <<<"$1" | sed '/^$/d;/^null$/d'; }
check "egress: the shell reader declares Prometheus" \
  '{"allowedServices":[{"name":"prom","namespace":"obs","ports":[9091]}]}' \
  "$(egress_of "$(render "${on[@]}" --set shellReader.prometheusUrl=http://prom.obs:9091)" shell-reader-mcp)"
check "egress: the code sandbox declares the bus and nothing else" '{"bus":true}' "$(egress_of "$out" code-sandbox-mcp)"
check "egress: a values entry replaces the shell reader's" '{"allowedHosts":["api.example.com"]}' \
  "$(egress_of "$(render "${on[@]}" --set 'egress.mcpServers.shell-reader-mcp.allowedHosts[0]=api.example.com')" shell-reader-mcp)"

[ "$failures" = 0 ] || exit 1
echo "all passed"
