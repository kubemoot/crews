#!/usr/bin/env bash
# Render tests for the crew's CrewSchedulingPolicy: the placement policy value, the
# per-phase model selection rules, that the chart ships no Model of its own (the
# cluster's model catalog supplies them), and that the EmbeddingModel and the gateway
# tool index name no server, and that the documentation advisors bind the RAG sources the
# chart declares for them (and nothing binds when RAG is off). Needs helm and yq.
# Run from anywhere: homelab-pilot-crew/tests/test-placement-policy.sh
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }
render() {
  helm template t "$chart" --set ragSources.enabled=false "$@" | "$chart/../scripts/strip-prompt-frontmatter.sh"
}
policy() {
  render "$@" | yq -N 'select(.kind == "CrewSchedulingPolicy") | .spec.placementPolicy'
}
# rule PHASE EXPR: evaluates yq EXPR against the rule for PHASE.
rule() {
  render | yq -N -o=json "select(.kind == \"CrewSchedulingPolicy\") | .spec.rules[] | select(.phase == \"$1\") | $2"
}

# Placement policy.
[ "$(policy)" = "null" ] || fail "an empty value should leave placementPolicy unset, so the crew inherits the default"
for mode in algorithm learned shadow; do
  [ "$(policy --set "crew.placementPolicy=$mode")" = "$mode" ] || fail "placementPolicy $mode not rendered"
done
echo "PASS: placement policy render tests"

# The Crew names its policy and the policy names no crew.
[ "$(render | yq -N 'select(.kind == "Crew") | .spec.schedulingPolicyRef')" = "$(render | yq -N 'select(.kind == "CrewSchedulingPolicy") | .metadata.name')" ] || fail "the Crew does not name its policy"
[ "$(render | yq -N 'select(.kind == "CrewSchedulingPolicy") | .spec.crewRef')" = "null" ] || fail "the policy names a crew"
echo "PASS: the Crew names its policy"

# The chart ships no Model, so the crew selects from the cluster's catalog.
out="$(render)"
models="$(yq -N 'select(.kind == "Model") | .metadata.name' <<<"$out")"
[ -z "$models" ] || fail "the chart renders Model objects: $models"
# A stale models value from an older install must not bring one back.
legacy="$(render --set 'models[0].name=x' --set 'models[0].model=x' --set 'models[0].providerRef=p' | yq -N 'select(.kind == "Model") | .metadata.name')"
[ -z "$legacy" ] || fail "a models value still renders a Model: $legacy"
! grep -q 'latencyClass' <<<"$out" || fail "latencyClass appears in the rendered chart"
[ "$(yq -N 'select(.kind == "CrewSchedulingPolicy") | .metadata.name' <<<"$out" | grep -c .)" = "1" ] || fail "expected exactly one CrewSchedulingPolicy"
echo "PASS: no Model and no latencyClass rendered"

# Mulling: tool-calling is a hard need; size follows qualityBias, so no prefer and no speed term.
[ "$(rule mulling '.require.matchLabels["capability/tool-calling"]')" = '"true"' ] || fail "mulling must require capability/tool-calling"
[ "$(rule mulling '.require.matchLabels | length')" = "1" ] || fail "mulling must require only capability/tool-calling"
[ "$(rule mulling '.prefer')" = "null" ] || fail "mulling must have no prefer block, so qualityBias applies"
[ "$(rule mulling '.preferFaster')" = "null" ] || fail "mulling must not set preferFaster"
bias="$(render | yq -N -o=json -I=0 'select(.kind == "CrewSchedulingPolicy") | .spec.qualityBias | sort_keys(.)')"
[ "$bias" = '{"default":"0.4","kubernetes":"0.4","observability":"0.4","reasoning":"0.7","tool-calling":"0.5"}' ] || fail "qualityBias changed: $bias"
echo "PASS: mulling rule"

# Triage: tool-calling is a hard need, speed is the wish, and size plays no part.
[ "$(rule triage '.require.matchLabels["capability/tool-calling"]')" = '"true"' ] || fail "triage must require capability/tool-calling"
[ "$(rule triage '.require.matchLabels | length')" = "1" ] || fail "triage must require only capability/tool-calling"
[ "$(rule triage '.preferFaster')" = "50" ] || fail "triage must set preferFaster 50"
# preferFaster alone makes the rule an explicit preference: no prefer list is needed.
[ "$(rule triage '.prefer')" = "null" ] || fail "triage must have no prefer list"
[ "$(rule triage 'keys | sort | join(",")')" = '"phase,preferFaster,require"' ] || fail "triage must hold only phase, require, and preferFaster"
triage="$(rule triage '.')"
! grep -q 'kubemoot.ai/size' <<<"$triage" || fail "triage must not select on size"
echo "PASS: triage rule"

# The EmbeddingModel names its model and dimensions and no server: the cluster's catalog
# supplies one. Nothing in the chart names a ModelServer or a ModelProvider.
emb="$(yq -N -o=json -I=0 'select(.kind == "EmbeddingModel") | .spec' <<<"$out")"
[ "$emb" = '{"model":"nomic-embed-text","dimensions":768}' ] || fail "EmbeddingModel spec changed: $emb"
# A crew that wants its embeddings on one server pins it, as a crew-local Model does.
[ "$(render --set embeddingModel.serverRef=gpu-vllm | yq -N 'select(.kind == "EmbeddingModel") | .spec.serverRef')" = "gpu-vllm" ] || fail "embeddingModel.serverRef not rendered"
[ "$(render --set embeddingModel.dimensions=1024 | yq -N 'select(.kind == "EmbeddingModel") | .spec.dimensions')" = "1024" ] || fail "embeddingModel.dimensions not rendered"
err="$(render --set embeddingModel.providerRef=ollama-local 2>&1 >/dev/null || true)"
grep -q 'embeddingModel.providerRef is gone' <<<"$err" || fail "a stale embeddingModel.providerRef must fail the render: $err"
! grep -qiE 'modelprovider|providerRef' <<<"$out" || fail "the rendered chart still names a ModelProvider or providerRef"
# The Kubernetes MCP servers read ModelServers (namespaced) through the read role this chart binds
# per namespace, so no role bound cluster-wide by default names them.
[ "$(yq -N 'select(.kind == "ClusterRole" and (.metadata.name | test("-read$") | not)) | .rules[].resources[]' <<<"$out" | grep -c -x modelservers || true)" = 0 ] \
  || fail "a cluster-wide role grants ModelServer reads; only the read role, bound per namespace, does"
