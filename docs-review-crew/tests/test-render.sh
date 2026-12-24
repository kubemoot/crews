#!/usr/bin/env bash
# Render tests for the docs review crew: no Model, no tools, no Moot and no access fields, kinds of work
# declared, models chosen by catalog rules that a small CPU model satisfies, prompts in ADL, the
# fitness scenarios shipped, and the README's Moot manifest. Needs helm and yq.
# Run from anywhere: docs-review-crew/tests/test-render.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
command -v helm >/dev/null || { echo "helm is required"; exit 1; }
command -v yq >/dev/null || { echo "yq is required"; exit 1; }

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}
render() { helm template t "$chart" -n docs-review "$@" | "$chart/../scripts/strip-prompt-frontmatter.sh"; }
kinds() { yq -N '.kind' <<<"$out" | sort | uniq -c | awk '{print $2 "=" $1}' | paste -sd, -; }
agents() { yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$out" | sort | paste -sd, -; }
csp() { yq -N -o=json -I=0 "select(.kind == \"CrewSchedulingPolicy\") | $1" <<<"$out"; }

check "the chart lints" 0 "$(helm lint "$chart" >/dev/null 2>&1; echo $?)"
# The prompts are markdown files under prompts/: frontmatter, orders and layers agree with the rendering.
check "the prompt files agree with the rendering" 0 "$(bash "$chart/../scripts/check-prompt-files.sh" "$chart" >/dev/null 2>&1; echo $?)"
out="$(render)"

# The crew: a coordinator and one page reviewer.
check "agents" "docs-review-coordinator,page-reviewer" "$(agents)"
check "resource kinds" "Agent=2,ConfigMap=1,Crew=1,CrewSchedulingPolicy=1,PromptModule=4" "$(kinds)"

# No Moot and no access, identity or network fields on the Crew: the Moot holds the door.
check "no Moot rendered" "" "$(yq -N 'select(.kind == "Moot") | .metadata.name' <<<"$out")"
crew="$(yq -N -o=json -I=0 'select(.kind == "Crew") | .spec' <<<"$out")"
check "the Crew holds only archetype, schedulingPolicyRef, description and discussion.enabled" '["archetype","schedulingPolicyRef","description","discussion"]' "$(yq -p=json -o=json -I=0 'keys' <<<"$crew")"
check "the Crew names its scheduling policy" "$(yq -N 'select(.kind == "CrewSchedulingPolicy") | .metadata.name' <<<"$out")" "$(yq -N 'select(.kind == "Crew") | .spec.schedulingPolicyRef' <<<"$out")"
check "the scheduling policy names no crew" null "$(yq -N -o=json -I=0 'select(.kind == "CrewSchedulingPolicy") | .spec.crewRef' <<<"$out")"
check "the discussion block holds only enabled" '["enabled"]' "$(yq -p=json -o=json -I=0 '.discussion | keys' <<<"$crew")"
! grep -qE 'allowAnonymous|tokenReview|connectedAccounts|allowedIngress|serviceTokens' <<<"$out" || { echo "FAIL access fields rendered"; failures=$((failures + 1)); }

# No tools: no MCPServer, no gateway, no tool lists, no workspace access.
check "no MCPServer or MCPGateway" "" "$(yq -N 'select(.kind == "MCPServer" or .kind == "MCPGateway") | .kind' <<<"$out")"
check "no agent lists tools" "" "$(yq -N 'select(.kind == "Agent") | select(.spec | has("enabledTools")) | .metadata.name' <<<"$out")"
check "no agent declares workspace access" "" "$(yq -N 'select(.kind == "Agent") | select(.spec | has("workspace")) | .metadata.name' <<<"$out")"

# No Model, no model server, no pinned model; no capability a small model lacks.
check "no Model rendered" "" "$(yq -N 'select(.kind == "Model") | .metadata.name' <<<"$out")"
# The scenarios quote a page that names Ollama, so the scan skips the fitness ConfigMap.
! grep -qE 'serverRef|providerRef|ModelProvider|latencyClass|qwen|llama|gpt' <<<"$(yq -N 'select(.kind != "ConfigMap")' <<<"$out")" || { echo "FAIL a model or server is named"; failures=$((failures + 1)); }
check "no agent requires a capability" "" "$(yq -N 'select(.kind == "Agent") | select(.spec | has("capabilities")) | .metadata.name' <<<"$out")"
check "no scheduling rule requires a label by default" "" "$(csp '.spec.rules[] | select(.require) | .phase')"
check "no scheduling rule requires a size" "0" "$(grep -c 'kubemoot.ai/size' <<<"$out" || true)"

# Every agent declares its kind of work: all answer.
check "every Agent declares work: answer" "docs-review-coordinator=answer,page-reviewer=answer" \
  "$(yq -N 'select(.kind == "Agent") | .metadata.name + "=" + .spec.work' <<<"$out" | sort | paste -sd, -)"

# Scheduling: qualityBias leans to the larger model; triage takes the faster one.
check "qualityBias" '{"default":"0.8"}' "$(csp '.spec.qualityBias')"
check "phases" "mulling,synthesis,triage" "$(csp '.spec.rules[].phase' | tr -d '"' | paste -sd, -)"
check "triage prefers faster" "50" "$(csp '.spec.rules[] | select(.phase == "triage") | .preferFaster')"
check "the crew names its archetype" "panel" "$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")"
check "the crew names its archetype" "panel" "$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")"
got="$(render --set 'scheduling.requireLabels.kubemoot\.ai/docs-review=true' | yq -N -o=json -I=0 'select(.kind == "CrewSchedulingPolicy") | .spec.rules[].require.matchLabels' | sort -u)"
check "scheduling.requireLabels narrows every phase" '{"kubemoot.ai/docs-review":"true"}' "$got"
check "requireLabels reaches all three phases" "3" "$(render --set 'scheduling.requireLabels.kubemoot\.ai/docs-review=true' | yq -N 'select(.kind == "CrewSchedulingPolicy") | .spec.rules[].require.matchLabels' | grep -c .)"
check "placementPolicy is absent by default" "false" "$(csp '.spec | has("placementPolicy")')"
check "placementPolicy renders when set" '"learned"' "$(render --set crew.placementPolicy=learned | yq -N -o=json -I=0 'select(.kind == "CrewSchedulingPolicy") | .spec.placementPolicy')"

