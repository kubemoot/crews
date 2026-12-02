#!/usr/bin/env bash
# Render tests for who may ask the crew: the namespace's Moot decides, so the chart renders no
# Moot and no refused Crew field (spec.discussion.access, identity, spec.connectedAccounts,
# spec.network), the install notes tell the installer to apply the Moot, and the README carries
# the Moot manifest. Needs helm and yq.
# Run from anywhere: homelab-pilot-crew/tests/test-access.sh
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

crew() { render "$@" | yq -N -o=json -I=0 'select(.kind == "Crew") | .spec'; }
refused='(.discussion.access, .discussion.identity, .connectedAccounts, .network)'

check "the Crew renders" '"homelab-pilot"' "$(render | yq -N -o=json -I=0 'select(.kind == "Crew") | .metadata.name')"
check "discussion stays enabled and is the only discussion field" '{"enabled":true}' \
  "$(crew | yq -o=json -I=0 '.discussion')"
check "no refused Crew field renders" "0" \
  "$(crew | yq -p=json "[$refused | select(. != null)] | length")"
# Old values that fed the refused fields no longer render, even when an old values file sets them.
stale() { crew --set crew.discussion.access.allowAnonymous=true \
  --set 'network.allowedIngress[0].matchLabels.kubernetes\.io/metadata\.name=x' "$@"; }
check "stale access and network values render nothing" "0" \
  "$(stale | yq -p=json "[$refused | select(. != null)] | length")"
check "the chart renders no Moot" "0" \
  "$(render --set crew.discussion.access.allowAnonymous=true | yq -N 'select(.kind == "Moot") | .metadata.name' | grep -c . || true)"
check "values.yaml no longer holds access or network" "null|null" \
  "$(yq '.crew.discussion.access' "$chart/values.yaml")|$(yq '.network' "$chart/values.yaml")"

n="$(notes_full -n crew-homelab-pilot)"
check "the install notes tell the installer to apply the Moot" "yes|yes" \
  "$(has "$n" 'MOOT: this chart does not render')|$(has "$n" 'crew-homelab-pilot/moot')"
check "the tenant and the default render print the Moot note" "yes|yes" \
  "$(has "$(notes_full --set rbac.render=namespaced)" 'MOOT:')|$(has "$(notes_full)" 'MOOT:')"
check "the notes point at the Moot, and no Crew value tells who may ask" "no|yes" \
  "$(has "$n" 'set crew.discussion.access')|$(has "$n" 'spec.door.access')"

# README: the Moot manifest an installer applies.
readme="$(cat "$chart/README.md")"
check "the README has the Moot section" "yes" "$(has "$readme" '## The Moot for this crew')"
moot="$(awk '/^## The Moot for this crew/{f=1} f&&/^```yaml/{g=1;next} g&&/^```/{exit} g' "$chart/README.md")"
check "the README Moot manifest is a Moot named moot" "Moot|moot" \
  "$(yq '.kind' <<<"$moot")|$(yq '.metadata.name' <<<"$moot")"
check "the README Moot requires a token and refuses anonymous callers" "true|false" \
  "$(yq '.spec.door.access.tokenReview' <<<"$moot")|$(yq '.spec.door.access.allowAnonymous' <<<"$moot")"
check "the README Moot keeps the ingress rule" "homelab-pilot" \
  "$(yq '.spec.door.network.allowedIngress[0].matchLabels["kubernetes.io/metadata.name"]' <<<"$moot")"
check "the chart lints" 0 "$(helm lint "$chart" --set ragSources.enabled=false --set vectorStore.host=db.test >/dev/null 2>&1; echo $?)"

[ "$failures" = 0 ] || exit 1
echo "all passed"