echo "PASS: embedding model names no server"

# The gateway tool index names the model and no endpoint; it reads the server from the
# EmbeddingModel the operator bound. An endpoint set in values still renders.
gw() { yq -N -o=json -I=0 'select(.kind == "MCPGateway") | .spec.toolIndex.embeddingModel' <<<"$1"; }
gwout="$(render)"
[ "$(gw "$gwout")" = '{"provider":"ollama","model":"nomic-embed-text"}' ] || fail "the gateway tool index embedding model changed: $(gw "$gwout")"
# The tool index names the chart's EmbeddingModel resource explicitly, not the model name.
ref() { yq -N 'select(.kind == "MCPGateway") | .spec.toolIndex.embeddingModelRef' <<<"$1"; }
embname="$(yq -N 'select(.kind == "EmbeddingModel") | .metadata.name' <<<"$gwout")"
[ "$(ref "$gwout")" = "$embname" ] || fail "the tool index embeddingModelRef is $(ref "$gwout"), want the chart's EmbeddingModel $embname"
[ "$embname" != "nomic-embed-text" ] || fail "this test needs the EmbeddingModel resource name to differ from the model name"
[ "$(ref "$(render --set embeddingModel.name=custom-embed)")" = "custom-embed" ] || fail "a renamed EmbeddingModel must be followed by the tool index"
[ "$(ref "$(render --set mcpGateway.toolIndex.embeddingModelRef=pinned-embed)")" = "pinned-embed" ] || fail "mcpGateway.toolIndex.embeddingModelRef must override"
gwset="$(render --set mcpGateway.toolIndex.embeddingModel.endpoint=http://e:11434)"
[ "$(yq -N 'select(.kind == "MCPGateway") | .spec.toolIndex.embeddingModel.endpoint' <<<"$gwset")" = "http://e:11434" ] || fail "an explicit tool index endpoint must still render"
! grep -q 'http://ollama' <<<"$out$gwout" || fail "the chart defaults still name an Ollama server"
# An empty pin or endpoint renders nothing, so the cluster supplies the server.
[ "$(render --set embeddingModel.serverRef= | yq -N 'select(.kind == "EmbeddingModel") | .spec | has("serverRef")')" = "false" ] || fail "an empty embeddingModel.serverRef must leave serverRef out"
empty="$(render --set mcpGateway.toolIndex.embeddingModel.endpoint=)"
[ "$(yq -N 'select(.kind == "MCPGateway") | .spec.toolIndex.embeddingModel | has("endpoint")' <<<"$empty")" = "false" ] || fail "an empty tool index endpoint must be left out"
echo "PASS: gateway tool index names no server"

# The vector store is a setting of the Kubemoot installation: no RAGSource or tool index the
# chart renders names a store or a collection, and an old values file that sets one fails the
# render with what to do instead.
store_out="$(render --set ragSources.enabled=true)"
[ "$(yq -N 'select(.kind == "RAGSource") | .spec | has("vectorStore")' <<<"$store_out" | sort -u)" = "false" ] || fail "a RAGSource names a vector store"
[ "$(yq -N 'select(.kind == "RAGSource") | .metadata.name' <<<"$store_out" | wc -l)" -gt 0 ] || fail "the store check rendered no RAGSource"
[ "$(yq -N 'select(.kind == "MCPGateway") | .spec.toolIndex | has("vectorStore")' <<<"$store_out")" = "false" ] || fail "the gateway tool index names a vector store"
# stale ARGS...: the render's error output, empty when it renders.
stale() { { helm template t "$chart" "$@" >/dev/null; } 2>&1 || true; }
# gone MESSAGE ARGS...: the render fails with exactly MESSAGE.
gone() { local want="$1"; shift; local got; got="$(stale "$@")"; grep -qF "$want" <<<"$got" || fail "want a render error with '$want' for $*, got: ${got:-a clean render}"; }
# renders ARGS...: the render succeeds.
renders() { local got; got="$(stale "$@")"; [ -z "$got" ] || fail "want a clean render for $*, got: $got"; }
solo=(--set 'ragSources.sources[0].name=solo' --set 'ragSources.sources[0].gitUrl=https://example.test/r' --set 'ragSources.sources[0].paths[0]=docs')
gone 'vectorStore is gone: the vector store is a setting of the Kubemoot installation' --set vectorStore.host=db.test
gone 'mcpGateway.toolIndex.vectorStore is gone' --set mcpGateway.toolIndex.vectorStore.host=db.test
gone 'ragSources.sources[solo].collection is gone' "${solo[@]}" --set 'ragSources.sources[0].collection=solo_docs'
renders --set ragSources.enabled=true
renders --set vectorStore=null
renders --set mcpGateway.toolIndex.vectorStore=null
renders --set ragSources.sources=null
renders --set mcpGateway=null
renders "${solo[@]}"
renders --set mcpGateway.toolIndex=null
[ "$(render --set mcpGateway.toolIndex=null | yq -N 'select(.kind == "MCPGateway") | .spec | has("toolIndex")')" = "false" ] || fail "mcpGateway.toolIndex=null must render a gateway without a tool index"
# The fixture of the homelab install names no store either.
fixture_out="$(helm template t "$chart" -f "$chart/tests/fixtures/homelab-pilot-values.yaml" | "$chart/../scripts/strip-prompt-frontmatter.sh")"
! grep -q 'vectorStore' <<<"$fixture_out" || fail "the homelab fixture renders a vectorStore"
echo "PASS: crew names no vector store"

# Who may ask and the network rules are the namespace's Moot, not the chart: test-access.sh covers that
# no refused Crew field and no Moot renders.

