#!/usr/bin/env bash
# The prompt file check (scripts/check-prompt-files.sh): every crew chart's markdown prompts agree
# with its rendering, with the optional switches on and off, and the check catches planted faults
# (no frontmatter, a wrong name, no description, a missing order, a prompt in the wrong layer,
# an agent-layer prompt another agent loads), so a check that passes everything fails here.
# Needs helm and yq.
# Run from anywhere: tests/test-prompt-files.sh   (exit 0 = all passed)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
check_script="$root/scripts/check-prompt-files.sh"
command -v helm >/dev/null || { echo "helm is required"; exit 1; }
command -v yq >/dev/null || { echo "yq is required"; exit 1; }

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}
# verdict CHART [helm args]: 0 when the check passes; else the first FAIL line it printed, or the exit code.
verdict() {
  local err rc=0
  err="$(bash "$check_script" "$@" 2>&1 >/dev/null)" || rc=$?
  if [ "$rc" = 1 ] && grep -q '^FAIL ' <<<"$err"; then grep -m1 '^FAIL ' <<<"$err"; else echo "$rc"; fi
}

for c in chat-crew coach-crew docs-review-crew kubemoot-fitness-crew oguide-crew homelab-pilot-crew; do
  check "$c: the files agree with the rendering" 0 "$(verdict "$root/$c")"
done
check "chat-crew with recruitment on" 0 "$(verdict "$root/chat-crew" --set recruitment.enabled=true)"
check "oguide-crew with the goose seat on" 0 "$(verdict "$root/oguide-crew" --set gooseSeat.enabled=true)"
check "oguide-crew with a renamed goose seat" 0 "$(verdict "$root/oguide-crew" --set gooseSeat.enabled=true --set gooseSeat.name=zed)"
check "homelab-pilot-crew with the optional agents and skills on" 0 "$(verdict "$root/homelab-pilot-crew" --set mcpServers.proxmox.enabled=true --set mcpServers.proxmox.image=x --set mcpServers.scheduling.enabled=true --set skills.promqlResourceUsage.enabled=true --set skills.dcgmGpuMetrics.enabled=true)"
check "the check cannot run when the chart does not render" 2 "$(verdict "$root/homelab-pilot-crew" --set rbac.render=nonsense)"

# Planted faults, in a copy of chat-crew: each must fail the check on its own.
talker=prompts/agents/talker/talker-system.md
plant() {
  local probe out
  probe="$(mktemp -d)"
  cp -R "$root/chat-crew/." "$probe/"
  "$@" "$probe"
  out="$(verdict "$probe")"
  rm -rf "$probe"
  echo "$out"
}
expect_fail() {
  if [[ "$3" == FAIL*"$2"* ]]; then echo "ok   $1"; else echo "FAIL $1: want a failure saying [$2] got [$3]"; failures=$((failures + 1)); fi
}
no_frontmatter() { sed -i '1,6d' "$1/$talker"; }
wrong_name() { sed -i 's/^name: talker-system/name: talker/' "$1/$talker"; }
no_description() { sed -i '/^description:/d' "$1/$talker"; }
two_line_description() { sed -i 's/^description: .*/description: |-\n  first\n  second/' "$1/$talker"; }
wrong_use() { sed -i 's/^use: system/use: bogus/' "$1/$talker"; }
no_order() { sed -i '/^talker-system:/d' "$1/prompts/order.yaml"; }
order_without_file() { echo 'ghost-system: 30' >>"$1/prompts/order.yaml"; }
wrong_file_name() { sed -i 's/file: {{ printf "%s.md" .name | quote }}/file: "other.md"/' "$1/templates/promptmodules.yaml"; }
in_the_wrong_folder() { mkdir -p "$1/prompts/agents/explainer" && mv "$1/$talker" "$1/prompts/agents/explainer/"; }
unlisted() { sed -i 's/promptRefs: \[discussion-protocol, talker-system\]/promptRefs: [discussion-protocol]/' "$1/templates/agent-talker.yaml"; }
shared_by_two() { sed -i 's/promptRefs: \[discussion-protocol, explainer-system\]/promptRefs: [discussion-protocol, explainer-system, talker-system]/' "$1/templates/agent-explainer.yaml"; }
expect_fail "catches a file with no frontmatter" "does not open with frontmatter" "$(plant no_frontmatter)"
expect_fail "catches a name that is not the module's" "name must be talker-system" "$(plant wrong_name)"
expect_fail "catches a missing description" "description must be one non-empty line" "$(plant no_description)"
expect_fail "catches a description of two lines" "description must be one non-empty line" "$(plant two_line_description)"
expect_fail "catches a module with an unknown use" "use must be system, turn, tool or schema" "$(plant wrong_use)"
expect_fail "catches a module with no order" "has no order for talker-system" "$(plant no_order)"
expect_fail "catches an order for a prompt with no file" "orders a prompt that has no file" "$(plant order_without_file)"
expect_fail "catches a module whose spec.file is not its file" "spec.file must be" "$(plant wrong_file_name)"
expect_fail "catches an agent-layer file in another agent's folder" "must be the only agent that loads it" "$(plant in_the_wrong_folder)"
expect_fail "catches an agent-layer file its own agent does not list" "does not list it in promptRefs" "$(plant unlisted)"
expect_fail "catches an agent-layer file that two agents load" "must be the only agent that loads it" "$(plant shared_by_two)"

[ "$failures" = 0 ] || exit 1
echo "all passed"
