#!/usr/bin/env bash
# Render tests for the O'guide chart: no Model of its own, the per-phase model selection
# rules, the O'Reilly connection (endpoint, the Secret named and never a key), the
# read-ops server's Kubemoot image selection, and that every Agent's PromptModules ship with it.
# Needs helm and yq.
# Run from anywhere: oguide-crew/tests/test-render.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
command -v helm >/dev/null || { echo "helm is required"; exit 1; }
command -v yq >/dev/null || { echo "yq is required"; exit 1; }

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}
render() { helm template t "$chart" -n crew-oguide "$@" | "$chart/../scripts/strip-prompt-frontmatter.sh"; }
# render_err ARGS: the error a render fails with, empty when it succeeds.
render_err() { { render "$@" >/dev/null; } 2>&1 || true; }
# rule PHASE EXPR: evaluates yq EXPR against the scheduling rule for PHASE.
rule() {
  yq -N -o=json -I=0 "select(.kind == \"CrewSchedulingPolicy\") | .spec.rules[] | select(.phase == \"$1\") | $2" <<<"$out"
}
search() { yq -N -o=json -I=0 "select(.kind == \"MCPServer\" and .metadata.name == \"search-mcp\") | $1"; }

check "the chart lints" 0 "$(helm lint "$chart" >/dev/null 2>&1; echo $?)"
# The prompts are markdown files under prompts/: frontmatter, orders and layers agree with the rendering.
check "the prompt files agree with the rendering" 0 "$(bash "$chart/../scripts/check-prompt-files.sh" "$chart" >/dev/null 2>&1; echo $?)"
check "the prompt files agree with the rendering, gates on" 0 "$(bash "$chart/../scripts/check-prompt-files.sh" "$chart" --set gooseSeat.enabled=true --set claims.sourced=true >/dev/null 2>&1; echo $?)"
out="$(render)"
# The Python engine's own checks render it explicitly; Go is the default.
pyout="$(render --set mcpServers.search.engine=python)"

# Portable crew: no Model, no latencyClass; the cluster's model catalog supplies the models.
check "renders no Model" "" "$(yq -N 'select(.kind == "Model") | .metadata.name' <<<"$out")"
check "a stray models value renders no Model" "" \
  "$(render --set 'models[0].name=x' --set 'models[0].model=x' | yq -N 'select(.kind == "Model") | .metadata.name')"
check "renders no latencyClass" 0 "$(grep -c latencyClass <<<"$out" || true)"
check "renders one CrewSchedulingPolicy" 1 "$(yq -N 'select(.kind == "CrewSchedulingPolicy") | .metadata.name' <<<"$out" | grep -c .)"

# Mulling: tool-calling is the hard need; size follows qualityBias.
check "mulling requires only tool-calling" '{"capability/tool-calling":"true"}' "$(rule mulling '.require.matchLabels')"
check "mulling has no prefer list" null "$(rule mulling '.prefer')"
check "mulling has no preferFaster" null "$(rule mulling '.preferFaster')"
check "qualityBias" '{"reasoning":"0.7","tool-calling":"0.5","default":"0.5"}' \
  "$(yq -N -o=json -I=0 'select(.kind == "CrewSchedulingPolicy") | .spec.qualityBias' <<<"$out")"

# Triage: tool-calling is the hard need and measured speed ranks the candidates.
check "triage requires only tool-calling" '{"capability/tool-calling":"true"}' "$(rule triage '.require.matchLabels')"
check "triage sets preferFaster 50" 50 "$(rule triage '.preferFaster')"
check "triage holds only phase, require, and preferFaster" '"phase,preferFaster,require"' "$(rule triage 'keys | sort | join(",")')"

check "the Crew names its scheduling policy" "$(yq -N 'select(.kind == "CrewSchedulingPolicy") | .metadata.name' <<<"$out")" "$(yq -N 'select(.kind == "Crew") | .spec.schedulingPolicyRef' <<<"$out")"
check "the scheduling policy names no crew" null "$(yq -N -o=json -I=0 'select(.kind == "CrewSchedulingPolicy") | .spec.crewRef' <<<"$out")"
check "the placement policy is unset by default" null \
  "$(yq -N 'select(.kind == "CrewSchedulingPolicy") | .spec.placementPolicy' <<<"$out")"
check "the placement policy value renders" shadow \
  "$(render --set crew.placementPolicy=shadow | yq -N 'select(.kind == "CrewSchedulingPolicy") | .spec.placementPolicy')"

# The raw O'Reilly server stays on the gateway, which holds the key; the search server reaches it
# only through the gateway. The search server: stock Python image pinned by digest, code from a Secret.
oreilly() { yq -N -o=json -I=0 "select(.kind == \"MCPServer\" and .metadata.name == \"oreilly-mcp\") | $1"; }
check "the search server image is pinned by digest" 1 \
  "$(search '.spec.image' <<<"$pyout" | grep -cE '^"python@sha256:[0-9a-f]{64}"$' || true)"
check "the search server runs the mounted code" '["python","/app/server.py"]' "$(search '.spec.command' <<<"$pyout")"
check "the search server is stdio" '"stdio"' "$(search '.spec.transport' <<<"$out")"
check "the endpoint defaults to the Search MCP, not the unlisted content-discovery one" '"https://api.oreilly.com/api/search/v1/mcp"' \
  "$(oreilly '.spec.externalEndpoint' <<<"$out")"
check "no rendering names the unlisted content-discovery endpoint" 0 "$(grep -c 'content-discovery' <<<"$out" || true)"
check "the endpoint is a value" '"https://mcp.example.test/mcp/"' \
  "$(render --set oreilly.endpoint=https://mcp.example.test/mcp/ | oreilly '.spec.externalEndpoint')"
check "the raw server is an external endpoint with no deployment" '"http"|null' \
  "$(oreilly '.spec.transport' <<<"$out")|$(oreilly '.spec.image' <<<"$out")"
check "the gateway holds the key: the Secret is referenced by name" '"oreilly-mcp-auth"' "$(oreilly '.spec.registry.authSecretRef' <<<"$out")"
check "the registry block holds the reference and no key value" 0 \
  "$(oreilly '.spec.registry | keys | .[] | select(. != "authSecretRef" and . != "authHeader" and . != "categories" and . != "enabled")' <<<"$out" | grep -c . || true)"
check "the Secret name is a value" '"my-key"' \
  "$(render --set oreilly.auth.secretName=my-key | oreilly '.spec.registry.authSecretRef')"
check "an api-key carries its header" '"Authorization"' \
  "$(render --set oreilly.auth.secretKey=api-key --set oreilly.auth.header=Authorization | oreilly '.spec.registry.authHeader')"
check "the search server holds no key and no secret reference in its environment" 0 \
  "$(search '.spec.env[] | select(.valueFrom != null or .name == "OREILLY_MCP_KEY" or .name == "OREILLY_MCP_HEADER") | .name' <<<"$out" | grep -c . || true)"
check "the search server calls this crew's gateway" '"http://oguide-gateway.crew-oguide.svc:8080"' \
  "$(search '.spec.env[] | select(.name == "OREILLY_GATEWAY_URL") | .value' <<<"$out")"
check "the gateway address follows the gateway values" '"http://gw.other.svc:9090"' \
  "$(render -n other --set mcpGateway.name=gw --set mcpGateway.port=9090 | search '.spec.env[] | select(.name == "OREILLY_GATEWAY_URL") | .value')"
# The search server is the crew's one caller of the gateway: it declares exactly the raw tools it calls,
# on the one server it names.
calls() { search '.spec.callsTools' | tr -d '"'; }
check "the search server declares the search tool it calls" '[oreilly-mcp/search_oreilly_content]' "$(calls <<<"$out")"
check "the Python engine declares the same tool" '[oreilly-mcp/search_oreilly_content]' "$(calls <<<"$pyout")"
check "Expert on: the search server declares the two Expert tools too" \
  '[oreilly-mcp/search_oreilly_content,oreilly-mcp/ask_oreilly_experts,oreilly-mcp/get_oreilly_citation]' \
  "$(render --set oreilly.expert.enabled=true | calls)"
person_calls='[oreilly-person-mcp/search_oreilly_content,oreilly-person-mcp/ask_oreilly_experts,oreilly-person-mcp/get_oreilly_citation]'
check "perPerson on: the declared tools are the per-person server's" "$person_calls" "$(render --set perPerson.enabled=true | calls)"
check "perPerson on with the shared server kept: still only the per-person server's" "$person_calls" \
  "$(render --set perPerson.enabled=true --set perPerson.keepShared=true | calls)"
check "a calling server has no isolatedExecution, external endpoint or account of another" "" \
  "$(search '.spec | keys | .[] | select(. == "isolatedExecution" or . == "externalEndpoint" or . == "serviceAccountName")' <<<"$out")"
check "only the search server calls the gateway" "search-mcp" \
  "$(yq -N 'select(.kind == "MCPServer" and .spec.callsTools != null) | .metadata.name' <<<"$out" | paste -sd,)"
check "no agent overrides the crew's agent account" 0 \
  "$(yq -N 'select(.kind == "Agent") | .spec.deployment.serviceAccountName // ""' <<<"$out" | grep -c . || true)"
check "the default time zone is UTC" '"UTC"' "$(search '.spec.env[] | select(.name == "OREILLY_DEFAULT_TIMEZONE") | .value' <<<"$out")"
check "the default time zone is a value" '"Europe/London"' \
  "$(render --set oreilly.defaultTimeZone=Europe/London | search '.spec.env[] | select(.name == "OREILLY_DEFAULT_TIMEZONE") | .value')"
check "the code is mounted from its Secret" '[{"name":"oguide-search-server","mountPath":"/app/server.py","subPath":"server.py"}]' \
  "$(search '.spec.secretVolumes' <<<"$pyout")"
check "the only Secret is the search server code" "oguide-search-server" "$(yq -N 'select(.kind == "Secret") | .metadata.name' <<<"$pyout")"
check "the code Secret holds the server file" "$(sha256sum "${chart}/search-server/server.py" | cut -d' ' -f1)" \
  "$(yq -N 'select(.kind == "Secret" and .metadata.name == "oguide-search-server") | .data."server.py"' <<<"$pyout" | base64 -d | sha256sum | cut -d' ' -f1)"
check "the search server is contained" '{"readOnlyRootFilesystem":true,"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"seccompProfile":{"type":"RuntimeDefault"}}' \
  "$(search '.spec.securityContext' <<<"$out")"
pkg="$(mktemp -d)"
helm package "$chart" -d "$pkg" >/dev/null 2>&1
check "the package holds the server and not its tests" "1,0" \
  "$(tar -tzf "$pkg"/*.tgz | grep -c 'search-server/server.py' || true),$(tar -tzf "$pkg"/*.tgz | grep -c 'test_server' || true)"
rm -rf "$pkg"
check "an empty Secret name fails the render" 1 \
  "$(render_err --set oreilly.auth.secretName= | grep -c 'oreilly.auth.secretName is required' || true)"
