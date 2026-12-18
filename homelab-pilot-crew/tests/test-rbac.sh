#!/usr/bin/env bash
# Render tests for the pilot crew's ServiceAccounts and RBAC. The chart ships the Kubernetes MCP
# servers' ServiceAccount and k8sgpt's own, their roles, and the bindings: a RoleBinding in each
# namespace listed in kubernetesAccess, or one ClusterRoleBinding with clusterWide, a Secret tier
# and a write tier per namespace, and a small read-only ClusterRole of the cluster-scoped kinds
# that stays cluster-wide. Needs helm and yq.
# Run from anywhere: homelab-pilot-crew/tests/test-rbac.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"


out="$(render)"
doc() { yq -N "select(.kind == \"$2\" and .metadata.name == \"$3\") | $4" <<<"$1"; }
sa_of() { doc "$1" MCPServer "$2" .spec.serviceAccountName; }
# The resources a ClusterRole names, one per line, sorted; its verbs, sorted and joined.
res_of() { doc "$1" ClusterRole "$2" '.rules[].resources[]' | sort | paste -sd, -; }
verbs_of() { doc "$1" ClusterRole "$2" '.rules[].verbs[]' | sort -u | paste -sd, -; }
groups_of() { doc "$1" ClusterRole "$2" '.rules[].apiGroups[] | select(. == "") = "(core)"' | sort -u | paste -sd, -; }
# The bindings that name a role, as "Kind namespace" lines, sorted and joined by commas.
bound() { yq -N "select((.kind == \"RoleBinding\" or .kind == \"ClusterRoleBinding\") and .roleRef.name == \"$2\") | .kind + \" \" + (.metadata.namespace // \"-\")" <<<"$1" | sort | paste -sd, -; }
# The ServiceAccounts a role's bindings name, as "namespace/name", sorted and unique.
subjects() { yq -N "select((.kind == \"RoleBinding\" or .kind == \"ClusterRoleBinding\") and .roleRef.name == \"$2\") | .subjects[] | .namespace + \"/\" + .name" <<<"$1" | sort -u | paste -sd, -; }
count() { grep -c . || true; }

# Each server keeps its own ServiceAccount; k8sgpt does not share the Kubernetes servers' one.
check "k8sgpt runs as its own ServiceAccount" "t-k8sgpt-mcp" "$(sa_of "$out" k8sgpt-mcp)"
check "the ServiceAccount k8sgpt names is rendered" "t-k8sgpt-mcp" "$(doc "$out" ServiceAccount t-k8sgpt-mcp .metadata.name)"
check "the Kubernetes MCP server keeps the shared ServiceAccount" "t-kubernetes-mcp" "$(sa_of "$out" t-kubernetes-mcp)"
check "k8sgpt does not share the Kubernetes servers' ServiceAccount" "no" \
  "$([ "$(sa_of "$out" k8sgpt-mcp)" = "$(sa_of "$out" t-kubernetes-mcp)" ] && echo yes || echo no)"

# Defaults: nothing listed and clusterWide false. Each account is bound to its small
# cluster-scoped role and to nothing namespaced, so the tool servers read nothing in a namespace.
check "default values: the Kubernetes cluster-scoped role is bound cluster-wide" "ClusterRoleBinding -" "$(bound "$out" t-kubernetes-mcp)"
check "default values: the k8sgpt cluster-scoped role is bound cluster-wide" "ClusterRoleBinding -" "$(bound "$out" t-k8sgpt-mcp)"
check "default values: the Kubernetes servers have no read binding" "" "$(bound "$out" t-kubernetes-mcp-read)"
check "default values: k8sgpt has no read binding" "" "$(bound "$out" t-k8sgpt-mcp-read)"
# The crew-asker ClusterRole (templates/crew-askers-rbac.yaml) is the one grant that is not the
# Kubernetes servers' access: get on this Crew by name, and nothing else.
asker() { doc "$out" ClusterRole t-crew-asker "$1"; }
check "crew-asker role: one rule" "1" "$(asker '.rules | length')"
check "crew-asker role: verbs are exactly get" "get" "$(asker '.rules[0].verbs | join(",")')"
check "crew-asker role: resources are exactly crews" "crews" "$(asker '.rules[0].resources | join(",")')"
check "crew-asker role: API group is kubemoot.ai" "kubemoot.ai" "$(asker '.rules[0].apiGroups | join(",")')"
check "crew-asker role: resourceNames are exactly the crew's name" "homelab-pilot" "$(asker '.rules[0].resourceNames | join(",")')"
check "crew-asker role: no wildcard anywhere" "0" "$(asker '.rules[] | [.apiGroups[], .resources[], .verbs[], .resourceNames[]] | join(" ")' | grep -c '\*' || true)"
check "default values: no Kubernetes-access RoleBinding is rendered (the crew-asker binding is the crew's own)" "0" "$(yq -N 'select(.kind == "RoleBinding" and .metadata.name != "t-crew-asker") | .metadata.name' <<<"$out" | count)"
check "default values: this chart renders exactly two ClusterRoleBindings" "2" "$(yq -N 'select(.kind == "ClusterRoleBinding") | .metadata.name' <<<"$out" | count)"
check "default values: no Secret or write role is rendered" "0" \
  "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$out" | grep -c -e -secrets -e -secret-get -e -write || true)"
