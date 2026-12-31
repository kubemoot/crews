#!/usr/bin/env bash
# Render tests for the homelab-shell crew's shape: exactly three Agents (the coordinator and the
# two gatherers, cluster-shell and cluster-witness), one MCP server (the shell reader) and nothing else that gathers: no
# other MCP server, no workspace server, no advisor, no RAG source, no catalog or quality policy.
# Needs helm and yq.
# Run from anywhere: homelab-shell-crew/tests/test-agents.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

out="$(render)"
kinds() { yq -N '.kind + " " + .metadata.name' <<<"$1" | sort; }

check "renders exactly the coordinator and the two gatherers as Agents" "shell-coordinator cluster-witness cluster-shell" \
  "$(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$out" | sort -r | paste -sd' ' -)"
check "renders exactly one MCPServer, the shell reader" "shell-reader-mcp" \
  "$(yq -N 'select(.kind == "MCPServer") | .metadata.name' <<<"$out" | paste -sd' ' -)"
check "renders exactly one MCPGateway" "homelab-shell-gateway" "$(yq -N 'select(.kind == "MCPGateway") | .metadata.name' <<<"$out")"
check "the kinds the crew renders" \
  "$(printf '%s\n' 'Agent cluster-shell' 'Agent cluster-witness' 'Agent shell-coordinator' 'ClusterRole t-kubernetes-mcp' 'ClusterRole t-kubernetes-mcp-read' \
    'ClusterRoleBinding t-kubernetes-mcp' 'CiliumNetworkPolicy shell-reader-apiserver' 'ConfigMap homelab-shell-fitness' 'Crew homelab-shell' 'CrewSchedulingPolicy homelab-shell-scheduling' \
    'MCPGateway homelab-shell-gateway' 'MCPServer shell-reader-mcp' 'NetworkPolicy shell-reader-egress' 'PromptModule cluster-shell' 'PromptModule cluster-witness' \
    'PromptModule homelab-shell-crew' 'PromptModule shell-coordinator' 'PromptModule worker' 'ServiceAccount t-kubernetes-mcp' | sort)" \
  "$(kinds "$out")"
check "no workspace server, advisor, RAG source, catalog or quality policy" 0 \
  "$(yq -N '.kind' <<<"$out" | grep -cE '^(RAGSource|MCPCatalog|MCPQualityPolicy|EmbeddingModel|Skill)$' || true)"
check "the crew is named homelab-shell" homelab-shell "$(doc "$out" Crew homelab-shell .metadata.name)"
check "the crew runs the panel archetype" panel "$(doc "$out" Crew homelab-shell .spec.archetype.name)"

agent() { doc "$out" Agent "$1" "$2"; }
check "the coordinator coordinates and answers" "coordinator answer" "$(agent shell-coordinator '[.spec.discussRole, .spec.work] | join(" ")')"
check "the coordinator has no tool and no gateway" "false" "$(agent shell-coordinator '.spec.deployment.env[] | select(.name == "KUBEMOOT_GATEWAY_ENABLED") | .value')"
check "the coordinator lists no enabled tool" null "$(agent shell-coordinator .spec.enabledTools)"
check "the coordinator answers without thinking first" false "$(agent shell-coordinator .spec.think)"
check "the shell agent is a tooler that gathers" "tooler gather" "$(agent cluster-shell '[.spec.discussRole, .spec.work] | join(" ")')"
check "the shell agent has only execute_code and validate_code, on the shell reader" "shell-reader-mcp/execute_code,shell-reader-mcp/validate_code" \
  "$(agent cluster-shell '.spec.enabledTools | join(",")')"
check "the shell agent writes to the workspace and reads none" write "$(agent cluster-shell .spec.workspace.access)"
check "the shell agent loads the crew, worker and its own module" "homelab-shell-crew,worker,cluster-shell" \
  "$(agent cluster-shell '.spec.promptRefs | join(",")')"
