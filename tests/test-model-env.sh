#!/usr/bin/env bash
# No crew chart sets the engine-native Quarkus Ollama variables: the agent runtime reads the
# model endpoint, model and timeout under their Kubemoot names (KUBEMOOT_MODEL_*). Needs helm.
# Run from anywhere: tests/test-model-env.sh   (exit 0 = all passed)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
command -v helm >/dev/null || { echo "helm is required"; exit 1; }

failures=0
for crew in oguide-crew coach-crew chat-crew docs-review-crew kubemoot-fitness-crew homelab-pilot-crew homelab-shell-crew; do
  out="$(helm template t "$root/$crew" -n x --set ragSources.enabled=false)"
  if grep -qi 'QUARKUS_LANGCHAIN4J_OLLAMA' <<<"$out"; then
    echo "FAIL $crew renders a QUARKUS_LANGCHAIN4J_OLLAMA variable"; failures=$((failures + 1))
  else
    echo "ok   $crew renders no QUARKUS_LANGCHAIN4J_OLLAMA variable"
  fi
  if ! grep -q 'name: KUBEMOOT_MODEL_TIMEOUT' <<<"$out"; then
    echo "FAIL $crew sets no KUBEMOOT_MODEL_TIMEOUT"; failures=$((failures + 1))
  else
    echo "ok   $crew sets KUBEMOOT_MODEL_TIMEOUT"
  fi
done

# The sources hold none either (a template that renders only under other values).
if grep -rqi 'QUARKUS_LANGCHAIN4J_OLLAMA' "$root"/*-crew/templates "$root"/*-crew/values.yaml; then
  echo "FAIL a crew chart source names QUARKUS_LANGCHAIN4J_OLLAMA"; failures=$((failures + 1))
else
  echo "ok   no crew chart source names QUARKUS_LANGCHAIN4J_OLLAMA"
fi

if [ "$failures" -eq 0 ]; then echo "all passed"; else echo "$failures failed"; exit 1; fi