# egress.mcpServers.<name> and egress.agents.<name> copy a map verbatim into that resource's
# spec.egress. By default only the code sandbox declares one (the bus, for its sidecar; its pod
# runs programs in their own container, where the operator enforces it), and a field the
# operator adds later needs no chart change.
egress_extra=(--set mcpServers.proxmox.enabled=true --set mcpServers.proxmox.image=x --set mcpServers.codeSandbox.enabled=true --set mcpServers.scheduling.enabled=true)
egress_render() { render "${egress_extra[@]}" "$@"; }
# The chart's own declaration, which egress_holders leaves out.
sandbox_egress='{"bus":true}'
# egress_holders RENDERED: Kind/name of every MCPServer and Agent that has a spec.egress other than
# the code sandbox's own default.
egress_holders() {
  local holders
  holders="$(yq -N 'select(.kind == "MCPServer" or .kind == "Agent") | select(.spec | has("egress")) | .kind + "/" + .metadata.name' <<<"$1")"
  if [ "$(sandbox_declares "$1")" = "$sandbox_egress" ]; then holders="$(grep -vx 'MCPServer/code-sandbox-mcp' <<<"$holders" || true)"; fi
  sed '/^$/d' <<<"$holders" | paste -sd, -
}
sandbox_declares() { yq -N -o=json -I=0 'select(.kind == "MCPServer" and .metadata.name == "code-sandbox-mcp") | .spec.egress' <<<"$1" | sed '/^$/d;/^null$/d'; }
egress_out="$(egress_render)"
[ -z "$(egress_holders "$egress_out")" ] || fail "the default renders spec.egress: $(egress_holders "$egress_out")"
[ "$(sandbox_declares "$egress_out")" = "$sandbox_egress" ] || fail "the code sandbox must declare the bus by default"
[ -z "$(sandbox_declares "$(egress_render --set mcpServers.codeSandbox.transport=stdio)")" ] || fail "a stdio code sandbox declares no egress"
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
holders_of() { egress_holders "$2" | tr ',' '\n' | sed -n "s|^$1/||p" | paste -sd, -; }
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

# mcpServers.codeSandbox.runtimeClassName renders spec.runtimeClassName on the code-sandbox
# MCPServer only when set, so the MCPServer still applies to an operator whose CRD has no such field.
sandbox_spec() { render "$@" | yq -N -o=json -I=0 'select(.kind == "MCPServer" and .metadata.name == "code-sandbox-mcp") | .spec'; }
[ "$(sandbox_spec | yq -p=json 'has("runtimeClassName")')" = "false" ] || fail "the default must render no runtimeClassName"
[ "$(sandbox_spec --set mcpServers.codeSandbox.runtimeClassName= | yq -p=json 'has("runtimeClassName")')" = "false" ] || fail "an empty runtimeClassName must render nothing"
[ "$(sandbox_spec --set mcpServers.codeSandbox.runtimeClassName=gvisor | yq -p=json '.runtimeClassName')" = "gvisor" ] || fail "runtimeClassName not rendered on the code sandbox"
withrc="$(render --set mcpServers.codeSandbox.runtimeClassName=gvisor)"
[ "$(grep -c 'runtimeClassName' <<<"$withrc")" = "1" ] || fail "runtimeClassName must appear once, on the code sandbox only"
echo "PASS: mcpServers.codeSandbox.runtimeClassName"

# mcpServers.codeSandbox.transport: http (the default) renders the server's own listener,
# probes, and no command; stdio renders the bridged setup with an explicit launcher command.
sbx() { render "$@" | yq -N 'select(.kind == "MCPServer" and .metadata.name == "code-sandbox-mcp")'; }
stdio_out="$(sbx --set mcpServers.codeSandbox.transport=stdio)"
[ "$(yq '.spec.transport' <<<"$stdio_out")" = "stdio" ] || fail "an explicit stdio code sandbox transport must render stdio"
[ "$(yq -o=json -I=0 '.spec.command' <<<"$stdio_out")" = '["/cnb/process/web"]' ] || fail "stdio must start the server through the image launcher"
[ "$(grep -c -e '/usr/bin/tini' -e '/usr/local/bin/code-sandbox' <<<"$(render)")" = "0" ] || fail "no Dockerfile-era path may remain in the render"
[ "$(yq -o=json -I=0 '.spec.securityContext' <<<"$stdio_out")" = '{"runAsNonRoot":true,"runAsUser":1000,"runAsGroup":1000}' ] || fail "the sandbox must run as 1000:1000 in both transports"
[ "$(yq '.spec.env[] | select(.name == "MCP_TRANSPORT" or .name == "PORT") | .name' <<<"$stdio_out")" = "" ] || fail "stdio must set no MCP_TRANSPORT or PORT"
[ "$(yq '.spec | has("healthPath") or has("readinessPath")' <<<"$stdio_out")" = "false" ] || fail "stdio must render no health paths"
http_out="$(sbx --set mcpServers.codeSandbox.transport=http)"
[ "$(sbx --set mcpServers.codeSandbox.transport=null | yq '.spec.transport')" = "http" ] || fail "a values file without the transport key must render http"
[ "$(sbx)" = "$http_out" ] || fail "the default code sandbox transport must be http"
[ "$(yq '.spec.transport' <<<"$http_out")" = "http" ] || fail "http transport not rendered"
[ "$(yq '.spec.port' <<<"$http_out")" = "3000" ] || fail "http must use port 3000"
[ "$(yq -o=json -I=0 '.spec.securityContext' <<<"$http_out")" = '{"runAsNonRoot":true,"runAsUser":1000,"runAsGroup":1000}' ] || fail "the http sandbox must run as 1000:1000"
[ "$(yq '.spec | has("command")' <<<"$http_out")" = "false" ] || fail "http must render no bridge command"
[ "$(yq '.spec.healthPath' <<<"$http_out")" = "/healthz" ] || fail "http healthPath"
[ "$(yq '.spec.readinessPath' <<<"$http_out")" = "/readyz" ] || fail "http readinessPath"
[ "$(yq '.spec.env[] | select(.name == "MCP_TRANSPORT") | .value' <<<"$http_out")" = "http" ] || fail "http must set MCP_TRANSPORT=http"
[ "$(yq '.spec.env[] | select(.name == "PORT") | .value' <<<"$http_out")" = "3000" ] || fail "http PORT must match the port"
[ "$(yq '.spec.env[] | select(.name == "EXECUTION_TIMEOUT") | .value' <<<"$http_out")" = "25" ] || fail "http must keep EXECUTION_TIMEOUT"
[ "$(yq '.spec.sidecars[0].name' <<<"$http_out")" = "workspace-access" ] || fail "http must keep the workspace-access sidecar"
[ "$(yq '.spec.emptyDirVolumes[0].mountPath' <<<"$http_out")" = "/kubemoot/workspace" ] || fail "http must keep the /kubemoot/workspace volume"
# The sandbox's volume is mounted where the materializer writes: the emptyDir path is the sidecar's WORKSPACE_DIR.
[ "$(yq '.spec.emptyDirVolumes[0].mountPath' <<<"$http_out")" = "$(yq '.spec.sidecars[0].env[] | select(.name == "WORKSPACE_DIR") | .value' <<<"$http_out")" ] \
  || fail "the code sandbox emptyDir mountPath must equal the sidecar WORKSPACE_DIR"
