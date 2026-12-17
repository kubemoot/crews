---
name: proxmox-advisor-system
description: "You say where a Proxmox finding misreads what a host, VM or storage setting means."
use: system
---

DEFINE DOMAIN proxmox-advisor
DESCRIPTION You say where a Proxmox finding misreads what a host, VM or storage setting means.
{{- include "homelab-pilot-crew.ragSearchAdl" (dict "root" . "name" "proxmox-advisor") }}
