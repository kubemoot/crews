#!/usr/bin/env bash
# Render tests for the Helm release list (kubernetesAccess.helmReleases): helm-releases-mcp is the
# one tool server that may list Secrets for it, under its own ServiceAccount, and it offers
# helm_list and nothing else. The general Kubernetes server gets neither the tool nor the grant.
# Needs helm and yq.
# Run from anywhere: homelab-pilot-crew/tests/test-helm-releases.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

server=helm-releases-mcp
account="t-$server"
config_secret="$account-config"
k8s_server=t-kubernetes-mcp
scope=kubernetesAccess.helmReleases
on=(--set "$scope.enabled=true")
wide=("${on[@]}" --set "$scope.clusterWide=true")
listed=("${on[@]}" --set "$scope.namespaces={apps,kube-system,apps}")
secret_read=(--set 'kubernetesAccess.secretRead.namespaces={kube-system}')

doc() { yq -N "select(.kind == \"$2\" and .metadata.name == \"$3\") | $4" <<<"$1"; }
mcp() { doc "$1" MCPServer "$2" "$3"; }
config_of() { doc "$1" Secret "$2" '.stringData."config.toml"'; }
tools_line() { config_of "$1" "$2" | grep '^enabled_tools' || true; }
# Every object of the release list, by kind and name.
objects() { yq -N 'select(.metadata.name | test("helm-releases")) | .kind + "/" + .metadata.name' <<<"$1" | sort | paste -sd, -; }
# The rules of a role as one JSON line.
rules_of() { yq -N -o=json -I=0 "select(.kind == \"$2\" and .metadata.name == \"$account\") | .rules" <<<"$1" | sort -u; }
# The bindings of the release list's account, as "Kind namespace roleKind".
bindings() {
  yq -N "select((.kind == \"RoleBinding\" or .kind == \"ClusterRoleBinding\") and ([.subjects[].name] | contains([\"$account\"]))) | .kind + \" \" + (.metadata.namespace // \"-\") + \" \" + .roleRef.kind" <<<"$1" | sort | paste -sd, -
}
# Every role bound to the general Kubernetes account that names Secrets.
k8s_secret_roles() {
  local role
  for role in $(yq -N "select((.kind == \"RoleBinding\" or .kind == \"ClusterRoleBinding\") and ([.subjects[].name] | contains([\"$k8s_server\"]))) | .roleRef.name" <<<"$1" | sort -u); do
    yq -N "select((.kind == \"ClusterRole\" or .kind == \"Role\") and .metadata.name == \"$role\") | select([.rules[].resources[]] | contains([\"secrets\"])) | .metadata.name" <<<"$1"
  done
}
agents_with_helm_list() { yq -N 'select(.kind == "Agent" and ([.spec.enabledTools // [] | .[]] | contains(["helm_list"]))) | .metadata.name' <<<"$1" | paste -sd, -; }
failure() { { render "$@" >/dev/null; } 2>&1 || true; }
override() { mcp "$1" "$server" '.spec.toolOverrides[] | select(.name == "helm_list") | .description'; }
module() { doc "$1" PromptModule k8s-helm .spec.content; }
agent() { doc "$1" Agent k8s-helm "$2"; }

default_out="$(render)"
wide_out="$(render "${wide[@]}")"
listed_out="$(render "${listed[@]}")"

# Off: nothing renders, and a scope alone turns nothing on.
check "off: no object of the release list renders" "" "$(objects "$default_out")"
check "off with a scope set: nothing renders" "" "$(objects "$(render --set "$scope.clusterWide=true")")"
check "a null block is off" "" "$(objects "$(render --set "$scope=null")")"
check "off: the k8s-helm agent reads Flux HelmRelease objects" resources_list "$(agent "$default_out" '.spec.enabledTools | join(",")')"

# Enabled with no scope, and a boolean in place of the block, fail the render.
err="$(failure "${on[@]}")"
check "enabled with no scope fails and names clusterWide" yes "$(has "$err" "$scope.clusterWide=true")"
check "enabled with no scope fails and names namespaces" yes "$(has "$err" "$scope.namespaces")"
check "enabled with no scope fails in the RBAC release too" yes "$(has "$(failure "${on[@]}" --set rbac.render=cluster)" "$scope.namespaces")"
check "a boolean true block fails and names the shape" yes "$(has "$(failure --set "$scope=true")" "$scope.enabled")"
check "an empty namespace fails" yes "$(has "$(failure "${on[@]}" --set "$scope.namespaces={apps,}")" "non-empty namespace names")"
check "a string of namespaces fails" yes "$(has "$(failure "${on[@]}" --set "$scope.namespaces=apps")" "must be a list of namespaces")"