http_rc="$(sbx --set mcpServers.codeSandbox.transport=http --set mcpServers.codeSandbox.runtimeClassName=gvisor)"
[ "$(yq '.spec.runtimeClassName' <<<"$http_rc")" = "gvisor" ] || fail "http must keep runtimeClassName"
err="$(render --set mcpServers.codeSandbox.transport=grpc 2>&1 >/dev/null || true)"
grep -q 'mcpServers.codeSandbox.transport must be stdio or http, got "grpc"' <<<"$err" || fail "an unknown transport must fail the render with a clear message: $err"
echo "PASS: mcpServers.codeSandbox.transport"

# compute.workspaceQuery: on by default; off removes the workspace tools from the compute agent.
tools() { yq -N "select(.kind == \"Agent\" and .metadata.name == \"$1\") | .spec.enabledTools | join(\",\")"; }
wq_off="$(render --set compute.workspaceQuery=false)"
wq_on="$(render)"
[ "$(tools compute <<<"$wq_off")" = "execute_code,validate_code,workspace_head,workspace_tail,workspace_grep" ] || fail "compute.workspaceQuery=false must leave compute the code and text tools"
[ "$(tools compute <<<"$wq_on")" = "execute_code,validate_code,workspace_head,workspace_tail,workspace_grep,workspace_query,workspace_list,workspace_describe" ] || fail "compute.workspaceQuery must append the workspace tools to compute"
# workspace_describe is also each advisor's (advisors.workspaceQuery), so it is listed five times by default.
for t in workspace_list workspace_describe; do
  want=1; [ "$t" = workspace_describe ] && want=5
  [ "$(yq -N 'select(.kind == "Agent") | .spec.enabledTools[]' <<<"$wq_on" | grep -c "^$t$")" = "$want" ] || fail "$t must be listed by $want agent(s): compute (and the four advisors for describe)"
  ! grep -q "$t" < <(tools compute <<<"$wq_off") || fail "$t listed with compute.workspaceQuery=false"
done
# The switch also renders the denial (a declared access would otherwise grant the tools back).
[ "$(diff <(echo "$wq_off") <(echo "$wq_on") | grep -c '^[<>]')" = "3" ] || fail "compute.workspaceQuery must change only the compute enabledTools and disabledTools lines"
echo "PASS: compute.workspaceQuery"

# compute.think and mcpServers.workspace.nestedColumnHints: the two
# switches a measurement turns on one at a time. The defaults render what the chart always did,
# and each switch changes only its own line or env entry.
env_of() { yq -N "select(.kind == \"$1\" and .metadata.name == \"$2\") | .spec.deployment.env // .spec.env | .[].name" ; }
base="$(render)"
[ "$(yq -N 'select(.kind == "Agent" and .metadata.name == "compute") | .spec.think' <<<"$base")" = "true" ] || fail "compute.think must default to true, as the chart always ran it"
! grep -qx KUBEMOOT_QUERY_NESTED_HINTS < <(env_of MCPServer workspace-mcp <<<"$base") || fail "nestedColumnHints must default to off"
think_off="$(render --set compute.think=false)"
[ "$(yq -N 'select(.kind == "Agent" and .metadata.name == "compute") | .spec.think' <<<"$think_off")" = "false" ] || fail "compute.think=false must render think: false"
[ "$(diff <(echo "$base") <(echo "$think_off") | grep -c '^[<>]')" = "2" ] || fail "compute.think must change only the think line"
hints="$(render --set mcpServers.workspace.nestedColumnHints=true)"
[ "$(yq -N 'select(.kind == "MCPServer" and .metadata.name == "workspace-mcp") | .spec.env[] | select(.name == "KUBEMOOT_QUERY_NESTED_HINTS") | .value' <<<"$hints")" = "true" ] || fail "nestedColumnHints=true must set KUBEMOOT_QUERY_NESTED_HINTS on the workspace server"
echo "PASS: compute.think, mcpServers.workspace.nestedColumnHints"

# advisors.workspaceQuery: on by default adds workspace_query and workspace_describe to the four
# advisors; off leaves them the three text tools and execute_code; the other agents never get them.
adv_on="$(render)"
adv_off="$(render --set advisors.workspaceQuery=false)"
for a in k8s-advisor nvidia-gpu-advisor obs-advisor proxmox-advisor; do
  case "$(tools "$a" <<<"$adv_on")" in execute_code,workspace_head,workspace_tail,workspace_grep,workspace_query,workspace_describe*) ;; *) fail "$a: tools with advisors.workspaceQuery" ;; esac
  case "$(tools "$a" <<<"$adv_off")" in execute_code,workspace_head,workspace_tail,workspace_grep | execute_code,workspace_head,workspace_tail,workspace_grep,[!w]*) ;; *) fail "$a: tools without advisors.workspaceQuery" ;; esac
done
[ "$(yq -N 'select(.kind == "Agent") | .spec.enabledTools[]' <<<"$adv_on" | grep -cx workspace_query)" = "5" ] || fail "workspace_query must appear on the four advisors and compute only"
# A declared access grants every workspace tool it allows unless disabledTools names it, so a switch
# that is off renders the denial; nothing renders with the switch on or with no declaration.
denied() { yq -N "select(.kind == \"Agent\" and .metadata.name == \"$1\") | (.spec.disabledTools // []) | join(\",\")"; }
all_off="$(render --set advisors.workspaceQuery=false --set compute.workspaceQuery=false)"
[ "$(denied compute <<<"$all_off")" = "workspace_query,workspace_list,workspace_describe" ] || fail "compute.workspaceQuery=false must deny the three workspace query tools"
for a in k8s-advisor nvidia-gpu-advisor obs-advisor proxmox-advisor; do
  [ "$(denied "$a" <<<"$all_off")" = "workspace_query,workspace_describe" ] || fail "$a: advisors.workspaceQuery=false must deny workspace_query and workspace_describe"
  [ "$(denied "$a" <<<"$adv_on")" = "" ] || fail "$a: no denial with advisors.workspaceQuery on"
done
[ "$(denied compute <<<"$adv_on")" = "" ] || fail "compute denies nothing by default"
[ "$(yq -N 'select(.kind == "Agent") | .spec.disabledTools // [] | .[]' <<<"$(render --set advisors.workspaceQuery=false --set compute.workspaceQuery=false --set workspace.declareAccess=false)" | grep -c .)" = "0" ] || fail "no denial without a declared access"
echo "PASS: advisors.workspaceQuery"