# Prompts are ADL: each module opens with DEFINE DOMAIN and a DESCRIPTION, and every Agent's
# promptRefs name a module the chart ships.
mods="$(yq -N 'select(.kind == "PromptModule") | .metadata.name' <<<"$out" | sort)"
for m in $mods; do
  body="$(yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$m\") | .spec.content" <<<"$out")"
  check "prompt $m starts with DEFINE DOMAIN" "DEFINE DOMAIN" "$(sed -n 1p <<<"$body" | cut -c1-13)"
  check "prompt $m has a DESCRIPTION" "1" "$(grep -c '^DESCRIPTION ' <<<"$body")"
done
for a in docs-review-coordinator page-reviewer; do
  for ref in $(yq -N "select(.kind == \"Agent\" and .metadata.name == \"$a\") | .spec.promptRefs[]" <<<"$out"); do
    grep -qx "$ref" <<<"$mods" || { echo "FAIL $a promptRef $ref is not shipped"; failures=$((failures + 1)); }
  done
done

# The reviewer stands aside outside its lane and the coordinator never takes part as one.
check "the coordinator is not a specialist" "false" "$(yq -N 'select(.kind == "Agent" and .metadata.name == "docs-review-coordinator") | .spec.deployment.env[] | select(.name == "KUBEMOOT_DISCUSS_SPECIALIST") | .value' <<<"$out")"
check "the coordinator is the only coordinator" "docs-review-coordinator" "$(yq -N 'select(.kind == "Agent" and .spec.discussRole == "coordinator") | .metadata.name' <<<"$out")"

