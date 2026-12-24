#!/usr/bin/env bash
# Render tests for the fitness crew's model selection: the chart ships no Model and
# names no model server (the cluster's model catalog supplies the judge's model), and
# its CrewSchedulingPolicy requires reasoning, ranks by size through qualityBias, and
# reads nothing that changes between runs. Needs helm and yq.
# Run from anywhere: kubemoot-fitness-crew/tests/test-render.sh
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }
render() {
  helm template t "$chart" "$@" | "$chart/../scripts/strip-prompt-frontmatter.sh"
}
# csp EXPR [helm args...]: evaluates yq EXPR against the rendered CrewSchedulingPolicy.
csp() {
  local expr="$1"; shift
  render "$@" | yq -N -o=json -I=0 "select(.kind == \"CrewSchedulingPolicy\") | $expr"
}
# agent_env NAME VAR: the value of env VAR on Agent NAME.
agent_env() {
  yq -N "select(.kind == \"Agent\" and .metadata.name == \"$1\") | .spec.deployment.env[] | select(.name == \"$2\") | .value" <<<"$out"
}

out="$(render)"

# No Model, no model server, no retired label: the judge selects from the catalog.
models="$(yq -N 'select(.kind == "Model") | .metadata.name' <<<"$out")"
[ -z "$models" ] || fail "the chart renders Model objects: $models"
# A stale models value from an older install must not bring one back.
legacy="$(render --set 'models[0].name=x' --set 'models[0].model=x' --set 'models[0].serverRef=s' | yq -N 'select(.kind == "Model") | .metadata.name')"
[ -z "$legacy" ] || fail "a models value still renders a Model: $legacy"
! grep -q 'serverRef' <<<"$out" || fail "serverRef appears in the rendered chart"
! grep -qiE 'providerRef|modelprovider' <<<"$out" || fail "the rendered chart names a ModelProvider or providerRef"
! grep -q 'latencyClass' <<<"$out" || fail "latencyClass appears in the rendered chart"
! grep -q '^models:' "$chart/values.yaml" || fail "values.yaml still has models"
echo "PASS: no Model, serverRef, or latencyClass rendered"

# One policy; qualityBias 0.9 ranks large over medium over small.
[ "$(yq -N 'select(.kind == "CrewSchedulingPolicy") | .metadata.name' <<<"$out" | grep -c .)" = "1" ] || fail "expected exactly one CrewSchedulingPolicy"
[ "$(csp '.spec.crewRef')" = 'null' ] || fail "the policy names a crew"
[ "$(yq -N 'select(.kind == "Crew") | .spec.schedulingPolicyRef' <<<"$out")" = "$(yq -N 'select(.kind == "CrewSchedulingPolicy") | .metadata.name' <<<"$out")" ] || fail "the Crew does not name its policy"
bias="$(csp '.spec.qualityBias')"
[ "$bias" = '{"reasoning":"0.9","default":"0.9"}' ] || fail "qualityBias changed: $bias"
echo "PASS: qualityBias leans to the largest model"

# The judge's verdict is not put to a table: the panel archetype ships with ratify.enabled false,
# and the crew must not opt in with an archetype that ratifies.
crew_archetype="$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")"
[ "$crew_archetype" = "panel" ] || fail "the judge must use panel, which ships with ratification off: $crew_archetype"
[ "$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")" = 'panel' ] || fail "the crew names its archetype: $(yq -N 'select(.kind == "Crew") | .spec.archetype' <<<"$out")"
echo "PASS: the judge's archetype does not ratify"

# Every phase requires only reasoning and states no explicit preference, so the size
# score applies and nothing measured at run time (preferFaster) moves the pick.
phases="$(csp '.spec.rules[].phase' | tr -d '"' | paste -sd, -)"
[ "$phases" = "triage,mulling,synthesis" ] || fail "phases changed: $phases"
for phase in triage mulling synthesis; do
  rule="$(csp ".spec.rules[] | select(.phase == \"$phase\")")"
  [ "$(yq -N -o=json -I=0 '.require' <<<"$rule")" = '{"matchLabels":{"capability/reasoning":"true"}}' ] \
    || fail "$phase must require only capability/reasoning: $rule"
  [ "$(yq -N 'keys | sort | join(",")' <<<"$rule")" = "phase,require" ] \
    || fail "$phase must hold only phase and require (no prefer, preferFaster, or requireExpressions): $rule"
done
! grep -q 'kubemoot.ai/size' <<<"$out" || fail "no rule may require or prefer a size: a cluster without a large model must still run the judge"
echo "PASS: every phase requires reasoning, with no explicit preference"

