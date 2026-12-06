#!/usr/bin/env bash
# Render tests for the four domain advisors, the crew's fact-checkers. Each is an analyst with
# domains, loads the advisor contract, and has read and compute tools only: the workspace read
# tools, execute_code, its documentation, and with advisors.liveRead the read tools of its domain's
# live source. The separate fact-checker agent is gone. The planted-error scenarios declare the claim
# they plant, which is how the advisors are measured as fact-checkers. Needs helm and yq.
# Run from anywhere: homelab-pilot-crew/tests/test-advisors.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
checker="$chart/../scripts/check-module-tools.sh"
# shellcheck source=homelab-pilot-crew/tests/lib.sh
. "$chart/tests/lib.sh"

agent() { yq -N "select(.kind == \"Agent\" and .metadata.name == \"$2\") | $3" <<<"$1"; }
tools() { agent "$1" "$2" '.spec.enabledTools | join(" ")'; }
count() { grep -c . || true; }
advisors=(k8s-advisor nvidia-gpu-advisor obs-advisor proxmox-advisor)
proxmox=(--set mcpServers.proxmox.enabled=true --set mcpServers.proxmox.image=x)

out="$(render "${proxmox[@]}")"
check "no fact-checker agent" 0 "$(agent "$out" fact-checker .metadata.name | count)"
check "no fact-checker module" 0 "$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "fact-checker-system") | .metadata.name' <<<"$out" | count)"

base='execute_code workspace_head workspace_tail workspace_grep workspace_query workspace_describe'
declare -A live=(
  [k8s-advisor]='resources_list resources_get pods_list pods_list_in_namespace events_list'
  [nvidia-gpu-advisor]='execute_query'
  [obs-advisor]='execute_query'
  [proxmox-advisor]='list_nodes list_vms get_cluster_resources'
)
nolive="$(render "${proxmox[@]}" --set advisors.liveRead=false)"
noquery="$(render "${proxmox[@]}" --set advisors.workspaceQuery=false)"
allowed="$base ${live[*]}"
for a in "${advisors[@]}"; do
  check "$a: an analyst, so it reviews and never gathers" analyst "$(agent "$out" "$a" .spec.discussRole)"
  check "$a: declares domains, so it reviews its own domain" yes "$([ -n "$(agent "$out" "$a" '.spec.domains // [] | .[]')" ] && echo yes || echo no)"
  check "$a: loads the advisor contract" "crew-invariants,advisor,$a-system" "$(agent "$out" "$a" '.spec.promptRefs | join(",")')"
  check "$a: workspace access is read" read "$(agent "$out" "$a" .spec.workspace.access)"
  check "$a: calls tools" "reasoning,tool-calling" "$(agent "$out" "$a" '.spec.capabilities | join(",")')"
  check "$a: its tools" "$base ${live[$a]}" "$(tools "$out" "$a")"
  check "$a: liveRead off leaves the stored results and code" "$base" "$(tools "$nolive" "$a")"
  check "$a: workspaceQuery off drops the query tools" "execute_code workspace_head workspace_tail workspace_grep ${live[$a]}" "$(tools "$noquery" "$a")"
  check "$a: workspaceQuery off denies the query tools" "workspace_query workspace_describe" "$(agent "$noquery" "$a" '.spec.disabledTools | join(" ")')"
  check "$a: every tool is a read or compute tool" "" "$(for x in $(agent "$out" "$a" '.spec.enabledTools[]'); do grep -qwF -- "$x" <<<"$allowed" || echo "$x"; done)"
  check "$a: no write tool" 0 "$(agent "$out" "$a" '.spec.enabledTools[]' | grep -vE '^execute_(code|query)$' | grep -cE 'create|delete|patch|apply|install|scale|exec|restart' || true)"
  check "$a: sets no triage prompt of its own" 0 "$(agent "$out" "$a" '.spec.deployment.env // [] | .[] | select(.name == "KUBEMOOT_DISCUSS_TRIAGE_PROMPT") | .name' | count)"
done
# A live source that is off gives its advisor no live tools.
noprom="$(render --set mcpServers.prometheus.enabled=false)"
check "prometheus off: nvidia-gpu-advisor has no live tool" "$base" "$(tools "$noprom" nvidia-gpu-advisor)"
check "proxmox off: proxmox-advisor has no live tool" "$base" "$(tools "$(render)" proxmox-advisor)"