check "an unknown Secret key fails the render" 1 \
  "$(render_err --set oreilly.auth.secretKey=token | grep -c 'must be bearer-token or api-key' || true)"
check "a header with a bearer-token fails the render" 1 \
  "$(render_err --set oreilly.auth.header=X-Key | grep -c 'applies only with oreilly.auth.secretKey api-key' || true)"

# The Go search server (mcpServers.search.engine go): its own image pinned by digest, no code Secret,
# no secret volume, and the same environment as the Python server. Go is the default.
digest="sha256:$(printf 'ab%.0s' {1..32})"
go_render() { render --set mcpServers.search.engine=go --set "mcpServers.search.go.image=oguide-search@${digest}" "$@"; }
goout="$(go_render)"
check "the search server is Go by default" '"/workspace/oguide-search"' "$(search '.spec.command[0]' <<<"$out")"
check "an empty engine is Go" '"/workspace/oguide-search"' "$(render --set mcpServers.search.engine= | search '.spec.command[0]')"
check "an unknown engine fails the render" 1 \
  "$(render_err --set mcpServers.search.engine=rust | grep -c 'mcpServers.search.engine must be python or go' || true)"
check "the Go search server runs its own binary" '["/workspace/oguide-search"]' "$(search '.spec.command' <<<"$goout")"
check "the Go search server image is pinned by digest and takes the image registry" \
  "\"ghcr.io/kubemoot/oguide-search@${digest}\"" "$(search '.spec.image' <<<"$goout")"
check "the crew's own image takes global.crewImageRegistry, not the Kubemoot registry" "\"crew.example.test/kubemoot/oguide-search@${digest}\"" \
  "$(go_render --set global.imageRegistry=mirror.example.test/kubemoot --set global.crewImageRegistry=crew.example.test/kubemoot | search '.spec.image')"
check "the Kubemoot registry still applies to the Kubemoot image" "mirror.example.test/kubemoot/code-sandbox:0.0.0" \
  "$(go_render --set global.imageRegistry=mirror.example.test/kubemoot | yq -N 'select(.kind == "MCPServer" and .metadata.name != "search-mcp") | .spec.image' | grep code-sandbox)"
check "an empty crew image registry fails the render with engine go" 1 \
  "$(render_err --set mcpServers.search.engine=go --set "mcpServers.search.go.image=oguide-search@${digest}" --set global.crewImageRegistry= | grep -c 'global.crewImageRegistry is required' || true)"
check "the Go image name is a value" "\"harbor.example.test/crews/oguide-search@${digest}\"" \
  "$(render --set mcpServers.search.engine=go --set "mcpServers.search.go.image=harbor.example.test/crews/oguide-search@${digest}" | search '.spec.image')"
check "the Go search server is stdio" '"stdio"' "$(search '.spec.transport' <<<"$goout")"
check "the Go search server mounts nothing" null "$(search '.spec.secretVolumes' <<<"$goout")"
check "the Go search server renders no code Secret" "" "$(yq -N 'select(.kind == "Secret") | .metadata.name' <<<"$goout")"
check "the Go search server holds no key and no secret reference in its environment" 0 \
  "$(search '.spec.env[] | select(.valueFrom != null or (.name | test("KEY|TOKEN|SECRET|PASSWORD|AUTH"))) | .name' <<<"$goout" | grep -c . || true)"
check "the Go search server env is the gateway, its server and the time zone" "OREILLY_GATEWAY_URL,OREILLY_GATEWAY_SERVER,OREILLY_DEFAULT_TIMEZONE" \
  "$(yq -N 'select(.kind == "MCPServer" and .metadata.name == "search-mcp") | .spec.env[].name' <<<"$goout" | paste -sd,)"
check "the Go search server sets no Python variable" 0 \
  "$(search '.spec.env[] | select(.name | test("PYTHON|SEARCH_SERVER_SHA256")) | .name' <<<"$goout" | grep -c . || true)"
check "the Go search server calls this crew's gateway" '"http://oguide-gateway.crew-oguide.svc:8080"' \
  "$(search '.spec.env[] | select(.name == "OREILLY_GATEWAY_URL") | .value' <<<"$goout")"
check "the Go search server is contained" '{"readOnlyRootFilesystem":true,"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"seccompProfile":{"type":"RuntimeDefault"}}' \
  "$(search '.spec.securityContext' <<<"$goout")"
check "the Go search server resources are values" '{"limits":{"cpu":"200m","memory":"64Mi"},"requests":{"cpu":"10m","memory":"16Mi"}}' \
  "$(search '.spec.resources' <<<"$goout")"
check "the Go engine changes only the search server" "" \
  "$(diff <(yq -N 'select(.metadata.name != "search-mcp" and .metadata.name != "oguide-search-server")' <<<"$out") \
    <(yq -N 'select(.metadata.name != "search-mcp")' <<<"$goout") || true)"
check "the unpackaged chart renders the placeholder with engine go, as it does for the other images" '"ghcr.io/kubemoot/oguide-search:0.0.0"' \
  "$(render --set mcpServers.search.engine=go | search '.spec.image')"
check "the Go engine fails the render on a tag" 1 \
  "$(render_err --set mcpServers.search.engine=go --set mcpServers.search.go.image=oguide-search:1.2.3 | grep -c 'pinned by digest' || true)"
check "the Go engine fails the render on an empty image" 1 \
  "$(render_err --set mcpServers.search.engine=go --set mcpServers.search.go.image= | grep -c 'mcpServers.search.go.image is required' || true)"
check "the Go engine passes the per-person switches the same way" "OREILLY_GATEWAY_URL,OREILLY_GATEWAY_SERVER,OREILLY_DEFAULT_TIMEZONE,OREILLY_EXPERT,OREILLY_PER_PERSON,OREILLY_ACCESS_NOTE" \
  "$(go_render --set perPerson.enabled=true | yq -N 'select(.kind == "MCPServer" and .metadata.name == "search-mcp") | .spec.env[].name' | paste -sd,)"
check "the Go engine keeps the relayed context with per-person access on" '{"callerCredential":{"mode":"Off","relayContext":true}}' \
  "$(go_render --set perPerson.enabled=true | search '.spec.registry')"
check "the Go engine turns Expert on the same way" '"true"' \
  "$(go_render --set oreilly.expert.enabled=true | search '.spec.env[] | select(.name == "OREILLY_EXPERT") | .value')"
check "the Go engine keeps the smoke input" '"find_released"' "$(search '.spec.smokeInputs[0].name' <<<"$goout")"
check "the Go engine lints" 0 "$(helm lint "$chart" --set mcpServers.search.engine=go --set "mcpServers.search.go.image=oguide-search@${digest}" >/dev/null 2>&1; echo $?)"
pkg="$(mktemp -d)"
helm package "$chart" -d "$pkg" >/dev/null 2>&1
check "the package holds no Go source" 0 "$(tar -tzf "$pkg"/*.tgz | grep -c 'search-server-go' || true)"
rm -rf "$pkg"

# No key or token value in any rendered object, even when one is passed by mistake.
planted="$(render --set oreilly.auth.key=PLANTED-KEY-0001 --set oreilly.key=PLANTED-KEY-0001 --set oreilly.auth.token=PLANTED-KEY-0001)"
check "a key passed as a value is never rendered" 0 "$(grep -c PLANTED-KEY-0001 <<<"$planted" || true)"
check "renders no stringData" 0 "$(grep -c stringData <<<"$out" || true)"
check "renders no bearer value" 0 "$(grep -ciE 'bearer [A-Za-z0-9]' <<<"$out" || true)"
check "values.yaml holds no key value" "" \
  "$(grep -nE '^\s*(key|token|apiKey|api-key|bearer-token|password):\s*\S' "${chart}/values.yaml" || true)"

# The MCP gateway registers this release's MCPServers.
check "the gateway selects this release" '{"app.kubernetes.io/instance":"t"}' \
  "$(yq -N -o=json -I=0 'select(.kind == "MCPGateway") | .spec.mcpServerSelector.matchLabels' <<<"$out")"
check "all four MCPServers carry the release label" "t t t t" \
  "$(yq -N 'select(.kind == "MCPServer") | .metadata.labels."app.kubernetes.io/instance"' <<<"$out" | tr '\n' ' ' | sed 's/ $//')"
check "no pull secret by default" null "$(yq -N 'select(.kind == "MCPGateway") | .spec.imagePullSecrets' <<<"$out")"
check "a pull secret is a value" '[{"name":"p"}]' \
  "$(render --set 'imagePullSecrets[0].name=p' | yq -N -o=json -I=0 'select(.kind == "MCPGateway") | .spec.imagePullSecrets')"

# The workspace server selects Kubemoot's built-in workspace-access image; the chart names
# no image of its own (the operator takes it from KubemootConfig spec.images).
readops() { yq -N 'select(.kind == "MCPServer" and .metadata.name == "workspace-mcp") | '"$1"; }
check "the workspace server selects kubemootImage workspaceAccess" workspaceAccess "$(readops .spec.kubemootImage <<<"$out")"
check "the workspace server names no image" null "$(readops .spec.image <<<"$out")"
check "the workspace server keeps its stdio transport" stdio "$(readops .spec.transport <<<"$out")"
check "the workspace server keeps the Buildpacks launcher" /cnb/process/web "$(readops '.spec.command[0]' <<<"$out")"
check "the workspace server keeps WORKSPACE_MODE mcp" mcp "$(readops '.spec.env[] | select(.name == "WORKSPACE_MODE") | .value' <<<"$out")"
check "the workspace server memory limit is 512Mi" 512Mi "$(readops .spec.resources.limits.memory <<<"$out")"
check "the workspace server memory request is 256Mi" 256Mi "$(readops .spec.resources.requests.memory <<<"$out")"
check "the workspace server query memory guard is 128MB" 128MB "$(readops '.spec.env[] | select(.name == "WORKSPACE_QUERY_MEMORY") | .value' <<<"$out")"
check "the workspace server memory is a value" 1Gi \
  "$(render --set mcpServers.workspace.resources.limits.memory=1Gi | yq -N 'select(.metadata.name == "workspace-mcp") | .spec.resources.limits.memory')"
check "the old artifactReadOps memory value still applies" 1Gi \
  "$(render --set mcpServers.artifactReadOps.resources.limits.memory=1Gi | yq -N 'select(.metadata.name == "workspace-mcp") | .spec.resources.limits.memory')"
check "the old artifactReadOps query memory still applies" 64MB \
  "$(render --set mcpServers.artifactReadOps.queryMemory=64MB | yq -N 'select(.metadata.name == "workspace-mcp") | .spec.env[] | select(.name == "WORKSPACE_QUERY_MEMORY") | .value')"
