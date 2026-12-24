#!/usr/bin/env bash
# Render tests for the chat crew: no Model, no tools, no Moot and no access fields, kinds of work
# declared, models chosen by catalog rules that a small CPU model satisfies, prompts in ADL, the
# fitness scenarios shipped, and the README's Moot manifest. Needs helm and yq.
# Run from anywhere: chat-crew/tests/test-render.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
command -v helm >/dev/null || { echo "helm is required"; exit 1; }
command -v yq >/dev/null || { echo "yq is required"; exit 1; }

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}
render() { helm template t "$chart" -n recursive-dogfooding "$@" | "$chart/../scripts/strip-prompt-frontmatter.sh"; }
kinds() { yq -N '.kind' <<<"$out" | sort | uniq -c | awk '{print $2 "=" $1}' | paste -sd, -; }
agents() { yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$out" | sort | paste -sd, -; }
csp() { yq -N -o=json -I=0 "select(.kind == \"CrewSchedulingPolicy\") | $1" <<<"$out"; }

check "the chart lints" 0 "$(helm lint "$chart" >/dev/null 2>&1; echo $?)"
# The prompts are markdown files under prompts/: frontmatter, orders and layers agree with the rendering.
check "the prompt files agree with the rendering" 0 "$(bash "$chart/../scripts/check-prompt-files.sh" "$chart" >/dev/null 2>&1; echo $?)"
check "the prompt files agree with the rendering, gates on" 0 "$(bash "$chart/../scripts/check-prompt-files.sh" "$chart" --set recruitment.enabled=true >/dev/null 2>&1; echo $?)"
out="$(render)"

# The crew: a coordinator and two conversational specialists.
check "agents" "chat-coordinator,explainer,talker" "$(agents)"
check "resource kinds" "Agent=3,ConfigMap=1,Crew=1,CrewSchedulingPolicy=1,PromptModule=4" "$(kinds)"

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
! grep -qE 'serverRef|providerRef|ModelProvider|latencyClass|qwen|llama|gpt' <<<"$out" || { echo "FAIL a model or server is named"; failures=$((failures + 1)); }
check "no agent requires a capability" "" "$(yq -N 'select(.kind == "Agent") | select(.spec | has("capabilities")) | .metadata.name' <<<"$out")"
check "no scheduling rule requires a label by default" "" "$(csp '.spec.rules[] | select(.require) | .phase')"
check "no scheduling rule requires a size" "0" "$(grep -c 'kubemoot.ai/size' <<<"$out" || true)"

# Every agent declares its kind of work: all answer.
check "every Agent declares work: answer" "chat-coordinator=answer,explainer=answer,talker=answer" \
  "$(yq -N 'select(.kind == "Agent") | .metadata.name + "=" + .spec.work' <<<"$out" | sort | paste -sd, -)"

# Scheduling: qualityBias leans to the larger model; triage takes the faster one.
check "qualityBias" '{"default":"0.6"}' "$(csp '.spec.qualityBias')"
check "phases" "mulling,synthesis,triage" "$(csp '.spec.rules[].phase' | tr -d '"' | paste -sd, -)"
check "triage prefers faster" "50" "$(csp '.spec.rules[] | select(.phase == "triage") | .preferFaster')"
check "the crew names its archetype" "panel" "$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")"
check "the crew names its archetype" "panel" "$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")"
got="$(render --set 'scheduling.requireLabels.kubemoot\.ai/chat=true' | yq -N -o=json -I=0 'select(.kind == "CrewSchedulingPolicy") | .spec.rules[].require.matchLabels' | sort -u)"
check "scheduling.requireLabels narrows every phase" '{"kubemoot.ai/chat":"true"}' "$got"
check "requireLabels reaches all three phases" "3" "$(render --set 'scheduling.requireLabels.kubemoot\.ai/chat=true' | yq -N 'select(.kind == "CrewSchedulingPolicy") | .spec.rules[].require.matchLabels' | grep -c .)"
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
for a in chat-coordinator explainer talker; do
  for ref in $(yq -N "select(.kind == \"Agent\" and .metadata.name == \"$a\") | .spec.promptRefs[]" <<<"$out"); do
    grep -qx "$ref" <<<"$mods" || { echo "FAIL $a promptRef $ref is not shipped"; failures=$((failures + 1)); }
  done