# scheduling.requireLabels narrows every phase to the labeled catalog entry.
for phase in triage mulling synthesis; do
  got="$(csp ".spec.rules[] | select(.phase == \"$phase\") | .require.matchLabels" --set 'scheduling.requireLabels.kubemoot\.ai/fitness-judge=true')"
  [ "$got" = '{"capability/reasoning":"true","kubemoot.ai/fitness-judge":"true"}' ] || fail "$phase did not take requireLabels: $got"
done
# A value cannot drop the reasoning requirement.
got="$(csp '.spec.rules[0].require.matchLabels' --set-string 'scheduling.requireLabels.capability/reasoning=false')"
[ "$got" = '{"capability/reasoning":"true"}' ] || fail "requireLabels overrode capability/reasoning: $got"
# A non-string value renders as a string, as a label selector needs.
got="$(csp '.spec.rules[0].require.matchLabels.tier' --set 'scheduling.requireLabels.tier=1')"
[ "$got" = '"1"' ] || fail "a numeric requireLabels value must render as a string: $got"
echo "PASS: scheduling.requireLabels"

# Both agents keep to the bound model's score: no lower-scoring warm stand-in.
for agent in fitness-judge fitness-coordinator; do
  [ "$(agent_env "$agent" KUBEMOOT_MODEL_CANDIDATE_TOLERANCE)" = "0" ] || fail "$agent must set KUBEMOOT_MODEL_CANDIDATE_TOLERANCE to 0"
  [ "$(yq -N "select(.kind == \"Agent\" and .metadata.name == \"$agent\") | .spec.capabilities | join(\",\")" <<<"$out")" = "reasoning" ] \
    || fail "$agent must declare reasoning"
done
echo "PASS: both agents hold the candidate tolerance at 0"

# Who may ask is the namespace's Moot, which this chart never renders: the Crew carries no field the
# operator now refuses (spec.discussion.access, identity, spec.connectedAccounts, spec.network), and
# no Moot renders, whatever an old values file sets.
crew_spec() { render "$@" | yq -N -o=json -I=0 'select(.kind == "Crew") | .spec'; }
stale=(--set crew.discussion.access.allowAnonymous=true --set 'network.allowedIngress[0].matchLabels.kubernetes\.io/metadata\.name=homelab-pilot')
[ "$(crew_spec | yq -p=json 'keys | sort | join(",")')" = "archetype,description,discussion,schedulingPolicyRef" ] || fail "the Crew spec holds more than the archetype, description, discussion and schedulingPolicyRef: $(crew_spec)"
[ "$(crew_spec | yq -p=json -o=json -I=0 '.discussion')" = '{"enabled":true}' ] || fail "the Crew's discussion holds more than enabled: $(crew_spec)"
[ "$(crew_spec "${stale[@]}" | yq -p=json '[(.discussion.access, .discussion.identity, .connectedAccounts, .network) | select(. != null)] | length')" = "0" ] \
  || fail "an old access or network value renders a refused Crew field"
[ -z "$(render "${stale[@]}" | yq -N 'select(.kind == "Moot") | .metadata.name')" ] || fail "the chart renders a Moot"
! grep -qE 'tokenReview|allowAnonymous|allowedIngress' < <(render "${stale[@]}") || fail "an access or network rule renders"
[ "$(yq '.crew.discussion.access' "$chart/values.yaml")|$(yq '.network' "$chart/values.yaml")" = "null|null" ] || fail "values.yaml still holds access or network"
echo "PASS: no refused Crew field and no Moot"

# The install notes tell the installer to apply the Moot. NOTES.txt is copied out of templates/ and
# run through tpl in a ConfigMap that helm template keeps (helm install --dry-run needs a cluster).
probe="$(mktemp -d)"
cp -R "$chart/." "$probe/"
cp "$chart/templates/NOTES.txt" "$probe/notes-src.txt"
printf '%s\n' 'apiVersion: v1' 'kind: ConfigMap' 'metadata:' '  name: notes-probe' 'data:' \
  '  notes: {{ tpl (.Files.Get "notes-src.txt") . | toJson }}' >"$probe/templates/notes-probe.yaml"
notes="$(helm template t "$probe" -n crew-kubemoot-fitness | yq -N 'select(.metadata.name == "notes-probe") | .data.notes')"
rm -rf "$probe"
grep -q 'MOOT: this chart does not render' <<<"$notes" || fail "the install notes do not tell the installer to apply the Moot: $notes"
grep -q 'Moot named crew-kubemoot-fitness' <<<"$notes" || fail "the install notes do not name the release namespace's Moot: $notes"
echo "PASS: the install notes name the Moot"

# The README carries the Moot manifest an installer applies.
moot="$(awk '/^## The Moot for this crew/{f=1;next} /^## /{f=0} f&&/^```yaml/{g=1;next} f&&/^```/{g=0} f&&g' "$chart/README.md")"
[ "$(yq '.kind + " " + .metadata.name' <<<"$moot")" = "Moot crew-kubemoot-fitness" ] || fail "the README Moot is not named for the namespace"
[ "$(yq '.spec.door.access.tokenReview' <<<"$moot")|$(yq '.spec.door.access.allowAnonymous' <<<"$moot")" = "true|false" ] || fail "the README Moot does not require a token"
echo "PASS: the README Moot"

# egress.mcpServers.<name> and egress.agents.<name> copy a map verbatim into that resource's
# spec.egress. Nothing renders by default, so a Kubemoot without egress policies still
# applies the chart, and a field the operator adds later needs no chart change.
egress_extra=()
egress_render() { render "${egress_extra[@]}" "$@"; }
# egress_holders RENDERED: Kind/name of every MCPServer and Agent that has spec.egress.
egress_holders() {
  yq -N 'select(.kind == "MCPServer" or .kind == "Agent") | select(.spec | has("egress")) | .kind + "/" + .metadata.name' <<<"$1" | paste -sd, -
}
egress_out="$(egress_render)"
[ -z "$(egress_holders "$egress_out")" ] || fail "the default renders spec.egress: $(egress_holders "$egress_out")"
want_egress='{"allowedHosts":["api.example.com"],"ports":[443]}'
egress_count=0
for kind in MCPServer Agent; do
  key=mcpServers; other=agents
  if [ "$kind" = Agent ]; then key=agents; other=mcpServers; fi
  for name in $(yq -N "select(.kind == \"$kind\") | .metadata.name" <<<"$egress_out"); do
    # An entry renders on that resource only.
    got="$(egress_render --set-json "egress={\"$key\":{\"$name\":$want_egress}}")"
    [ "$(egress_holders "$got")" = "$kind/$name" ] || fail "egress.$key.$name must render on $kind/$name only, got: $(egress_holders "$got")"
    [ "$(yq -N -o=json -I=0 "select(.kind == \"$kind\" and .metadata.name == \"$name\") | .spec.egress" <<<"$got")" = "$want_egress" ] \
      || fail "egress for $name did not render verbatim"
    # The same name under the other kind renders nothing.
    got="$(egress_render --set-json "egress={\"$other\":{\"$name\":$want_egress}}")"
    [ -z "$(egress_holders "$got")" ] || fail "egress.$other.$name must not reach $kind/$name"
    egress_count=$((egress_count + 1))
  done
done
[ "$egress_count" -gt 0 ] || fail "no MCPServer or Agent found to test"
# An unknown name renders nothing, leaves the output unchanged, and does not fail.
got="$(egress_render --set-json 'egress={"mcpServers":{"no-such-server":{"allowedHosts":["x.example.com"]}},"agents":{"no-such-agent":{"apiServer":true}}}')"
[ "$got" = "$egress_out" ] || fail "an unknown name changed the output"
egress_render --set-json 'egress=null' >/dev/null || fail "egress=null does not render"
# A field the chart does not know copies through unchanged.
first="$(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$egress_out" | sed -n 1p)"
got="$(egress_render --set-json "egress={\"agents\":{\"$first\":{\"apiServer\":true,\"future\":{\"a\":[1,2]}}}}")"
[ "$(yq -N -o=json -I=0 "select(.kind == \"Agent\" and .metadata.name == \"$first\") | .spec.egress" <<<"$got")" = '{"apiServer":true,"future":{"a":[1,2]}}' ] \
  || fail "an unlisted egress field was not copied verbatim"
# egress.agentsDefault gives every Agent without its own egress.agents entry a spec.egress;
# a named entry replaces it entirely; MCP servers never take it.
agent_names="$(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$egress_out" | paste -sd, -)"
holders_of() { yq -N "select(.kind == \"$1\") | select(.spec | has(\"egress\")) | .metadata.name" <<<"$2" | paste -sd, -; }
got="$(egress_render --set-json 'egress={"agentsDefault":null}')"
[ "$got" = "$egress_out" ] || fail "a null agentsDefault changed the output"
got="$(egress_render --set-json 'egress={"agentsDefault":{}}')"
[ "$(holders_of Agent "$got")" = "$agent_names" ] || fail "agentsDefault {} must reach every Agent, got: $(holders_of Agent "$got")"
[ -z "$(holders_of MCPServer "$got")" ] || fail "agentsDefault reached an MCPServer: $(holders_of MCPServer "$got")"
[ "$(yq -N -o=json -I=0 'select(.kind == "Agent") | .spec.egress' <<<"$got" | sort -u)" = '{}' ] || fail "agentsDefault {} did not render an empty egress on every Agent"
got="$(egress_render --set-json "egress={\"agentsDefault\":$want_egress}")"
[ "$(holders_of Agent "$got")" = "$agent_names" ] || fail "a non-empty agentsDefault must reach every Agent"
[ "$(yq -N -o=json -I=0 'select(.kind == "Agent") | .spec.egress' <<<"$got" | sort -u)" = "$want_egress" ] || fail "a non-empty agentsDefault did not render verbatim"
[ -z "$(holders_of MCPServer "$got")" ] || fail "a non-empty agentsDefault reached an MCPServer"
named_override='{"apiServer":true}'
for name in ${agent_names//,/ }; do
  got="$(egress_render --set-json "egress={\"agentsDefault\":$want_egress,\"agents\":{\"$name\":$named_override}}")"
  [ "$(yq -N -o=json -I=0 "select(.kind == \"Agent\" and .metadata.name == \"$name\") | .spec.egress" <<<"$got")" = "$named_override" ] || fail "egress.agents.$name did not replace the default"
  others="$(yq -N -o=json -I=0 "select(.kind == \"Agent\" and .metadata.name != \"$name\") | .spec.egress" <<<"$got" | sort -u)"
  [ "$others" = "$want_egress" ] || fail "the override for $name leaked into other agents: $others"
  # an empty named entry is still a value that beats the default
  got="$(egress_render --set-json "egress={\"agentsDefault\":$want_egress,\"agents\":{\"$name\":{}}}")"
  [ "$(yq -N -o=json -I=0 "select(.kind == \"Agent\" and .metadata.name == \"$name\") | .spec.egress" <<<"$got")" = '{}' ] || fail "an empty egress.agents.$name did not beat the default"
done
echo "PASS: egress values (${egress_count} resources)"

# The judge prompt tells the judge about trimmed evidence, with the marker text the operator writes.
judge_prompt="$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "fitness-judge") | .spec.content' <<<"$out")"
grep -q 'evidenceTrimmed' <<<"$judge_prompt" || fail "the judge prompt does not name evidenceTrimmed"
grep -qF '[... N characters of evidence omitted ...]' <<<"$judge_prompt" || fail "the judge prompt does not show the omission marker"
grep -qF '[N characters of evidence omitted]' <<<"$judge_prompt" || fail "the judge prompt does not show the short omission marker"
echo "PASS: judge prompt names evidenceTrimmed and its markers"

# No agent or prompt names a retired or renamed workspace tool (the artifact_* read tools), and no
# agent declares workspace access: the judge reads no discussion workspace.
! grep -qE '(^|[^A-Za-z0-9_])artifact_(head|tail|grep|count|rows|select|jq)($|[^A-Za-z0-9_])' < <(render) || fail "the chart names a retired or renamed artifact_* tool"
[ "$(render | grep -c 'workspace:' || true)" = "0" ] || fail "the chart declares workspace access"
echo "PASS: no retired artifact tool and no workspace access"

helm lint "$chart" >/dev/null || fail "helm lint"
echo "PASS: helm lint"
bash "$chart/../scripts/check-prompt-files.sh" "$chart" >/dev/null 2>&1 || fail "the prompt files disagree with the rendering"
echo "PASS: the prompt files agree with the rendering"

# The Crew runs on panel, and both agents load the crew's own participation and careful-worker
# files (declared replacements) so neither receives the base layer's assumption or unsure lines.
refs() { render | yq -N "select(.kind == \"Agent\" and .metadata.name == \"$1\") | .spec.promptRefs | join(\",\")"; }
[ "$(refs fitness-judge)" = "participation,careful-worker,kubemoot-fitness-crew,fitness-judge" ] || fail "the judge's promptRefs: $(refs fitness-judge)"
[ "$(refs fitness-coordinator)" = "participation,careful-worker,synthesis,fitness-coordinator" ] || fail "the coordinator's promptRefs: $(refs fitness-coordinator)"
for agent in fitness-judge fitness-coordinator; do
  for m in $(render | yq -N "select(.kind == \"Agent\" and .metadata.name == \"$agent\") | .spec.promptRefs[]"); do
    ! render | yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$m\") | .spec.content" | grep -i 'name the assumption you made' >/dev/null || fail "$agent receives an assumption line from $m"
  done
done
[ "$(render | yq -N 'select(.kind == "PromptModule" and .metadata.name == "careful-worker") | .spec.file')" = "careful-worker.md" ] || fail "the careful-worker module does not replace the base file name"
echo "PASS: panel, the promptRefs of both agents and no assumption line for the judge"