check "no binding reaches the view role" "0" "$(yq -N 'select(.kind == "ClusterRoleBinding" and .roleRef.name == "view") | .metadata.name' <<<"$out" | count)"
notes_default="$(notes)"
check "default values: the install notes say the servers read no namespace" yes "$(has "$notes_default" "binds no")"
notes_wide="$(notes --set kubernetesAccess.clusterWide=true)"
check "clusterWide: the install notes carry no warning" no "$(has "$notes_wide" "WARNING")"
# Every release says the crew is for administrators: one ServiceAccount serves every asker.
check "default values: the notes say the crew is for administrators" yes "$(has "$notes_default" "ADMINISTRATORS ONLY")"
check "clusterWide: the notes say the crew is for administrators" yes "$(has "$notes_wide" "ADMINISTRATORS ONLY")"
check "namespaced release: the notes say the crew is for administrators" yes "$(has "$(notes --set rbac.render=namespaced)" "ADMINISTRATORS ONLY")"

# The Kubernetes servers' cluster-scoped kinds, each read by an agent (see the template header).
check "the Kubernetes role names only the reviewed cluster-scoped kinds" \
  "clusterrolebindings,clusterroles,customresourcedefinitions,namespaces,nodes,persistentvolumes,storageclasses" "$(res_of "$out" t-kubernetes-mcp)"
check "the Kubernetes role only reads" "get,list,watch" "$(verbs_of "$out" t-kubernetes-mcp)"
check "the Kubernetes role names only reviewed API groups" "(core),apiextensions.k8s.io,rbac.authorization.k8s.io,storage.k8s.io" "$(groups_of "$out" t-kubernetes-mcp)"

# Every kind the Kubernetes role keeps is one an agent says it reads: its description, summary
# or own module names it, so a kind nobody reads cannot stay.
read_texts="$(yq -N 'select(.kind == "Agent") | (.spec.description, .spec.triageSummary)' <<<"$out"; yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$out")"
for kind in nodes volumes StorageClasses CRDs ClusterRoles namespaces; do
  check "an agent reads $kind" "yes" "$(has "$read_texts" "$kind")"
done

# k8sgpt: the cluster-scoped kinds its analyzers read, read-only, and nothing namespaced.
check "the k8sgpt role names the reviewed cluster-scoped kinds" \
  "gatewayclasses,ingressclasses,mutatingwebhookconfigurations,namespaces,nodes,persistentvolumes,storageclasses,validatingwebhookconfigurations" \
  "$(res_of "$out" t-k8sgpt-mcp)"
check "k8sgpt can only read" "get,list,watch" "$(verbs_of "$out" t-k8sgpt-mcp)"
check "the k8sgpt role names the reviewed API groups" \
  "(core),admissionregistration.k8s.io,gateway.networking.k8s.io,networking.k8s.io,storage.k8s.io" "$(groups_of "$out" t-k8sgpt-mcp)"

