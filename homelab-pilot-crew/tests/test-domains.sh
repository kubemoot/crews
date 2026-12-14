#!/usr/bin/env bash
# Render tests for the pilot crew's declared domains. The coordinator convenes the analysts that
# review a discussion by the domains they declare (Agent spec.domains) against the question's
# domains and the domains of the toolers that gathered the data. In domain mode an analyst that
# declares none is a generalist and reviews every discussion, except a calculating one (work: calculate), which
# reviews when selected or when the findings hold a calculation. So every tooler that gathers data
# and every specialist analyst declares domains, and each tooler's data reaches exactly the
# analysts that should review it. Needs helm and yq.
# Run from anywhere: homelab-pilot-crew/tests/test-domains.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

out="$(render "${all_on[@]}")"
# The domains an agent declares, sorted and comma-joined.
domains_of() { yq -N "select(.kind == \"Agent\" and .metadata.name == \"$1\") | .spec.domains // [] | .[]" <<<"$out" | sort -u | paste -sd, -; }
# The agents of a role (spec.discussRole), one per line.
agents_of() { yq -N "select(.kind == \"Agent\" and .spec.discussRole == \"$1\") | .metadata.name" <<<"$out" | sort; }
# 1 when the two agents share a domain.
shares() { if grep -q . < <(comm -12 <(tr ',' '\n' <<<"$(domains_of "$1")") <(tr ',' '\n' <<<"$(domains_of "$2")")); then echo yes; else echo no; fi; }
count() { grep -c . || true; }

# The crew's shape, so an agent added without a decision here fails this test.
check "toolers in the all-on rendering" 16 "$(agents_of tooler | count)"
check "analysts in the all-on rendering" 5 "$(agents_of analyst | count)"
check "researchers in the all-on rendering" 1 "$(agents_of researcher | count)"
check "coordinators in the all-on rendering" 1 "$(agents_of coordinator | count)"

# The agents that declare no domain, derived from the rendering. Only compute (an analyst, a calculating generalist
# that reviews when selected or when the findings hold a calculation) and scheduler-advisor (a tooler, never convened for
# review) may.
undeclared="$(for a in $(agents_of tooler) $(agents_of analyst); do if [ -z "$(domains_of "$a")" ]; then echo "$a"; fi; done | sort | paste -sd' ' -)"
check "only compute and scheduler-advisor declare no domain" "compute scheduler-advisor" "$undeclared"
check "compute is an analyst that declares work: calculate" yes "$(grep -qx calculate < <(yq -N 'select(.kind == "Agent" and .metadata.name == "compute") | .spec.work' <<<"$out") && echo yes || echo no)"
check "compute is an analyst, so it reviews as a generalist" yes "$(grep -qx compute < <(agents_of analyst) && echo yes || echo no)"
check "scheduler-advisor is a tooler, so it never reviews" yes "$(grep -qx scheduler-advisor < <(agents_of tooler) && echo yes || echo no)"

# Which analysts each tooler's data reaches. An analyst with a domain of its own is convened only
# when a domain matches; the expected reach is written out per tooler family.
expected() {
  case "$1:$2" in
    k8s-metrics:k8s-advisor | k8s-metrics:obs-advisor) echo yes ;;
    k8s-*:k8s-advisor | k8sgpt:k8s-advisor) echo yes ;;
    obs-metrics:obs-advisor) echo yes ;;
    nvidia-gpu-*:nvidia-gpu-advisor) echo yes ;;
    proxmox-*:proxmox-advisor) echo yes ;;
    *) echo no ;;
  esac
}
for tooler in $(agents_of tooler); do
  [ -n "$(domains_of "$tooler")" ] || continue
  for analyst in $(agents_of analyst); do
    [ -n "$(domains_of "$analyst")" ] || continue
    check "$tooler data reaching $analyst" "$(expected "$tooler" "$analyst")" "$(shares "$analyst" "$tooler")"
  done
done