check "the coordinator loads the crew and its own module" "homelab-shell-crew,shell-coordinator" \
  "$(agent shell-coordinator '.spec.promptRefs | join(",")')"
check "the agent description opens with running programs" yes "$(grep -q '^Writes and runs short shell programs' <<<"$(agent cluster-shell .spec.description)" && echo yes || echo no)"
check "the agent description says it computes without a cluster" yes "$(has "$(agent cluster-shell .spec.description)" "with or without a cluster")"
check "the agent description still says it reads live cluster state" yes "$(has "$(agent cluster-shell .spec.description)" "reads live cluster state")"
for phrase in 'shell programs' kubectl Prometheus jq grep; do
  check "the shell agent's description names $phrase" yes "$(has "$(agent cluster-shell .spec.description)" "$phrase")"
done
check "the witness loads the crew, worker and its own module" "homelab-shell-crew,worker,cluster-witness" \
  "$(agent cluster-witness '.spec.promptRefs | join(",")')"
check "the witness description opens with what it reads" yes "$(grep -q '^Reads ' <<<"$(agent cluster-witness .spec.description)" && echo yes || echo no)"
# Same tools, access and declared needs as the shell agent, so scheduling treats both alike.
needs='[.spec.discussRole, .spec.work, .spec.think, .spec.maxTokens, .spec.capabilities, .spec.enabledTools, .spec.workspace, .spec.domains, .spec.discussChannels, .spec.deployment, .metadata.annotations, .metadata.labels."kubemoot.ai/role"] | @json'
# yq answers [] for each document the selection skips.
declared() { agent "$1" "$needs" | grep -v -x -F '[]'; }
check "the two gatherers declare the same tools and needs" "$(declared cluster-shell)" "$(declared cluster-witness)"
check "the two gatherers describe different perspectives" no \
  "$([ "$(agent cluster-shell .spec.triageSummary)" = "$(agent cluster-witness .spec.triageSummary)" ] && echo yes || echo no)"
egressed="$(render --set egress.agents.cluster-witness.internet=true)"
check "egress.agents.cluster-witness reaches the witness" true "$(doc "$egressed" Agent cluster-witness .spec.egress.internet)"
check "egress.agents.cluster-witness reaches no other agent" null "$(doc "$egressed" Agent cluster-shell .spec.egress)"
check "no agent names a model" 0 "$(yq -N 'select(.kind == "Agent") | .spec | (.model // "") + (.modelRef // "")' <<<"$out" | count)"

# The split release pair: the tenant renders the agents and the server, the admin only the RBAC.
tenant="$(render --set rbac.render=namespaced)"
admin="$(render --set rbac.render=cluster --set rbac.namePrefix=crew-x)"
check "namespaced release: every agent and the server, no RBAC object" "3 1 0" \
  "$(echo "$(yq -N 'select(.kind == "Agent")' <<<"$tenant" | grep -c '^kind: Agent') $(yq -N 'select(.kind == "MCPServer")' <<<"$tenant" | grep -c '^kind: MCPServer') $(yq -N 'select(.kind == "ClusterRole" or .kind == "ClusterRoleBinding" or .kind == "RoleBinding")' <<<"$tenant" | grep -c '^kind: ' || true)")"
check "cluster release: RBAC only, no Agent, server or ServiceAccount" "0" \
  "$(yq -N 'select(.kind == "Agent" or .kind == "MCPServer" or .kind == "ServiceAccount" or .kind == "Crew")' <<<"$admin" | grep -c '^kind: ' || true)"
check "rbac.render rejects another value" yes "$(has "$(failure --set rbac.render=nonsense)" 'rbac.render must be')"

# The signal tool switch only changes the reply words the prompts teach.
off_signal="$(render --set discussion.signalTool.enabled=false)"
check "signal tool off: the worker module teaches the reply words" yes "$(has "$off_signal" 'NOTHING_TO_ADD')"
check "signal tool on: no reply word is taught" no "$(has "$out" 'NOTHING_TO_ADD')"

[ "$failures" = 0 ] || exit 1
echo "all passed"