# The namespaced read roles never name Secrets, a write verb or a cluster-scoped kind.
for who in kubernetes k8sgpt; do
  role="t-$who-mcp-read"
  check "the $who read role only reads" "get,list,watch" "$(verbs_of "$out" "$role")"
  check "the $who read role names no Secret, exec, namespace or node" "0" \
    "$(doc "$out" ClusterRole "$role" '.rules[].resources[]' | grep -c -x -e secrets -e pods/exec -e namespaces -e nodes -e persistentvolumes || true)"
done

# Namespaces listed: one RoleBinding per namespace, for both accounts, and no wide binding.
listed="$(render --set 'kubernetesAccess.namespaces={kube-system,apps}')"
check "namespaces listed: the Kubernetes read role is bound in each" "RoleBinding apps,RoleBinding kube-system" "$(bound "$listed" t-kubernetes-mcp-read)"
check "namespaces listed: the k8sgpt read role is bound in each" "RoleBinding apps,RoleBinding kube-system" "$(bound "$listed" t-k8sgpt-mcp-read)"
check "namespaces listed: the bindings name the release namespace's accounts" "default/t-kubernetes-mcp" "$(subjects "$listed" t-kubernetes-mcp-read)"
check "namespaces listed: the k8sgpt bindings name the k8sgpt account" "default/t-k8sgpt-mcp" "$(subjects "$listed" t-k8sgpt-mcp-read)"
check "namespaces listed: the only ClusterRoleBindings are the two cluster-scoped roles" "2" \
  "$(yq -N 'select(.kind == "ClusterRoleBinding") | .metadata.name' <<<"$listed" | count)"
check "namespaces listed: the RoleBinding names its ClusterRole" "ClusterRole t-kubernetes-mcp-read" \
  "$(yq -N 'select(.kind == "RoleBinding" and .metadata.namespace == "apps" and .metadata.name == "t-kubernetes-mcp-read") | .roleRef.kind + " " + .roleRef.name' <<<"$listed")"
check "namespaces listed: no Secret or write role is rendered" "0" \
  "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$listed" | grep -c -e -secrets -e -secret-get -e -write || true)"

# clusterWide: one ClusterRoleBinding for each read role, no RoleBinding, and namespaces ignored.
wide="$(render --set kubernetesAccess.clusterWide=true --set 'kubernetesAccess.namespaces={kube-system}')"
check "clusterWide: the Kubernetes read role has one ClusterRoleBinding" "ClusterRoleBinding -" "$(bound "$wide" t-kubernetes-mcp-read)"
check "clusterWide: the k8sgpt read role has one ClusterRoleBinding" "ClusterRoleBinding -" "$(bound "$wide" t-k8sgpt-mcp-read)"
check "clusterWide: no Kubernetes-access RoleBinding is rendered (the crew-asker binding is the crew's own)" "0" "$(yq -N 'select(.kind == "RoleBinding" and .metadata.name != "t-crew-asker") | .metadata.name' <<<"$wide" | count)"
check "clusterWide: no Secret or write role is rendered" "0" \
  "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$wide" | grep -c -e -secrets -e -secret-get -e -write || true)"

# Secret tier: per namespace only. The Kubernetes servers list Secrets there; k8sgpt gets one.
secrets="$(render --set 'kubernetesAccess.namespaces={kube-system,apps}' --set 'kubernetesAccess.secretRead.namespaces={kube-system}')"
check "secretRead: the Secret role is bound only in the listed namespace" "RoleBinding kube-system" "$(bound "$secrets" t-kubernetes-mcp-secrets)"
check "secretRead: the Secret role names Secrets with get, list, watch" "secrets get,list,watch" \
  "$(doc "$secrets" ClusterRole t-kubernetes-mcp-secrets '.rules[0].resources[0] + " " + (.rules[0].verbs | join(","))')"
check "secretRead: the Secret role has one rule" "1" "$(doc "$secrets" ClusterRole t-kubernetes-mcp-secrets '.rules | length')"
check "secretRead: k8sgpt gets one Secret, in the listed namespace only" "RoleBinding kube-system" "$(bound "$secrets" t-k8sgpt-mcp-secret-get)"
check "secretRead: the k8sgpt Secret role is get only" "secrets get" \
  "$(doc "$secrets" ClusterRole t-k8sgpt-mcp-secret-get '.rules[0].resources[0] + " " + (.rules[0].verbs | join(","))')"