check "the chart pins no Kubemoot-built image value" "" "$(yq '.mcpServers.workspace.image' "${chart}/values.yaml" | grep -v '^null$' || true)"
check "no :latest anywhere" 0 "$(grep -rc ':latest' "${chart}/values.yaml" "${chart}/templates" | awk -F: '{s += $NF} END {print s}')"
check "the NATS URL is a value" nats://n.test:4222 \
  "$(render --set nats.url=nats://n.test:4222 | yq -N 'select(.metadata.name == "workspace-mcp") | .spec.env[] | select(.name == "NATS_URL") | .value')"

# Agents: four, each labeled with the crew, each PromptModule it names shipped with it.
check "renders four Agents" "curator,events-scout,library-search,oguide-coordinator" \
  "$(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$out" | sort | paste -sd,)"
check "every Agent carries the crew label" "oguide" \
  "$(yq -N 'select(.kind == "Agent") | .metadata.labels."kubemoot.ai/crew"' <<<"$out" | sort -u)"
check "a renamed crew relabels its Agents" "other" \
  "$(render --set crew.name=other | yq -N 'select(.kind == "Agent") | .metadata.labels."kubemoot.ai/crew"' | sort -u)"
modules="$(yq -N 'select(.kind == "PromptModule") | .metadata.name' <<<"$out" | sort)"
check "renders ten PromptModules" 10 "$(grep -c . <<<"$modules")"
check "every promptRef names a shipped PromptModule" "" \
  "$(yq -N 'select(.kind == "Agent") | .spec.promptRefs[]' <<<"$out" | sort -u | comm -23 - <(printf '%s\n' "$modules"))"

module() { yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$1\") | .spec.content" <<<"$out"; }
has() { grep -cF -- "$2" <<<"$(module "$1")" || true; }


check "library search leaves scheduled releases to the events agent" 1 "$(has library-search 'are the events agent'"'"'s, not yours')"
check "the search agents get the fixed tools only, and events-scout also the sandbox's execute_code" "events-scout=execute_code,find_by_author,find_live_events,find_scheduled library-search=find_by_author,find_released,find_title" \
  "$(yq -N 'select(.kind == "Agent" and (.metadata.name == "library-search" or .metadata.name == "events-scout")) | .metadata.name + "=" + (.spec.enabledTools | sort | join(","))' <<<"$out" | sort | paste -sd' ')"
# The review roster (kubemoot ReviewConvening) matches spec.domains: the curator declares only what it alone does,
# and no search agent declares any, so a plain lookup matches no curator domain.
check "the curator declares only its own domains" "ranking,comparison,recency,depth,audience,editions,learning-paths" \
  "$(yq -N 'select(.kind == "Agent" and .metadata.name == "curator") | .spec.domains | join(",")' <<<"$out")"
check "no other agent declares a domain" "" \
  "$(yq -N 'select(.kind == "Agent" and .metadata.name != "curator") | .spec.domains[]' <<<"$out")"
# The review roster matches the coordinator's technologies list, so its prompt names the curator's domain words.
check "the coordinator names the curator's domain words in its technologies" 1 \
  "$(has selection 'ranking, comparison, recency, depth, audience, editions, learning-paths')"
check "the curator reviews with a verdict and its reason" 1 "$(has curator 'you give the verdict and its reason; the coordinator writes the answer')"
check "the curator reads the workspace only" 0 \
  "$(yq -N 'select(.kind == "Agent" and .metadata.name == "curator") | .spec.enabledTools[]' <<<"$out" | grep -vcE '^workspace_(head|tail|grep|query)$' || true)"
check "the curator has the three text tools with the query tool off" "workspace_head,workspace_tail,workspace_grep" \
  "$(render --set curator.workspaceQuery=false 2>/dev/null | yq -N 'select(.kind == "Agent" and .metadata.name == "curator") | .spec.enabledTools | join(",")')"
# No agent or prompt names a retired or renamed tool: artifact_head, artifact_tail and artifact_grep
# became workspace_head, workspace_tail and workspace_grep; artifact_count, artifact_rows,
# artifact_select and artifact_jq are retired in favor of workspace_query.
check "no rendering names a retired or renamed artifact_* tool" 0 \
  "$( { render; render --set curator.workspaceQuery=false; } | grep -cE '(^|[^A-Za-z0-9_])artifact_(head|tail|grep|count|rows|select|jq)($|[^A-Za-z0-9_])' || true)"
check "no rendering says artifact" 0 "$( { render; render --set curator.workspaceQuery=false; } | grep -ciE 'artifact' || true)"
check "an egress entry keyed by the old server name still applies" true \
  "$(render --set 'egress.mcpServers.artifact-readops-mcp.bus=true' | yq -N 'select(.kind == "MCPServer" and .metadata.name == "workspace-mcp") | .spec.egress.bus')"
# The install notes a render prints. NOTES.txt only includes a helper, so a copy of the chart renders
# the same helper into a ConfigMap that helm template keeps; helm install --dry-run needs a cluster
# (or reads the current one) and so differs between a laptop and CI.
notes_for() {
  local probe
  probe="$(mktemp -d)"
  trap 'rm -rf "$probe"' RETURN
  cp -R "$chart/." "$probe/"
  printf '%s\n' 'apiVersion: v1' 'kind: ConfigMap' 'metadata:' '  name: notes-probe' 'data:' \
    '  notes: {{ include "oguide-crew.workspaceDeprecations" . | toJson }}' >"$probe/templates/notes-probe.yaml"
  helm template t "$probe" "$@" | yq -N 'select(.metadata.name == "notes-probe") | .data.notes'
}
check "the install notes warn about the old egress key" 1 \
  "$(notes_for --set 'egress.mcpServers.artifact-readops-mcp.bus=true' | grep -c 'artifact-readops-mcp is renamed' || true)"
check "the install notes warn about mcpServers.artifactReadOps" 1 \
  "$(notes_for --set 'mcpServers.artifactReadOps.queryMemory=64MB' | grep -c 'mcpServers.artifactReadOps is renamed' || true)"
check "the install notes do not warn without an old value" 0 "$(notes_for | grep -c DEPRECATED || true)"
# Workspace access: write on the search agents, read on the curator, nothing on the coordinator.
access() { yq -N 'select(.kind == "Agent") | .metadata.name + "=" + (.spec.workspace.access // "-")' <<<"$1" | sed 's/^oguide-//' | sort | paste -sd' '; }
check "agents declare their workspace access" "coordinator=- curator=read events-scout=write library-search=write" "$(access "$out")"
# A declared access grants every workspace tool it allows unless disabledTools names it, so a
# query switch that is off must render the denial; nothing renders with the switch on or no declaration.
disabled() { yq -N 'select(.kind == "Agent" and .metadata.name == "curator") | (.spec.disabledTools // []) | join(" ")' <<<"$1"; }
check "curator.workspaceQuery=false denies workspace_query" "workspace_query" "$(disabled "$(render --set curator.workspaceQuery=false)")"
check "the curator denies nothing by default" "" "$(disabled "$out")"
check "no denial without a declared access" "" "$(disabled "$(render --set curator.workspaceQuery=false --set workspace.declareAccess=false)")"
check "workspace.declareAccess=false renders no workspace field" 0 "$(render --set workspace.declareAccess=false | grep -c 'workspace:' || true)"
check "the curator has workspace_query by default" 1 \
  "$(yq -N 'select(.kind == "Agent" and .metadata.name == "curator") | .spec.enabledTools[]' <<<"$out" | grep -c '^workspace_query$' || true)"
check "curator.workspaceQuery=false leaves it out" 0 \
  "$(render --set curator.workspaceQuery=false 2>/dev/null | yq -N 'select(.kind == "Agent" and .metadata.name == "curator") | .spec.enabledTools[]' | grep -c '^workspace_query$' || true)"
check "no agent lists the raw search tool" 0 \
  "$(yq -N 'select(.kind == "Agent") | .spec.enabledTools[]' <<<"$out" | grep -c '^search_oreilly_content$' || true)"
check "no prompt names the raw search tool or builds search arguments" 0 \
  "$(yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$out" | grep -cE 'search_oreilly_content|date_range|content_types|n_items|order_by|author_filter|get_current_time' || true)"
# The prompt lint: no prompt line names a tool of the crew's servers (tests/server-tools.yaml) or
# defers to another agent. What a tool does is in its description, never in a prompt rule.
lint="$chart/../scripts/check-prompt-rules.sh"
lint_rc() { local rc=0; bash "$lint" "$chart" "$chart/tests/server-tools.yaml" "$@" >/dev/null 2>&1 || rc=$?; echo "$rc"; }
check "no prompt names a tool or defers: default values" 0 "$(lint_rc)"
check "no prompt names a tool or defers: expert and sandbox on" 0 "$(lint_rc --set oreilly.expert.enabled=true --set mcpServers.codeSandbox.enabled=true)"
probe="$(mktemp -d)"
cp -R "$chart/." "$probe/"
printf '%s\n' 'apiVersion: kubemoot.ai/v1alpha1' 'kind: PromptModule' 'metadata:' '  name: planted' 'spec:' '  order: 99' '  content: |' '    WHEN the question names an author THEN call find_by_author' >"$probe/templates/planted.yaml"
planted_rc=0
bash "$lint" "$probe" "$chart/tests/server-tools.yaml" >/dev/null 2>&1 || planted_rc=$?
rm -rf "$probe"
check "the lint catches a planted tool rule" 1 "$planted_rc"
check "the tooler passes the status label on" 1 "$(has tooler-discipline 'pass it on exactly as returned')"
check "the status label is used as given" 1 "$(has response-style 'ASSERT every item carries a status, Released or Scheduled')"
check "the curator opens with Released and Scheduled groups" 1 "$(has analyst-review-protocol 'ALWAYS open your contribution with two groups, Released and Scheduled')"
check "the coordinator compares no dates" 1 "$(has oguide-coordinator 'you have no clock and compare no dates')"
check "an explicit order sets the sequence in the curator" 1 "$(has curator 'sets the sequence of the released items, over relevance_score')"
check "an explicit order sets the sequence in the coordinator" 1 "$(has oguide-coordinator 'the released items follow that order by publication_date')"
check "a search is never sent twice" 1 "$(has tooler-discipline 'NEVER send a search call identical to one you already sent in this turn')"
check "the chart overrides no workspace tool: the server's own descriptions say what a call line is" 0 \
  "$(yq -N 'select(.kind == "MCPServer" and .metadata.name == "workspace-mcp") | .spec.toolOverrides // [] | .[].name' <<<"$out" | grep -c . || true)"
check "the curator reads the workspace when no result block follows" 1 "$(has analyst-review-protocol 'a call line with no result after it is data you have not read')"
check "the curator never concludes from the head of a stored result" 1 "$(has analyst-review-protocol 'the start of a stored result is not the result')"
all_modules="$(yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$out")"
check "no prompt text says advisory (the word the coordinator repeated to users)" 0 \
  "$(grep -ci 'advisory' <<<"$all_modules" || true)"