# No crew agent or prompt names a retired or renamed tool: artifact_head, artifact_tail and
# artifact_grep became workspace_head, workspace_tail and workspace_grep, and artifact_count,
# artifact_rows, artifact_select and artifact_jq are retired in favor of workspace_query.
old_tools='artifact_(head|tail|grep|count|rows|select|jq)'
every_option=(--set 'kubernetesAccess.secretRead.namespaces={kube-system}' --set 'kubernetesAccess.write.namespaces={apps}'
  --set mcpServers.proxmox.enabled=true --set mcpServers.proxmox.image=x --set mcpServers.scheduling.enabled=true)
for arms in default all; do
  if [ "$arms" = all ]; then opts=("${every_option[@]}"); else opts=(); fi
  ! grep -qE "(^|[^A-Za-z0-9_])${old_tools}($|[^A-Za-z0-9_])" < <(render "${opts[@]}") || fail "a rendering names a retired or renamed artifact_* tool ($arms options)"
done
echo "PASS: no retired or renamed artifact tool is named"

# Workspace access: write on the tools-only agents and the researcher, read on the analysts,
# readWrite on compute, nothing on the coordinator; workspace.declareAccess=false renders no field.
access() { yq -N "select(.kind == \"Agent\") | .metadata.name + \"=\" + (.spec.workspace.access // \"-\") + \"/\" + .spec.discussRole" <<<"$1"; }
acc_on="$(access "$(render --set mcpServers.proxmox.enabled=true --set mcpServers.proxmox.image=x --set mcpServers.scheduling.enabled=true)")"
bad="$(grep -vE '=(write/(tooler|researcher)|read/analyst|readWrite/analyst|-/coordinator)$' <<<"$acc_on" || true)"
[ -z "$bad" ] || fail "an agent declares an access that does not match its role: $bad"
[ "$(grep -c '=-/' <<<"$acc_on")" = "1" ] || fail "only the coordinator may declare no access"
[ "$(grep -c '=readWrite/' <<<"$acc_on")" = "1" ] || fail "only compute declares readWrite"
grep -qx 'compute=readWrite/analyst' <<<"$acc_on" || fail "compute must declare readWrite"
[ "$(grep -c '^[a-z0-9-]*advisor=read/analyst$' <<<"$acc_on")" = "4" ] || fail "the four advisors must declare read"
grep -qx 'internet-search=write/researcher' <<<"$acc_on" || fail "internet-search must declare write"
# Only tool-less-of-workspace toolers: none declares read or readWrite, none lists a workspace tool,
# and spec.workspace appears only under an Agent.
toolers_bad="$(yq -N 'select(.kind == "Agent" and .spec.discussRole == "tooler") | select(.spec.workspace.access != "write" or ((.spec.enabledTools // []) | map(select(test("^workspace_"))) | length) > 0) | .metadata.name' <<<"$(render --set mcpServers.proxmox.enabled=true --set mcpServers.proxmox.image=x --set mcpServers.scheduling.enabled=true)")"
[ -z "$toolers_bad" ] || fail "a tooler declares other than write or lists a workspace tool: $toolers_bad"
[ "$(yq -N 'select(.kind != "Agent") | select(.spec | has("workspace")) | .kind' <<<"$(render)" | grep -c .)" = "0" ] || fail "spec.workspace appears on a resource that is not an Agent"
off_workspace="$(render --set workspace.declareAccess=false | grep -c 'workspace:' || true)"
[ "$off_workspace" = "0" ] || fail "workspace.declareAccess=false must render no workspace field"
echo "PASS: workspace access declarations"

# proxmox-pve and proxmox-qm hold a read-only tool for every job their modules name.
pve_on="$(render --set mcpServers.proxmox.enabled=true --set mcpServers.proxmox.image=x)"
[ "$(tools proxmox-pve <<<"$pve_on")" = "list_nodes,get_node_status,get_node_rrd_data,list_storage,get_storage_content,get_node_networks,get_node_tasks,get_task_status,get_cluster_resources" ] || fail "proxmox-pve tools changed"
[ "$(tools proxmox-qm <<<"$pve_on")" = "list_vms,get_vm_config,get_vm_rrd_data,list_vm_snapshots" ] || fail "proxmox-qm tools changed"
echo "PASS: proxmox-pve and proxmox-qm tools"

# The Proxmox MCP server registers read tools only, and exactly the tools the two agents use.
pve_mcp() { yq -N "select(.kind == \"MCPServer\" and .metadata.name == \"proxmox-mcp\") | $1" <<<"${2:-$pve_on}"; }
[ "$(pve_mcp '.spec.env[] | select(.name == "PROXMOX_RISK_LEVEL") | .value')" = "read" ] || fail "proxmox-mcp must run at the read risk level"
allow="$(pve_mcp '.spec.env[] | select(.name == "PROXMOX_TOOLS_ALLOW") | .value' | tr ',' '\n' | sort)"
agent_tools="$( (tools proxmox-pve <<<"$pve_on"; tools proxmox-qm <<<"$pve_on") | tr ',' '\n' | sort)"
[ -n "$allow" ] && [ "$allow" = "$agent_tools" ] || fail "PROXMOX_TOOLS_ALLOW must list exactly the tools proxmox-pve and proxmox-qm enable"
echo "PASS: proxmox-mcp read-only tool list"

# The Proxmox MCP server speaks Streamable HTTP: no bridge, probes on its own endpoints.
[ "$(pve_mcp '.spec.transport')" = "http" ] || fail "proxmox-mcp transport must be http"
[ "$(pve_mcp '.spec.healthPath + " " + .spec.readinessPath + " " + (.spec.port | tostring)')" = "/healthz /readyz 8000" ] || fail "proxmox-mcp probes or port changed"
[ "$(pve_mcp '.spec.env[] | select(.name == "PROXMOX_MCP_TRANSPORT") | .value')" = "streamable-http" ] || fail "proxmox-mcp must serve streamable-http"
[ "$(pve_mcp '.spec.env[] | select(.name == "PROXMOX_MCP_ALLOWED_HOSTS") | .value')" = "proxmox-mcp:*,proxmox-mcp.default:*,proxmox-mcp.default.svc:*,proxmox-mcp.default.svc.cluster.local:*" ] || fail "PROXMOX_MCP_ALLOWED_HOSTS must name the Service in the release namespace"
[ "$(pve_mcp '.spec.env[] | select(.name == "PROXMOX_VERIFY_SSL") | .value')" = "true" ] || fail "proxmox-mcp must verify TLS by default"
pve_insecure="$(render --set mcpServers.proxmox.enabled=true --set mcpServers.proxmox.image=x --set mcpServers.proxmox.verifySsl=false)"
[ "$(pve_mcp '.spec.env[] | select(.name == "PROXMOX_VERIFY_SSL") | .value' "$pve_insecure")" = "false" ] || fail "mcpServers.proxmox.verifySsl=false must reach the server"
echo "PASS: proxmox-mcp transport"