check "secretRead: the read bindings stay as listed" "RoleBinding apps,RoleBinding kube-system" "$(bound "$secrets" t-kubernetes-mcp-read)"
check "secretRead: no write role is rendered" "0" "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$secrets" | grep -c -e -write || true)"
check "secretRead: the read roles still name no Secret" "0" \
  "$(for r in t-kubernetes-mcp t-kubernetes-mcp-read t-k8sgpt-mcp t-k8sgpt-mcp-read; do doc "$secrets" ClusterRole "$r" '.rules[].resources[]'; done | grep -c -x secrets || true)"
secrets_wide="$(render --set kubernetesAccess.clusterWide=true --set 'kubernetesAccess.secretRead.namespaces={kube-system}')"
check "secretRead with clusterWide: Secrets stay in the listed namespace" "RoleBinding kube-system" "$(bound "$secrets_wide" t-kubernetes-mcp-secrets)"

# Secret tier clusterWide: one ClusterRoleBinding per role, whatever namespaces are listed.
secrets_all="$(render --set kubernetesAccess.secretRead.clusterWide=true)"
check "secretRead clusterWide: the Kubernetes Secret role is bound cluster-wide" "ClusterRoleBinding -" "$(bound "$secrets_all" t-kubernetes-mcp-secrets)"
check "secretRead clusterWide: the Secret role is get, list, watch" "secrets get,list,watch" \
  "$(doc "$secrets_all" ClusterRole t-kubernetes-mcp-secrets '.rules[0].resources[0] + " " + (.rules[0].verbs | join(","))')"
check "secretRead clusterWide: the Secret role is bound to the Kubernetes servers' account" "default/t-kubernetes-mcp" "$(subjects "$secrets_all" t-kubernetes-mcp-secrets)"
check "secretRead clusterWide: k8sgpt gets Secrets cluster-wide, get only" "ClusterRoleBinding -|secrets get" \
  "$(bound "$secrets_all" t-k8sgpt-mcp-secret-get)|$(doc "$secrets_all" ClusterRole t-k8sgpt-mcp-secret-get '.rules[0].resources[0] + " " + (.rules[0].verbs | join(","))')"
check "secretRead clusterWide: no read binding is added" "" "$(bound "$secrets_all" t-kubernetes-mcp-read)"
check "secretRead clusterWide: no write role is rendered" "0" "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$secrets_all" | grep -c -e -write || true)"
secrets_both="$(render --set kubernetesAccess.secretRead.clusterWide=true --set 'kubernetesAccess.secretRead.namespaces={kube-system}')"
check "secretRead clusterWide with namespaces: one ClusterRoleBinding, no RoleBinding" "ClusterRoleBinding -" "$(bound "$secrets_both" t-kubernetes-mcp-secrets)"
check "a clusterWide secretRead set to false renders no Secret role" "0" \
  "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$(render --set kubernetesAccess.secretRead.clusterWide=false)" | grep -c -e -secrets -e -secret-get || true)"
check "default values: no role names Secrets and no server denial is rendered" "0" \
  "$(for r in t-kubernetes-mcp t-kubernetes-mcp-read t-k8sgpt-mcp t-k8sgpt-mcp-read; do doc "$out" ClusterRole "$r" '.rules[].resources[]'; done | grep -c -x secrets || true)"

# Write tier: per namespace, the Kubernetes servers only, and the servers leave read-only mode.
write="$(render --set 'kubernetesAccess.namespaces={apps}' --set 'kubernetesAccess.write.namespaces={apps}')"
check "write: the write role is bound only in the listed namespace" "RoleBinding apps" "$(bound "$write" t-kubernetes-mcp-write)"
check "write: the write role names exec, patch and scale on workloads only" \
  "daemonsets,deployments,deployments/rollout,deployments/scale,pods/exec,replicasets,replicasets/scale,statefulsets,statefulsets/scale" \
  "$(res_of "$write" t-kubernetes-mcp-write)"