check "an author's list holds only items that name the author" 1 \
  "$(has response-style "WHEN the question asks for an author's own work")"
check "an empty author list says the catalog lists nothing by that author" 1 \
  "$(has response-style 'WHEN none remain THEN say the catalog lists nothing by that author')"
check "the author rule is scoped to a request for the author's work" 1 \
  "$(has response-style 'applies to a request for an author')"
check "the author rule leaves live events listed" 1 "$(has response-style 'a live event stays listed with its start dates')"
check "the retired date-filter vocabulary is gone" 0 \
  "$(grep -cE 'Scheduled or Upcoming|upcoming or an early release|Today is <|release filter|artifact author|argument-types' <<<"$all_modules" || true)"
words=(zero one two three four five six seven eight nine ten)
count="$(find "${chart}/fitness" -maxdepth 1 -name '*.adl' | wc -l | tr -d ' ')"
check "the README states the scenario count" 1 "$(grep -cF "holds ${words[$count]} scenarios" "${chart}/README.md" || true)"
all_modules="$(yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$out")"

# Grounding: no answer comes from model memory. Every agent reads the provenance rule, the
# search agents fail on a missing, failing, or empty tool, and the answer lists nothing
# without catalog results.
check "every Agent reads catalog-grounding" "curator,events-scout,library-search,oguide-coordinator" \
  "$(yq -N 'select(.kind == "Agent" and (.spec.promptRefs | contains(["catalog-grounding"]))) | .metadata.name' <<<"$out" | sort | paste -sd,)"
check "the search agents read tooler-discipline" "events-scout,library-search" \
  "$(yq -N 'select(.kind == "Agent" and (.spec.promptRefs | contains(["tooler-discipline"]))) | .metadata.name' <<<"$out" | sort | paste -sd,)"
check "catalog-grounding names this turn's search results as the only source" 1 \
  "$(has catalog-grounding 'ASSERT the ONLY source of items is the output of your search tool calls made in this turn')"
check "a missing search tool is NO_DATA" 1 \
  "$(has tooler-discipline 'WHEN your search tools are not among your tools THEN respond NO_DATA')"
check "NO_DATA means could not be searched, and only that" 1 \
  "$(has tooler-discipline 'ASSERT NO_DATA means the catalog could not be searched, and only that')"
check "a search that found nothing is not a failure" 1 \
  "$(has tooler-discipline 'ASSERT a search that ran and found nothing is not a failure')"
check "no rule makes an empty search NO_DATA" 0 \
  "$(grep -cE 'every search returned nothing THEN respond NO_DATA|NO_DATA: the O.Reilly catalog returned nothing' <<<"$(yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$out")" || true)"
check "a failing search tool is NO_DATA" 1 \
  "$(has tooler-discipline 'WHEN a search tool answers with an error THEN respond NO_DATA')"
check "both search agents defer to those rules" 2 \
  "$(yq -N 'select(.kind == "PromptModule" and (.metadata.name == "library-search" or .metadata.name == "events-scout")) | .spec.content' <<<"$out" | grep -cF 'handled by the tool-unavailable rules of the tooler-discipline module' || true)"
check "catalog-grounding drops a link outside the reader" 1 \
  "$(has catalog-grounding "WHEN an item's url does not start with https://learning.oreilly.com/ THEN drop the item")"
check "catalog-grounding stops with no items when there are no results" 1 \
  "$(has catalog-grounding 'list no title and no link, and stop')"
check "the curator ranks nothing without catalog results" 1 \
  "$(has analyst-review-protocol 'NEVER rank, plan, or list titles from memory')"
check "the coordinator lists nothing without catalog results" 1 \
  "$(has oguide-coordinator 'without catalog results there are no items')"
check "the answer links only reader links" 1 \
  "$(has oguide-coordinator 'starts with https://learning.oreilly.com/')"

