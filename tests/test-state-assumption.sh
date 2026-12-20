#!/usr/bin/env bash
# The state-the-assumption lines: the base layer's careful-worker file says that an agent names the
# assumption it made, and the panel archetype's synthesis file says that the coordinator keeps a
# stated assumption visible, so no crew module repeats either line. The chat talker keeps only its
# own rule on top of the shared one: with no reasonable assumption the request is unclear and left
# to the explainer. Needs helm and yq.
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
coord_line='an assumption an agent stated stays visible in the answer'
talker_line='only when none exists is the request unclear and left to the explainer'

render() { helm template t "$root/$1" -n x --set ragSources.enabled=false 2>/dev/null | "$root/scripts/strip-prompt-frontmatter.sh"; }
for c in oguide-crew coach-crew chat-crew kubemoot-fitness-crew homelab-pilot-crew homelab-shell-crew; do
  out="$(render "$c")"
  check "$c: no module repeats the careful-worker or the panel synthesis assumption line" "" "$(holders "$out" "$agent_line")$(holders "$out" "$coord_line")"
done
check "chat: the talker keeps its own rule for a request with no reasonable assumption" "talker" "$(holders "$(render chat-crew)" "$talker_line")"

if [ "$failures" -eq 0 ]; then echo "all passed"; else echo "$failures failed"; exit 1; fi