check "write: the write role holds no read-wide verb" "create,get,patch,update" "$(verbs_of "$write" t-kubernetes-mcp-write)"
check "write: k8sgpt gets no write binding" "0" "$(yq -N 'select(.kind == "RoleBinding" and (.roleRef.name | test("k8sgpt.*write")))' <<<"$write" | count)"
check "write: the config leaves read-only mode" 1 \
  "$(yq -N 'select(.kind == "Secret" and .metadata.name == "t-kubernetes-mcp-config") | .stringData["config.toml"]' <<<"$write" | grep -cxF 'read_only = false' || true)"
check "write: no Secret role is rendered" "0" "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$write" | grep -c -e -secrets -e -secret-get || true)"
check "write off: no write role is rendered" "0" "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$out" | grep -c -e -write || true)"
check "write off: the config stays read-only" 1 \
  "$(yq -N 'select(.kind == "Secret" and .metadata.name == "t-kubernetes-mcp-config") | .stringData["config.toml"]' <<<"$out" | grep -cxF 'read_only = true' || true)"

# Both tiers together bind the roles where listed and nowhere else.
all="$(render "${all_on[@]}")"
check "both tiers: the Secret role is bound in kube-system only" "RoleBinding kube-system" "$(bound "$all" t-kubernetes-mcp-secrets)"
check "both tiers: the write role is bound in apps only" "RoleBinding apps" "$(bound "$all" t-kubernetes-mcp-write)"
check "both tiers: no read binding appears without a listed namespace" "" "$(bound "$all" t-kubernetes-mcp-read)"

# The annotations crews #62 added to ask the operator for access are gone.
check "no MCPServer carries a kubemoot.ai/kubernetes-access annotation" "0" \
  "$(yq -N 'select(.kind == "MCPServer") | .metadata.annotations["kubemoot.ai/kubernetes-access"] // ""' <<<"$all" | count)"
check "nothing names a namespace consent label" "0" \
  "$(grep -c -e 'kubemoot.ai/crew-read' -e 'kubemoot.ai/crew-write' <<<"$all" || true)"

# The old boolean shape: false, the old default, is off and renders; true fails with the new
# shape named, because it cannot say which namespaces get the access.
old_false="$(render --set kubernetesAccess.secretRead=false --set kubernetesAccess.writeAccess=false)"
check "a boolean false secretRead and a stale writeAccess render with the tiers off" "0" \
  "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$old_false" | grep -c -e -secrets -e -secret-get -e -write || true)"
err="$(render --set kubernetesAccess.secretRead=true 2>&1 >/dev/null || true)"
check "a boolean true secretRead fails the render and names the new shape" yes "$(has "$err" "kubernetesAccess.secretRead.namespaces")"
err="$(render --set kubernetesAccess.write=true 2>&1 >/dev/null || true)"
check "a boolean true write fails the render and names the new shape" yes "$(has "$err" "kubernetesAccess.write.namespaces")"

# Malformed namespaces fail the render, and never become a cluster-wide binding. An empty entry
# or a string would otherwise widen a Secret or write grant.
values_file="$(mktemp)"
trap 'rm -f "$values_file"' EXIT
for tier in namespaces secretRead.namespaces write.namespaces; do
  case "$tier" in
    namespaces) path="kubernetesAccess:\n  namespaces: [\"\"]\n" ;;
    secretRead.namespaces) path="kubernetesAccess:\n  secretRead:\n    namespaces: [\"\"]\n" ;;
    *) path="kubernetesAccess:\n  write:\n    namespaces: [\"\"]\n" ;;
  esac
  printf '%b' "$path" >"$values_file"
  err="$(render -f "$values_file" 2>&1 >/dev/null || true)"
  check "an empty entry in kubernetesAccess.$tier fails the render" yes "$(has "$err" "non-empty namespace names")"
  err="$(render --set "kubernetesAccess.$tier=a\\,b" 2>&1 >/dev/null || true)"
  check "a string in kubernetesAccess.$tier fails the render" yes "$(has "$err" "must be a list of namespaces")"
done
dup="$(render --set 'kubernetesAccess.namespaces={apps,apps}')"
check "a namespace listed twice renders one RoleBinding" "RoleBinding apps" "$(bound "$dup" t-kubernetes-mcp-read)"
nulled="$(render --set kubernetesAccess.secretRead=null --set kubernetesAccess.write=null)"
check "a tier set to null is off" "0" "$(yq -N 'select(.kind == "ClusterRole") | .metadata.name' <<<"$nulled" | grep -c -e -secrets -e -secret-get -e -write || true)"