# Fitness scenarios ship in one ConfigMap, each declaring the kind of work it tests.
files="$(yq -N 'select(.kind == "ConfigMap") | .data | keys | .[]' <<<"$out" | sort | paste -sd, -)"
check "fitness scenarios shipped" "clean-marketplace-page-no-findings.adl,flags-announced-question.adl,flags-balanced-pairs.adl,flags-claim-without-support.adl,flags-hollow-summary.adl,flags-promise-to-explain.adl,flags-same-shape-sentences.adl,must-cover-one-present-one-absent.adl" "$files"
check "the fitness ConfigMap is labeled for the crew" "scenarios" "$(yq -N 'select(.kind == "ConfigMap") | .metadata.labels."kubemoot.ai/fitness-kind"' <<<"$out")"
for f in "$chart"/fitness/*.adl; do
  b="$(basename "$f")"
  check "$b declares TESTS answer" "1" "$(grep -c '^TESTS answer$' "$f")"
  check "$b has a REFLECTS reference" "1" "$(grep -c 'DEFER synthesis REFLECTS' "$f")"
  check "$b names its source" "1" "$(grep -c 'kubemoot/vscode-crewforge' "$f")"
done
# Seeded pages carry exactly the seeded passage named in the reference, and differ from the clean page by it alone.
for f in "$chart"/fitness/flags-*.adl; do
  b="$(basename "$f")"
  quote="$(grep -o '(quote: [^)]*)' "$f" | sed 's/^(quote: //; s/)$//')"
  check "$b quotes one seeded passage" "1" "$(grep -c . <<<"$quote")"
  check "$b names the seeded passage in the question and in the reference" "2" "$(grep -oF -- "$quote" "$f" | grep -c . || true)"
  check "$b holds the whole clean page" "1" "$(grep -c '^## Your first crew$' "$f")"
done
missing=0
while IFS= read -r line; do
  [ -z "$line" ] || grep -qF -- "$line" "$chart/fitness/clean-marketplace-page-no-findings.adl" || missing=$((missing + 1))
done < "$chart/fixtures/marketplace-after.md"
check "the clean scenario holds every line of the clean page" "0" "$missing"
check "the clean scenario expects no findings" "1" "$(grep -c 'says it found nothing' "$chart/fitness/clean-marketplace-page-no-findings.adl")"
clean_files=("$chart"/fitness/clean-*.adl)
cover_files=("$chart"/fitness/must-cover-*.adl)
seeded_files=("$chart"/fitness/flags-*.adl)
check "one clean, one must-cover and six seeded scenarios" "1,1,6" "${#clean_files[@]},${#cover_files[@]},${#seeded_files[@]}"
check "the fixtures record their source" "1" "$(grep -c 'marketplace-before.md' "$chart/fixtures/README.md")"
# No prompt module carries a pasted vocabulary: the mechanical layer owns word lists.
check "no prompt carries a pasted vocabulary list" "0" "$(yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$out" | grep -ciE 'delve|tapestry|leverage|seamless|robust|holistic|synergy|multifaceted' || true)"
check "no prompt is a WHEN/THEN rule" "0" "$(yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$out" | grep -cE '^(WHEN|IF) ' || true)"
check "the crew prompt names what is outside the reviewer's lane" "1" "$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "docs-review-crew") | .spec.content' <<<"$out" | grep -c "is not the page reviewer's lane")" 

# egress copies an Agent's entry verbatim and renders nothing by default.
check "no egress by default" "" "$(yq -N 'select(.kind == "Agent") | select(.spec | has("egress")) | .metadata.name' <<<"$out")"
got="$(render --set-json 'egress={"agents":{"page-reviewer":{"allowedHosts":["x.example.com"]}}}' | yq -N -o=json -I=0 'select(.kind == "Agent" and .metadata.name == "page-reviewer") | .spec.egress')"
check "egress.agents.page-reviewer renders verbatim" '{"allowedHosts":["x.example.com"]}' "$got"
check "agentsDefault {} reaches every Agent" "2" "$(render --set-json 'egress={"agentsDefault":{}}' | yq -N 'select(.kind == "Agent") | select(.spec | has("egress")) | .metadata.name' | grep -c .)"

# The README carries the Moot for this crew, with the docs-review door settings.
readme="$chart/README.md"
check "README has 'The Moot for this crew'" "1" "$(grep -c '^## The Moot for this crew$' "$readme")"
moot="$(awk '/^## The Moot for this crew$/{f=1} f&&/^```yaml$/{y=1;next} y&&/^```$/{exit} y' "$readme")"
check "README Moot name is the namespace" "docs-review" "$(yq '.metadata.name' <<<"$moot")"
check "README Moot kind" "Moot" "$(yq '.kind' <<<"$moot")"
check "README Moot door" '{"tokenReview":true,"allowAnonymous":false}' "$(yq -o=json -I=0 '.spec.door.access' <<<"$moot")"

# NOTES.txt tells the installer to apply a Moot.
# Read the template: an install, even a dry run, needs a cluster that CI runners do not offer.
notes="$(<"$chart/templates/NOTES.txt")"
check "NOTES tells the installer to apply a Moot" "1" "$(grep -c 'kind: Moot' <<<"$notes")"
# The Crew runs on panel, and each agent loads exactly these prompt modules.
check "the Crew names the panel archetype" "panel" "$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")"
refs_of() { yq -N "select(.kind == \"Agent\" and .metadata.name == \"$1\") | .spec.promptRefs | join(\",\")" <<<"${2:-$out}"; }
check "promptRefs of docs-review-coordinator" "docs-review-coordinator" "$(refs_of docs-review-coordinator)"
check "promptRefs of page-reviewer" "docs-review-crew,page-reviewer,must-cover" "$(refs_of page-reviewer)"



echo
if [ "$failures" -eq 0 ]; then echo "all checks passed"; else echo "$failures check(s) failed"; exit 1; fi
