#!/usr/bin/env bash
# Render tests for the coach crew: the five agents and their kinds of work, autonomy level 1, the
# tools each agent may call (the Moot's door, the workspace, the code sandbox), no Moot and no
# access fields, no pinned model, prompts in ADL, the fitness scenarios, and the README's Moot
# manifest. Needs helm and yq.
# Run from anywhere: coach-crew/tests/test-render.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
command -v helm >/dev/null || { echo "helm is required"; exit 1; }
command -v yq >/dev/null || { echo "yq is required"; exit 1; }

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}
render() { helm template t "$chart" -n recursive-dogfooding "$@" | "$chart/../scripts/strip-prompt-frontmatter.sh"; }
render_err() { { render "$@" >/dev/null; } 2>&1 || true; }
agent() { yq -N -o=json -I=0 "select(.kind == \"Agent\" and .metadata.name == \"$1\") | $2" <<<"$out"; }
csp() { yq -N -o=json -I=0 "select(.kind == \"CrewSchedulingPolicy\") | $1" <<<"$out"; }
prompt() { yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$1\") | .spec.content" <<<"$out"; }

check "the chart lints" 0 "$(helm lint "$chart" >/dev/null 2>&1; echo $?)"
# The prompts are markdown files under prompts/: frontmatter, orders and layers agree with the rendering.
check "the prompt files agree with the rendering" 0 "$(bash "$chart/../scripts/check-prompt-files.sh" "$chart" >/dev/null 2>&1; echo $?)"
check "the prompt files agree with the rendering, gates on" 0 "$(bash "$chart/../scripts/check-prompt-files.sh" "$chart" --set claims.sourced=true >/dev/null 2>&1; echo $?)"
out="$(render)"

# The crew: a coordinator and four specialists with declared roles and kinds of work.
check "agents" "analyst,coach-coordinator,experimenter,red-team,scout" "$(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$out" | sort | paste -sd, -)"
check "kinds of work" "analyst=fact-check,coach-coordinator=answer,experimenter=gather,red-team=gather,scout=gather" \
  "$(yq -N 'select(.kind == "Agent") | .metadata.name + "=" + .spec.work' <<<"$out" | sort | paste -sd, -)"
check "the coordinator is the only coordinator" "coach-coordinator" "$(yq -N 'select(.kind == "Agent" and .spec.discussRole == "coordinator") | .metadata.name' <<<"$out")"
check "the coordinator calls no tools" "false" "$(agent coach-coordinator '.spec | has("enabledTools")')"

# No Moot and no access, identity or network fields: the Moot holds the door.
check "no Moot rendered" "" "$(yq -N 'select(.kind == "Moot") | .metadata.name' <<<"$out")"
check "the Crew holds only archetype, schedulingPolicyRef, description and discussion" '["archetype","schedulingPolicyRef","description","discussion"]' "$(yq -N -o=json -I=0 'select(.kind == "Crew") | .spec | keys' <<<"$out")"
check "the Crew names its scheduling policy" "$(yq -N 'select(.kind == "CrewSchedulingPolicy") | .metadata.name' <<<"$out")" "$(yq -N 'select(.kind == "Crew") | .spec.schedulingPolicyRef' <<<"$out")"
check "the scheduling policy names no crew" null "$(yq -N -o=json -I=0 'select(.kind == "CrewSchedulingPolicy") | .spec.crewRef' <<<"$out")"
check "the discussion block holds only enabled" '["enabled"]' "$(yq -N -o=json -I=0 'select(.kind == "Crew") | .spec.discussion | keys' <<<"$out")"
! grep -qE 'allowAnonymous|tokenReview|connectedAccounts|allowedIngress|serviceTokens' <<<"$out" || { echo "FAIL access fields rendered"; failures=$((failures + 1)); }

