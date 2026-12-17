#!/usr/bin/env bash
# For one crew chart: the claims switch (Kubemoot's spec.claims.sourced) is a value, off by
# default, and turning it on only adds. Claims that point to their sources are checked by the
# Kubemoot runtime; the crew's part is one idea in its agents' declared role (claim only what you
# examined, name what you examined, read a claim's mark, state an unsupported one as a gap) and
# the Crew field that turns the runtime's check on. Off, the prompts and the Crew are what they
# were before the switch existed, so the render has none of the new text and no claims field.
#
# Usage: scripts/check-claims-switch.sh CHART_DIR [helm args...]
# Checks, for a render with claims.sourced unset (the default), false and true:
#   - the default render and the claims.sourced=false render are the same bytes;
#   - off, the Crew has no spec.claims; on, it has spec.claims.sourced: true;
#   - on only adds: no line of the off render is removed or changed, every added line is the
#     Crew's two lines or a prompt line (ASSERT, NEVER, ALWAYS) that names a claim, a source or a
#     reference;
#   - every agent role that should carry the idea gains at least one prompt line: CLAIMS_ROLES names
#     the PromptModules (space separated), and each must gain a line. It is required, so a chart
#     cannot pass by adding every line to one module.
# Exit 0 = all hold; 1 = one fails (printed as FAIL lines); 2 = the render failed. Needs helm and yq.
set -euo pipefail
chart="$1"
shift
roles="${CLAIMS_ROLES:?set CLAIMS_ROLES to the PromptModules that carry the idea}"
fail=0
no() { echo "FAIL $*" >&2; fail=1; }

strip="$(dirname "$0")/strip-prompt-frontmatter.sh"
default="$(helm template t "$chart" "$@" | "$strip")" || { echo "the chart did not render" >&2; exit 2; }
off="$(helm template t "$chart" "$@" --set claims.sourced=false | "$strip")" || { echo "the chart did not render" >&2; exit 2; }
on="$(helm template t "$chart" "$@" --set claims.sourced=true | "$strip")" || { echo "the chart did not render with claims on" >&2; exit 2; }

[ "$default" = "$off" ] || no "the default render differs from claims.sourced=false: the switch must default to off"
crew_claims() { yq -N 'select(.kind == "Crew") | .spec.claims.sourced // "unset"' <<<"$1" | grep . || echo none; }
[ "$(crew_claims "$off")" = unset ] || no "off: the Crew has spec.claims ($(crew_claims "$off"))"
[ "$(crew_claims "$on")" = true ] || no "on: the Crew does not set spec.claims.sourced to true ($(crew_claims "$on"))"

delta="$(diff <(printf '%s\n' "$off") <(printf '%s\n' "$on") || true)"
removed="$(grep -E '^< ' <<<"$delta" || true)"
[ -z "$removed" ] || no "turning claims on removes or changes a line of the render: $(head -3 <<<"$removed" | tr '\n' '|')"
added="$(sed -n 's/^> //p' <<<"$delta")"
while IFS= read -r line; do
  [ -n "$line" ] || continue
  trimmed="${line#"${line%%[![:space:]]*}"}"
  case "$trimmed" in
    "claims:"|"sourced: true") ;;
    ASSERT\ *|NEVER\ *|ALWAYS\ *)
      grep -qiE 'claim|source|reference|examined|document' <<<"$trimmed" || no "on adds a prompt line that does not speak of claims or their sources: $trimmed" ;;
    *) no "on adds a line that is neither the Crew's claims field nor a prompt rule: $trimmed" ;;
  esac
done <<<"$added"
module_lines() { yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$2\") | .spec.content" <<<"$1" | grep -c . || true; }
for role in $roles; do
  before="$(module_lines "$off" "$role")"
  after="$(module_lines "$on" "$role")"
  [ "$before" -gt 0 ] || no "role $role is not a PromptModule of the chart"
  [ "$after" -gt "$before" ] || no "role $role gains no prompt line when claims are on: its agents do not carry the idea"
done
exit "$fail"
