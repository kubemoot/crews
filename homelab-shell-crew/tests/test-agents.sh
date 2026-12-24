#!/usr/bin/env bash
# Render tests for the homelab-shell crew's shape: exactly three Agents (the coordinator, the
# cluster-shell gatherer and the shell-checker), one MCP server (the shell reader) and nothing
# else: no other MCP server, no workspace server, no advisor, no RAG source, no catalog or
# quality policy.
# Needs helm and yq.
# Run from anywhere: homelab-shell-crew/tests/test-agents.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

out="$(render)"
kinds() { yq -N '.kind + " " + .metadata.name' <<<"$1" | sort; }

check "renders exactly the coordinator, cluster-shell and the checker as Agents" "cluster-shell shell-checker shell-coordinator" \
  "$(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$out" | sort | paste -sd' ' -)"
check "renders exactly one MCPServer, the shell reader" "shell-reader-mcp" \
  "$(yq -N 'select(.kind == "MCPServer") | .metadata.name' <<<"$out" | paste -sd' ' -)"
check "renders exactly one MCPGateway" "homelab-shell-gateway" "$(yq -N 'select(.kind == "MCPGateway") | .metadata.name' <<<"$out")"
check "the kinds the crew renders" \
  "$(printf '%s\n' 'Agent cluster-shell' 'Agent shell-checker' 'Agent shell-coordinator' 'ClusterRole t-kubernetes-mcp' 'ClusterRole t-kubernetes-mcp-read' \
    'ClusterRoleBinding t-kubernetes-mcp' 'CiliumNetworkPolicy shell-reader-apiserver' 'ConfigMap homelab-shell-fitness' 'Crew homelab-shell' 'CrewSchedulingPolicy homelab-shell-scheduling' \
    'MCPGateway homelab-shell-gateway' 'MCPServer shell-reader-mcp' 'NetworkPolicy shell-reader-egress' 'PromptModule cluster-shell' \
    'PromptModule homelab-shell-crew' 'PromptModule shell-checker' 'PromptModule shell-coordinator' 'PromptModule worker' 'ServiceAccount t-kubernetes-mcp' | sort)" \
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
check "the agent description opens with what it reads" yes "$(grep -q '^Reads ' <<<"$(agent cluster-shell .spec.description)" && echo yes || echo no)"
for phrase in 'shell programs' kubectl Prometheus jq grep; do
  check "the shell agent's description names $phrase" yes "$(has "$(agent cluster-shell .spec.description)" "$phrase")"
done
checker() { agent shell-checker "$1"; }
check "the checker is an analyst that fact-checks" "analyst fact-check" "$(checker '[.spec.discussRole, .spec.work] | join(" ")')"
check "the checker has no domains, so it joins every review" null "$(checker .spec.domains)"
check "the checker answers without thinking first" false "$(checker .spec.think)"
tools='.spec.enabledTools | join(",")'
check "the checker has only the shell agent's two tools" "$(agent cluster-shell "$tools")" "$(checker "$tools")"
defaults="$(render --set-json 'egress.agentsDefault={}')"
check "the checker takes the default egress of agents" "{}" "$(doc "$defaults" Agent shell-checker '.spec.egress | to_json(0)')"
check "the checker's prompt is ordered after the shell agent's" 35 "$(doc "$out" PromptModule shell-checker .spec.order)"
check "the checker declares no workspace access: the chart renders no workspace server" null "$(checker .spec.workspace)"
check "the checker loads the crew and its own module" "homelab-shell-crew,shell-checker" \
  "$(checker '.spec.promptRefs | join(",")')"
check "the checker's description names the other route" yes "$(has "$(checker .spec.description)" 'by another route')"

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