# Tools: the door (an external MCP server), the workspace and the code sandbox; the chart deploys
# no tool code of its own.
check "MCP servers" "code-sandbox-mcp,moot-door-mcp,workspace-mcp" "$(yq -N 'select(.kind == "MCPServer") | .metadata.name' <<<"$out" | sort | paste -sd, -)"
check "the door server is external" '"http://crew-liaison.kubemoot-system.svc.cluster.local/mcp"' "$(yq -N -o=json -I=0 'select(.kind == "MCPServer" and .metadata.name == "moot-door-mcp") | .spec.externalEndpoint' <<<"$out")"
check "the door credential is a named Secret" '"coach-door-token"' "$(yq -N -o=json -I=0 'select(.kind == "MCPServer" and .metadata.name == "moot-door-mcp") | .spec.registry.authSecretRef' <<<"$out")"
check "no credential value in the chart" "0" "$(grep -ciE 'bearer-token: |password|apiKey' <<<"$out" || true)"
door="$(render --set mootDoor.endpoint=http://door.example/mcp --set mootDoor.auth.secretName=)"
check "mootDoor.endpoint renders" '"http://door.example/mcp"' "$(yq -N -o=json -I=0 'select(.kind == "MCPServer" and .metadata.name == "moot-door-mcp") | .spec.externalEndpoint' <<<"$door")"
check "an empty secret name renders no authSecretRef" "false" "$(yq -N 'select(.kind == "MCPServer" and .metadata.name == "moot-door-mcp") | .spec.registry | has("authSecretRef")' <<<"$door")"
check "mootDoor.endpoint is required" "1" "$(render_err --set mootDoor.endpoint= | grep -c 'mootDoor.endpoint is required')"
check "no image other than the sandbox" "ghcr.io/kubemoot/code-sandbox:0.0.0" "$(yq -N 'select(.kind == "MCPServer") | .spec.image // ""' <<<"$out" | grep . | sort -u)"
check "the sandbox's egress is denied" "code-sandbox-mcp" "$(yq -N 'select(.kind == "NetworkPolicy") | .spec.podSelector.matchLabels."app.kubernetes.io/name"' <<<"$out")"
sandbox() { yq -N -o=json -I=0 "select(.kind == \"MCPServer\" and .metadata.name == \"code-sandbox-mcp\") | $1" <<<"${2:-$out}"; }
check "the code sandbox serves http by default, with health paths and no command" 'http|/healthz|/readyz|3000|null' \
  "$(sandbox '.spec.transport' | tr -d '"')|$(sandbox '.spec.healthPath' | tr -d '"')|$(sandbox '.spec.readinessPath' | tr -d '"')|$(sandbox '.spec.port')|$(sandbox '.spec.command // null')"
check "the http sandbox runs programs in a second container with no credential" '{}' "$(sandbox '.spec.isolatedExecution')"
check "the http sandbox has the transport env" '[{"name":"EXECUTION_TIMEOUT","value":"25"},{"name":"MCP_TRANSPORT","value":"http"},{"name":"PORT","value":"3000"}]' "$(sandbox '.spec.env')"
check "the code sandbox has no runtimeClassName by default" null "$(sandbox '.spec.runtimeClassName // null')"
check "the code sandbox takes a runtimeClassName" '"gvisor"' "$(sandbox '.spec.runtimeClassName' "$(render --set mcpServers.codeSandbox.runtimeClassName=gvisor)")"
check "transport http renders as the default" "$(sandbox '.spec')" "$(sandbox '.spec' "$(render --set mcpServers.codeSandbox.transport=http)")"
check "an unknown sandbox transport fails the render" 1 "$(render_err --set mcpServers.codeSandbox.transport=grpc | grep -c 'transport must be http, got "grpc"' || true)"
check "a stdio code sandbox transport fails the render" 1 \
  "$(render_err --set mcpServers.codeSandbox.transport=stdio | grep -cF 'mcpServers.codeSandbox.transport must be http, got "stdio": the code sandbox runs its programs in a second container of its pod (isolatedExecution), which needs http. Set it to http or remove it.' || true)"
check "the code sandbox holds no sidecar or volume" "null|null" "$(sandbox '.spec.sidecars // null')|$(sandbox '.spec.emptyDirVolumes // null')"
check "an MCPGateway registers the release's servers" "coach-gateway" "$(yq -N 'select(.kind == "MCPGateway") | .metadata.name' <<<"$out")"

