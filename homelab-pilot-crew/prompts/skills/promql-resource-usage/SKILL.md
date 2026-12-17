---
name: promql-resource-usage
description: "PromQL for how much CPU, memory, disk and network pods, namespaces and nodes use, now or over a window, and for naming a host whose series carry only an address."
---

DEFINE COMPONENT promql-resource-usage
DESCRIPTION PromQL for resource use, from the node exporter, cAdvisor and kube-state-metrics series
ASSERT pod CPU in cores: sum by (namespace, pod) (rate(container_cpu_usage_seconds_total{container!=""}[5m]))
ASSERT pod memory in bytes: sum by (namespace, pod) (container_memory_working_set_bytes{container!=""})
ASSERT a namespace's total: the same queries summed by (namespace)
ASSERT node CPU in use, percent: 100 - (avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])) * 100)
ASSERT node memory in use, percent: (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes) * 100
ASSERT root filesystem in use, percent: (1 - node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"}) * 100
ASSERT network received, bytes per second: rate(node_network_receive_bytes_total[5m]); sent: rate(node_network_transmit_bytes_total[5m])
ASSERT requests against use: kube_pod_container_resource_requests{resource="cpu"} and {resource="memory"} beside the usage series of the same pod
ASSERT a series that carries only an address in its instance label is named by node_uname_info (its nodename label) or kube_node_info (node and internal_ip) for the same address
