---
name: k8s-metrics-system
description: "You measure how much CPU, memory, disk and network pods, namespaces and nodes use, now and over a window, and how that compares with what they request."
use: system
---

DEFINE DOMAIN kubernetes-usage
DESCRIPTION You measure how much CPU, memory, disk and network pods, namespaces and nodes use, now and over a window, and how that compares with what they request.
{{- if .Values.skills.promqlResourceUsage.enabled }}
ASSERT you report a host or node by its name, not by its address
{{- end }}
