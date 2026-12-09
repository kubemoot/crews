{{/*
Chart name.
*/}}
{{- define "coach-crew.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Chart name + version label value.
*/}}
{{- define "coach-crew.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels. Includes kubemoot.ai/crew so the operator's namespace controller,
resume sync, and scheduler group these resources by crew.
*/}}
{{- define "coach-crew.labels" -}}
helm.sh/chart: {{ include "coach-crew.chart" . }}
app.kubernetes.io/name: {{ include "coach-crew.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
kubemoot.ai/crew: {{ .Values.crew.name }}
{{- end }}

{{/*
spec.egress for one MCPServer or Agent, copied verbatim from the egress value:
egress.mcpServers.<name> or egress.agents.<name>, keyed by the resource's rendered
metadata.name. An Agent with no entry of its own takes egress.agentsDefault when that is
set (an empty map included); a named entry replaces the default entirely, with no merging.
MCP servers never take the default. Call as: include "coach-crew.egress" (dict "root" $ "kind" "agents" "name" "<name>").
Renders nothing (not even a blank line) when nothing applies, so a chart with the
default values renders exactly as it did before the setting existed. An empty map is
a value, not an absence: it renders "egress: {}". Rendered directly after "spec:" at a
two-space indent, so it starts with a newline.
*/}}
{{- define "coach-crew.egress" -}}
{{- $egress := default dict .root.Values.egress -}}
{{- $named := default dict (get $egress .kind) -}}
{{- $entry := index $named .name -}}
{{- if and (eq .kind "agents") (kindIs "invalid" $entry) -}}
{{- $entry = index $egress "agentsDefault" -}}
{{- end -}}
{{- if not (kindIs "invalid" $entry) }}
  egress:
    {{- if $entry }}
    {{- toYaml $entry | nindent 4 }}
    {{- else }} {}
    {{- end }}
{{- end }}
{{- end }}

{{/*
Resolve a Kubemoot image reference. A bare "name:tag" is prefixed with global.imageRegistry;
a reference that already names a registry (contains "/") is used as written.
Usage: include "coach-crew.image" (dict "root" $ "image" .Values.mcpServers.codeSandbox.image)
*/}}
{{- define "coach-crew.image" -}}
{{- if contains "/" .image -}}
{{- .image -}}
{{- else -}}
{{- printf "%s/%s" .root.Values.global.imageRegistry .image -}}
{{- end -}}
{{- end }}

{{/* "true" when the crew turns on claims that point to their sources (values claims.sourced). A release
     installed with reused values from before the switch has no claims block, which reads as off. */}}
{{- define "coach-crew.claimsSourced" -}}
{{- if (.Values.claims | default dict).sourced -}}true{{- end -}}
{{- end }}