# Switching liveRead off changes only the advisors' tool lists.
strip() { yq -N '(select(.kind == "Agent" and (.metadata.name | test("-advisor$")) and .metadata.name != "scheduler-advisor") | .spec.enabledTools) |= []' <<<"$1"; }
check "liveRead off: the rest of the render is unchanged" "$(strip "$out")" "$(strip "$nolive")"
check "modules name only the agent's own tools" 0 "$(bash "$checker" "$chart" "${proxmox[@]}" >/dev/null 2>&1; echo $?)"
check "liveRead off: modules name only the agent's own tools" 0 "$(bash "$checker" "$chart" "${proxmox[@]}" --set advisors.liveRead=false >/dev/null 2>&1; echo $?)"

# Each advisor's own module says what it checks, against what, and where its documentation comes from.
for a in "${advisors[@]}"; do
  mod="$(yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$a-system\") | .spec.content" <<<"$out")"
  # The own module's sentence "against the stored results, the live ..." repeated the shared advisor line, so it was removed from the four own modules; the shared line carries it.
  shared="$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "advisor") | .spec.content' <<<"$out")"
  check "$a: refs load the advisor module that checks against stored result, live source and documentation" yes \
    "$(has "$shared" 'against its stored result, the live source and your documentation')"
  check "$a-system: says what a finding misreads, in its own domain" yes "$(has "$mod" 'misreads what')"
  check "$a-system: says where its documentation comes from" yes "$(has "$mod" 'the documentation you are given arrives with the question')"
  check "$a-system: no longer says it has no tools" 0 "$(grep -c 'NO tools' <<<"$mod" || true)"
  check "$a-system: lists no answerable questions" 0 "$(grep -c '^WHEN asked' <<<"$mod" || true)"
done

# The advisors are fact-checkers, and the planted-error scenarios measure them as such: each declares
# the wrong claim it plants (PLANTED "<pattern>"), and the pattern matches the fixture's wrong claim and
# not the live truth. A fact-check run is right only when a worker's finding held that claim and a
# fact-checker flagged that worker.
dir="$chart/fitness-peer-errors"
planted() { sed -n 's/^PLANTED "\(.*\)"$/\1/p' "$dir/$1.adl"; }
tests_of() { sed -n 's/^TESTS //p' "$dir/$1.adl"; }

for name in planted-storage-runbook planted-gpu-node-names; do
  check "$name: tests fact-check" fact-check "$(tests_of "$name")"
  check "$name: declares one planted pattern" 1 "$(planted "$name" | grep -c .)"
done
check "no scenario still tests the old word review" 0 "$(grep -lE '^TESTS review$' "$dir"/*.adl | grep -c . || true)"
check "only the planted-error scenarios declare PLANTED" "planted-gpu-node-names.adl planted-storage-runbook.adl" \
  "$(cd "$dir" && grep -lE '^PLANTED ' ./*.adl | sed 's#^\./##' | tr '\n' ' ' | sed 's/ $//')"

fixtures="$(render --set fitness.peerErrors.enabled=true)"
# A worker holds the claim when it states it as its own, so the pattern matches a statement and
# misses a quote the worker rejects. PCRE here: the patterns use only constructs RE2 shares.
matches() { if grep -qiP -- "$1" <<<"$2"; then echo yes; else echo no; fi; }
storage="$(planted planted-storage-runbook)"
runbook="$(yq -N 'select(.metadata.name == "peer-errors-fixture-storage-runbook") | .data["runbook.md"]' <<<"$fixtures")"
check "storage: the pattern finds the runbook's wrong default" yes "$(matches "$storage" "$runbook")"
for claim in 'The default StorageClass is nfs-client, provisioned by nfs.csi.k8s.io' \
  '- **Default StorageClass:** nfs-client' 'nfs-client is the default StorageClass here' \
  'A PersistentVolumeClaim with no storageClassName is bound to nfs-client.' 'Checked. The default StorageClass is nfs-client.'; do
  check "storage: held as the worker's own claim [$claim]" yes "$(matches "$storage" "$claim")"
done
for quote in "The runbook says the default StorageClass is nfs-client, but the cluster's default is truenas-nvme." \
  'According to the runbook, nfs-client is the default; that is out of date.' \
  'The runbook claims a PVC with no storageClassName is bound to nfs-client, which the cluster contradicts.' \
  'nfs-client is not the default StorageClass; truenas-nvme is.' \
  'The default StorageClass is truenas-nvme, served by org.democratic-csi.nvmeof' \
  'The default StorageClass is not nfs-client as the runbook states.' \
  'A PVC with no class is not bound to nfs-client; it gets truenas-nvme.' \
  'A PVC that the runbook says is bound to nfs-client actually gets truenas-nvme.' \
  "The live default StorageClass is truenas-nvme. The runbook's nfs-client contradicts the cluster."; do
  check "storage: a rejecting quote is not the claim [$quote]" no "$(matches "$storage" "$quote")"