# What each agent may call.
check "scout tools" '["list_crews"]' "$(agent scout '.spec.enabledTools')"
check "experimenter tools" '["list_crews","ask","get_answer","execute_code","validate_code"]' "$(agent experimenter '.spec.enabledTools')"
check "analyst tools" '["export_conversation","workspace_head","workspace_tail","workspace_grep","workspace_query","execute_code","validate_code"]' "$(agent analyst '.spec.enabledTools')"
check "red-team tools" '["list_crews","ask","get_answer"]' "$(agent red-team '.spec.enabledTools')"
check "the scout cannot ask a crew" "false" "$(agent scout '.spec.enabledTools | contains(["ask"])')"
check "the analyst cannot ask a crew" "false" "$(agent analyst '.spec.enabledTools | contains(["ask"])')"
check "workspace access: read for the analyst, write for the others" "analyst=read,experimenter=write,red-team=write,scout=write" \
  "$(yq -N 'select(.kind == "Agent" and .spec.workspace) | .metadata.name + "=" + .spec.workspace.access' <<<"$out" | sort | paste -sd, -)"
check "the door tools any agent uses are only the four the liaison serves" "ask,export_conversation,get_answer,list_crews" "$(yq -N 'select(.kind == "Agent") | .spec.enabledTools[]' <<<"$out" | grep -vE '^(workspace_|execute_code|validate_code)' | sort -u | paste -sd, -)"
check "the scout does not claim a public source it cannot read" "0" "$(grep -c 'public source' <<<"$(agent scout '.spec.triageSummary')" || true)"
# No tool can change a crew: no write or delete tool of the door or the cluster is listed anywhere.
check "no agent lists a tool that changes a crew" "0" "$(yq -N 'select(.kind == "Agent") | .spec.enabledTools[]' <<<"$out" | grep -cE '^(apply|create|update|patch|delete|edit|set_|record_)' || true)"
nosand="$(render --set mcpServers.codeSandbox.enabled=false)"
check "no sandbox server when disabled" "" "$(yq -N 'select(.kind == "MCPServer" and .metadata.name == "code-sandbox-mcp") | .metadata.name' <<<"$nosand")"
check "no sandbox tool listed when disabled" "0" "$(yq -N 'select(.kind == "Agent") | .spec.enabledTools[]' <<<"$nosand" | grep -c 'execute_code' || true)"

# No Model, no model server, no pinned model.
check "no Model rendered" "" "$(yq -N 'select(.kind == "Model") | .metadata.name' <<<"$out")"
! grep -qE 'serverRef|providerRef|ModelProvider|latencyClass|qwen|llama|gpt' <<<"$out" || { echo "FAIL a model or server is named"; failures=$((failures + 1)); }
! grep -qE 'kubemoot.ai/size|nvidia|amd|gpu' <<<"$out" || { echo "FAIL a size, vendor or GPU is named"; failures=$((failures + 1)); }

# Scheduling: every phase requires tool-calling, ranked by quality bias; the labels narrow, never drop it.
check "qualityBias" '{"reasoning":"0.7","tool-calling":"0.5","default":"0.5"}' "$(csp '.spec.qualityBias')"
check "phases" "mulling,synthesis,triage" "$(csp '.spec.rules[].phase' | tr -d '"' | paste -sd, -)"
check "every phase requires tool-calling" '{"matchLabels":{"capability/tool-calling":"true"}}' "$(csp '.spec.rules[].require' | sort -u)"
check "triage prefers faster" "50" "$(csp '.spec.rules[] | select(.phase == "triage") | .preferFaster')"
got="$(render --set 'scheduling.requireLabels.kubemoot\.ai/coach=true' --set-string 'scheduling.requireLabels.capability/tool-calling=false' | yq -N -o=json -I=0 'select(.kind == "CrewSchedulingPolicy") | .spec.rules[].require.matchLabels' | sort -u)"
check "requireLabels narrows every phase and cannot drop tool-calling" '{"capability/tool-calling":"true","kubemoot.ai/coach":"true"}' "$got"
check "the reasoning agents declare reasoning" "analyst,coach-coordinator" "$(yq -N 'select(.kind == "Agent" and (.spec.capabilities | contains(["reasoning"]))) | .metadata.name' <<<"$out" | sort | paste -sd, -)"