# k8sgpt reads a subset of what the Kubernetes servers read, so a kind added to one list only
# cannot widen k8sgpt unnoticed.
only_k8sgpt="$(comm -13 <(doc "$out" ClusterRole t-kubernetes-mcp-read '.rules[].resources[]' | sort -u) \
  <(doc "$out" ClusterRole t-k8sgpt-mcp-read '.rules[].resources[]' | sort -u) | paste -sd, -)"
check "k8sgpt's read role names nothing the Kubernetes read role does not" "" "$only_k8sgpt"

# The install notes flag a Secret or write namespace that is not also readable.
notes_gap="$(notes --set 'kubernetesAccess.namespaces={apps}' --set 'kubernetesAccess.write.namespaces={other}')"
check "a write namespace outside namespaces is flagged in the notes" yes "$(has "$notes_gap" "lists other")"
check "a covered write namespace is not flagged" no \
  "$(has "$(notes --set 'kubernetesAccess.namespaces={apps}' --set 'kubernetesAccess.write.namespaces={apps}')" "NOTE:")"
check "NOTES.txt is exactly the include of the helper the tests render" '{{ include "homelab-pilot-crew.accessNotes" . }}' \
  "$(tr -d '\n' <"$chart/templates/NOTES.txt")"

# Switching k8sgpt off removes its objects at every tier and leaves the Kubernetes servers alone.
off="$(render --set mcpServers.k8sgpt.enabled=false "${all_on[@]}" --set 'kubernetesAccess.namespaces={apps}')"
check "k8sgpt off: no k8sgpt ServiceAccount" "" "$(doc "$off" ServiceAccount t-k8sgpt-mcp .metadata.name)"
check "k8sgpt off: no k8sgpt ClusterRole" "" "$(doc "$off" ClusterRole t-k8sgpt-mcp .metadata.name)"
check "k8sgpt off: no k8sgpt binding of any kind" "0" "$(yq -N 'select(.kind == "RoleBinding" or .kind == "ClusterRoleBinding") | .metadata.name' <<<"$off" | grep -c k8sgpt || true)"
check "k8sgpt off: the Kubernetes ServiceAccount stays" "t-kubernetes-mcp" "$(doc "$off" ServiceAccount t-kubernetes-mcp .metadata.name)"
check "k8sgpt off: the Kubernetes read binding stays" "RoleBinding apps" "$(bound "$off" t-kubernetes-mcp-read)"

# Two releases from the same values: rbac.render=cluster renders only the objects a namespaced
# applier cannot create, rbac.render=namespaced renders everything else, and together they are
# the default rendering (rbac.render=all), object for object. rbac.namePrefix keeps the names the
# bindings use.
split_set=(--set 'kubernetesAccess.namespaces={apps}' "${all_on[@]}")
whole="$(render "${split_set[@]}")"
admin="$(render "${split_set[@]}" --set rbac.render=cluster --set rbac.namePrefix=t)"
tenant="$(render "${split_set[@]}" --set rbac.render=namespaced)"
kinds_of() { yq -N '.kind' <<<"$1" | sort -u | paste -sd, -; }
# Every document as one sorted JSON line: the whole object, not its name.
content() { yq -N -o json -I0 '.' <<<"$1" | sort; }
check "rbac.render=cluster renders only ClusterRoles, ClusterRoleBindings and RoleBindings" \
  "ClusterRole,ClusterRoleBinding,RoleBinding" "$(kinds_of "$admin")"
check "rbac.render=namespaced renders no object of the RBAC API group" "0" \
  "$(yq -N 'select(.apiVersion == "rbac.authorization.k8s.io/v1") | .kind' <<<"$tenant" | count)"
check "rbac.render=namespaced still renders both ServiceAccounts" "t-k8sgpt-mcp,t-kubernetes-mcp" \
  "$(yq -N 'select(.kind == "ServiceAccount") | .metadata.name' <<<"$tenant" | sort | paste -sd, -)"
