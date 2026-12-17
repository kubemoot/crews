#!/usr/bin/env bash
# Proves a move of a crew chart's prompts into markdown files changed no word: each chart is
# rendered at a base ref (default origin/main) and in the working tree with the same values
# (defaults, then each gate switched on), and scripts/compare_prompts.py compares what every agent
# is told (modules without their frontmatter, in the operator's join order) and every Skill.
# A chart whose base already holds prompts/order.yaml has nothing to prove and is skipped, so this
# stays quiet once the move has landed. Needs git, helm, yq and python3.
# Run from anywhere: tests/test-prompts-identical.sh [BASE_REF]   (exit 0 = all identical)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
base_ref="${1:-origin/main}"
cd "$root"
for tool in git helm yq python3; do command -v "$tool" >/dev/null || { echo "$tool is required"; exit 1; }; done
# resolve_base: the commit to compare against. A SHA is fetched by its id; a branch name such as
# origin/main is fetched when the checkout (a CI checkout is shallow) does not hold it.
resolve_base() {
  local ref="$1"
  if [[ "$ref" =~ ^[0-9a-f]{7,40}$ ]]; then
    git rev-parse --verify --quiet "${ref}^{commit}" 2>/dev/null \
      || { git fetch --quiet --depth 1 origin "$ref" && git rev-parse --verify --quiet FETCH_HEAD; }
  else
    git rev-parse --verify --quiet "${ref}^{commit}" 2>/dev/null \
      || { git fetch --quiet --depth 1 origin "${ref#origin/}:refs/remotes/${ref}" && git rev-parse --verify --quiet "${ref}^{commit}"; }
  fi
}
base_sha="$(resolve_base "$base_ref")" || { echo "base ref ${base_ref} is not available"; exit 1; }
base_ref="$base_sha"

charts=(chat-crew coach-crew docs-review-crew kubemoot-fitness-crew oguide-crew homelab-pilot-crew)
pilot_all_on=(--set 'kubernetesAccess.secretRead.namespaces={kube-system}' --set 'kubernetesAccess.write.namespaces={apps}'
  --set compute.workspaceQuery=true --set advisors.workspaceQuery=true --set mcpServers.proxmox.enabled=true
  --set mcpServers.proxmox.image=x --set mcpServers.scheduling.enabled=true)

# value_sets CHART: the helm arguments of each rendering to compare, one set per line.
value_sets() {
  case "$1" in
    chat-crew) echo "--set recruitment.enabled=true" ;;
    coach-crew | oguide-crew) echo "--set claims.sourced=true" ;;
  esac
  case "$1" in
    oguide-crew)
      echo "--set oreilly.expert.enabled=true"
      echo "--set perPerson.enabled=true"
      echo "--set gooseSeat.enabled=true"
      echo "--set gooseSeat.enabled=true --set gooseSeat.name=zed"
      echo "--set claims.sourced=true --set oreilly.expert.enabled=true --set perPerson.enabled=true --set gooseSeat.enabled=true" ;;
    homelab-pilot-crew)
      echo "--set claims.sourced=true"
      echo "--set discussion.signalTool.enabled=false"
      echo "--set skills.promqlResourceUsage.enabled=true --set skills.dcgmGpuMetrics.enabled=true"
      echo "--set ragSources.enabled=true --set ragSources.retrieval=tool"
      echo "${pilot_all_on[*]}"
      echo "${pilot_all_on[*]} --set claims.sourced=true --set skills.promqlResourceUsage.enabled=true --set discussion.signalTool.enabled=false" ;;
  esac
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
compared=0
skipped=0
charts_compared=0
compare_one() { # CHART ARGS...
  local chart="$1" rc=0
  shift
  compared=$((compared + 1))
  # shellcheck disable=SC2068  # the value set is words on purpose
  python3 scripts/compare_prompts.py "$work/$chart" "$root/$chart" --set ragSources.enabled=false $@ 2>"$work/diff" || rc=$?
  if [ "$rc" = 0 ]; then echo "ok   $chart identical: ${*:-defaults}"; else echo "FAIL $chart differs (exit $rc): ${*:-defaults}"; head -40 "$work/diff"; failures=$((failures + 1)); fi
}
for chart in "${charts[@]}"; do
  if git cat-file -e "${base_ref}:${chart}/prompts/order.yaml" 2>/dev/null; then echo "skip $chart: the base already holds its prompt files"; skipped=$((skipped + 1)); continue; fi
  charts_compared=$((charts_compared + 1))
  git archive "$base_ref" -- "$chart" | tar -x -C "$work"
  compare_one "$chart"
  while IFS= read -r set; do
    [ -n "$set" ] || continue
    # shellcheck disable=SC2086  # the value set is words on purpose
    compare_one "$chart" $set
  done < <(value_sets "$chart")
done
[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
echo "${charts_compared} charts compared (${compared} renderings), ${skipped} skipped"
echo "all passed"
