{{/*
Expand the name of the chart.
*/}}
{{- define "homelab-shell-crew.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "homelab-shell-crew.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "homelab-shell-crew.labels" -}}
helm.sh/chart: {{ include "homelab-shell-crew.chart" . }}
{{ include "homelab-shell-crew.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
{{/* managed-by stays `.Release.Service` (renders to "Helm"): Helm and Flux's Helm controller enforce it. */}}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: homelab-shell
{{- if .Chart.Version }}
kubemoot.ai/crew-version: {{ .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" | quote }}
{{- end }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "homelab-shell-crew.selectorLabels" -}}
app.kubernetes.io/name: {{ include "homelab-shell-crew.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
"true" when the agents record their verdicts with the signal tool (discussion.signalTool.enabled),
and nothing otherwise, so it works as a condition. On (the default), the panel archetype says to
record each verdict with the signal tool; off, the prompts teach the reply words an older Kubemoot
parses (NOTHING_TO_ADD, NO_DATA, TOOL_GAP:).
*/}}
{{- define "homelab-shell-crew.signalTool" -}}
{{- $discussion := .Values.discussion | default dict -}}
{{- $signal := $discussion.signalTool | default dict -}}
{{- if and (kindIs "map" $signal) (eq (toString $signal.enabled) "true") -}}
true
{{- end -}}
{{- end }}

{{/*
Resolve an image reference. A bare "name:tag" or "name@sha256:..." is prefixed with
global.imageRegistry; a reference that already names a registry (contains "/") is used as-is.
Usage: include "homelab-shell-crew.image" (dict "root" $ "image" .Values.shellReader.image)
*/}}
{{- define "homelab-shell-crew.image" -}}
{{- if contains "/" .image -}}
{{- .image -}}
{{- else -}}
{{- printf "%s/%s" .root.Values.global.imageRegistry .image -}}
{{- end -}}
{{- end }}

{{/*
spec.egress for one MCPServer or Agent, copied verbatim from the egress value:
egress.mcpServers.<name> or egress.agents.<name>, keyed by the resource's rendered
metadata.name. An Agent with no entry of its own takes egress.agentsDefault when that is
set (an empty map included); a named entry replaces the default entirely, with no merging.
MCP servers never take the default. Call as: include "homelab-shell-crew.egress" (dict "root" $ "kind" "agents" "name" "<name>").
Renders nothing when nothing applies. An empty map is a value, not an absence: it renders
"egress: {}". Rendered directly after "spec:" at a two-space indent, so it starts with a newline.
*/}}
{{- define "homelab-shell-crew.egress" -}}
{{- $egress := default dict .root.Values.egress -}}
{{- $named := default dict (get $egress .kind) -}}
{{- $entry := index $named .name -}}
{{- if and (eq .kind "agents") (kindIs "invalid" $entry) -}}
{{- $entry = index $egress "agentsDefault" -}}
{{- end -}}
{{- if and (kindIs "invalid" $entry) (hasKey . "default") -}}
{{- $entry = .default -}}
{{- end -}}
{{- if not (kindIs "invalid" $entry) }}
  egress:
    {{- if $entry }}
    {{- toYaml $entry | nindent 4 }}
    {{- else }} {}
    {{- end }}
{{- end }}
{{- end }}

{{/* Fails the render unless the value is a list of non-empty strings (the namespaces of a
tier). Arguments: path (for the message) and value. A string such as "a,b", a map, or an empty
entry would otherwise bind in the wrong places or, for an empty entry, cluster-wide. */}}
{{- define "homelab-shell-crew.namespaceList" -}}
{{- if not (kindIs "slice" .value) -}}
{{- fail (printf "%s must be a list of namespaces, for example [kube-system, monitoring]" .path) -}}
{{- end -}}
{{- range .value -}}
{{- if or (not (kindIs "string" .)) (eq . "") -}}
{{- fail (printf "%s must hold only non-empty namespace names" $.path) -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/* The tiers of Kubernetes access this release is asked for (values.yaml, kubernetesAccess).
Each helper renders "true" when its tier is on and nothing when it is off, so it works as a
condition. This chart grants neither the Secret read tier nor the write tier: they are read only
so shellReaderCheck can refuse the render. A boolean where a tier has a list of namespaces fails
the render with the shape; a tier set to null is off. */}}
{{- define "homelab-shell-crew.accessTier" -}}
{{- $tier := index .root.Values.kubernetesAccess .name | default dict -}}
{{- if and (kindIs "bool" $tier) $tier -}}
{{- fail (printf "kubernetesAccess.%s is a list of namespaces: kubernetesAccess.%s.namespaces" .name .name) -}}
{{- end -}}
{{- if kindIs "bool" $tier }}{{ $tier = dict }}{{ end -}}
{{- include "homelab-shell-crew.namespaceList" (dict "path" (printf "kubernetesAccess.%s.namespaces" .name) "value" ($tier.namespaces | default list)) -}}
{{- if or $tier.namespaces (and (eq .name "secretRead") $tier.clusterWide) }}true{{ end -}}
{{- end }}

{{/* "true" when the Secret read tier names at least one namespace or is clusterWide. */}}
{{- define "homelab-shell-crew.secretReadOn" -}}
{{- include "homelab-shell-crew.accessTier" (dict "root" . "name" "secretRead") -}}
{{- end }}

{{/* "true" when the write tier names at least one namespace. */}}
{{- define "homelab-shell-crew.writeOn" -}}
{{- include "homelab-shell-crew.accessTier" (dict "root" . "name" "write") -}}
{{- end }}

{{/* One binding of a ClusterRole to a ServiceAccount of this release. A RoleBinding grants the
role in its namespace only; a ClusterRoleBinding, asked for only with cluster set to true,
grants it everywhere. A missing namespace never turns into a ClusterRoleBinding: it fails the
render. Arguments: root, role, account (the ServiceAccount name), and either namespace or cluster. */}}
{{- define "homelab-shell-crew.binding" -}}
{{- if and (not .cluster) (not .namespace) -}}
{{- fail (printf "the binding of %s needs a namespace" .role) -}}
{{- end -}}
apiVersion: rbac.authorization.k8s.io/v1
kind: {{ if .cluster }}ClusterRoleBinding{{ else }}RoleBinding{{ end }}
metadata:
  name: {{ .role }}
  {{- if not .cluster }}
  namespace: {{ .namespace }}
  {{- end }}
  labels:
    {{- include "homelab-shell-crew.labels" .root | nindent 4 }}
subjects:
  - kind: ServiceAccount
    name: {{ .account }}
    namespace: {{ .root.Release.Namespace }}
roleRef:
  kind: ClusterRole
  name: {{ .role }}
  apiGroup: rbac.authorization.k8s.io
{{- end }}

{{/* The bindings of one role to one account: one RoleBinding in each listed namespace, or when
clusterWide is true one ClusterRoleBinding instead. Arguments: root, role, account, namespaces,
path (the values path, for messages), and optionally clusterWide. Renders nothing for an empty
list that is not clusterWide. */}}
{{- define "homelab-shell-crew.tierBindings" -}}
{{- include "homelab-shell-crew.namespaceList" (dict "path" .path "value" (.namespaces | default list)) -}}
{{- if .clusterWide }}
---
{{ include "homelab-shell-crew.binding" (dict "root" .root "role" .role "account" .account "cluster" true) }}
{{- else }}
{{- range uniq (.namespaces | default list) }}
---
{{ include "homelab-shell-crew.binding" (dict "root" $.root "role" $.role "account" $.account "namespace" .) }}
{{- end }}
{{- end }}
{{- end }}

{{/* Every kubemoot.ai kind the shell's account reads, by the scope of its CRD, as JSON. This is the
only list: the cluster-scoped kinds go in the ClusterRole bound cluster-wide, the namespaced ones
in the read role that kubernetesAccess binds. tests/test-shell-crew-kinds.sh fails when Kubemoot has
a kind that is not listed here, or this list has a kind Kubemoot does not. */}}
{{- define "homelab-shell-crew.kubemootKinds" -}}
{{- $cluster := list "busaccesses" "crewarchetypes" "kubemootconfigs" "mootarchetypes" "moots" -}}
{{- $namespaced := list "agents" "crewfitnesses" "crewfitnesssuites" "crews" "crewschedulingpolicies" "embeddingmodels" "mcpcatalogs" "mcpgateways" "mcpqualitypolicies" "mcpserverreports" "mcpservers" "models" "modelservers" "notificationsinks" "promptmodules" "ragsources" "recruitments" "skills" -}}
{{- dict "cluster" $cluster "namespaced" $namespaced | toJson -}}
{{- end }}

{{/* The install notes about Kubernetes access. NOTES.txt prints it. */}}
{{- define "homelab-shell-crew.accessNotes" -}}
ADMINISTRATORS ONLY: this crew is for cluster administrators. Everyone who can ask it a question
runs programs on the cluster as the {{ include "homelab-shell-crew.rbacName" . }}-kubernetes-mcp ServiceAccount, with the read-only RBAC granted
under kubernetesAccess. Do not expose its door to a general audience or the internet.

MOOT: this chart does not render the namespace's Moot. Apply a cluster-scoped Moot named {{ .Release.Namespace }} once for
the namespace, with spec.door.access that admits only your administrators. The manifest is in the
chart README, "The Moot for this crew". Until a declared Moot owns
{{ .Release.Namespace }}, the operator's default Moot of that name serves this crew: every caller presents a Kubernetes token.

{{- if include "homelab-shell-crew.rbacAdmin" . }}
{{- if and (not .Values.kubernetesAccess.clusterWide) (not .Values.kubernetesAccess.namespaces) }}
WARNING: kubernetesAccess lists no namespaces and clusterWide is false, so this release binds no
namespaced read role. The shell can list the cluster-scoped kinds (namespaces, nodes, persistent
volumes, storage classes, CRDs, cluster RBAC, cluster-scoped Kubemoot kinds) and read nothing
inside a namespace. Grant the read role where the crew should look:

  helm upgrade {{ .Release.Name }} ... --set 'kubernetesAccess.namespaces={kube-system,monitoring}'
  helm upgrade {{ .Release.Name }} ... --set kubernetesAccess.clusterWide=true
{{ end -}}
{{- else }}
This release (rbac.render: namespaced) renders no RBAC objects. The shell reads what the release with rbac.render: cluster binds for {{ include "homelab-shell-crew.rbacName" . }}-kubernetes-mcp.
{{- end }}
{{- end }}

{{/* Which part of the chart this release renders (values.yaml, rbac.render): "all" (also when the key is
absent), "cluster" (only the objects a namespaced applier cannot create: ClusterRoles, ClusterRoleBindings and
RoleBindings) or "namespaced" (everything else). Any other value fails the render. */}}
{{- define "homelab-shell-crew.rbacRender" -}}
{{- $rbac := .Values.rbac | default dict -}}
{{- $mode := "all" -}}
{{- if hasKey $rbac "render" -}}{{- $mode = $rbac.render -}}{{- end -}}
{{- if not (has $mode (list "all" "cluster" "namespaced")) -}}
{{- fail (printf "rbac.render must be all, cluster or namespaced (an absent key means all), got %q" (printf "%v" $mode)) -}}
{{- end -}}
{{- $mode -}}
{{- end }}

{{/* "true" when this release renders the RBAC objects, and nothing otherwise. */}}
{{- define "homelab-shell-crew.rbacAdmin" -}}
{{- if ne (include "homelab-shell-crew.rbacRender" .) "namespaced" -}}true{{- end -}}
{{- end }}

{{/* "true" when this release renders everything except the RBAC objects. */}}
{{- define "homelab-shell-crew.rbacTenant" -}}
{{- if ne (include "homelab-shell-crew.rbacRender" .) "cluster" -}}true{{- end -}}
{{- end }}

{{/* The name the RBAC objects and the account they bind derive from: rbac.namePrefix, or the
release name. The release that renders only the RBAC objects sets rbac.namePrefix to the name of
the release that renders the account, so the bindings name that account. */}}
{{- define "homelab-shell-crew.rbacName" -}}
{{- ((.Values.rbac | default dict).namePrefix | default .Release.Name) -}}
{{- end }}

{{/*
The agent's declared workspace access (Agent.spec.workspace.access). Renders nothing when
workspace.declareAccess is false.
Usage: discussRole: tooler{{ include "homelab-shell-crew.workspaceAccess" (dict "root" $ "access" "write") }}
*/}}
{{- define "homelab-shell-crew.workspaceAccess" -}}
{{- if .root.Values.workspace.declareAccess }}
  workspace:
    access: {{ .access }}
{{- end }}
{{- end }}

{{/* The Prometheus base URL the shell's programs read as $PROMETHEUS_URL: shellReader.prometheusUrl.
It must be a string. */}}
{{- define "homelab-shell-crew.shellReaderPrometheusUrl" -}}
{{- $url := .Values.shellReader.prometheusUrl -}}
{{- if not (kindIs "string" $url) -}}
{{- fail (printf "shellReader.prometheusUrl must be a string, got %v" (kindOf $url)) -}}
{{- end -}}
{{- $url -}}
{{- end }}

{{/* The namespace and port of the shell reader's Prometheus URL, "namespace port", for the egress
rule. The URL is http(s)://service.namespace[.svc[.cluster.local]][:port] with no path: the rule
names a namespace, so an IP address or a host without a namespace cannot be turned into one and
fails the render. */}}
{{- define "homelab-shell-crew.shellReaderPrometheusTarget" -}}
{{- $url := include "homelab-shell-crew.shellReaderPrometheusUrl" . -}}
{{- if not (regexMatch `^https?://[a-z0-9]([a-z0-9-]*[a-z0-9])?\.[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.svc(\.cluster\.local)?)?(:[0-9]+)?$` $url) -}}
{{- fail (printf "shellReader: the Prometheus URL %q must be http(s)://service.namespace[:port] with no path (a service.namespace DNS name, not an IP address), so the egress rule can name the namespace" $url) -}}
{{- end -}}
{{- $hostPort := index (splitList "/" (trimPrefix "//" (trimPrefix "https:" (trimPrefix "http:" $url)))) 0 -}}
{{- $hostParts := splitList ":" $hostPort -}}
{{- $labels := splitList "." (index $hostParts 0) -}}
{{- if regexMatch `^[0-9]+$` (index $labels 0) -}}
{{- fail (printf "shellReader: the Prometheus URL %q has an IP address or a numeric host; use a service.namespace DNS name so the egress rule can name the namespace" $url) -}}
{{- end -}}
{{- $port := ternary 443 80 (hasPrefix "https:" $url) -}}
{{- if gt (len $hostParts) 1 }}{{ $port = int (index $hostParts 1) }}{{ end -}}
{{- printf "%s %d %s" (index $labels 1) $port (index $labels 0) -}}
{{- end }}

{{/* "true" when the string is an IPv4 or IPv6 range with a valid address and a prefix of at least 1
(a /0 would allow every destination): IPv4 octets 0 to 255 and a prefix of 1 to 32; IPv6 hex groups of at
most four digits, at most one "::", and a prefix of 1 to 128. Renders nothing otherwise. */}}
{{- define "homelab-shell-crew.cidrValid" -}}
{{- $parts := splitList "/" . -}}
{{- if eq (len $parts) 2 -}}
{{- $ip := index $parts 0 -}}
{{- $prefix := index $parts 1 -}}
{{- if contains ":" $ip -}}
{{- $groups := splitList ":" $ip -}}
{{- $compressed := contains "::" $ip -}}
{{- $filled := 0 -}}
{{- $groupsOk := true -}}
{{- range $groups }}{{ if . }}{{ $filled = add1 $filled }}{{ if not (regexMatch `^[0-9a-fA-F]{1,4}$` .) }}{{ $groupsOk = false }}{{ end }}{{ end }}{{ end -}}
{{- $edgesOk := and (or (not (hasPrefix ":" $ip)) (hasPrefix "::" $ip)) (or (not (hasSuffix ":" $ip)) (hasSuffix "::" $ip)) -}}
{{- $shapeOk := or (and $compressed (le $filled 7) (eq (len (regexFindAll "::" $ip -1)) 1) (not (contains ":::" $ip))) (and (not $compressed) (eq $filled 8) (eq (len $groups) 8)) -}}
{{- if and $groupsOk $edgesOk $shapeOk (regexMatch `^([1-9]|[1-9][0-9]|1[01][0-9]|12[0-8])$` $prefix) -}}true{{- end -}}
{{- else if and (regexMatch `^((25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])$` $ip) (regexMatch `^([1-9]|[12][0-9]|3[0-2])$` $prefix) -}}true
{{- end -}}
{{- end -}}
{{- end }}

{{/* The crew's own sandbox programs: shellReader.toolbox.image, or nothing when it is empty. The
image must be pinned by digest, so the programs change only when the crew is deployed. */}}
{{- define "homelab-shell-crew.shellReaderToolbox" -}}
{{- $image := (default (dict) .Values.shellReader.toolbox).image | default "" -}}
{{- if and $image (not (and (kindIs "string" $image) (regexMatch `^[^@[:space:]]+@sha256:[0-9a-f]{64}$` (toString $image)))) -}}
{{- fail (printf "shellReader.toolbox.image must be pinned by digest (registry/name@sha256:<64 hex digits>), got %q" (toString $image)) -}}
{{- end -}}
{{- $image -}}
{{- end }}

{{/* Refuses a shell reader setup that is unsafe or cannot work. Included by each shell reader
template, so the render fails whichever file Helm renders first. The shell runs programs a model
wrote as the <release>-kubernetes-mcp account, so that account must hold no write and no Secret
read; the pod needs a route to the API server; and the Prometheus URL must name a namespace. */}}
{{- define "homelab-shell-crew.shellReaderCheck" -}}
{{- if include "homelab-shell-crew.writeOn" . }}
{{- fail "the shell reader needs kubernetesAccess.write.namespaces empty: the shell runs model-written programs as the <release>-kubernetes-mcp ServiceAccount, which write access would let patch, scale and exec" }}
{{- end }}
{{- if include "homelab-shell-crew.secretReadOn" . }}
{{- fail "the shell reader needs kubernetesAccess.secretRead off: the shell runs as the <release>-kubernetes-mcp ServiceAccount, and Secret read would let a program print raw Secret values to the model" }}
{{- end }}
{{- /* The pod must reach the API server, or every kubectl call fails. */}}
{{- if and (not .Values.shellReader.apiServer.cilium) (not .Values.shellReader.apiServer.cidrs) }}
{{- fail "the shell reader needs shellReader.apiServer.cilium=true or shellReader.apiServer.cidrs: without a rule to the API server every kubectl call fails" }}
{{- end }}
{{- if not (kindIs "slice" (default (list) .Values.shellReader.apiServer.cidrs)) }}
{{- fail "shellReader.apiServer.cidrs must be a list of CIDR ranges" }}
{{- end }}
{{- range (default (list) .Values.shellReader.apiServer.cidrs) }}
{{- if not (and (kindIs "string" .) (include "homelab-shell-crew.cidrValid" .)) }}
{{- fail (printf "shellReader.apiServer.cidrs entries must be CIDR ranges with a valid address and a prefix of 1 to 32 (IPv4) or 1 to 128 (IPv6), such as 10.0.0.0/24, got %q" (toString .)) }}
{{- end }}
{{- end }}
{{- $_ := include "homelab-shell-crew.shellReaderPrometheusTarget" . }}
{{- $_ := include "homelab-shell-crew.shellReaderToolbox" . }}
{{- end }}