check "rbac.render=cluster renders no ServiceAccount" "0" "$(yq -N 'select(.kind == "ServiceAccount") | .metadata.name' <<<"$admin" | count)"
check "cluster plus namespaced equals the default rendering, object for object" "$(content "$whole")" "$( { content "$admin"; content "$tenant"; } | sort)"
check "the default is rbac.render=all" "$(content "$whole")" "$(content "$(render "${split_set[@]}" --set rbac.render=all)")"
check "no object is rendered by both releases" "0" "$( { ident_of() { yq -N '.kind + "/" + .metadata.name' <<<"$1"; }; ident_of "$admin"; ident_of "$tenant"; } | sort | uniq -d | count)"

# rbac.namePrefix differing from the release name: names, subjects and the namespace follow it.
prefixed="$(render "${split_set[@]}" --namespace crew-x --set rbac.render=cluster --set rbac.namePrefix=other)"
check "rbac.namePrefix renames the roles" "other-k8sgpt-mcp,other-k8sgpt-mcp-read,other-k8sgpt-mcp-secret-get,other-kubernetes-mcp,other-kubernetes-mcp-read,other-kubernetes-mcp-secrets,other-kubernetes-mcp-write" \
  "$(yq -N 'select(.kind == "ClusterRole" and (.metadata.name | test("crew-asker$") | not)) | .metadata.name' <<<"$prefixed" | sort | paste -sd, -)"
check "rbac.namePrefix names the accounts in every binding" "other-k8sgpt-mcp,other-kubernetes-mcp" \
  "$(yq -N 'select((.kind == "RoleBinding" or .kind == "ClusterRoleBinding") and (.metadata.name | test("crew-asker$") | not)) | .subjects[].name' <<<"$prefixed" | sort -u | paste -sd, -)"
check "every binding subject is in the namespace the release is installed into" "crew-x" \
  "$(yq -N 'select((.kind == "RoleBinding" or .kind == "ClusterRoleBinding") and (.metadata.name | test("crew-asker$") | not)) | .subjects[].namespace' <<<"$prefixed" | sort -u | paste -sd, -)"
check "no binding names the release name when a prefix is set" "0" \
  "$(yq -N 'select(.kind == "RoleBinding" or .kind == "ClusterRoleBinding") | .subjects[].name' <<<"$prefixed" | grep -c '^t-' || true)"

# rbac.render: only an absent key means all; anything else outside the three values fails.
render_err() { helm template t "$chart" --set ragSources.enabled=false "$@" 2>&1 || true; }
check "rbac.render rejects an unknown value" "yes" "$(has "$(render_err --set rbac.render=bogus)" 'rbac.render must be')"
check "rbac.render rejects an empty string" "yes" "$(has "$(render_err --set rbac.render=)" 'got ""')"
check "rbac.render rejects the wrong case" "yes" "$(has "$(render_err --set rbac.render=Cluster)" 'got "Cluster"')"
check "an absent rbac.render key renders everything" "$(content "$whole")" \
  "$(content "$(render "${split_set[@]}" --set rbac=null)")"

# The install notes warn only in the release that binds. A namespaced release has nothing to
# warn about and says where the binding comes from.
check "namespaced release: no access warning" "no" "$(has "$(notes --set rbac.render=namespaced)" "WARNING")"
check "cluster release: the access warning stays" "yes" "$(has "$(notes --set rbac.render=cluster)" "binds no")"
check "namespaced release: the notes say where the binding comes from" "yes" "$(has "$(notes --set rbac.render=namespaced)" "renders no RBAC objects")"

# The Homelab Pilot's own values (tests/fixtures/homelab-pilot-values.yaml): the release pair the
# homelab runs. The tenant release is named as it is there; the admin release has another name
# and sets rbac.namePrefix, so only the instance label differs from the whole.
hrel=crew-homelab-pilot-homelab-pilot-crew
hv="$chart/tests/fixtures/homelab-pilot-values.yaml"
hrender() { helm template "$1" "$chart" --namespace crew-homelab-pilot -f "$hv" "${@:2}" | "$chart/../scripts/strip-prompt-frontmatter.sh"; }
h_all="$(hrender $hrel)"
h_admin="$(hrender ${hrel}-rbac --set rbac.render=cluster --set rbac.namePrefix=$hrel)"
h_tenant="$(hrender $hrel --set rbac.render=namespaced)"
noinst() { yq -N -o json -I0 'del(.metadata.labels."app.kubernetes.io/instance")' <<<"$1" | sort; }
check "homelab values: the whole release has 4 ClusterRoles and 4 ClusterRoleBindings" "4 4" \
  "$(yq -N 'select(.kind == "ClusterRole" and (.metadata.name | test("crew-asker$") | not)) | .kind' <<<"$h_all" | count) $(yq -N 'select(.kind == "ClusterRoleBinding") | .kind' <<<"$h_all" | count)"
