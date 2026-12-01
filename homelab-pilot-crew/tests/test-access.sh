#!/usr/bin/env bash
# Render tests for who may ask the crew: crew.discussion.access becomes the Crew's
# spec.discussion.access as given; the default is tokenReview true, and allowAnonymous true
# renders only when set. Needs helm and yq.
# Run from anywhere: homelab-pilot-crew/tests/test-access.sh
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

crew_access() { render "$@" | yq -N -o=json -I=0 'select(.kind == "Crew") | .spec.discussion.access'; }

check "access is explicit by default" '{"tokenReview":true}' "$(crew_access)"
check "allowAnonymous true renders when set" '{"allowAnonymous":true,"tokenReview":true}' \
  "$(crew_access --set crew.discussion.access.allowAnonymous=true)"
check "access renders as given" '{"allowAnonymous":false,"tokenReview":true}' \
  "$(crew_access --set crew.discussion.access.tokenReview=true --set crew.discussion.access.allowAnonymous=false)"
check "discussion stays enabled with access set" "true" \
  "$(render --set crew.discussion.access.tokenReview=true | yq -N 'select(.kind == "Crew") | .spec.discussion.enabled')"

[ "$failures" = 0 ] || exit 1
echo "all passed"