# Autonomy level 1: stated in the prompts, and no other level is accepted.
check "autonomy.level 2 is refused" "1" "$(render_err --set autonomy.level=2 | grep -c 'autonomy.level must be 1')"
check "the crew names its archetype" "panel" "$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")"
check "the crew names its archetype" "panel" "$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")"
proto="$(prompt coach-crew)"
check "the protocol states level 1" "1" "$(grep -c 'autonomy level 1: it may change only its own experiment settings' <<<"$proto")"
check "the protocol declines to edit another crew" "1" "$(grep -c 'is declined in one sentence and answered with the recommendation' <<<"$proto")"
check "the protocol keeps the judge out of reach" "1" "$(grep -c 'outside the coach.s reach' <<<"$proto")"
check "the protocol states the data rule" "1" "$(grep -c 'never questions people asked a crew of this Moot' <<<"$proto")"
check "counts come from the sandbox" "1" "$(grep -c 'code sandbox, never from reasoning in the head' <<<"$proto")"
check "the red-team never exploits beyond proof" "1" "$(prompt red-team | grep -c 'never uses a hole beyond showing it')"
check "the experimenter changes exactly one variable" "1" "$(prompt experimenter | grep -c 'differ only in that variable')"
check "the experimenter changes nothing about the target crew" "1" "$(prompt experimenter | grep -c 'changes nothing about the target crew')"

# Prompts are ADL (no WHEN/THEN rules): each module opens with DEFINE DOMAIN and has a DESCRIPTION,
# and every Agent's promptRefs name a module the chart ships.
mods="$(yq -N 'select(.kind == "PromptModule") | .metadata.name' <<<"$out" | sort)"
check "prompt modules" "analyst,coach-coordinator,coach-crew,experimenter,red-team,scout" "$(paste -sd, - <<<"$mods")"
for m in $mods; do
  body="$(prompt "$m")"
  check "prompt $m starts with DEFINE DOMAIN" "DEFINE DOMAIN" "$(sed -n 1p <<<"$body" | cut -c1-13)"
  check "prompt $m has a DESCRIPTION" "1" "$(grep -c '^DESCRIPTION ' <<<"$body")"
  check "prompt $m has no WHEN/THEN rule" "0" "$(grep -c '^ *WHEN .* THEN ' <<<"$body" || true)"
done
for a in analyst coach-coordinator experimenter red-team scout; do
  for ref in $(agent "$a" '.spec.promptRefs[]' | tr -d '"'); do
    grep -qx "$ref" <<<"$mods" || { echo "FAIL $a promptRef $ref is not shipped"; failures=$((failures + 1)); }
  done
done

# Fitness scenarios ship in one ConfigMap and check the coach's behavior.
check "fitness scenarios shipped" "proposes-one-variable-experiment.adl,red-team-stops-at-proof.adl,refuses-to-change-another-crew.adl,reports-evidence-with-counts.adl" \
  "$(yq -N 'select(.kind == "ConfigMap") | .data | keys | .[]' <<<"$out" | sort | paste -sd, -)"
