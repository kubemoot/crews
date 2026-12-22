#!/usr/bin/env bash
# No crew chart points a workspace reader at the shared kubemoot_workspace bucket. Each crew's
# NATS user may read only its own bucket, kubemoot_workspace_<crew>, which workspace-access uses
# when WORKSPACE_BUCKET is unset; the shared name is refused with a permissions violation, and
# every read of the workspace (the code sandbox's materializer, workspace queries) then fails.
# Needs helm and yq. Run from anywhere: tests/test-workspace-bucket.sh   (exit 0 = all passed)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
command -v helm >/dev/null || { echo "helm is required"; exit 1; }
command -v yq >/dev/null || { echo "yq is required"; exit 1; }

shared='kubemoot_workspace'
failures=0

# bucket_values prints the value of every WORKSPACE_BUCKET variable in rendered manifests,
# wherever the env entry sits and however its value is quoted.
bucket_values() {
  yq ea '.. | select(tag == "!!map" and .name == "WORKSPACE_BUCKET") | .value // ""' -
}

for crew in oguide-crew coach-crew chat-crew docs-review-crew kubemoot-fitness-crew homelab-pilot-crew homelab-shell-crew; do
  out="$(helm template t "$root/$crew" -n x --set ragSources.enabled=false)"
  bad="$(bucket_values <<<"$out" | grep -cx "$shared" || true)"
  if [ "$bad" -gt 0 ]; then
    echo "FAIL $crew points $bad workspace reader(s) at the shared $shared bucket"; failures=$((failures + 1))
  else
    echo "ok   $crew reads only its own workspace bucket"
  fi
done

# The sources name it nowhere either (a template that renders only under other values).
if grep -rqE "value: *[\"']?${shared}[\"']? *$" "$root"/*-crew/templates "$root"/*-crew/values.yaml; then
  echo "FAIL a crew chart source sets the shared $shared bucket"; failures=$((failures + 1))
else
  echo "ok   no crew chart source sets the shared $shared bucket"
fi

if [ "$failures" -eq 0 ]; then echo "all passed"; else echo "$failures failed"; exit 1; fi
