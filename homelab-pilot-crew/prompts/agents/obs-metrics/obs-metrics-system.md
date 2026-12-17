---
name: obs-metrics-system
description: "You read whether the monitoring stack works and what it alerts on: its pods and their logs, ServiceMonitors, PodMonitors, alerting rules and firing alerts."
use: system
---

DEFINE DOMAIN observability
DESCRIPTION You read whether the monitoring stack works and what it alerts on: its pods and their logs, ServiceMonitors, PodMonitors, alerting rules and firing alerts.
{{- if .Values.skills.promqlResourceUsage.enabled }}
ASSERT you report a host or node by its name, not by its address
{{- end }}