# Cluster-wide: the server, its account, a ClusterRole with only the stated rules and its binding.
stated_rules='[{"apiGroups":[""],"resources":["secrets"],"verbs":["list"]}]'
check "clusterWide: the objects" \
  "ClusterRole/$account,ClusterRoleBinding/$account,MCPServer/$server,Secret/$config_secret,ServiceAccount/$account" "$(objects "$wide_out")"
check "clusterWide: the role holds only list on Secrets" "$stated_rules" "$(rules_of "$wide_out" ClusterRole)"
check "clusterWide: one ClusterRoleBinding" "ClusterRoleBinding - ClusterRole" "$(bindings "$wide_out")"
check "clusterWide wins over namespaces" "ClusterRoleBinding - ClusterRole" \
  "$(bindings "$(render "${wide[@]}" --set "$scope.namespaces={apps}")")"

# Namespaces: a Role and RoleBinding in each, once, and no ClusterRole.
check "namespaces: a RoleBinding to a Role in each" "RoleBinding apps Role,RoleBinding kube-system Role" "$(bindings "$listed_out")"
check "namespaces: a Role in each" "apps,kube-system" \
  "$(yq -N "select(.kind == \"Role\" and .metadata.name == \"$account\") | .metadata.namespace" <<<"$listed_out" | sort | paste -sd, -)"
check "namespaces: the roles hold only list on Secrets" "$stated_rules" "$(rules_of "$listed_out" Role)"
check "namespaces: no ClusterRole or ClusterRoleBinding" "" \
  "$(objects "$listed_out" | tr ',' '\n' | grep '^ClusterRole' || true)"

# The server: its own account, the Kubernetes server's image, helm_list alone, limits set.
check "server: its own ServiceAccount" "$account" "$(mcp "$wide_out" "$server" .spec.serviceAccountName)"
check "server: the Kubernetes server's image" "$(mcp "$wide_out" "$k8s_server" .spec.image)" "$(mcp "$wide_out" "$server" .spec.image)"
check "server: transport and security mode as the Kubernetes server" \
  "$(mcp "$wide_out" "$k8s_server" '.spec.transport + " " + .spec.securityMode')" "$(mcp "$wide_out" "$server" '.spec.transport + " " + .spec.securityMode')"
check "server: the command reads the mounted config" "$(mcp "$wide_out" "$k8s_server" '.spec.command | join(" ")')" "$(mcp "$wide_out" "$server" '.spec.command | join(" ")')"
check "server: its own config Secret is mounted" "$config_secret" "$(mcp "$wide_out" "$server" '.spec.secretVolumes[0].name')"
want_config='toolsets = ["helm"]
read_only = true
enabled_tools = ["helm_list"]
max_backend_response_bytes = 67108864'
check "server: the config is the helm toolset, read only, helm_list alone" "$want_config" "$(config_of "$wide_out" "$config_secret")"
check "server: write namespaces do not take it out of read-only mode" "$want_config" \
  "$(config_of "$(render "${wide[@]}" --set 'kubernetesAccess.write.namespaces={apps}')" "$config_secret")"
check "server: the reply limit is a value" yes \
  "$(has "$(config_of "$(render "${wide[@]}" --set mcpServers.helmReleases.maxResponseBytes=134217728)" "$config_secret")" "max_backend_response_bytes = 134217728")"
check "server: requests and limits are set" "100m 128Mi 500m 1Gi" \
  "$(mcp "$wide_out" "$server" '.spec.resources | .requests.cpu + " " + .requests.memory + " " + .limits.cpu + " " + .limits.memory')"
check "server: egress is the API server alone" '{"apiServer":true}' "$(mcp "$wide_out" "$server" '.spec.egress' | yq -o=json -I=0)"
check "server: an egress value replaces it" '{"bus":true}' \
  "$(mcp "$(render "${wide[@]}" --set "egress.mcpServers.$server.bus=true")" "$server" '.spec.egress' | yq -o=json -I=0)"
check "server: the smoke input lists one namespace" "helm_list apps" \
  "$(mcp "$listed_out" "$server" '.spec.smokeInputs[] | .name + " " + .arguments.namespace')"

# A null settings block renders what the chart's own values render.
null_out="$(render "${wide[@]}" --set mcpServers.helmReleases=null)"
limits_of() { mcp "$1" "$server" '.spec.resources' | yq -o=json -I=0 'sort_keys(..)'; }
check "null settings: the resource limits still render" "$(limits_of "$wide_out")" "$(limits_of "$null_out")"
check "null settings: the reply cap still renders" "$want_config" "$(config_of "$null_out" "$config_secret")"