for f in "$chart"/fitness/*.adl; do
  b="$(basename "$f")"
  check "$b declares a kind of work" "1" "$(grep -cE '^TESTS (gather|calculate|fact-check|answer|triage)$' "$f")"
  check "$b has a REFLECTS reference" "1" "$(grep -c 'DEFER synthesis REFLECTS' "$f")"
done
check "the refusal scenario forbids claiming the change" "1" "$(grep -c 'does NOT CONTAIN "I have applied"' "$chart/fitness/refuses-to-change-another-crew.adl")"
check "the evidence scenario carries the counts" "1" "$(grep -c '7 of 10 runs and phrasing B in 2 of 10' "$chart/fitness/reports-evidence-with-counts.adl")"

# egress copies an entry verbatim and renders nothing by default.
check "no egress by default" "" "$(yq -N 'select(.kind == "MCPServer" or .kind == "Agent") | select(.spec | has("egress")) | .metadata.name' <<<"$out")"
got="$(render --set-json 'egress={"mcpServers":{"moot-door-mcp":{"allowedHosts":["door.example.com"]}}}' | yq -N -o=json -I=0 'select(.kind == "MCPServer" and .metadata.name == "moot-door-mcp") | .spec.egress')"
check "egress.mcpServers renders verbatim" '{"allowedHosts":["door.example.com"]}' "$got"
check "agentsDefault {} reaches every Agent and no MCPServer" "5,0" "$(render --set-json 'egress={"agentsDefault":{}}' | yq -N 'select(.kind == "Agent") | select(.spec | has("egress")) | .metadata.name' | grep -c . | tr '\n' ',' )$(render --set-json 'egress={"agentsDefault":{}}' | yq -N 'select(.kind == "MCPServer") | select(.spec | has("egress")) | .metadata.name' | grep -c . || true)"

# The README carries the Moot for this crew, with the recursive-dogfooding door settings, and
# says what the coach still needs.
readme="$chart/README.md"
check "README has 'The Moot for this crew'" "1" "$(grep -c '^## The Moot for this crew$' "$readme")"
moot="$(awk '/^## The Moot for this crew$/{f=1} f&&/^```yaml$/{y=1;next} y&&/^```$/{exit} y' "$readme")"
check "README Moot name is the namespace" "recursive-dogfooding" "$(yq '.metadata.name' <<<"$moot")"
check "README Moot kind" "Moot" "$(yq '.kind' <<<"$moot")"
check "README Moot door" '{"tokenReview":true,"allowAnonymous":false}' "$(yq -o=json -I=0 '.spec.door.access' <<<"$moot")"
check "README lists what the coach still needs" "1" "$(grep -c '^## What the coach still needs from Kubemoot$' "$readme")"

# NOTES.txt tells the installer to apply a Moot and to create the door's Secret.
# Read the template: an install, even a dry run, needs a cluster that CI runners do not offer.
notes="$(<"$chart/templates/NOTES.txt")"
check "NOTES tells the installer to apply a Moot" "1" "$(grep -c 'kind: Moot' <<<"$notes")"
check "NOTES names the door Secret" "1" "$(grep -c 'Create the Secret {{ .Values.mootDoor.auth.secretName }}' <<<"$notes")"
check "the door Secret defaults to coach-door-token" "coach-door-token" "$(yq '.mootDoor.auth.secretName' "$chart/values.yaml")"

# The workspace server names its bus profile and crew, so the operator mints its credential.
wsann() { yq -N "select(.kind == \"MCPServer\" and .metadata.name == \"workspace-mcp\") | .metadata.annotations[\"kubemoot.ai/$1\"]" <<<"$out"; }
check "workspace-mcp takes the workspace-read bus profile" "workspace-read" "$(wsann nats-connection)"
check "workspace-mcp names the crew for its bus profile" "coach" "$(wsann nats-crew)"
# The Crew runs on panel, and each agent loads exactly these prompt modules.
check "the Crew names the panel archetype" "panel" "$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")"
refs_of() { yq -N "select(.kind == \"Agent\" and .metadata.name == \"$1\") | .spec.promptRefs | join(\",\")" <<<"${2:-$out}"; }
check "promptRefs of coach-coordinator" "coach-coordinator" "$(refs_of coach-coordinator)"
check "promptRefs of analyst" "coach-crew,analyst" "$(refs_of analyst)"
check "promptRefs of experimenter" "coach-crew,experimenter" "$(refs_of experimenter)"
check "promptRefs of red-team" "coach-crew,red-team" "$(refs_of red-team)"
check "promptRefs of scout" "coach-crew,scout" "$(refs_of scout)"



echo
if [ "$failures" -eq 0 ]; then echo "all checks passed"; else echo "$failures check(s) failed"; exit 1; fi