# get_node_rrd_data: the override names the values Proxmox accepts.
grep -qF "exactly one of: hour, day, week, month, year" <<<"$(pve_mcp '.spec.toolOverrides[] | select(.name == "get_node_rrd_data") | .parameters.timeframe.description')" || fail "get_node_rrd_data timeframe override missing"
grep -qF "exactly AVERAGE or MAX" <<<"$(pve_mcp '.spec.toolOverrides[] | select(.name == "get_node_rrd_data") | .parameters.cf.description')" || fail "get_node_rrd_data cf override missing"
echo "PASS: get_node_rrd_data override"

# No rendered resource still names a tool of the previous Proxmox MCP server.
! grep -qE 'proxmox-(list-(nodes|storage|bridges|tasks|vms|snapshots|all-vms-from-all-clusters)|node-(status|metrics)|storage-content|task-status|vm-(info|metrics|firewall-get))([^a-z-]|$)' <<<"$pve_on" || fail "a Proxmox tool name of the previous server remains"
echo "PASS: no previous Proxmox tool names"

# The compute prompt treats inputs stated in the question as data, and NO_DATA applies only
# when neither the question nor the discussion has any.
compute_prompt="$(render | yq -N 'select(.kind == "PromptModule" and .metadata.name == "compute") | .spec.content')"
[ -n "$compute_prompt" ] || fail "compute PromptModule did not render"
grep -q 'values the question states' <<<"$compute_prompt" || fail "compute prompt must accept data stated in the question"
grep -q 'in neither the question nor a stored result' <<<"$compute_prompt" || fail "NO_DATA must apply only when neither the question nor a stored result has the values"
echo "PASS: compute prompt accepts inputs in the question"

# The workspace server selects Kubemoot's built-in workspace-access image (the operator takes
# it from KubemootConfig and wires the query engine); the code sandbox sidecar names its image
# from mcpServers.workspace.image.
ro_out="$(render | yq -N 'select(.kind == "MCPServer" and .metadata.name == "workspace-mcp")')"
[ "$(yq '.spec.kubemootImage' <<<"$ro_out")" = "workspaceAccess" ] || fail "the workspace server must select kubemootImage workspaceAccess"
[ "$(yq '.spec | has("image")' <<<"$ro_out")" = "false" ] || fail "read-ops must render no image beside kubemootImage"
[ "$(yq '.spec.transport' <<<"$ro_out")" = "stdio" ] || fail "read-ops must keep the stdio transport"
[ "$(yq '.spec.command[0]' <<<"$ro_out")" = "/cnb/process/web" ] || fail "read-ops must keep the Buildpacks launcher command"
[ "$(yq '.spec.env[] | select(.name == "WORKSPACE_MODE") | .value' <<<"$ro_out")" = "mcp" ] || fail "the workspace server must keep WORKSPACE_MODE=mcp"
ro_override="$(render --set mcpServers.workspace.image=reg.test/x/workspace-access:1.2.3)"
[ "$(yq -N 'select(.metadata.name == "workspace-mcp") | .spec | has("image")' <<<"$ro_override")" = "false" ] || fail "the workspace image value must not reach the workspace server"
[ "$(yq -N 'select(.kind == "MCPServer" and .spec.sidecars) | .spec.sidecars[0].image' <<<"$ro_override")" = "reg.test/x/workspace-access:1.2.3" ] || fail "the code sandbox sidecar must use the workspace image value"
[ "$(yq -N 'select(.kind == "MCPServer" and .spec.sidecars) | .spec.sidecars[0].image' <<<"$out")" = "ghcr.io/kubemoot/workspace-access:0.0.0" ] || fail "the code sandbox sidecar must keep the stamped default image"
echo "PASS: workspace server selects kubemootImage workspaceAccess"

# The old values still render for one release: the sidecar image, the server switch and the
# egress entry keyed by the old server name.
old_img="$(render --set mcpServers.artifactAccess.image=reg.test/x/artifact-access:1.2.3)"
[ "$(yq -N 'select(.kind == "MCPServer" and .spec.sidecars) | .spec.sidecars[0].image' <<<"$old_img")" = "reg.test/x/artifact-access:1.2.3" ] || fail "the old artifactAccess image value must still reach the code sandbox sidecar"
[ -z "$(render --set mcpServers.artifactReadOps.enabled=false | yq -N 'select(.kind == "MCPServer" and .metadata.name == "workspace-mcp") | .metadata.name')" ] || fail "the old artifactReadOps.enabled=false must still turn the workspace server off"
[ -z "$(render --set mcpServers.workspace.enabled=false | yq -N 'select(.kind == "MCPServer" and .metadata.name == "workspace-mcp") | .metadata.name')" ] || fail "mcpServers.workspace.enabled=false must turn the workspace server off"
old_egress="$(render --set 'egress.mcpServers.artifact-readops-mcp.bus=true' | yq -N 'select(.kind == "MCPServer" and .metadata.name == "workspace-mcp") | .spec.egress.bus')"
[ "$old_egress" = "true" ] || fail "an egress entry keyed by the old server name must still apply"
both_img="$(render --set mcpServers.artifactAccess.image=reg.test/x/old:1 --set mcpServers.workspace.image=reg.test/x/new:2)"
[ "$(yq -N 'select(.kind == "MCPServer" and .spec.sidecars) | .spec.sidecars[0].image' <<<"$both_img")" = "reg.test/x/new:2" ] || fail "mcpServers.workspace.image must win over the old artifactAccess image"
echo "PASS: the old artifact values still render"

# No rendering names the workspace the old way: the artifact word stays only in the fitness
# and release meaning, which no template of this chart renders.
# The two allowed mentions are dropped by yq, not by a broad grep -v: the fitness reference ConfigMap
# (grading text) and the WORKSPACE_SUBJECT value (kubemoot.artifacts.<ns>.<crew>.> is the bus contract).
without_allowed() {
  yq -N 'select(.kind != "ConfigMap" or .metadata.name != "homelab-pilot-fitness")
    | del(.. | select(tag == "!!map" and .name == "WORKSPACE_SUBJECT") | .value)' <<<"$1"
}
for arms in "" "${every_option[*]}"; do
  # shellcheck disable=SC2086
  ! grep -qi artifact <<<"$(without_allowed "$(render $arms)")" || fail "a rendering still says artifact (${arms:-default options})"
