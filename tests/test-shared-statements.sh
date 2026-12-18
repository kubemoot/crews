#!/usr/bin/env bash
# The shared-statement check (scripts/check-shared-statements.sh) against a fixture operator chart
# (tests/fixtures/shared-statements/chart) and small fixture crew repositories: it passes a crew
# that keeps only its own words, and fails a crew that repeats an archetype or base statement
# (also with other whitespace), a crew file named like an archetype or base file, and a stale
# declared replacement, so a check that passes everything fails here.
# Run from anywhere: tests/test-shared-statements.sh   (exit 0 = all passed)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
check_script="$root/scripts/check-shared-statements.sh"
fixture_chart="$root/tests/fixtures/shared-statements/chart"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}

# crew_repo NAME: a repository root holding one crew with its own words and no declared replacement.
crew_repo() {
  local dir="$work/$1"
  mkdir -p "$dir/scripts" "$dir/demo-crew/prompts/crew" "$dir/demo-crew/prompts/agents/talker"
  : >"$dir/scripts/declared-prompt-overrides.txt"
  printf '%s\n' '---' 'name: demo-crew' 'description: "the crew"' 'use: system' '---' '' 'DEFINE DOMAIN demo' 'DESCRIPTION the crew' \
    'ASSERT the talker answers the question that was asked first and directly' >"$dir/demo-crew/prompts/crew/CREW.md"
  printf '%s\n' 'DEFINE DOMAIN talker' 'ASSERT the talker leaves a request to explain a topic to the explainer' >"$dir/demo-crew/prompts/agents/talker/AGENT.md"
  echo "$dir"
}
# verdict REPO: 0 when the check passes; else the first FAIL line, or the exit code.
verdict() {
  local err rc=0
  err="$(CREWS_ROOT="$1" KUBEMOOT_CHART_DIR="$fixture_chart" bash "$check_script" 2>&1 >/dev/null)" || rc=$?
  if [ "$rc" = 1 ] && grep -q '^FAIL ' <<<"$err"; then grep -m1 '^FAIL ' <<<"$err"; else echo "$rc"; fi
}
expect_fail() {
  if [[ "$3" == FAIL*"$2"* ]]; then echo "ok   $1"; else echo "FAIL $1: want a failure saying [$2] got [$3]"; failures=$((failures + 1)); fi
}

check "a crew that keeps only its own words passes" 0 "$(verdict "$(crew_repo clean)")"

repo="$(crew_repo repeats)"
echo 'ASSERT an agent whose lane the request is not in says NOTHING_TO_ADD' >>"$repo/demo-crew/prompts/crew/CREW.md"
expect_fail "fails a crew line identical to an archetype statement" "repeats a statement" "$(verdict "$repo")"

repo="$(crew_repo spaced)"
printf '%s\n' '   ALWAYS  say so when you do not know   or are unsure;  a claim you could not examine is not stated as fact  ' >>"$repo/demo-crew/prompts/agents/talker/AGENT.md"
expect_fail "fails a base statement written with other whitespace" "repeats a statement" "$(verdict "$repo")"

repo="$(crew_repo named)"
printf '%s\n' 'DEFINE DOMAIN mine' 'ASSERT the crew has its own rule about the weather' >"$repo/demo-crew/prompts/agents/talker/careful-worker.md"
expect_fail "fails a crew file named like a base file" "its name is the name of one of the archetype or base files" "$(verdict "$repo")"

repo="$(crew_repo declared)"
printf '%s\n' 'DEFINE DOMAIN mine' 'ASSERT the judge never stands aside and answers only in its verdict' >"$repo/demo-crew/prompts/crew/participation.md"
echo 'demo-crew/prompts/crew/participation.md' >"$repo/scripts/declared-prompt-overrides.txt"
check "a declared replacement with its own words passes" 0 "$(verdict "$repo")"

repo="$(crew_repo undeclared)"
printf '%s\n' 'DEFINE DOMAIN mine' 'ASSERT the judge never stands aside and answers only in its verdict' >"$repo/demo-crew/prompts/crew/participation.md"
expect_fail "fails the same replacement when it is not declared" "its name is the name of one of the archetype or base files" "$(verdict "$repo")"

repo="$(crew_repo stale)"
echo 'demo-crew/prompts/crew/gone.md' >"$repo/scripts/declared-prompt-overrides.txt"
expect_fail "fails a declared replacement that does not exist" "does not exist" "$(verdict "$repo")"

repo="$(crew_repo nothing-replaced)"
echo 'demo-crew/prompts/crew/CREW.md' >"$repo/scripts/declared-prompt-overrides.txt"
expect_fail "fails a declared replacement of no archetype or base file" "none of the archetype or base files has its name" "$(verdict "$repo")"

# The pinned commit cannot be fetched: exit 2 with a message that says to bump the pin.
mkdir -p "$work/pinned/scripts"
cp "$check_script" "$root/scripts/kubemoot-chart-lib.sh" "$work/pinned/scripts/"
printf '%s\n' 0000000000000000000000000000000000000000 >"$work/pinned/scripts/kubemoot-chart.ref"
pin_rc=0
pin_err="$(CREWS_ROOT="$work/clean" XDG_CACHE_HOME="$work/cache" bash "$work/pinned/scripts/check-shared-statements.sh" 2>&1 >/dev/null)" || pin_rc=$?
check "an unreachable pinned commit exits 2" 2 "$pin_rc"
check "an unreachable pinned commit says to bump the pin" 1 "$(grep -c 'is unreachable; bump scripts/kubemoot-chart.ref' <<<"$pin_err")"
mkdir -p "$work/empty"
check "a root with no crew prompt file exits 2" 2 "$(CREWS_ROOT="$work/empty" KUBEMOOT_CHART_DIR="$fixture_chart" bash "$check_script" >/dev/null 2>&1; echo $?)"

# Prompt text in a chart helper and in a Skill is scanned too.
repo="$(crew_repo helper)"
mkdir -p "$repo/demo-crew/templates"
printf '%s\n' '{{- define "demo.line" -}}' 'ALWAYS say so when you do not know or are unsure; a claim you could not examine is not stated as fact' '{{- end }}' >"$repo/demo-crew/templates/_helpers.tpl"
expect_fail "fails a base statement repeated in a chart helper" "repeats a statement" "$(verdict "$repo")"
repo="$(crew_repo skill)"
mkdir -p "$repo/demo-crew/prompts/skills/s"
printf '%s\n' '---' 'description: a skill' '---' 'ASSERT an agent whose lane the request is not in says NOTHING_TO_ADD' >"$repo/demo-crew/prompts/skills/s/SKILL.md"
expect_fail "fails an archetype statement repeated in a Skill" "repeats a statement" "$(verdict "$repo")"

check "the check cannot run without an operator chart" 2 "$(CREWS_ROOT="$work/clean" KUBEMOOT_CHART_DIR="$work/missing" bash "$check_script" >/dev/null 2>&1; echo $?)"

[ "$failures" = 0 ] || exit 1
echo "all passed"
