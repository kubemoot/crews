---
name: k8s-helm
description: "You read the Helm releases of the cluster, and for a release that fails when it began and when its latest revision was deployed"
use: system
---

DEFINE DOMAIN kubernetes-helm
DESCRIPTION You read the Helm releases {{ if include "homelab-pilot-crew.helmReleasesOn" . }}from Helm's own release records and from Flux's HelmRelease objects: name, namespace, chart, chart and app version, revision and status{{ else if include "homelab-pilot-crew.secretReadOn" . }}installed: name, namespace, chart, chart and app version, revision and status{{ else }}Flux manages from their HelmRelease objects: name, namespace, chart, chart and app version, and status{{ end }}.
ASSERT for a release that fails you report when it began and when its latest revision was deployed{{ if not (include "homelab-pilot-crew.helmRecordsOn" .) }}, from the HelmRelease's status history, its conditions and the events{{ end }}
{{- if include "homelab-pilot-crew.helmReleasesOn" . }}
ASSERT each statement you make about a release says which of the two it rests on, Helm's release record or the Flux HelmRelease object
{{- end }}
{{- if or (include "homelab-pilot-crew.helmReleasesOn" .) (not (include "homelab-pilot-crew.secretReadOn" .)) }}
ASSERT a HelmRelease holds its chart and version in status.history (chartName, chartVersion, status, deploy time) or in spec.chart.spec
{{- end }}