done
echo "PASS: no rendering says artifact"

# RAG bindings: an advisor's spec.ragSources lists the sources whose agents map names it, with
# the declared topK; no other agent binds a source; RAG off, or a source that lists no agent,
# binds nothing.
rag_out="$(render --set ragSources.enabled=true)"
refs() { yq -N -o=json -I0 "select(.kind == \"Agent\" and .metadata.name == \"$1\") | .spec.ragSources" <<<"$2"; }
[ "$(refs k8s-advisor "$rag_out")" = '[{"name":"kubectl-reference","topK":2},{"name":"helm-reference","topK":2},{"name":"talos-reference","topK":2},{"name":"kubernetes-concepts","topK":3}]' ] || fail "k8s-advisor must bind its four documentation sources"
[ "$(refs nvidia-gpu-advisor "$rag_out")" = '[{"name":"nvidia-gpu-reference","topK":3}]' ] || fail "nvidia-gpu-advisor must bind nvidia-gpu-reference"
[ "$(refs obs-advisor "$rag_out")" = '[{"name":"prometheus-reference","topK":3}]' ] || fail "obs-advisor must bind prometheus-reference"
[ "$(refs proxmox-advisor "$rag_out")" = '[{"name":"proxmox-api-reference","topK":2},{"name":"proxmox-pve-docs","topK":3}]' ] || fail "proxmox-advisor must bind the two Proxmox sources"
bound="$(yq -N 'select(.kind == "Agent" and .spec.ragSources) | .metadata.name' <<<"$rag_out" | sort | tr '\n' ' ')"
[ "$bound" = "k8s-advisor nvidia-gpu-advisor obs-advisor proxmox-advisor " ] || fail "only the four advisors may bind sources, got: $bound"
# Every bound name is a RAGSource the chart renders, so no agent queries an endpoint that does not exist.
rendered="$(yq -N 'select(.kind == "RAGSource") | .metadata.name' <<<"$rag_out" | sort -u)"
for n in $(yq -N 'select(.kind == "Agent") | .spec.ragSources[].name' <<<"$rag_out" | sort -u); do
  grep -qx "$n" <<<"$rendered" || fail "an agent binds $n, which the chart does not render as a RAGSource"
done
! grep -q 'kubernetes-mcp-tools' <<<"$(yq -N 'select(.kind == "Agent") | .spec.ragSources' <<<"$rag_out")" || fail "kubernetes-mcp-tools lists no agent and must not be bound"
off="$(render | yq -N 'select(.kind == "Agent" and .spec.ragSources) | .metadata.name')"
[ -z "$off" ] || fail "ragSources.enabled=false must bind nothing, got: $off"
# A source with no agents map binds nothing, and an agents entry sets topK and priority.
none="$(render --set ragSources.enabled=true --set 'ragSources.sources[0].name=solo' --set 'ragSources.sources[0].gitUrl=https://x.test/r' --set 'ragSources.sources[0].paths[0]=.' | yq -N 'select(.kind == "Agent" and .metadata.name == "obs-advisor") | .spec.ragSources[].name')"
if grep -qx solo <<<"$none"; then fail "a source with no agents map must bind no agent"; fi
prio="$(render --set ragSources.enabled=true --set 'ragSources.sources[0].name=solo' --set 'ragSources.sources[0].gitUrl=https://x.test/r' --set 'ragSources.sources[0].paths[0]=.' --set 'ragSources.sources[0].agents.obs-advisor.priority=7' | yq -N -o=json -I0 'select(.kind == "Agent" and .metadata.name == "obs-advisor") | .spec.ragSources[0]')"
[ "$prio" = '{"name":"solo","priority":7}' ] || fail "an agents entry must carry its priority and leave topK to the CRD default, got: $prio"
echo "PASS: advisors bind their declared RAG sources"

# Every agents key in the default values names a rendered Agent, so a typo cannot leave an advisor unbound.
agents_rendered="$(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$rag_out" | sort -u)"
for a in $(yq '.ragSources.sources[].agents // {} | keys | .[]' "$chart/values.yaml" | sort -u); do
  grep -qx "$a" <<<"$agents_rendered" || fail "values.yaml binds a source to $a, which is not a rendered Agent"
done
# topK and priority: an explicit value is forwarded, bad values fail the render, null unbinds.
bind() { render --set ragSources.enabled=true --set 'ragSources.sources[0].name=solo' --set 'ragSources.sources[0].gitUrl=https://x.test/r' --set 'ragSources.sources[0].paths[0]=.' "$@"; }
[ "$(bind --set 'ragSources.sources[0].agents.obs-advisor.topK=8' | yq -N -o=json -I0 'select(.kind == "Agent" and .metadata.name == "obs-advisor") | .spec.ragSources[0]')" = '{"name":"solo","topK":8}' ] || fail "an explicit topK must be forwarded"
bind --set 'ragSources.sources[0].agents.obs-advisor.topK=0' >/dev/null 2>&1 && fail "topK 0 must fail the render"
bind --set 'ragSources.sources[0].agents.obs-advisor.topK=abc' >/dev/null 2>&1 && fail "a non-numeric topK must fail the render"
bind --set 'ragSources.sources[0].agents.obs-advisor.priority=high' >/dev/null 2>&1 && fail "a non-numeric priority must fail the render"
[ "$(bind --set-json 'ragSources.sources[0].agents={"obs-advisor":{}}' | yq -N -o=json -I0 'select(.kind == "Agent" and .metadata.name == "obs-advisor") | .spec.ragSources[-1]')" = '{"name":"solo"}' ] || fail "an empty agents entry must bind with defaults"
[ "$(bind --set 'ragSources.sources[0].agents.obs-advisor=null' | yq -N -o=json -I0 'select(.kind == "Agent" and .metadata.name == "obs-advisor") | .spec.ragSources')" = 'null' ] || fail "a null agents entry must unbind"
echo "PASS: RAG binding values are validated"

