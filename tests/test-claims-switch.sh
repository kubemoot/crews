#!/usr/bin/env bash
# Render tests for the claims switch (values claims.sourced, Kubemoot's spec.claims.sourced): every
# crew chart whose agents gather facts has it, off by default, and on only adds the Crew field and
# the prompt lines of the agents' roles (scripts/check-claims-switch.sh). chat-crew calls no tool,
# so it has no claims to point to a source and carries no switch. The check must also catch planted
# faults, so a check that passes everything fails here. Needs helm and yq.
# Run from anywhere: tests/test-claims-switch.sh   (exit 0 = all passed)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
check="$root/scripts/check-claims-switch.sh"
command -v helm >/dev/null || { echo "helm is required"; exit 1; }
command -v yq >/dev/null || { echo "yq is required"; exit 1; }

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}
# verdict CHART [helm args]: 0 when the check passes, "1 FAIL" when it fails and says why, else the exit code.
verdict() {
  local err rc=0
  err="$(bash "$check" "$@" 2>&1 >/dev/null)" || rc=$?
  if [ "$rc" = 1 ] && grep -q '^FAIL ' <<<"$err"; then echo "1 FAIL"; else echo "$rc"; fi
}

check "homelab-pilot-crew: off by default, on only adds" 0 "$(verdict "$root/homelab-pilot-crew" --set ragSources.enabled=false)"
check "oguide-crew: off by default, on only adds" 0 "$(verdict "$root/oguide-crew")"
check "coach-crew: off by default, on only adds" 0 "$(verdict "$root/coach-crew")"

# Off renders the same with the claims block absent, as a release installed with reused values from
# before the switch has it.
for c in homelab-pilot-crew oguide-crew coach-crew; do
  extra=()
  [ "$c" != homelab-pilot-crew ] || extra=(--set ragSources.enabled=false)
  check "$c: no claims block in the values reads as off" "$(helm template t "$root/$c" "${extra[@]}")" \
    "$(helm template t "$root/$c" "${extra[@]}" --set claims=null)"
  check "$c: the Crew has no claims field by default" "" "$(helm template t "$root/$c" "${extra[@]}" | yq -N 'select(.kind == "Crew") | .spec.claims // ""' | grep . || true)"
done

# The crews whose agents gather no fact carry no switch: chat-crew calls no tool, and the fitness
# crew's judge scores answers against references.
for c in chat-crew kubemoot-fitness-crew; do
  check "$c carries no switch value" "null" "$(helm show values "$root/$c" | yq '.claims')"
done

# Planted faults, in a copy of coach-crew: each must fail the check on its own.
plant() {
  local probe rc
  probe="$(mktemp -d)"
  cp -r "$root/coach-crew/." "$probe/"
  "$@" "$probe"
  rc="$(verdict "$probe")"
  rm -rf "$probe"
  echo "$rc"
}
on_by_default() { sed -i 's/^  sourced: false/  sourced: true/' "$1/values.yaml"; }
crew_ignores_switch() { sed -i '/claimsSourced/,/{{- end }}/d' "$1/templates/crew.yaml"; }
no_prompt_lines() { sed -i '/UNSUPPORTED\|you claim only/d' "$1/templates/promptmodules.yaml"; }
off_topic_line() { sed -i 's/^    ASSERT a claim marked UNSUPPORTED has no source.*/    ASSERT be kind/' "$1/templates/promptmodules.yaml"; }
changes_a_line() { sed -i 's/^    ASSERT one concise contribution per phase$/    {{- if include "coach-crew.claimsSourced" . }}\n    ASSERT one concise contribution per claim\n    {{- else }}\n    ASSERT one concise contribution per phase\n    {{- end }}/' "$1/templates/promptmodules.yaml"; }
check "the check catches a switch that is on by default" "1 FAIL" "$(plant on_by_default)"
check "the check catches a Crew that ignores the switch" "1 FAIL" "$(plant crew_ignores_switch)"
check "the check catches a role with no new idea" "1 FAIL" "$(plant no_prompt_lines)"
check "the check catches an added line that is not about claims" "1 FAIL" "$(plant off_topic_line)"
check "the check catches a line the switch changes" "1 FAIL" "$(plant changes_a_line)"

[ "$failures" = 0 ] || exit 1
echo "all passed"
