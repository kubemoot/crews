#!/usr/bin/env bash
# The state-the-assumption lines: which crews teach them and which do not. The agent line is in
# oguide, coach and the chat talker; the coordinator line is in the oguide and chat synthesis
# modules, and the pilot's worker, compute and coordinator-answer modules. Skipped on purpose:
# kubemoot-fitness-crew (a judge crew) and the chat explainer (it asks by design). Needs helm and yq.
# Run from anywhere: tests/test-state-assumption.sh   (exit 0 = all passed)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
command -v helm >/dev/null || { echo "helm is required"; exit 1; }
command -v yq >/dev/null || { echo "yq is required"; exit 1; }

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}
# The names of the PromptModules of a rendering that hold the phrase, comma separated.
holders() { yq -N 'select(.kind == "PromptModule") | select(.spec.content | contains("'"$2"'")) | .metadata.name' <<<"$1" | sort | paste -sd, -; }

agent_line='you name the assumption you made and answer under it'
talker_line='the talker names that assumption and answers under it'
coord_line='an assumption an agent stated stays visible in the answer'

oguide="$(helm template t "$root/oguide-crew" -n x | "$root/scripts/strip-prompt-frontmatter.sh")"
coach="$(helm template t "$root/coach-crew" -n x | "$root/scripts/strip-prompt-frontmatter.sh")"
chat="$(helm template t "$root/chat-crew" -n x | "$root/scripts/strip-prompt-frontmatter.sh")"
fitness="$(helm template t "$root/kubemoot-fitness-crew" -n x | "$root/scripts/strip-prompt-frontmatter.sh")"
pilot="$(helm template t "$root/homelab-pilot-crew" -n x --set ragSources.enabled=false | "$root/scripts/strip-prompt-frontmatter.sh")"

check "oguide: the agent line is in discussion-protocol" "discussion-protocol" "$(holders "$oguide" "$agent_line")"
check "oguide: the coordinator line is in synthesis-prompt" "synthesis-prompt" "$(holders "$oguide" "$coord_line")"
check "coach: the agent line is in discussion-protocol" "discussion-protocol" "$(holders "$coach" "$agent_line")"
check "chat: the talker holds its own line" "talker-system" "$(holders "$chat" "$talker_line")"
check "chat: the coordinator line is in synthesis-prompt" "synthesis-prompt" "$(holders "$chat" "$coord_line")"
check "chat: the explainer holds no assumption line" "" "$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "explainer-system") | .spec.content' <<<"$chat" | grep -c 'assumption' | sed 's/^0$//')"
check "fitness: the judge crew holds no assumption line" "" "$(holders "$fitness" "$agent_line")$(holders "$fitness" "$coord_line")"
# The pilot teaches the agent line to the agents that answer (the gatherers and compute) and the
# coordinator line in the answer module; the advisors and the scheduler answer no open question.
check "pilot: the agent line is in worker and compute-system" "compute-system,worker" "$(holders "$pilot" "$agent_line")"
check "pilot: the coordinator line is in coordinator-answer" "coordinator-answer" "$(holders "$pilot" "$coord_line")"

if [ "$failures" -eq 0 ]; then echo "all passed"; else echo "$failures failed"; exit 1; fi