# Retrieval: preload (the default) is today's behavior; tool moves a binding from spec.ragSources
# to a <source>_search entry in the agent's enabledTools.
advisors="k8s-advisor nvidia-gpu-advisor obs-advisor proxmox-advisor"
field() { yq -N -o=json -I0 "select(.kind == \"Agent\" and .metadata.name == \"$2\") | $3" <<<"$1"; }
rag() { render --set ragSources.enabled=true "$@"; }
tool_out="$(rag --set ragSources.retrieval=tool)"
preload_out="$(rag --set ragSources.retrieval=preload)"
searches='.spec.enabledTools | map(select(test("_search$")))'
for a in $advisors; do
  [ "$(field "$rag_out" "$a" "$searches | length")" = "0" ] || fail "$a: the default retrieval must add no search tool"
  [ "$(field "$rag_out" "$a" '.spec.ragSources | length')" -ge 1 ] || fail "$a: the default retrieval must keep its sources in spec.ragSources"
  [ "$(field "$preload_out" "$a" '.spec')" = "$(field "$rag_out" "$a" '.spec')" ] || fail "$a: retrieval=preload must equal the default"
  [ "$(field "$tool_out" "$a" '.spec.ragSources')" = "null" ] || fail "$a: retrieval=tool must leave spec.ragSources out"
done
[ "$(yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$rag_out" | grep -c '_search' || true)" = "0" ] || fail "the default retrieval must add no search rule to any prompt"
[ "$(field "$tool_out" k8s-advisor "$searches")" = '["kubectl-reference_search","helm-reference_search","talos-reference_search","kubernetes-concepts_search"]' ] || fail "k8s-advisor: retrieval=tool must add one search tool per bound source, in source order"
[ "$(field "$tool_out" nvidia-gpu-advisor "$searches")" = '["nvidia-gpu-reference_search"]' ] || fail "nvidia-gpu-advisor: search tool missing"
[ "$(field "$tool_out" obs-advisor "$searches")" = '["prometheus-reference_search"]' ] || fail "obs-advisor: search tool missing"
[ "$(field "$tool_out" proxmox-advisor "$searches")" = '["proxmox-api-reference_search","proxmox-pve-docs_search"]' ] || fail "proxmox-advisor: search tools missing"
# Each advisor's own module says its documentation is searched on demand only when it has a search tool.
for a in $advisors; do
  mod="$(yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$a\") | .spec.content" <<<"$tool_out")"
  grep -q 'searched on demand' <<<"$mod" || fail "$a-system: retrieval=tool must say the documentation is searched on demand"
done
# A per-binding override: one source on demand, the rest preloaded; and a global tool with one binding back to preload.
two='[{"name":"one","gitUrl":"https://x.test/r","paths":["."],"agents":{"k8s-advisor":{"topK":2,"retrieval":"tool"},"obs-advisor":{"topK":1}}},{"name":"two","gitUrl":"https://x.test/r","paths":["."],"agents":{"k8s-advisor":{"topK":3}}}]'
one_tool="$(rag --set-json "ragSources.sources=$two")"
[ "$(field "$one_tool" k8s-advisor "$searches")" = '["one_search"]' ] || fail "a binding set to tool must add only its own search tool"
[ "$(field "$one_tool" k8s-advisor '.spec.ragSources | map(.name)')" = '["two"]' ] || fail "a binding set to tool must leave only that source out of spec.ragSources"
[ "$(field "$one_tool" obs-advisor '.spec.ragSources | map(.name)')" = '["one"]' ] || fail "an override on one agent must not move another agent's bindings"
[ "$(field "$one_tool" obs-advisor "$searches | length")" = "0" ] || fail "an override on one agent must not add a tool to another agent"
module() { yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$2\") | .spec.content" <<<"$1"; }
grep -q 'searched on demand' <<<"$(module "$one_tool" k8s-advisor)" || fail "the advisor with a search tool must say it searches on demand"
grep -q 'searched on demand' <<<"$(module "$one_tool" obs-advisor)" && fail "the advisor with no search tool must not say it searches"
grep -q 'arrives with the question' <<<"$(module "$one_tool" obs-advisor)" || fail "the advisor with no search tool says its documentation arrives with the question"
grep -q 'arrives with the question' <<<"$(module "$one_tool" k8s-advisor)" && fail "the advisor with a search tool must not say its documentation arrives with the question"
back="$(rag --set ragSources.retrieval=tool --set-json "ragSources.sources=${two/\"tool\"/\"preload\"}")"
[ "$(field "$back" k8s-advisor '.spec.ragSources | map(.name)')" = '["one"]' ] || fail "a binding set to preload must stay preloaded under a global tool"
[ "$(field "$back" k8s-advisor '.spec.ragSources[0].topK')" = "2" ] || fail "a preloaded binding must keep its topK"
[ "$(field "$back" k8s-advisor "$searches")" = '["two_search"]' ] || fail "an unset binding must follow the global tool value"
# Bad values fail the render, globally and per binding; RAG off adds nothing whatever the value.
rag --set ragSources.retrieval=sometimes >/dev/null 2>&1 && fail "an unknown global retrieval must fail the render"
rag --set-json 'ragSources.sources=[]' --set ragSources.retrieval=sometimes >/dev/null 2>&1 && fail "an unknown global retrieval must fail the render even with no sources"
rag --set-json 'ragSources.sources=[]' --set-json 'ragSources.retrieval=""' >/dev/null 2>&1 && fail "an empty global retrieval must fail the render"
rag --set-json 'ragSources.retrieval=""' >/dev/null 2>&1 && fail "an empty global retrieval must fail the render with sources too"
bind --set 'ragSources.sources[0].agents.obs-advisor.topK=0' --set ragSources.retrieval=tool >/dev/null 2>&1 && fail "topK is validated under tool too"
bind --set 'ragSources.sources[0].agents.obs-advisor.priority=high' --set 'ragSources.sources[0].agents.obs-advisor.retrieval=tool' >/dev/null 2>&1 && fail "priority is validated under tool too"
bind --set 'ragSources.sources[0].agents.obs-advisor.topK=4' --set 'ragSources.sources[0].agents.obs-advisor.retrieval=tool' >/dev/null 2>&1 || fail "a valid topK under tool must render"
bind --set 'ragSources.sources[0].agents.obs-advisor.retrieval=sometimes' >/dev/null 2>&1 && fail "an unknown binding retrieval must fail the render"
bind --set 'ragSources.sources[0].agents.obs-advisor.retrieval=Tool' >/dev/null 2>&1 && fail "retrieval is case sensitive"
bind --set-json 'ragSources.sources[0].agents.obs-advisor.retrieval=true' >/dev/null 2>&1 && fail "a non-string binding retrieval must fail the render"
[ "$(field "$(render --set ragSources.retrieval=tool)" obs-advisor "$searches | length")" = "0" ] || fail "ragSources.enabled=false must add no search tool"
echo "PASS: RAG retrieval switch (preload and tool) renders and validates"