check "homelab values: the cluster release alone renders those 8 objects" "ClusterRole,ClusterRoleBinding" "$(kinds_of "$(yq 'select((.metadata.name | test("crew-asker$") | not))' <<<"$h_admin")")"
check "homelab values: the cluster release renders 8 objects (clusterWide is set)" "8" "$(yq -N 'select((.metadata.name | test("crew-asker$") | not)) | .kind' <<<"$h_admin" | count)"
# A fitness scenario's SETUP builds a sandbox namespace per trial and the operator binds a read role there
# (the suite's sandboxReadRole, "view" by default). The crew's own read role still covers the same objects,
# so a diagnosis reads the same whichever binding reaches the sandbox: workloads, history, events and logs.
check "homelab values: the Kubernetes read role is bound cluster-wide" "ClusterRoleBinding -" "$(bound "$h_admin" $hrel-kubernetes-mcp-read)"
for res in deployments replicasets pods events pods/log; do
  check "homelab values: the Kubernetes read role reads $res, which a sandbox diagnosis needs" "yes" \
    "$([ "$(yq -N 'select(.kind == "ClusterRole" and .metadata.name == "'$hrel'-kubernetes-mcp-read") | .rules[].resources[] | select(. == "'$res'")' <<<"$h_admin" | count)" -ge 1 ] && echo yes || echo no)"
done
check "homelab values: the tenant release renders no RBAC object" "0" "$(yq -N 'select(.apiVersion == "rbac.authorization.k8s.io/v1") | .kind' <<<"$h_tenant" | count)"
check "homelab values: the tenant release keeps both ServiceAccounts" "$hrel-k8sgpt-mcp,$hrel-kubernetes-mcp" \
  "$(yq -N 'select(.kind == "ServiceAccount") | .metadata.name' <<<"$h_tenant" | sort | paste -sd, -)"
check "homelab values: the two releases are the whole, ignoring the instance label" "$(noinst "$h_all")" \
  "$( { noinst "$h_admin"; noinst "$h_tenant"; } | sort)"
check "homelab values: the MCP servers name the ServiceAccounts the bindings name" "$hrel-k8sgpt-mcp,$hrel-kubernetes-mcp" \
  "$(yq -N 'select(.kind == "MCPServer") | .spec.serviceAccountName // ""' <<<"$h_tenant" | grep . | sort -u | paste -sd, -)"
check "homelab values: the bindings name the same accounts in the render namespace" "crew-homelab-pilot/$hrel-k8sgpt-mcp,crew-homelab-pilot/$hrel-kubernetes-mcp" \
  "$(yq -N 'select(.kind == "ClusterRoleBinding") | .subjects[] | .namespace + "/" + .name' <<<"$h_admin" | sort -u | paste -sd, -)"

# The install notes warn once per pre-workspace value that is set, and nothing when none is.
check "the notes do not warn when no old workspace value is set" 0 "$(notes | grep -c DEPRECATED || true)"
check "the notes warn about mcpServers.artifactReadOps" 1 "$(notes --set mcpServers.artifactReadOps.enabled=true | grep -c 'mcpServers.artifactReadOps is renamed' || true)"
check "the notes warn about mcpServers.artifactAccess.image" 1 "$(notes --set mcpServers.artifactAccess.image=reg.test/x/old:1 | grep -c 'mcpServers.artifactAccess.image is renamed' || true)"
check "the notes warn about the old egress key" 1 "$(notes --set 'egress.mcpServers.artifact-readops-mcp.bus=true' | grep -c 'artifact-readops-mcp is renamed' || true)"

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
echo "all passed"