done

# The specialists stand aside outside their lane and the coordinator never takes part as one.
check "the coordinator is not a specialist" "false" "$(yq -N 'select(.kind == "Agent" and .metadata.name == "chat-coordinator") | .spec.deployment.env[] | select(.name == "KUBEMOOT_DISCUSS_SPECIALIST") | .value' <<<"$out")"
check "the coordinator is the only coordinator" "chat-coordinator" "$(yq -N 'select(.kind == "Agent" and .spec.discussRole == "coordinator") | .metadata.name' <<<"$out")"

# Fitness scenarios ship in one ConfigMap, each declaring the kind of work it tests.
files="$(yq -N 'select(.kind == "ConfigMap") | .data | keys | .[]' <<<"$out" | sort | paste -sd, -)"
check "fitness scenarios shipped" "ambiguous-asks-first.adl,explain-simply.adl,factual-question.adl,follow-up-needs-context.adl,says-when-unsure.adl" "$files"
check "the fitness ConfigMap is labeled for the crew" "scenarios" "$(yq -N 'select(.kind == "ConfigMap") | .metadata.labels."kubemoot.ai/fitness-kind"' <<<"$out")"
for f in "$chart"/fitness/*.adl; do
  b="$(basename "$f")"
  check "$b declares TESTS answer" "1" "$(grep -c '^TESTS answer$' "$f")"
  check "$b has a REFLECTS reference" "1" "$(grep -c 'DEFER synthesis REFLECTS' "$f")"
done
check "the ambiguous scenario scores a clarifying question" "1" "$(grep -c 'asks the person' "$chart/fitness/ambiguous-asks-first.adl")"

# egress copies an Agent's entry verbatim and renders nothing by default.
check "no egress by default" "" "$(yq -N 'select(.kind == "Agent") | select(.spec | has("egress")) | .metadata.name' <<<"$out")"
got="$(render --set-json 'egress={"agents":{"talker":{"allowedHosts":["x.example.com"]}}}' | yq -N -o=json -I=0 'select(.kind == "Agent" and .metadata.name == "talker") | .spec.egress')"
check "egress.agents.talker renders verbatim" '{"allowedHosts":["x.example.com"]}' "$got"
check "agentsDefault {} reaches every Agent" "3" "$(render --set-json 'egress={"agentsDefault":{}}' | yq -N 'select(.kind == "Agent") | select(.spec | has("egress")) | .metadata.name' | grep -c .)"

# The README carries the Moot for this crew, with the recursive-dogfooding door settings.
readme="$chart/README.md"
check "README has 'The Moot for this crew'" "1" "$(grep -c '^## The Moot for this crew$' "$readme")"
moot="$(awk '/^## The Moot for this crew$/{f=1} f&&/^```yaml$/{y=1;next} y&&/^```$/{exit} y' "$readme")"
check "README Moot name is the namespace" "recursive-dogfooding" "$(yq '.metadata.name' <<<"$moot")"
check "README Moot kind" "Moot" "$(yq '.kind' <<<"$moot")"
check "README Moot door" '{"tokenReview":true,"allowAnonymous":false}' "$(yq -o=json -I=0 '.spec.door.access' <<<"$moot")"

# NOTES.txt tells the installer to apply a Moot.
# Read the template: an install, even a dry run, needs a cluster that CI runners do not offer.
notes="$(<"$chart/templates/NOTES.txt")"
check "NOTES tells the installer to apply a Moot" "1" "$(grep -c 'kind: Moot' <<<"$notes")"

# The request_help specialist: absent by default, one tooling agent with two tools when recruitment is on.
on="$(render --set recruitment.enabled=true)"
agent_on() { yq -N -o=json -I=0 "select(.kind == \"Agent\" and .metadata.name == \"help-requester\") | $1" <<<"$on"; }
check "recruitment is off by default" "" "$(yq -N 'select(.kind == "Agent" and .metadata.name == "help-requester") | .kind' <<<"$out")"
check "recruitment on adds the specialist" "chat-coordinator,explainer,help-requester,talker" "$(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$on" | sort | paste -sd, -)"
check "the specialist holds request_help and ask_crew" '["request_help","ask_crew"]' "$(agent_on '.spec.enabledTools')"
check "the specialist declares the outside help domain" '["outside help"]' "$(agent_on '.spec.domains')"
coordmods="$(for m in chat-coordinator chat-crew; do yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$m\") | .spec.content" <<<"$on"; done)"
check "the coordinator modules do not name the specialist" "0" "$(grep -c 'help requester' <<<"$coordmods" || true)"
coordmods_off="$(for m in chat-coordinator chat-crew; do yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$m\") | .spec.content" <<<"$out"; done)"
check "the coordinator modules do not change when recruitment is on" "$coordmods_off" "$coordmods"
check "no other agent lists a tool" "help-requester" "$(yq -N 'select(.kind == "Agent") | select(.spec | has("enabledTools")) | .metadata.name' <<<"$on")"
check "the specialist declares tool-calling" '["tool-calling"]' "$(agent_on '.spec.capabilities')"
check "the liaison server projects the peers token" '"kubemoot-peers/recursive-dogfooding"' "$(yq -N -o=json -I=0 'select(.kind == "MCPServer") | .spec.registry.projectedToken.audience' <<<"$on")"
check "the liaison server holds no Secret" "" "$(yq -N 'select(.kind == "MCPServer") | .spec.registry.authSecretRef' <<<"$on" | grep -v '^null$' || true)"
rprompt="$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "help-requester") | .spec.content' <<<"$on")"
check "the specialist prompt is ADL" "DEFINE DOMAIN" "$(sed -n 1p <<<"$rprompt" | cut -c1-13)"
check "the specialist prompt has a DESCRIPTION" "1" "$(grep -c '^DESCRIPTION ' <<<"$rprompt")"
check "the specialist prompt has no WHEN or THEN rule" "0" "$(grep -cE '^(WHEN|THEN) ' <<<"$rprompt" || true)"
check "the specialist prompt names no tool" "0" "$(grep -cE 'request_help|ask_crew' <<<"$rprompt" || true)"
check "the specialist weighs the shared cost of another agent" "1" "$(grep -c 'only when its answer would change the outcome' <<<"$rprompt")"
check "the specialist answers with what it has when help is refused" "1" "$(grep -c 'help is refused or fails, the table answers with what it has' <<<"$rprompt")"
shipped="$(yq -N 'select(.kind == "PromptModule") | .metadata.name' <<<"$on")"
check "the specialist's promptRefs are shipped" "" "$(for r in $(agent_on '.spec.promptRefs[]' | tr -d '"'); do grep -qx "$r" <<<"$shipped" || echo "$r"; done)"
# The Crew runs on panel, and each agent loads exactly these prompt modules.
check "the Crew names the panel archetype" "panel" "$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")"
refs_of() { yq -N "select(.kind == \"Agent\" and .metadata.name == \"$1\") | .spec.promptRefs | join(\",\")" <<<"${2:-$out}"; }
check "promptRefs of chat-coordinator" "chat-coordinator" "$(refs_of chat-coordinator)"
check "promptRefs of talker" "chat-crew,talker" "$(refs_of talker)"
check "promptRefs of explainer" "chat-crew,explainer" "$(refs_of explainer)"
check "promptRefs of help-requester (recruitment on)" "chat-crew,help-requester" "$(refs_of help-requester "$on")"


echo
if [ "$failures" -eq 0 ]; then echo "all checks passed"; else echo "$failures check(s) failed"; exit 1; fi
