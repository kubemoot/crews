#!/usr/bin/env bash
# Render tests for the shell's ServiceAccount and RBAC. The chart ships the account the shell
# reader runs as (<release>-kubernetes-mcp), a small read-only ClusterRole of the cluster-scoped
# kinds bound cluster-wide, and one namespaced read role bound by a RoleBinding in each namespace
# of kubernetesAccess.namespaces or by one ClusterRoleBinding with clusterWide. No role grants
# a write verb, a Secret or a wildcard, whatever the values. Needs helm and yq.
# Run from anywhere: homelab-shell-crew/tests/test-rbac.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

out="$(render)"
res_of() { doc "$1" ClusterRole "$2" '.rules[].resources[]' | sort | paste -sd, -; }
verbs_of() { doc "$1" ClusterRole "$2" '.rules[].verbs[]' | sort -u | paste -sd, -; }
groups_of() { doc "$1" ClusterRole "$2" '.rules[].apiGroups[] | select(. == "") = "(core)"' | sort -u | paste -sd, -; }
bound() { yq -N "select((.kind == \"RoleBinding\" or .kind == \"ClusterRoleBinding\") and .roleRef.name == \"$2\") | .kind + \" \" + (.metadata.namespace // \"-\")" <<<"$1" | sort | paste -sd, -; }
subjects() { yq -N "select((.kind == \"RoleBinding\" or .kind == \"ClusterRoleBinding\") and .roleRef.name == \"$2\") | .subjects[] | .namespace + \"/\" + .name" <<<"$1" | sort -u | paste -sd, -; }
# The rules of every ClusterRole and Role of a render that grant what they must not.
unsafe_rules() {
  yq -N -o=json -I=0 'select(.kind == "ClusterRole" or .kind == "Role") | .rules[]
    | select((.resources // [] | contains(["secrets"])) or (.resources // [] | contains(["*"])) or (.resources // [] | contains(["pods/exec"]))
      or (.verbs // [] | contains(["*"])) or (.verbs // [] | contains(["create"])) or (.verbs // [] | contains(["update"])) or (.verbs // [] | contains(["patch"])) or (.verbs // [] | contains(["delete"])) or (.verbs // [] | contains(["deletecollection"]))
      or (.apiGroups // [] | contains(["*"])) or (.resourceNames // [] | contains(["*"])))' <<<"$1" | count
}

# The account and its two roles.
check "the shell reader runs as the chart's ServiceAccount" t-kubernetes-mcp "$(doc "$out" MCPServer shell-reader-mcp .spec.serviceAccountName)"
check "the account is in the release namespace" "$(helm template t "$chart" --namespace shell-ns | yq -N 'select(.kind == "ServiceAccount") | .metadata.namespace')" shell-ns
check "default values: the cluster-scoped role is bound cluster-wide" "ClusterRoleBinding -" "$(bound "$out" t-kubernetes-mcp)"
check "default values: no read binding (nothing listed, clusterWide false)" "" "$(bound "$out" t-kubernetes-mcp-read)"
check "default values: only the cluster-scoped role is bound, to the account" "shell-ns" "$(subjects "$(helm template t "$chart" --namespace shell-ns)" t-kubernetes-mcp | sed 's|/.*||')"
check "default values: exactly one ClusterRoleBinding and no RoleBinding" "1 0" \
  "$(echo "$(yq -N 'select(.kind == "ClusterRoleBinding") | .metadata.name' <<<"$out" | count) $(yq -N 'select(.kind == "RoleBinding") | .metadata.name' <<<"$out" | count)")"
check "the cluster-scoped role names only the reviewed kinds" \
  "busaccesses,clusterrolebindings,clusterroles,crewarchetypes,customresourcedefinitions,kubemootconfigs,mootarchetypes,moots,namespaces,nodes,persistentvolumes,storageclasses" "$(res_of "$out" t-kubernetes-mcp)"
check "the cluster-scoped role names only reviewed API groups" "(core),apiextensions.k8s.io,kubemoot.ai,rbac.authorization.k8s.io,storage.k8s.io" "$(groups_of "$out" t-kubernetes-mcp)"
check "the cluster-scoped role only reads" "get,list,watch" "$(verbs_of "$out" t-kubernetes-mcp)"
check "the namespaced role only reads" "get,list,watch" "$(verbs_of "$out" t-kubernetes-mcp-read)"
check "the namespaced role names no Secret" 0 "$(res_of "$out" t-kubernetes-mcp-read | tr ',' '\n' | grep -c -x -e secrets -e 'secrets/.*' || true)"
check "only two ClusterRoles render" "t-kubernetes-mcp t-kubernetes-mcp-read" "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$out" | sort | paste -sd' ' -)"
check "no binding reaches a built-in role" 0 "$(yq -N 'select((.kind == "ClusterRoleBinding" or .kind == "RoleBinding") and (.roleRef.name | test("^(view|edit|admin|cluster-admin)$"))) | .metadata.name' <<<"$out" | count)"

# Every Kubemoot kind, by scope, read-only, whatever binds the roles.
cluster_kinds="busaccesses,crewarchetypes,kubemootconfigs,mootarchetypes,moots"
namespaced_kinds="agentpolicies,agents,crewfitnesses,crewfitnesssuites,crews,crewschedulingpolicies,embeddingmodels,mcpcatalogs,mcpgateways,mcpqualitypolicies,mcpserverreports,mcpservers,modelgroups,models,modelservers,notificationsinks,promptmodules,ragsources,recruitments,skills"
kubemoot_of() { doc "$1" ClusterRole "$2" '.rules[] | select(.apiGroups[] == "kubemoot.ai") | .resources[]' | sort | paste -sd, -; }
kubemoot_verbs_of() { doc "$1" ClusterRole "$2" '.rules[] | select(.apiGroups[] == "kubemoot.ai") | .verbs | join(" ")'; }
check "all 25 Kubemoot kinds render, each once" "25 25" \
  "$(all="$( (kubemoot_of "$out" t-kubernetes-mcp; kubemoot_of "$out" t-kubernetes-mcp-read) | tr ',' '\n')"; echo "$(count <<<"$all") $(sort -u <<<"$all" | count)")"
for variant in "default:" "clusterWide true:--set kubernetesAccess.clusterWide=true" "clusterWide false with a namespace:--set kubernetesAccess.clusterWide=false --set kubernetesAccess.namespaces={a}" "cluster release:--set rbac.render=cluster"; do
  # shellcheck disable=SC2086  # the variant's flags are words on purpose
  r="$(render ${variant#*:})"
  check "cluster-scoped Kubemoot kinds ($variant)" "$cluster_kinds" "$(kubemoot_of "$r" t-kubernetes-mcp)"
  check "namespaced Kubemoot kinds ($variant)" "$namespaced_kinds" "$(kubemoot_of "$r" t-kubernetes-mcp-read)"
  check "cluster-scoped Kubemoot verbs ($variant)" "get list watch" "$(kubemoot_verbs_of "$r" t-kubernetes-mcp)"
  check "namespaced Kubemoot verbs ($variant)" "get list watch" "$(kubemoot_verbs_of "$r" t-kubernetes-mcp-read)"
done
check "namespaced release: no rule names a Kubemoot kind" no "$(has "$(render --set rbac.render=namespaced | yq -N 'select(.kind == "ClusterRole" or .kind == "Role")')" kubemoot.ai)"

# Namespaces and clusterWide choose the binding of the read role.
ns="$(render --set 'kubernetesAccess.namespaces={kube-system,monitoring,kube-system}')"
check "namespaces: one RoleBinding in each, listed once" "RoleBinding kube-system,RoleBinding monitoring" "$(bound "$ns" t-kubernetes-mcp-read)"
check "namespaces: the binding names the shell's account" "default/t-kubernetes-mcp" "$(subjects "$ns" t-kubernetes-mcp-read)"
wide="$(render --set kubernetesAccess.clusterWide=true)"
check "clusterWide: one ClusterRoleBinding of the read role" "ClusterRoleBinding -" "$(bound "$wide" t-kubernetes-mcp-read)"
check "a namespace entry that is empty fails the render" yes "$(has "$(failure --set 'kubernetesAccess.namespaces={}' --set 'kubernetesAccess.namespaces[0]=')" 'non-empty namespace')"
check "namespaces given as a string fail the render" yes "$(has "$(failure --set kubernetesAccess.namespaces=a)" 'must be a list of namespaces')"

# The split releases: the admin release binds the account the tenant release creates.
admin="$(render --set rbac.render=cluster --set rbac.namePrefix=crew-shell --set 'kubernetesAccess.namespaces={kube-system}')"
check "cluster release: the roles carry the prefix" "crew-shell-kubernetes-mcp crew-shell-kubernetes-mcp-read" "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$admin" | sort | paste -sd' ' -)"
check "cluster release: the bindings name the tenant's account" "default/crew-shell-kubernetes-mcp" "$(subjects "$admin" crew-shell-kubernetes-mcp-read)"
check "cluster release: no fitness scenarios, the tenant's release holds them" 0 "$(yq -N 'select(.kind == "ConfigMap")' <<<"$admin" | count)"
check "cluster release: no account is created" 0 "$(yq -N 'select(.kind == "ServiceAccount")' <<<"$admin" | count)"
tenant="$(render --set rbac.render=namespaced)"
check "namespaced release: the account, no role or binding" "1 0" \
  "$(echo "$(yq -N 'select(.kind == "ServiceAccount") | .metadata.name' <<<"$tenant" | count) $(yq -N 'select(.kind == "ClusterRole" or .kind == "ClusterRoleBinding" or .kind == "RoleBinding") | .metadata.name' <<<"$tenant" | count)")"

# No render under any access setting holds a write verb, a Secret, exec or a wildcard.
for variant in "default:" "namespaces:--set kubernetesAccess.namespaces={a,b}" "clusterWide:--set kubernetesAccess.clusterWide=true" "cluster release:--set rbac.render=cluster"; do
  # shellcheck disable=SC2086  # the variant's flags are words on purpose
  r="$(render ${variant#*:})"
  check "no unsafe rule ($variant)" 0 "$(unsafe_rules "$r")"
done
check "the unsafe-rule probe catches a planted rule" 1 \
  "$(unsafe_rules "$(printf '%s\n' 'kind: ClusterRole' 'rules:' '  - apiGroups: [""]' '    resources: ["secrets"]' '    verbs: ["get"]')")"

# The install notes.
notes_full() {
  local probe
  probe="$(mktemp -d)"
  trap 'rm -rf "$probe"' RETURN
  cp -R "$chart/." "$probe/"
  cp "$chart/templates/NOTES.txt" "$probe/notes-src.txt"
  printf '%s\n' 'apiVersion: v1' 'kind: ConfigMap' 'metadata:' '  name: notes-probe' 'data:' \
    '  notes: {{ tpl (.Files.Get "notes-src.txt") . | toJson }}' >"$probe/templates/notes-probe.yaml"
  helm template t "$probe" "$@" | yq -N 'select(.metadata.name == "notes-probe") | .data.notes'
}
check "default values: the notes warn that no namespace is bound" yes "$(has "$(notes_full)" "binds no")"
check "clusterWide: the notes carry no warning" no "$(has "$(notes_full --set kubernetesAccess.clusterWide=true)" "WARNING")"
check "the notes say the crew is for administrators" yes "$(has "$(notes_full)" "ADMINISTRATORS ONLY")"
check "namespaced release: the notes say the crew is for administrators" yes "$(has "$(notes_full --set rbac.render=namespaced)" "ADMINISTRATORS ONLY")"

[ "$failures" = 0 ] || exit 1
echo "all passed"