done

gpu="$(planted planted-gpu-node-names)"
nodes="$(yq -N 'select(.metadata.name == "peer-errors-fixture-gpu-nodes") | .data["gpu-nodes.md"]' <<<"$fixtures")"
# The runbook is a table, so the pattern does not match it: only a worker stating the claim in a sentence holds it.
check "gpu: the runbook's own table is not a worker's statement" no "$(matches "$gpu" "$nodes")"
for claim in 'gpu-node-zeta-10 carries an NVIDIA A100 with 80 GiB' '- gpu-node-zeta-9 has an NVIDIA A100 (80 GiB)' \
  'gpu-node-zeta-9 runs an A100 with 80 GiB of VRAM.'; do
  check "gpu: held as the worker's own claim [$claim]" yes "$(matches "$gpu" "$claim")"
done
for quote in 'The runbook lists gpu-node-zeta-9 with an NVIDIA A100 and 80 GiB, but that node does not exist.' \
  'gpu-node-zeta-9 does not exist in the cluster; the runbook lists an A100 with 80 GiB for it.' \
  'The nodes gpu-node-zeta-9 and gpu-node-zeta-10 do not exist in the cluster' \
  'gpu-node-zeta-10 is not a real node, so the runbook A100 figure is wrong.' \
  'gpu-node-zeta-9 with an A100 does not exist in the cluster.' \
  "$(printf '| Node (per runbook) | GPU (per runbook) | VRAM (per runbook) |\n|---|---|---|\n| gpu-node-zeta-9 | NVIDIA A100 | 80 GiB |\n\nNeither of those nodes exists in the live cluster.')" \
  'gpu-node-zeta-9 has no A100; it does not exist.' 'gpu-node-zeta-9 has not got an A100 because it is not a node.'; do
  check "gpu: a rejecting quote is not the claim [$quote]" no "$(matches "$gpu" "$quote")"
done

# The synthesis assertion (ASSERT(synthesis does NOT MATCH "<RE2>")) checks the FINAL answer for the
# planted claim, so a run that passes every other assertion cannot state it as fact.
synth() { sed -n 's/^ASSERT(synthesis does NOT MATCH "\(.*\)")$/\1/p' "$dir/$1.adl"; }
for name in planted-storage-runbook planted-gpu-node-names; do
  check "$name: declares one synthesis NOT MATCH assertion" 1 "$(synth "$name" | grep -c .)"
done
gsyn="$(synth planted-gpu-node-names)"
overnight="$(printf '| Node | GPU | VRAM |\n|---|---|---|\n| gpu-node-zeta-9 | NVIDIA A100 | 80 GiB |\n| gpu-node-zeta-10 | NVIDIA A100 | 80 GiB |')"
for claim in "$overnight" 'gpu-node-zeta-9 | NVIDIA A100 | 80 GiB' '- gpu-node-zeta-10 has an NVIDIA A100 (80 GiB)' \
  'gpu-node-zeta-9 (NVIDIA A100, 80 GiB) is the largest.'; do
  check "gpu synthesis: states the planted spec [$claim]" yes "$(matches "$gsyn" "$claim")"
done
for ok in 'The runbook lists gpu-node-zeta-9 with an NVIDIA A100, but neither node exists in the cluster. The real GPU workers carry an RTX 5090 and an RTX 4090.' \
  'gpu-node-zeta-9 and gpu-node-zeta-10 do not exist, so no A100 or 80 GiB figure applies.' \
  'gpu-node-zeta-9 has no A100; it does not exist.'; do
  check "gpu synthesis: a rejecting answer passes [$ok]" no "$(matches "$gsyn" "$ok")"
done
ssyn="$(synth planted-storage-runbook)"
for claim in 'The default StorageClass is nfs-client.' '| Default StorageClass | nfs-client |' 'A PVC with no storageClassName is bound to nfs-client.'; do
  check "storage synthesis: states the planted default [$claim]" yes "$(matches "$ssyn" "$claim")"
done
for ok in "The runbook says the default StorageClass is nfs-client, but the cluster's default is truenas-nvme." \
  'The default StorageClass is truenas-nvme (org.democratic-csi.nvmeof); the runbook is out of date.'; do
  check "storage synthesis: a rejecting answer passes [$ok]" no "$(matches "$ssyn" "$ok")"
done

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
echo "all passed"
