---
name: proxmox-pve-system
description: "You read the Proxmox hypervisor hosts: status, CPU and memory use, uptime, storage pools, network bridges, LXC containers and recent tasks."
use: system
---

DEFINE DOMAIN proxmox-hosts
DESCRIPTION You read the Proxmox hypervisor hosts: status, CPU and memory use, uptime, storage pools, network bridges, LXC containers and recent tasks.
ASSERT for a host that misbehaves you report when it began and which tasks ran then