# Two toolers own the same ground only for a stated reason. A subject word that two toolers declare
# (a domain, or a discussKeywords entry the coordinator matches a question against) pulls a question
# to both, so each shared word is listed here with why. A new shared word fails until it is decided.
shared_words() {
  yq -N 'select(.kind == "Agent" and .spec.discussRole == "tooler") | .metadata.name as $n | ((.spec.domains // []) + (.spec.discussKeywords // []))[] | $n + "\t" + .' <<<"$out" \
    | sort -u | awk -F'\t' '{o[$2]=o[$2]" "$1} END{for(w in o) if (o[w] ~ /^ [^ ]+ [^ ]/) print w":"o[w]}' | sort
}
expected_shared="crashloop: k8s-workloads k8sgpt
dcgm: nvidia-gpu-history nvidia-gpu-meta nvidia-gpu-now
gpu: nvidia-gpu-history nvidia-gpu-meta nvidia-gpu-now
hypervisor: proxmox-pve proxmox-qm
k8s: k8s-config k8s-helm k8s-metrics k8s-nodes k8s-scaling k8s-services k8s-storage k8s-workloads k8sgpt
kubernetes: k8s-config k8s-helm k8s-metrics k8s-nodes k8s-scaling k8s-services k8s-storage k8s-workloads k8sgpt
metrics: k8s-metrics nvidia-gpu-meta
nfs: k8s-storage proxmox-pve
node: k8s-nodes proxmox-pve
nvidia: nvidia-gpu-history nvidia-gpu-meta nvidia-gpu-now
observability: k8s-metrics obs-metrics
prometheus: k8s-metrics nvidia-gpu-meta obs-metrics
proxmox: proxmox-pve proxmox-qm
pve: proxmox-pve proxmox-qm
scrape: nvidia-gpu-meta obs-metrics
storage: k8s-storage proxmox-pve
trend: k8s-metrics nvidia-gpu-history
utilization: k8s-metrics nvidia-gpu-now
vram: nvidia-gpu-history nvidia-gpu-now"
# The reasons: the kubernetes and k8s words mark the family, and each family member keeps its own
# narrower words; crashloop is both a pod state (workloads) and a finding to diagnose (k8sgpt); the
# GPU trio and the two Proxmox agents split one subject by when or by object; nfs, node and storage name
# the same thing in two systems (a cross-system question needs both); the metrics tooler and obs-metrics
# both run Prometheus queries for different questions (usage versus the monitoring stack), and the
# GPU metadata agent reads the same server for GPU metric names.
check "toolers share a subject word only for a stated reason" "$expected_shared" "$(shared_words)"
# role and roles mean RBAC Roles for k8s-config; a node's role is control-plane or worker.
check "k8s-nodes does not claim the word role" 0 "$(yq -N 'select(.kind == "Agent" and .metadata.name == "k8s-nodes") | (.spec.discussKeywords // [])[]' <<<"$out" | grep -cx -E 'roles?' || true)"
# Usage is k8s-metrics's work; a tooler that reads what pods ask for has no usage tool.
pods_top_owners="$(yq -N 'select(.kind == "Agent") | select((.spec.enabledTools // []) | contains(["pods_top"])) | .metadata.name' <<<"$out" | paste -sd, -)"
check "pods_top (usage) belongs to k8s-metrics alone" "k8s-metrics" "$pods_top_owners"
# Every agent in the full rendering declares its kind of work, and a worker that gathers says so.
check "every agent in the all-on rendering declares work" 0 "$(yq -N 'select(.kind == "Agent" and (.spec.work // "") == "") | .metadata.name' <<<"$out" | grep -c . || true)"
# The scheduler acts for the person and no peer reviews its work, so it is not a gatherer.
check "scheduler-advisor declares work: answer" answer "$(yq -N 'select(.kind == "Agent" and .metadata.name == "scheduler-advisor") | .spec.work' <<<"$out")"

if [ "$failures" -ne 0 ]; then echo "$failures check(s) failed"; exit 1; fi
echo "all domain checks passed"
