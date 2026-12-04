#!/usr/bin/env bash
# Render tests for the bus access of the pilot crew's MCP servers: each server that dials NATS names
# its profile and its crew in annotations, so the operator mints it a credential (an anonymous
# connection is refused). The workspace server and the scheduling server hold it in their own
# container; the code sandbox holds none and only its workspace-access sidecar does. Needs helm and yq.
# Run from anywhere: homelab-pilot-crew/tests/test-bus-access.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

out="$(render "${all_on[@]}")"
ann() { yq -N "select(.kind == \"MCPServer\" and .metadata.name == \"$1\") | .metadata.annotations[\"kubemoot.ai/$2\"]" <<<"$out"; }

check "workspace-mcp takes the workspace-read profile" "workspace-read" "$(ann workspace-mcp nats-connection)"
check "scheduling-mcp takes the scheduled profile" "scheduled" "$(ann scheduling-mcp nats-connection)"
check "code-sandbox-mcp takes the materializer profile" "materializer" "$(ann code-sandbox-mcp nats-connection)"
check "only the workspace-access sidecar of the sandbox holds it" "workspace-access" "$(ann code-sandbox-mcp nats-containers)"
for server in workspace-mcp scheduling-mcp code-sandbox-mcp; do
  check "$server names the crew" "homelab-pilot" "$(ann "$server" nats-crew)"
done
out="$(render "${all_on[@]}" --set crew.name=other)"
check "the crew follows crew.name" "other" "$(ann workspace-mcp nats-crew)"

[ "$failures" = 0 ] || exit 1
echo "all passed"