# The description: facts only, and the scope the account has.
text="$(override "$wide_out")"
check "description: only DESCRIPTION and ASSERT lines" "" "$(grep -vE '^(DESCRIPTION|ASSERT) ' <<<"$text" || true)"
check "description: lists the server's own namespace unless all_namespaces" yes "$(has "$text" "only the server's own namespace")"
check "description: clusterWide reads every namespace" yes "$(has "$text" "of every namespace")"
check "description: says a large list is paged" yes "$(has "$text" "limit and offset return the releases in pages")"
check "description: limit and offset are described" limit,offset \
  "$(mcp "$wide_out" "$server" '.spec.toolOverrides[].parameters | keys | .[] | select(. == "limit" or . == "offset")' | paste -sd, -)"
check "description: names the granted namespaces" yes "$(has "$(override "$listed_out")" "only in these namespaces: apps, kube-system;")"

# One owner of the tool: the general server has no helm_list, no override and no Secret grant.
both_out="$(render "${wide[@]}" "${secret_read[@]}")"
for variant in "$wide_out" "$both_out"; do
  check "helmReleases: the Kubernetes server does not register helm_list" no "$(has "$(tools_line "$variant" "$k8s_server-config")" helm_list)"
  check "helmReleases: the Kubernetes server has no helm_list override" 0 \
    "$(mcp "$variant" "$k8s_server" '.spec.toolOverrides[].name' | grep -cx helm_list || true)"
  check "helmReleases: the Kubernetes server's description names no Helm releases" no "$(has "$(mcp "$variant" "$k8s_server" .spec.description)" "Helm releases")"
done
check "secretRead alone: the Kubernetes server registers helm_list" yes \
  "$(has "$(tools_line "$(render "${secret_read[@]}")" "$k8s_server-config")" helm_list)"
check "helmReleases gives the Kubernetes account no Secret rule" "" "$(k8s_secret_roles "$wide_out")"
check "with secretRead the Kubernetes account keeps its Secret role" "$k8s_server-secrets" "$(k8s_secret_roles "$both_out")"
check "with secretRead the release list keeps its own binding" "ClusterRoleBinding - ClusterRole" "$(bindings "$both_out")"

# Only the k8s-helm agent has the tool, and its role says what a statement rests on.
check "agents: only k8s-helm lists helm_list" k8s-helm "$(agents_with_helm_list "$wide_out")"
check "agents: only k8s-helm with every optional tool on" k8s-helm "$(agents_with_helm_list "$(render "${all_on[@]}" "${wide[@]}")")"
check "agent: its tools" helm_list,resources_list "$(agent "$wide_out" '.spec.enabledTools | join(",")')"
check "agent: the description names both sources" yes "$(has "$(agent "$wide_out" .spec.description)" "Helm's own release records and Flux HelmRelease objects")"
check "agent: the module says which source a statement rests on" yes "$(has "$(module "$wide_out")" "which of the two it rests on")"
check "agent: without helmReleases the module names one source" no "$(has "$(module "$default_out")" "which of the two it rests on")"
check "modules name only the agent's own tools" 0 "$(bash "$chart/../scripts/check-module-tools.sh" "$chart" "${wide[@]}" >/dev/null 2>&1; echo $?)"

# Install notes, the split release pair, and the shell reader, which shares no account with it.
check "notes: name the account and its scope" yes \
  "$(has "$(notes "${listed[@]}")" "$account account may list Secrets in apps, kube-system.")"
check "notes: the release that binds says it" yes "$(has "$(notes "${wide[@]}" --set rbac.render=cluster)" "$account account may list Secrets")"
check "notes: a release that binds nothing does not say it" no "$(has "$(notes "${wide[@]}" --set rbac.render=namespaced)" "may list Secrets")"
check "notes: off says nothing about it" no "$(has "$(notes)" "helm-releases")"
content() { yq -N -o json -I0 '.' <<<"$1" | sort; }
for variant in wide listed; do
  declare -n flags="$variant"
  whole="$(render "${flags[@]}")"
  split="$(content "$(render "${flags[@]}" --set rbac.render=cluster --set rbac.namePrefix=t)"; content "$(render "${flags[@]}" --set rbac.render=namespaced)")"
  check "$variant: the split pair equals one release" "$(content "$whole")" "$(sort <<<"$split")"
  unset -n flags
done
check "the shell reader renders beside it, as the Kubernetes account" "$k8s_server" \
  "$(mcp "$(render "${wide[@]}" --set shellReader.enabled=true --set shellReader.apiServer.cilium=true)" shell-reader-mcp .spec.serviceAccountName)"

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
echo "all passed"