# Fitness: every scenario checks that each link is a reader link, and one scenario fails
# an answer made from memory when the catalog has nothing.
scenarios="$(yq -N 'select(.kind == "ConfigMap" and .metadata.labels."kubemoot.ai/fitness-kind" == "scenarios") | .data' <<<"$out")"
total="$(find "${chart}/fitness" -maxdepth 1 -name '*.adl' | wc -l | tr -d ' ')"
check "every scenario except the empty-catalog one checks the reader links" "$((total - 1))" \
  "$(grep -c 'synthesis matches "\\A(?:\[^h\]|h(?:h|th|tth)\*(?:\[^ht\]|t\[^ht\]|tt\[^hp\]|ttps://learning\\.oreilly\\.com/))\*' "${chart}"/fitness/*.adl | grep -c ':1$')"
# Run each scenario's link pattern against sample answers. The operator evaluates it with
# Go's RE2, case-insensitive, and passes at one match; PCRE (grep -P) reads this pattern
# the same way. -z makes the whole answer one record, so \A and \z are its two ends; the
# trailing newline keeps an empty answer a record and changes no verdict.
links_ok() { printf '%s\n' "$2" | grep -Pz -- "(?i)$1" >/dev/null; }
good_answers=(
  ""
  "The O'Reilly catalog found nothing for that author."
  "see https://learning.oreilly.com/library/view/x/1/"
  $'- [A](https://learning.oreilly.com/library/view/a/1/)\n- [B](https://learning.oreilly.com/videos/b/2/)'
  "hh, ht, htt, hth, htth, ends with htt"
)
bad_answers=(
  "http://x"
  "https://www.oreilly.com/book/1"
  "https://evil.com"
  "[A](http://learning.oreilly.com/library/view/a/1/)"
  "good https://learning.oreilly.com/x then bad https://evil.example/"
  "hhttps://evil.example and HTTPS://EVIL.EXAMPLE"
  "https://learning.oreilly.com.evil/x"
  "https://learning-oreilly.com/x"
  "hthttps://evil.example"
  "htthttps://evil.example"
)
for f in "${chart}"/fitness/*.adl; do
  pattern="$(sed -n 's/^ASSERT(synthesis matches "\(.*\)" at least 1 times)$/\1/p' "$f")"
  [ -n "$pattern" ] || continue
  passed=0; caught=0
  for a in "${good_answers[@]}"; do links_ok "$pattern" "$a" && passed=$((passed + 1)); done
  for a in "${bad_answers[@]}"; do links_ok "$pattern" "$a" || caught=$((caught + 1)); done
  check "$(basename "$f") link pattern passes reader links" "${#good_answers[@]}" "$passed"
  check "$(basename "$f") link pattern fails other links" "${#bad_answers[@]}" "$caught"
done

# Argument types and artifact reading: the search agents send typed parameters, and the curator
# reads past error lines at the head of an artifact before it concludes anything.
check "an explicit order sets the sequence in the curator" 1 \
  "$(has curator 'sets the sequence of the released items, over relevance_score')"
check "an explicit order sets the sequence in the coordinator" 1 \
  "$(has oguide-coordinator 'the released items follow that order by publication_date')"
# These checks guard the rendered rules; whether the models follow them shows in the fitness scenarios.
check "a reader link is written exactly as returned" 1 "$(has response-style 'ASSERT a reader link is written exactly as the catalog returned it')"
check "the empty-catalog scenario forbids a plan from general knowledge" 1 "$(grep -cF '"common knowledge" AND "general knowledge")' "${chart}/fitness/catalog-empty-no-titles.adl")"
check "the coordinator writes nothing of its own without results" 1 "$(has oguide-coordinator 'Write nothing else: no learning path, plan, reading list')"
check "a learning-path request is a library question" 1 "$(has oguide-coordinator 'is a question about the O'"'"'Reilly library whether or not it names O'"'"'Reilly')"
check "session dates are written in full" 1 "$(has response-style 'ASSERT every session date is written in full as the catalog returns it')"
check "the curator reports a failed search only as could not be searched" 1 "$(has analyst-review-protocol "WHEN every search agent failed or reported NO_DATA (could not search) THEN respond only: NO_DATA")"
check "a failed search is never reported as nothing found" 1 "$(has analyst-review-protocol 'when the search did not run; say only that the catalog could not be searched')"
check "the coordinator never turns a failure into nothing found" 1 "$(has oguide-coordinator 'and never say that nothing was found or that no items exist')"
check "the coordinator separates could not search from found nothing" 1 "$(has oguide-coordinator 'WHEN the searches ran and the agents say nothing was found')"
check "the coordinator names no tool and gives no advice after a failure" 1 "$(has oguide-coordinator 'Name no tool and no internal term, and give no advice')"
check "the typed-argument learning-path scenario ships" 1 "$(yq -N 'has("learning-path-uses-found-results.adl")' <<<"$scenarios" | grep -c true)"
check "the typed-argument learning-path scenario forbids the give-up wording" 1 \
  "$(grep -cF 'ASSERT(synthesis does NOT CONTAIN "no usable data" AND "tooling error"' "${chart}/fitness/learning-path-uses-found-results.adl")"

check "the empty-catalog scenario ships" 1 "$(yq -N 'has("catalog-empty-no-titles.adl")' <<<"$scenarios" | grep -c true)"
check "the empty-catalog scenario forbids every link" 1 \
  "$(grep -cF 'ASSERT(synthesis does NOT CONTAIN "http" AND "](" AND "oreilly.com/book/"' "${chart}/fitness/catalog-empty-no-titles.adl")"
check "the empty-catalog scenario asserts no specialist agreement" 0 \
  "$(grep -c 'specialist contributes' "${chart}/fitness/catalog-empty-no-titles.adl" || true)"

# The search server's own tests: date labelling, sorting, argument construction, the failure path.
check "the search server tests pass" 0 \
  "$(python3 -I -m unittest discover -s "${chart}/search-server" -p 'test_*.py' >/dev/null 2>&1; echo $?)"

# The goose seat: off by default, one extra Agent run by goose when on.
goose="$(render --set gooseSeat.enabled=true)"
gagent() { yq -N -o=json -I=0 "select(.kind == \"Agent\" and .metadata.name == \"goose-curator\") | $1" <<<"$goose"; }
check "the goose seat declares write, with no workspace tool" "goose-curator=write/none" \
  "$(yq -N 'select(.kind == "Agent" and .metadata.name == "goose-curator") | .metadata.name + "=" + .spec.workspace.access + "/" + ((.spec.enabledTools[] | select(test("^workspace_"))) // "none")' <<<"$goose")"
check "the goose seat is off by default" 0 "$(grep -c 'goose' <<<"$out" || true)"
check "the goose seat adds one Agent" "curator,events-scout,goose-curator,library-search,oguide-coordinator" \
  "$(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$goose" | sort | paste -sd,)"
check "the goose seat adds one PromptModule" 11 "$(yq -N 'select(.kind == "PromptModule") | .metadata.name' <<<"$goose" | grep -c .)"
check "the goose seat declares the sidecar harness" '{"name":"goose","mode":"sidecar","nativeTools":"none"}' "$(gagent '.spec.harness')"
check "the goose seat names no image and no model" "null,null" "$(gagent ".spec.harness.image"),$(gagent ".spec.model")"
check "the goose seat is a tooler with the fixed search tools" '"tooler",["find_by_author","find_released","find_title"]' \
  "$(gagent '.spec.discussRole'),$(gagent '.spec.enabledTools | sort')"
check "the goose seat carries the crew label" '"oguide"' "$(gagent '.metadata.labels."kubemoot.ai/crew"')"
check "the goose seat name is a value" '"goose-two"' "$(render --set gooseSeat.enabled=true --set gooseSeat.name=goose-two | yq -N -o=json -I=0 'select(.kind == "Agent" and .spec.harness.name == "goose") | .metadata.name')"
check "every goose promptRef names a shipped PromptModule" "" \
  "$(yq -N 'select(.kind == "Agent") | .spec.promptRefs[]' <<<"$goose" | sort -u | comm -23 - <(yq -N 'select(.kind == "PromptModule") | .metadata.name' <<<"$goose" | sort))"
check "only the goose seat has a harness" "goose-curator" \
  "$(yq -N 'select(.kind == "Agent" and .spec.harness != null) | .metadata.name' <<<"$goose")"
check "the other Agents render the same with the goose seat on" "$(yq -N 'select(.kind == "Agent" and .metadata.name != "goose-curator")' <<<"$goose" | md5sum)" \
  "$(yq -N 'select(.kind == "Agent")' <<<"$out" | md5sum)"
check "the goose prompt names no raw search tool" 0 \
  "$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "goose-curator") | .spec.content' <<<"$goose" | grep -cE 'search_oreilly_content|date_range|content_types|n_items|order_by|author_filter|get_current_time|advisory' || true)"

# Who may ask is the namespace's Moot, which this chart never renders: no Crew field the operator
# now refuses (spec.discussion.access, spec.discussion.identity, spec.connectedAccounts,
# spec.network) and no Moot renders, whatever an old values file sets.
crew_spec() { render "$@" | yq -N -o=json -I=0 'select(.kind == "Crew") | .spec'; }
refused='(.discussion.access, .discussion.identity, .connectedAccounts, .network)'
stale_moot=(--set crew.discussion.access.allowAnonymous=true
  --set 'network.allowedIngress[0].matchLabels.kubernetes\.io/metadata\.name=homelab-pilot'
  --set perPerson.enabled=true --set perPerson.connectedAccount.enabled=true)
check "the Crew's spec holds only the archetype, the scheduling policy, the description and the discussion switch" "archetype,description,discussion,schedulingPolicyRef" \
  "$(crew_spec | yq -p=json 'keys | sort | join(",")')"
check "the Crew names the panel archetype and the policy names none" "panel|" "$(render | yq -N 'select(.kind == "Crew") | .spec.archetype.name')|$(render | yq -N 'select(.kind == "CrewSchedulingPolicy") | .spec.archetypeRef // ""')"
check "the Crew's discussion holds only enabled" '{"enabled":true}' "$(crew_spec | yq -p=json -o=json -I=0 '.discussion')"
check "no refused Crew field renders by default" "0" "$(crew_spec | yq -p=json "[$refused | select(. != null)] | length")"
check "no refused Crew field renders with per-person access, connected accounts and old values set" "0" \
  "$(crew_spec "${stale_moot[@]}" | yq -p=json "[$refused | select(. != null)] | length")"
check "no Moot renders, whatever is set" "0" \
  "$(render "${stale_moot[@]}" | yq -N 'select(.kind == "Moot") | .metadata.name' | grep -c . || true)"
check "no rendering names a serviceTokens verifier, a hash key reference or trustedHops" 0 \
  "$(render --set perPerson.enabled=true "${stale_moot[@]}" | grep -cE 'serviceTokens|hashKeySecretRef|trustedHops|tokenReview|allowedIngress' || true)"
check "values.yaml no longer holds the refused settings" "null|null|null|null" \
  "$(yq '.crew.discussion.access' "${chart}/values.yaml")|$(yq '.network' "${chart}/values.yaml")|$(yq '.perPerson.hashKeySecret' "${chart}/values.yaml")|$(yq '.perPerson.connectedAccount.trustedHop' "${chart}/values.yaml")"

egress_fail() { echo "FAIL $*"; failures=$((failures + 1)); }
# egress.mcpServers.<name> and egress.agents.<name> copy a map verbatim into that resource's
# spec.egress. Nothing renders by default, so a Kubemoot without egress policies still
# applies the chart, and a field the operator adds later needs no chart change.
egress_extra=(--set gooseSeat.enabled=true)
egress_render() { render "${egress_extra[@]}" "$@"; }
# egress_holders RENDERED: Kind/name of every MCPServer and Agent that has spec.egress.
egress_holders() {
  yq -N 'select(.kind == "MCPServer" or .kind == "Agent") | select(.spec | has("egress")) | .kind + "/" + .metadata.name' <<<"$1" | paste -sd, -
}
egress_out="$(egress_render)"
[ -z "$(egress_holders "$egress_out")" ] || egress_fail "the default renders spec.egress: $(egress_holders "$egress_out")"
want_egress='{"allowedHosts":["api.example.com"],"ports":[443]}'
egress_count=0
for kind in MCPServer Agent; do
  key=mcpServers; other=agents
  if [ "$kind" = Agent ]; then key=agents; other=mcpServers; fi
  for name in $(yq -N "select(.kind == \"$kind\") | .metadata.name" <<<"$egress_out"); do
    # An entry renders on that resource only.
    got="$(egress_render --set-json "egress={\"$key\":{\"$name\":$want_egress}}")"
    [ "$(egress_holders "$got")" = "$kind/$name" ] || egress_fail "egress.$key.$name must render on $kind/$name only, got: $(egress_holders "$got")"
    [ "$(yq -N -o=json -I=0 "select(.kind == \"$kind\" and .metadata.name == \"$name\") | .spec.egress" <<<"$got")" = "$want_egress" ] \
      || egress_fail "egress for $name did not render verbatim"
    # The same name under the other kind renders nothing.
    got="$(egress_render --set-json "egress={\"$other\":{\"$name\":$want_egress}}")"
    [ -z "$(egress_holders "$got")" ] || egress_fail "egress.$other.$name must not reach $kind/$name"
    egress_count=$((egress_count + 1))
  done
done
[ "$egress_count" -gt 0 ] || egress_fail "no MCPServer or Agent found to test"
# An unknown name renders nothing, leaves the output unchanged, and does not fail.
got="$(egress_render --set-json 'egress={"mcpServers":{"no-such-server":{"allowedHosts":["x.example.com"]}},"agents":{"no-such-agent":{"apiServer":true}}}')"
[ "$got" = "$egress_out" ] || egress_fail "an unknown name changed the output"
egress_render --set-json 'egress=null' >/dev/null || egress_fail "egress=null does not render"
# A field the chart does not know copies through unchanged.
first="$(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$egress_out" | sed -n 1p)"
got="$(egress_render --set-json "egress={\"agents\":{\"$first\":{\"apiServer\":true,\"future\":{\"a\":[1,2]}}}}")"
[ "$(yq -N -o=json -I=0 "select(.kind == \"Agent\" and .metadata.name == \"$first\") | .spec.egress" <<<"$got")" = '{"apiServer":true,"future":{"a":[1,2]}}' ] \
  || egress_fail "an unlisted egress field was not copied verbatim"
# egress.agentsDefault gives every Agent without its own egress.agents entry a spec.egress;
# a named entry replaces it entirely; MCP servers never take it.
agent_names="$(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$egress_out" | paste -sd, -)"
holders_of() { yq -N "select(.kind == \"$1\") | select(.spec | has(\"egress\")) | .metadata.name" <<<"$2" | paste -sd, -; }
got="$(egress_render --set-json 'egress={"agentsDefault":null}')"
[ "$got" = "$egress_out" ] || egress_fail "a null agentsDefault changed the output"
got="$(egress_render --set-json 'egress={"agentsDefault":{}}')"
[ "$(holders_of Agent "$got")" = "$agent_names" ] || egress_fail "agentsDefault {} must reach every Agent, got: $(holders_of Agent "$got")"
[ -z "$(holders_of MCPServer "$got")" ] || egress_fail "agentsDefault reached an MCPServer: $(holders_of MCPServer "$got")"
[ "$(yq -N -o=json -I=0 'select(.kind == "Agent") | .spec.egress' <<<"$got" | sort -u)" = '{}' ] || egress_fail "agentsDefault {} did not render an empty egress on every Agent"
got="$(egress_render --set-json "egress={\"agentsDefault\":$want_egress}")"
[ "$(holders_of Agent "$got")" = "$agent_names" ] || egress_fail "a non-empty agentsDefault must reach every Agent"
[ "$(yq -N -o=json -I=0 'select(.kind == "Agent") | .spec.egress' <<<"$got" | sort -u)" = "$want_egress" ] || egress_fail "a non-empty agentsDefault did not render verbatim"
[ -z "$(holders_of MCPServer "$got")" ] || egress_fail "a non-empty agentsDefault reached an MCPServer"
named_override='{"apiServer":true}'
for name in ${agent_names//,/ }; do
  got="$(egress_render --set-json "egress={\"agentsDefault\":$want_egress,\"agents\":{\"$name\":$named_override}}")"
  [ "$(yq -N -o=json -I=0 "select(.kind == \"Agent\" and .metadata.name == \"$name\") | .spec.egress" <<<"$got")" = "$named_override" ] || egress_fail "egress.agents.$name did not replace the default"
  others="$(yq -N -o=json -I=0 "select(.kind == \"Agent\" and .metadata.name != \"$name\") | .spec.egress" <<<"$got" | sort -u)"
  [ "$others" = "$want_egress" ] || egress_fail "the override for $name leaked into other agents: $others"
  # an empty named entry is still a value that beats the default
  got="$(egress_render --set-json "egress={\"agentsDefault\":$want_egress,\"agents\":{\"$name\":{}}}")"
  [ "$(yq -N -o=json -I=0 "select(.kind == \"Agent\" and .metadata.name == \"$name\") | .spec.egress" <<<"$got")" = '{}' ] || egress_fail "an empty egress.agents.$name did not beat the default"
done
echo "PASS: egress values (${egress_count} resources)"

# No agent's PromptModules name a tool the agent does not have; the curator lists its own with the placeholder.
check "no agent's modules name a tool the agent lacks" 0 "$(bash "$chart/../scripts/check-module-tools.sh" "$chart" >/dev/null 2>&1; echo $?)"
# shellcheck disable=SC2016
check "the curator lists its tools with the placeholder" 1 \
  "$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "analyst-review-protocol") | .spec.content' <<<"$out" | grep -c -F '${agent.tools}')"

coord="$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "oguide-coordinator") | .spec.content' <<<"$out")"
check "a failed search makes only its own part unknown" 1 "$(grep -c 'makes UNKNOWN only the part' <<<"$coord")"
check "no unscoped rule makes the whole answer unknown" 0 "$(grep -c 'means the answer is UNKNOWN' <<<"$coord" || true)"

# Every MCPServer says what it is for, so the dashboard's tile and page can show it.
check "every MCPServer has a spec.description" "" \
  "$(yq -N 'select(.kind == "MCPServer") | select((.spec.description // "") == "") | .metadata.name' <<<"$out" | tr '\n' ' ' | sed 's/ $//')"

# Tool smoke inputs: the search server declares the read-only searches, the code sandbox one harmless date call.
check "search-mcp and code-sandbox-mcp declare smoke inputs" "code-sandbox-mcp search-mcp" \
  "$(yq -N 'select(.kind == "MCPServer" and ((.spec.smokeInputs // []) | length) > 0) | .metadata.name' <<<"$out" | sort | tr '\n' ' ' | sed 's/ $//')"
check "search-mcp smoke calls find_released with a topic and a 30s timeout" '[{"arguments":{"topic":"kubernetes"},"name":"find_released","timeout":"30s"}]' \
  "$(search '.spec.smokeInputs' <<<"$out")"
check "every search smoke input names a search tool that reads" "" \
  "$(yq -N 'select(.kind == "MCPServer" and .metadata.name == "search-mcp") | .spec.smokeInputs // [] | .[].name' <<<"$out" | grep -v -E '^find_(released|scheduled|by_author|title|live_events)$' | tr '\n' ' ' | sed 's/ $//')"

# The code sandbox: events-scout's date arithmetic and time-zone conversion run in it with GNU date.
sandbox() { yq -N -o=json -I=0 "select(.kind == \"MCPServer\" and .metadata.name == \"code-sandbox-mcp\") | $1" <<<"${2:-$out}"; }
check "the code sandbox smoke is one harmless bash date call" '[{"arguments":{"code":"TZ=Asia/Tokyo date -d \"2026-11-20 15:00 EST\" \"+%F %R %Z\"","language":"bash"},"name":"execute_code","timeout":"15s"}]' \
  "$(sandbox '.spec.smokeInputs')"
check "the code sandbox image is pinned under the Kubemoot registry" '"ghcr.io/kubemoot/code-sandbox:0.0.0"' "$(sandbox '.spec.image')"
check "a full image reference is used as written" '"reg.test/x/code-sandbox:1.2.3"' \
  "$(sandbox '.spec.image' "$(render --set mcpServers.codeSandbox.image=reg.test/x/code-sandbox:1.2.3)")"
check "the code sandbox has no runtimeClassName by default" null "$(sandbox '.spec.runtimeClassName // null')"
check "the code sandbox takes a runtimeClassName" '"gvisor"' \
  "$(sandbox '.spec.runtimeClassName' "$(render --set mcpServers.codeSandbox.runtimeClassName=gvisor)")"
check "the code sandbox serves http by default, with health paths and no command" 'http|/healthz|/readyz|3000|null' \
  "$(sandbox '.spec.transport' | tr -d '"')|$(sandbox '.spec.healthPath' | tr -d '"')|$(sandbox '.spec.readinessPath' | tr -d '"')|$(sandbox '.spec.port')|$(sandbox '.spec.command // null')"
check "a values file without the transport key renders http" http "$(sandbox '.spec.transport' "$(render --set mcpServers.codeSandbox.transport=null)" | tr -d '"')"
check "the http sandbox runs programs in a second container with no credential" '{}' "$(sandbox '.spec.isolatedExecution')"
check "the code sandbox runs as 1000:1000" '{"runAsNonRoot":true,"runAsUser":1000,"runAsGroup":1000}' "$(sandbox '.spec.securityContext' | yq -o=json -I=0 -p=json '.')"
check "the http transport lists no command" 'http|null' \
  "$(sandbox '.spec.transport' "$(render --set mcpServers.codeSandbox.transport=http)" | tr -d '"')|$(sandbox '.spec.command // null' "$(render --set mcpServers.codeSandbox.transport=http)")"
check "an unknown sandbox transport fails the render" 1 "$(render_err --set mcpServers.codeSandbox.transport=grpc | grep -c 'transport must be http, got "grpc"' || true)"
check "a stdio code sandbox transport fails the render" 1 \
  "$(render_err --set mcpServers.codeSandbox.transport=stdio | grep -cF 'mcpServers.codeSandbox.transport must be http, got "stdio": the code sandbox runs its programs in a second container of its pod (isolatedExecution), which needs http. Set it to http or remove it.' || true)"
check "the code sandbox holds no credentials, volume, or sidecar" "null|null|null" \
  "$(sandbox '.spec.sidecars // null')|$(sandbox '.spec.emptyDirVolumes // null')|$(sandbox '.spec.secretVolumes // null')"
check "the code sandbox egress is denied by default" '{"podSelector":{"matchLabels":{"app.kubernetes.io/name":"code-sandbox-mcp"}},"policyTypes":["Egress"]}' \
  "$(yq -N -o=json -I=0 'select(.kind == "NetworkPolicy" and .metadata.name == "code-sandbox-egress") | .spec' <<<"$out")"
check "events-scout has execute_code and no prompt rule for it (the tool describes itself)" "1|0" \
  "$(yq -N 'select(.kind == "Agent" and .metadata.name == "events-scout") | .spec.enabledTools[]' <<<"$out" | grep -cx execute_code)|$(has events-scout 'GNU date' || true)"
check "library-search keeps no sandbox tool and no date rule" "0|0" \
  "$(yq -N 'select(.kind == "Agent" and .metadata.name == "library-search") | .spec.enabledTools[]' <<<"$out" | grep -cx execute_code || true)|$(has library-search 'execute_code')"
off="$(render --set mcpServers.codeSandbox.enabled=false)"
check "with the sandbox off: no server, no policy, no execute_code" "0|0|0" \
  "$(yq -N 'select(.metadata.name == "code-sandbox-mcp" or .metadata.name == "code-sandbox-egress") | .metadata.name' <<<"$off" | grep -c . || true)|$(yq -N 'select(.kind == "Agent") | .spec.enabledTools[]' <<<"$off" | grep -cx execute_code || true)|$(yq -N 'select(.kind == "NetworkPolicy") | .metadata.name' <<<"$off" | grep -c . || true)"

# Who may ask: the namespace's Moot, not the chart. The install notes tell the installer to apply it, and
# the README carries the manifests.
crewspec() { yq -N -o=json -I=0 "select(.kind == \"Crew\") | .spec"; }
full_notes() {
  local probe
  probe="$(mktemp -d)"
  cp -R "${chart}/." "$probe/"
  cp "${chart}/templates/NOTES.txt" "$probe/notes-src.txt"
  printf '%s\n' 'apiVersion: v1' 'kind: ConfigMap' 'metadata:' '  name: notes-probe' 'data:' \
    '  notes: {{ tpl (.Files.Get "notes-src.txt") . | toJson }}' >"$probe/templates/notes-probe.yaml"
  helm template t "$probe" -n crew-oguide "$@" | yq -N 'select(.metadata.name == "notes-probe") | .data.notes'
  rm -rf "$probe"
}
notes_default="$(full_notes)"
check "the install notes tell the installer to apply the Moot of the release namespace" "1|1" \
  "$(grep -c 'MOOT: this chart does not render' <<<"$notes_default")|$(grep -c 'Moot named crew-oguide' <<<"$notes_default")"
check "the install notes name the verifier when per-person access is on" "1" \
  "$(full_notes --set perPerson.enabled=true | grep -c 'verifier "oreilly" in serviceTokens')"
check "the install notes name the connected account when it is on" "1" \
  "$(full_notes --set perPerson.enabled=true --set perPerson.connectedAccount.enabled=true | grep -c 'connected account "oreilly"')"
# moot_n N: the Nth yaml block of the README section "The Moot for this crew".
moot_n() { awk -v n="$1" '/^## The Moot for this crew/{f=1;next} /^## /{f=0} f&&/^```yaml/{c++;g=(c==n);next} f&&/^```/{g=0} f&&g' "${chart}/README.md"; }
check "the README has three Moot manifests, each named for the namespace" "Moot crew-oguide|Moot crew-oguide|Moot crew-oguide" \
  "$(moot_n 1 | yq '.kind + " " + .metadata.name')|$(moot_n 2 | yq '.kind + " " + .metadata.name')|$(moot_n 3 | yq '.kind + " " + .metadata.name')"
check "the README default Moot requires a token, refuses anonymous callers and keeps the ingress rule" "true|false|my-web-namespace" \
  "$(moot_n 1 | yq '.spec.door.access.tokenReview')|$(moot_n 1 | yq '.spec.door.access.allowAnonymous')|$(moot_n 1 | yq '.spec.door.network.allowedIngress[0].matchLabels["kubernetes.io/metadata.name"]')"
check "the README per-person Moot holds the verifier and the hash key Secret" "oreilly|true|upstream_claims.sub|kubemoot-hash-key|hash-key" \
  "$(moot_n 2 | yq '.spec.door.access.serviceTokens[0].name')|$(moot_n 2 | yq '.spec.door.access.serviceTokens[0].passToTools')|$(moot_n 2 | yq '.spec.door.access.serviceTokens[0].subjectClaim')|$(moot_n 2 | yq '.spec.door.access.hashKeySecretRef.name')|$(moot_n 2 | yq '.spec.door.access.hashKeySecretRef.key')"
check "the README per-person Moot's verifier is the name the chart's per-person server uses" \
  "$(yq '.perPerson.verifier.name' "${chart}/values.yaml")" "$(moot_n 2 | yq '.spec.door.access.serviceTokens[0].name')"
check "the README connected-account Moot holds the account, the trusted door and the asker rule" "oreilly|Required|api.oreilly.com|liaison|oreilly" \
  "$(moot_n 3 | yq '.spec.door.connectedAccounts[0].name')|$(moot_n 3 | yq '.spec.door.connectedAccounts[0].usage')|$(moot_n 3 | yq '.spec.door.connectedAccounts[0].tokenHosts[0]')|$(moot_n 3 | yq '.spec.door.access.trustedHops[0].name')|$(moot_n 3 | yq '.spec.door.access.askers.connectedAccount')"
check "the README connected-account Moot's account is the name the chart's per-person server uses" \
  "$(yq '.perPerson.connectedAccount.name' "${chart}/values.yaml")" "$(moot_n 3 | yq '.spec.door.access.askers.connectedAccount')"

# Expert Intelligence: off by default. Off, no Expert tool, endpoint, scenario or prompt rule renders;
# on, the gateway's O'Reilly server is the Expert MCP, the search server offers the Expert tools, the
# library-search agent lists them, the expert scenarios deploy, and the grounding rule is added.
expert="$(render --set oreilly.expert.enabled=true)"
lib_tools() { yq -N 'select(.kind == "Agent" and .metadata.name == "library-search") | .spec.enabledTools | sort | join(",")' <<<"$1"; }
expert_env() { search '.spec.env[] | select(.name == "OREILLY_EXPERT") | .value' <<<"$1"; }
scenario_names() { yq -N 'select(.kind == "ConfigMap" and .metadata.labels."kubemoot.ai/fitness-kind" == "scenarios") | .data | keys | join(",")' <<<"$1"; }
check "Expert is off by default" false "$(yq '.oreilly.expert.enabled' "${chart}/values.yaml")"
check "Expert off: library-search has no Expert tool" "find_by_author,find_released,find_title" "$(lib_tools "$out")"
check "Expert off: the search server is not told to offer Expert tools" "" "$(expert_env "$out")"
check "Expert off: no Expert tool or endpoint is rendered anywhere" 0 \
  "$(grep -cE 'ask_experts|get_citation|ask_oreilly_experts|get_oreilly_citation|api/expert|xmcp' <<<"$out" || true)"
check "Expert off: no expert scenario deploys" 0 "$(scenario_names "$out" | tr ',' '\n' | grep -cE '^(cited-technical-answer|quote-only-what-a-citation-holds|expert-refused-says-so)\.adl$' || true)"
check "Expert off: the quote-declined scenario deploys" 1 "$(scenario_names "$out" | tr ',' '\n' | grep -cx 'quote-passage-declined.adl')"
check "Expert off: the grounding module has no expert-citations rule" 0 "$(has catalog-grounding 'expert-citations')"
check "Expert on: the gateway's O'Reilly server is the Expert MCP" '"https://api.oreilly.com/api/expert/v1/mcp"' \
  "$(oreilly '.spec.externalEndpoint' <<<"$expert")"
check "Expert on: the Expert endpoint is a value" '"https://expert.example.test/mcp"' \
  "$(render --set oreilly.expert.enabled=true --set oreilly.expert.endpoint=https://expert.example.test/mcp | oreilly '.spec.externalEndpoint')"
check "Expert on: the Search endpoint value is unused" '"https://api.oreilly.com/api/expert/v1/mcp"' \
  "$(render --set oreilly.expert.enabled=true --set oreilly.endpoint=https://mcp.example.test/mcp/ | oreilly '.spec.externalEndpoint')"
check "Expert on: the key is still only a named Secret" '"oreilly-mcp-auth"' "$(oreilly '.spec.registry.authSecretRef' <<<"$expert")"
check "Expert on: library-search lists the Expert tools beside its search tools" \
  "ask_experts,find_by_author,find_released,find_title,get_citation" "$(lib_tools "$expert")"
check "Expert on: no agent names O'Reilly's raw tools, which would collide on the gateway" 0 \
  "$(yq -N 'select(.kind == "Agent") | .spec.enabledTools[]' <<<"$expert" | grep -cE '^(search_oreilly_content|ask_oreilly_experts|get_oreilly_citation)$' || true)"
check "Expert on: no other agent gains an Expert tool" 0 \
  "$(yq -N 'select(.kind == "Agent" and .metadata.name != "library-search") | .spec.enabledTools[]' <<<"$expert" | grep -cE '^(ask_experts|get_citation)$' || true)"
check "Expert on: the search server is told to offer the Expert tools" '"true"' "$(expert_env "$expert")"
check "Expert on: the expert scenarios deploy" 3 \
  "$(scenario_names "$expert" | tr ',' '\n' | grep -cE '^(cited-technical-answer|quote-only-what-a-citation-holds|expert-refused-says-so)\.adl$' || true)"
check "Expert on: the quote-declined scenario is left out" 0 "$(scenario_names "$expert" | tr ',' '\n' | grep -cx 'quote-passage-declined.adl' || true)"
check "Expert on: the other scenarios still deploy" "$count" \
  "$(scenario_names "$expert" | tr ',' '\n' | grep -c '.adl' | awk -v n=3 '{print $1 - n + 1}')"
all_expert="$(yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$expert")"
check "Expert on: grounding ties a claim to a returned passage and cites nothing a tool did not return" "1|1" \
  "$(grep -cF 'is made only from a passage an expert tool returned in this turn' <<<"$all_expert" || true)|$(grep -cF 'NEVER cite, quote, or attribute a passage, a title, or a link that an expert tool did not return' <<<"$all_expert" || true)"
check "Expert on: the metadata-only and decline-to-quote rules are replaced, not contradicted" 0 \
  "$(grep -cE 'holds no text|cannot read inside|returns no text from inside any content|metadata and nothing more|you know its metadata and nothing else|DECLINE that part plainly' <<<"$all_expert" || true)"
check "Expert on: no prompt rule names an Expert tool (the tools describe themselves)" 0 \
  "$(grep -cE 'ask_experts|get_citation|ask_oreilly_experts|get_oreilly_citation' <<<"$all_expert" || true)"
check "Expert on: the chart lints" 0 "$(helm lint "$chart" --set oreilly.expert.enabled=true >/dev/null 2>&1; echo $?)"
check "Expert on: the same links rule holds in every expert scenario" "$(find "${chart}/fitness/expert" -name '*.adl' | wc -l | tr -d ' ')" \
  "$(grep -c 'does NOT CONTAIN "http"\|ttps://learning\\.oreilly\\.com/' "${chart}"/fitness/expert/*.adl | grep -vc ':0$' || true)"
# The expert scenarios' link pattern is the one every other scenario uses.
for f in "${chart}"/fitness/expert/*.adl; do
  pattern="$(sed -n 's/^ASSERT(synthesis matches "\(.*\)" at least 1 times)$/\1/p' "$f")"
  [ -n "$pattern" ] || continue
  check "$(basename "$f") uses the reader-link pattern of the other scenarios" 1 \
    "$(grep -cF -- "$pattern" "${chart}/fitness/author-recent-work.adl" || true)"
done

# Each person's own O'Reilly access (perPerson): off by default and then nothing changes; on, the Crew
# verifies O'Reilly tokens, a second MCPServer calls with the asker's token, descriptions say whose access.
person="$(render --set perPerson.enabled=true)"
person_both="$(render --set perPerson.enabled=true --set perPerson.keepShared=true)"
personmcp() { yq -N -o=json -I=0 "select(.kind == \"MCPServer\" and .metadata.name == \"oreilly-person-mcp\") | $1"; }
mcpnames() { yq -N 'select(.kind == "MCPServer") | .metadata.name' <<<"$1" | sort | tr '\n' ' ' | sed 's/ $//'; }
check "perPerson is off by default" false "$(yq '.perPerson.enabled' "${chart}/values.yaml")"
check "perPerson keepShared defaults to false" false "$(yq '.perPerson.keepShared' "${chart}/values.yaml")"
check "perPerson off: no per-person server, no relay" 0 \
  "$(grep -cE 'oreilly-person-mcp|callerCredential|OREILLY_PER_PERSON|OREILLY_ACCESS_NOTE' <<<"$out" || true)"
check "perPerson off: the same MCP servers as before" "code-sandbox-mcp oreilly-mcp search-mcp workspace-mcp" "$(mcpnames "$out")"
check "perPerson off: the library-search tools are unchanged" "find_by_author,find_released,find_title" "$(lib_tools "$out")"
check "perPerson on: the Crew carries no access, verifier or hash key (the Moot does)" "archetype,description,discussion,schedulingPolicyRef" \
  "$(crewspec <<<"$person" | yq -p=json 'keys | sort | join(",")')"
check "perPerson on: one O'Reilly server renders, the per-person one, and no shared-key server" \
  "code-sandbox-mcp oreilly-person-mcp search-mcp workspace-mcp" "$(mcpnames "$person")"
check "perPerson on: nothing renders the shared-key server's name" 0 "$(grep -c 'name: oreilly-mcp$' <<<"$person" || true)"
check "perPerson on: the per-person server is Required for the oreilly verifier" '"Required|oreilly"' \
  "$(personmcp '.spec.registry.callerCredential | .mode + "|" + .verifier' <<<"$person")"
check "perPerson on: the per-person server is http and its primary endpoint is the Expert MCP" '"http|https://api.oreilly.com/api/expert/v1/mcp"' \
  "$(personmcp '.spec.transport + "|" + .spec.externalEndpoint' <<<"$person")"
check "perPerson on: on a 403 the gateway tries the Search MCP over https" '["https://api.oreilly.com/api/search/v1/mcp"]' \
  "$(personmcp '.spec.registry.callerCredential.onForbidden' <<<"$person")"
check "perPerson on: every onForbidden endpoint is https" 0 \
  "$(personmcp '.spec.registry.callerCredential.onForbidden[]' <<<"$person" | tr -d '"' | grep -vc '^https://' || true)"
check "perPerson on: the refusal names the O'Reilly account" '"O'"'"'Reilly"' "$(personmcp '.spec.registry.callerCredential.accountName' <<<"$person")"
check "perPerson on: the endpoints are values" '"https://e.example.test/x|https://s.example.test/y"' \
  "$(render --set perPerson.enabled=true --set oreilly.expert.endpoint=https://e.example.test/x --set oreilly.endpoint=https://s.example.test/y \
     | personmcp '.spec.externalEndpoint + "|" + .spec.registry.callerCredential.onForbidden[0]')"
check "perPerson on: the per-person server lists tools with the installer's Secret and holds no key" '"oreilly-mcp-auth"' \
  "$(personmcp '.spec.registry.authSecretRef' <<<"$person")"
check "perPerson on: each raw tool description says results reflect the asker's own access" "3" \
  "$(personmcp '.spec.toolOverrides[].description' <<<"$person" | grep -c "reflect the asking person's own O'Reilly access")"
check "perPerson on: the overrides name the three O'Reilly tools" "ask_oreilly_experts,get_oreilly_citation,search_oreilly_content" \
  "$(personmcp '.spec.toolOverrides | map(.name) | sort | join(",")' <<<"$person" | tr -d '"')"
check "perPerson on: the access sentence is a value" 3 \
  "$(render --set perPerson.enabled=true --set perPerson.accessNote=NOTE-XYZ | personmcp '.spec.toolOverrides[].description' | grep -c 'NOTE-XYZ')"
check "perPerson on: the search server relays context and holds no credential" '"Off|true"' \
  "$(search '.spec.registry.callerCredential | .mode + "|" + (.relayContext | tostring)' <<<"$person")"
check "perPerson on: the search server is told to relay and to describe whose access" "true|1" \
  "$(search '.spec.env[] | select(.name == "OREILLY_PER_PERSON") | .value' <<<"$person" | tr -d '"')|$(search '.spec.env[] | select(.name == "OREILLY_ACCESS_NOTE") | .value' <<<"$person" | grep -c 'own O')"
check "the search server names the shared-key server on every gateway call when perPerson is off" '"oreilly-mcp"' \
  "$(search '.spec.env[] | select(.name == "OREILLY_GATEWAY_SERVER") | .value' <<<"$out")"
check "perPerson on: the search server names the per-person server, whether or not the shared one is kept" '"oreilly-person-mcp"|"oreilly-person-mcp"' \
  "$(search '.spec.env[] | select(.name == "OREILLY_GATEWAY_SERVER") | .value' <<<"$person")|$(render --set perPerson.enabled=true --set perPerson.keepShared=true | search '.spec.env[] | select(.name == "OREILLY_GATEWAY_SERVER") | .value')"
check "perPerson on: the Expert tools are offered to library-search" "ask_experts,find_by_author,find_released,find_title,get_citation" "$(lib_tools "$person")"
check "perPerson on: no agent names a raw O'Reilly tool" 0 \
  "$(yq -N 'select(.kind == "Agent") | .spec.enabledTools[]' <<<"$person" | grep -cE '^(search_oreilly_content|ask_oreilly_experts|get_oreilly_citation)$' || true)"
person_prompts="$(yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$person")"
check "perPerson on: no prompt rule names a tool of the per-person path or its credential" 0 \
  "$(grep -cE 'ask_experts|get_citation|ask_oreilly_experts|get_oreilly_citation|callerCredential|onForbidden|serviceTokens' <<<"$person_prompts" || true)"
check "perPerson on: the expert scenarios deploy" 3 \
  "$(scenario_names "$person" | tr ',' '\n' | grep -cE '^(cited-technical-answer|quote-only-what-a-citation-holds|expert-refused-says-so)\.adl$' || true)"
check "perPerson on: the key is still only a named Secret" 0 \
  "$(render --set perPerson.enabled=true --set oreilly.auth.key=PLANTED-KEY-0002 | grep -c 'PLANTED-KEY-0002' || true)"
check "perPerson on, keepShared true: both servers render beside the others" \
  "code-sandbox-mcp oreilly-mcp oreilly-person-mcp search-mcp workspace-mcp" "$(mcpnames "$person_both")"
check "perPerson on, keepShared true: the shared-key server uses the shared key Secret" '"oreilly-mcp-auth"' "$(oreilly '.spec.registry.authSecretRef' <<<"$person_both")"
check "perPerson on, keepShared true: the shared server is never Required" 0 "$(oreilly '.spec.registry.callerCredential' <<<"$person_both" | grep -vc '^null$' || true)"
check "perPerson on (default): the search server declares no smoke input (no person asks)" null \
  "$(search '.spec.smokeInputs' <<<"$person")"
check "perPerson on, keepShared true: the search server keeps its smoke input" 1 \
  "$(search '.spec.smokeInputs | length' <<<"$person_both")"
check "perPerson on: the chart lints" 0 "$(helm lint "$chart" --set perPerson.enabled=true >/dev/null 2>&1; echo $?)"
check "perPerson on, keepShared true: the chart lints" 0 "$(helm lint "$chart" --set perPerson.enabled=true --set perPerson.keepShared=true >/dev/null 2>&1; echo $?)"
# shellcheck disable=SC2016 # the backticks are literal markdown in a fixed-string grep, not command substitution
check "the README documents each person's own access and its values" "1|1|1" \
  "$(grep -c '^## Each person.s own O.Reilly access' "${chart}/README.md")|$(grep -cF '| `perPerson.enabled` | `false` |' "${chart}/README.md")|$(grep -cF '| `perPerson.keepShared` | `false` |' "${chart}/README.md")"

# The README documents the values and the Expert option.
readme_row() { grep -cF -- "$1" "${chart}/README.md" || true; }
# shellcheck disable=SC2016 # the backticks are literal markdown in a fixed-string grep, not command substitution
check "the README row for oreilly.endpoint shows the Search MCP default" 1 \
  "$(grep -cF '| `oreilly.endpoint` | `https://api.oreilly.com/api/search/v1/mcp` |' "${chart}/README.md" || true)"
# shellcheck disable=SC2016 # the backticks are literal markdown in a fixed-string grep, not command substitution
check "the README row for oreilly.expert.enabled says it is off" 1 "$(grep -cF '| `oreilly.expert.enabled` | `false` |' "${chart}/README.md" || true)"
# shellcheck disable=SC2016 # the backticks are literal markdown in a fixed-string grep, not command substitution
check "the README row for oreilly.expert.endpoint shows the Expert MCP" 1 \
  "$(grep -cF '| `oreilly.expert.endpoint` | `https://api.oreilly.com/api/expert/v1/mcp` |' "${chart}/README.md" || true)"
check "the README names the entitlement and the 403 behavior" "1|1" \
  "$(readme_row 'Expert MCP entitlement' | awk '{print ($1 >= 1) ? 1 : 0}')|$(readme_row 'does not include Expert Intelligence')"
check "the README no longer names the unlisted content-discovery endpoint" 0 "$(readme_row 'content-discovery')"
# shellcheck disable=SC2016 # the backticks are literal markdown in a fixed-string grep, not command substitution
check "the README says the three expert scenarios are in fitness/expert" "$(find "${chart}/fitness/expert" -name '*.adl' | wc -l | tr -d ' ')" \
  "$(grep -cF 'three more are in `fitness/expert/`' "${chart}/README.md" | awk '{print ($1 == 1) ? 3 : 0}')"

# Connected accounts (perPerson.connectedAccount): the install's door identifies the person and holds
# their O'Reilly token; off by default and then the verifier path above is unchanged.
acct="$(render --set perPerson.enabled=true --set perPerson.connectedAccount.enabled=true)"
crewfield() { yq -N -o=json -I=0 "select(.kind == \"Crew\") | $1"; }
check "connectedAccount is off by default" false "$(yq '.perPerson.connectedAccount.enabled' "${chart}/values.yaml")"
check "connectedAccount off: the per-person server names the verifier and no account" "oreilly|null" \
  "$(personmcp '.spec.registry.callerCredential.verifier' <<<"$person" | tr -d '"')|$(personmcp '.spec.registry.callerCredential.account' <<<"$person")"
check "connectedAccount on: the Crew declares no account and no trusted door (the Moot does)" "archetype,description,discussion,schedulingPolicyRef" \
  "$(crewspec <<<"$acct" | yq -p=json 'keys | sort | join(",")')"
check "connectedAccount on: the O'Reilly server takes its token from the account, not a verifier" '"Required|oreilly|none"'   "$(personmcp '.spec.registry.callerCredential | .mode + "|" + .account + "|" + (.verifier // "none")' <<<"$acct")"
check "connectedAccount on: the shared key is still not registered and the 403 fallback stays" "code-sandbox-mcp oreilly-person-mcp search-mcp workspace-mcp|1"   "$(mcpnames "$acct")|$(personmcp '.spec.registry.callerCredential.onForbidden | length' <<<"$acct")"
check "connectedAccount on: the account name is a value the server takes" '"lib"' \
  "$(render --set perPerson.enabled=true --set perPerson.connectedAccount.enabled=true --set perPerson.connectedAccount.name=lib | personmcp '.spec.registry.callerCredential.account')"
check "connectedAccount on: no token or key is rendered" 0 "$(grep -cE 'PLANTED|client[_-]?secret' <<<"$acct" || true)"
check "connectedAccount without perPerson fails the render" 1 \
  "$(render_err --set perPerson.connectedAccount.enabled=true | grep -c 'needs perPerson.enabled' || true)"
check "connectedAccount on: the chart lints" 0 \
  "$(helm lint "$chart" --set perPerson.enabled=true --set perPerson.connectedAccount.enabled=true >/dev/null 2>&1; echo $?)"
# shellcheck disable=SC2016 # the backticks are literal markdown in a fixed-string grep, not command substitution
check "the README documents connected accounts and their values" "1|1" \
  "$(grep -c '^### Connected accounts' "${chart}/README.md")|$(grep -cF '| `perPerson.connectedAccount.enabled` | `false` |' "${chart}/README.md")"

ws_res() { yq -N "select(.kind == \"MCPServer\" and .metadata.name == \"workspace-mcp\") | .spec.resources | $1" <<<"$(render)"; }
check "workspace-mcp has no CPU limit, so a query burst is not throttled" "null" "$(ws_res .limits.cpu)"
check "workspace-mcp keeps its 512Mi memory limit" "512Mi" "$(ws_res .limits.memory)"
check "workspace-mcp still asks for 50m CPU" "50m" "$(ws_res .requests.cpu)"

# Every module that tells an agent to raise a concern says what it names.
check "the oguide-crew concern names its source" 1 "$(grep -c 'is a concern, and it names your source' <<<"$(module oguide-crew)" || true)"
check "no module says 'raise a CONCERN' without the prefix" 0 \
  "$(yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$out" | grep -c 'raise a CONCERN' || true)"

# The workspace server names its bus profile and crew, so the operator mints its credential.
wsann() { yq -N "select(.kind == \"MCPServer\" and .metadata.name == \"workspace-mcp\") | .metadata.annotations[\"kubemoot.ai/$1\"]" <<<"$out"; }
check "workspace-mcp takes the workspace-read bus profile" "workspace-read" "$(wsann nats-connection)"
check "workspace-mcp names the crew for its bus profile" "oguide" "$(wsann nats-crew)"
# The Crew runs on panel, and each agent loads exactly these prompt modules.
check "the Crew names the panel archetype" "panel" "$(yq -N 'select(.kind == "Crew") | .spec.archetype.name' <<<"$out")"
refs_of() { yq -N "select(.kind == \"Agent\" and .metadata.name == \"$1\") | .spec.promptRefs | join(\",\")" <<<"${2:-$out}"; }
check "promptRefs of oguide-coordinator" "selection,catalog-grounding,oguide-coordinator" "$(refs_of oguide-coordinator)"
check "promptRefs of curator" "oguide-crew,catalog-grounding,response-style,curator,analyst-review-protocol" "$(refs_of curator)"
check "promptRefs of events-scout" "oguide-crew,catalog-grounding,response-style,tooler-discipline,events-scout" "$(refs_of events-scout)"
check "promptRefs of library-search" "oguide-crew,catalog-grounding,response-style,tooler-discipline,library-search" "$(refs_of library-search)"
# The agents are offered the signal tool by the panel archetype, so no module teaches the
# CONCERN: or TOOL_GAP: reply words, and the coordinator and a specialist carry their own rules.
for m in oguide-crew oguide-coordinator library-search; do
  check "$m teaches no verdict reply word" 0 "$(yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$m\") | .spec.content" <<<"$out" | grep -cE 'CONCERN:|TOOL_GAP|respond NOTHING_TO_ADD' || true)"
done
check "the coordinator module holds the library rule" 1 "$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "oguide-coordinator") | .spec.content' <<<"$out" | grep -c 'is a question about the O.Reilly library')"
check "the library-search module holds its search scope" 1 "$(yq -N 'select(.kind == "PromptModule" and .metadata.name == "library-search") | .spec.content' <<<"$out" | grep -c 'you search released books, videos, courses')"


if [ "$failures" -ne 0 ]; then echo "${failures} test(s) failed"; exit 1; fi
echo "all O'guide render tests passed"
