#!/usr/bin/env bash
# Render tests for the claims switch (values claims.sourced, Kubemoot's spec.claims.sourced): every
# crew chart whose agents gather facts has it, off by default, and on only adds the Crew field and
# the prompt lines of the agents' roles (scripts/check-claims-switch.sh). chat-crew and docs-review-crew call no tool,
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
# The roles of each chart that carry the idea (PromptModule names).
pilot_roles="findings advisor homelab-coordinator"
oguide_roles="tooler-discipline analyst-review-protocol oguide-coordinator"
coach_roles="coach-crew analyst coach-coordinator"
# verdict ROLES CHART [helm args]: 0 when the check passes; else the first FAIL line it printed, or the exit code.
verdict() {
  local roles="$1" err rc=0
  shift
  err="$(CLAIMS_ROLES="$roles" bash "$check" "$@" 2>&1 >/dev/null)" || rc=$?
  if [ "$rc" = 1 ] && grep -q '^FAIL ' <<<"$err"; then grep -m1 '^FAIL ' <<<"$err"; else echo "$rc"; fi
}
# expect_fail LABEL TEXT VERDICT: the check failed, and for the reason TEXT names.
expect_fail() {
  if [[ "$3" == FAIL*"$2"* ]]; then echo "ok   $1"; else echo "FAIL $1: want a failure saying [$2] got [$3]"; failures=$((failures + 1)); fi
}

check "homelab-pilot-crew: off by default, on only adds" 0 "$(verdict "$pilot_roles" "$root/homelab-pilot-crew" --set ragSources.enabled=false)"
check "oguide-crew: off by default, on only adds" 0 "$(verdict "$oguide_roles" "$root/oguide-crew")"
check "coach-crew: off by default, on only adds" 0 "$(verdict "$coach_roles" "$root/coach-crew")"

# Off renders the same with the claims block absent, as a release installed with reused values from
# before the switch has it.
for c in homelab-pilot-crew oguide-crew coach-crew; do
  extra=()
  [ "$c" != homelab-pilot-crew ] || extra=(--set ragSources.enabled=false)
  check "$c: no claims block in the values reads as off" "$(helm template t "$root/$c" ${extra[@]+"${extra[@]}"})" \
    "$(helm template t "$root/$c" ${extra[@]+"${extra[@]}"} --set claims=null)"
  check "$c: the Crew has no claims field by default" "" "$(helm template t "$root/$c" ${extra[@]+"${extra[@]}"} | yq -N 'select(.kind == "Crew") | .spec.claims // ""' | grep . || true)"
done

# The crews whose agents gather no fact carry no switch: chat-crew calls no tool, and the fitness
# crew's judge scores answers against references.
for c in chat-crew docs-review-crew kubemoot-fitness-crew; do
  check "$c carries no switch value" "null" "$(helm show values "$root/$c" | yq '.claims')"
done

# Planted faults, in a copy of coach-crew: each must fail the check on its own.
plant() {
  local probe rc
  probe="$(mktemp -d)"
  cp -R "$root/coach-crew/." "$probe/"
  "$@" "$probe"
  rc="$(verdict "$coach_roles" "$probe")"
  rm -rf "$probe"
  echo "$rc"
}
on_by_default() { sed -i 's/^  sourced: false/  sourced: true/' "$1/values.yaml"; }
crew_ignores_switch() { sed -i '/claimsSourced/,/{{- end }}/d' "$1/templates/crew.yaml"; }
# The prompt files of the probe: the markdown the chart renders its PromptModules from.
prompt_files() { find "$1/prompts" -name '*.md'; }
no_prompt_lines() { prompt_files "$1" | xargs sed -i '/UNSUPPORTED\|you claim only/d'; }
off_topic_line() { prompt_files "$1" | xargs sed -i 's/^ASSERT a claim marked UNSUPPORTED has no source.*/ASSERT be kind/'; }
one_role_missing() { prompt_files "$1" | xargs sed -i '/^ASSERT a claim marked UNSUPPORTED has no source/d'; }
changes_a_line() { prompt_files "$1" | xargs sed -i 's/^ASSERT a number is stated with its denominator, for example 7 of 10 runs$/{{- if include "coach-crew.claimsSourced" . }}\nASSERT a number is stated with its source\n{{- else }}\nASSERT a number is stated with its denominator, for example 7 of 10 runs\n{{- end }}/'; }
expect_fail "the check catches a switch that is on by default" "the default render differs" "$(plant on_by_default)"
expect_fail "the check catches a Crew that ignores the switch" "the Crew does not set spec.claims.sourced" "$(plant crew_ignores_switch)"
expect_fail "the check catches roles with no new idea" "gains no prompt line" "$(plant no_prompt_lines)"
expect_fail "the check catches one role left without it" "role coach-coordinator gains no prompt line" "$(plant one_role_missing)"
expect_fail "the check catches an added line that is not about claims" "does not speak of claims" "$(plant off_topic_line)"
expect_fail "the check catches a line the switch changes" "removes or changes a line" "$(plant changes_a_line)"

[ "$failures" = 0 ] || exit 1
echo "all passed"
