#!/usr/bin/env bash
# Render tests for the homelab-shell crew's prompts. They state a general method and hold nothing
# shaped to a question: no metric name, no query, no node, namespace or resource name, and no tool
# name. Each is ADL, under the prompt budget, and free of dash characters and hedge words. The
# crew's purpose is in CREW.md and the coordinator's prompt. Every file of the chart is ASCII.
# Needs helm and yq.
# Run from anywhere: homelab-shell-crew/tests/test-prompts.sh   (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$chart/tests/lib.sh"

out="$(render)"
off="$(render --set discussion.signalTool.enabled=false)"
module() { yq -N "select(.kind == \"PromptModule\" and .metadata.name == \"$1\") | .spec.content" <<<"${2:-$out}"; }
crew="$(module homelab-shell-crew)"
coord="$(module shell-coordinator)"
shell="$(module cluster-shell)"
worker="$(module worker)"
witness="$(module cluster-witness)"

check "five modules render" "cluster-shell cluster-witness homelab-shell-crew shell-coordinator worker" \
  "$(yq -N 'select(.kind == "PromptModule") | .metadata.name' <<<"$out" | sort | paste -sd' ' -)"
check "every module is loaded by an agent" "" \
  "$(comm -23 <(yq -N 'select(.kind == "PromptModule") | .metadata.name' <<<"$out" | sort -u) <(yq -N 'select(.kind == "Agent") | .spec.promptRefs[]' <<<"$out" | sort -u) | paste -sd' ' -)"
for m in homelab-shell-crew worker cluster-shell cluster-witness shell-coordinator; do
  check "$m is ADL: opens with DEFINE DOMAIN" yes "$(grep -q '^DEFINE DOMAIN ' < <(module "$m" | head -1) && echo yes || echo no)"
  check "$m has no Markdown headings" 0 "$(module "$m" | grep -c '^#' || true)"
done

# The purpose, stated generally.
check "CREW.md states the purpose: programs that compute the answer" yes "$(has "$crew" 'short programs')"
check "CREW.md: only the result reaches the model" yes "$(has "$crew" 'only the result reaches the model')"
check "CREW.md: the crew never changes what it reads" yes "$(has "$crew" 'never changes them')"
check "CREW.md: the crew never reports a Secret" yes "$(has "$crew" 'contents of a Secret')"
check "the coordinator briefs with the intent of the question" yes "$(has "$coord" 'intent of the question')"
check "the coordinator lets the shell agent design the program" yes "$(has "$coord" 'leaves the program to each gatherer')"
check "the coordinator names no command in a brief" yes "$(has "$coord" 'names no command')"
check "the coordinator briefs a change request for the present state" yes "$(has "$coord" 'a request to change a system needs live data: both gatherers read its present state')"
check "an answer given without gathering names no agent or brief" yes "$(has "$coord" 'with no word about agents or briefs')"
# The method the shell agent is taught.
check "shell: looks first, lists before it asks by name" yes "$(has "$shell" 'you look first')"
check "shell: composes filters and joins in one program" yes "$(has "$shell" 'one program composes the filters, joins and loops')"
check "shell: reads the error and changes the assumption" yes "$(has "$shell" 'change the assumption')"
check "shell: claims only what the output holds" yes "$(has "$shell" "states only what a program's output")"
check "shell: checks the fields behind an empty result or a zero" yes "$(has "$shell" 'an empty result or a zero counts only after you checked')"
check "shell: never hides a program's errors" yes "$(has "$shell" 'never hides its errors')"
check "shell: never shows a refused or missing read as 0" yes "$(has "$shell" 'never as 0')"
check "shell: a program prints what its result rests on" yes "$(has "$shell" 'how many objects it read, and how many of them held each field')"
check "shell: a field no object held is unproven" yes "$(has "$shell" 'is unproven until one object shows the name is right')"
check "shell: reads output before counting it" yes "$(has "$shell" 'output before counting it')"
check "shell: Python for counting and joining, bash for a lookup" yes "$(has "$shell" 'Python stops on a key that is not there')"
check "the coordinator takes a count without its evidence as unverified" yes "$(has "$coord" 'how many objects were read and how many held the field it rests on')"
check "shell: states what it could not verify" yes "$(has "$shell" 'what you could not verify')"
check "the coordinator says what could not be verified" yes "$(has "$coord" 'could not be verified')"
check "the coordinator takes that report as a complete answer" yes "$(has "$coord" 'that report is a complete answer')"
check "the coordinator takes an empty result only with its filter checked" yes "$(has "$coord" 'filter checked against what exists')"

# Two independent readings, from two different perspectives.
check "shell: computes from the raw records" yes "$(has "$shell" "you compute from the objects' raw records")"
check "both gatherers report from their own reads alone" yes "$(has "$worker" 'your report rests on your own reads alone')"
check "a gatherer runs no command that writes" yes "$(has "$worker" 'NEVER run a command that writes, even to see it refused')"
while IFS='|' read -r habit phrase; do
  check "witness: $habit" yes "$(has "$witness" "$phrase")"
done <<'HABITS'
answers from what the system itself reports|You answer from what the system itself reports, as an operator at the console would
reads listings, columns, descriptions, conditions and events|its listings, status columns, descriptions, conditions, events
looks first|you look first
reads the documentation of a field|the system's own documentation of a field
never computes from raw records what the system shows|NEVER parse raw records to compute what the system already shows
names the view behind an answer|naming the view that states it
checks an empty view or a zero|an empty view or a zero counts only after the same view showed an object you know exists
reads the error and changes the assumption|change the assumption
never hides errors|never hides its errors
a refusal is a finding, never 0|a refusal is a finding you quote, never a 0
claims only what output holds|states only what a program's output holds
states what it could not see or verify|what these views could not show you and what you did not verify
HABITS
while IFS='|' read -r habit phrase; do
  check "the coordinator $habit" yes "$(has "$coord" "$phrase")"
done <<'HABITS'
briefs both gatherers with one intent|goes to both gatherers with one intent
keeps a fact both readings hold|a fact both readings hold stands
never picks between readings that differ|NEVER pick between readings that differ: until settled, show both and call it unknown
keeps a fact only one reading reached, and says so|a fact only one could reach stands, as backed by one reading
says whether the readings agree|whether two independent readings agree
says one reading as one|a lone reading is said as one
takes a zero only with its basis|or a view that showed an object known to exist
declines a change on principle|decline on principle
lists technologies for discovery|for the gatherers to discover what is theirs
names no agent, brief, crew or Moot to the person|prose naming no agent, brief, crew or Moot
HABITS
check "the coordinator leaves the second brief's words to the archetype" 0 "$(grep -ci -e 'brief again' -e 'brief_again' -e 'second brief' <<<"$coord" || true)"
check "the coordinator no longer names one gatherer or a missing reader" 0 "$(grep -ci -e 'only gatherer' -e 'no second reader' <<<"$coord" || true)"

# No answer, metric, query or resource shaped to a question, in any module or either signal mode.
for variant in "on:$out" "off:$off"; do
  rendered="${variant#*:}"
  all="$(yq -N 'select(.kind == "PromptModule") | .spec.content' <<<"$rendered")"
  for word in temperature DCGM nvidia gpu rig0 rig1 rig2 'sum(' 'rate(' 'up{' node_ kube_ container_ histogram_quantile \
    restart memory limit HelmRelease CRD namespace_ 'kube-system' vllm pilot homelab-pilot; do
    # "namespace" and "limit" in plain words are fine only inside the generic method; these are the question words.
    check "prompts (${variant%%:*}): hold no '$word'" 0 "$(grep -ci -F -- "$word" <<<"$all" || true)"
  done
  check "prompts (${variant%%:*}): no tool name" 0 "$(grep -c -w -e execute_code -e validate_code -e workspace_head -e workspace_grep <<<"$all" || true)"
  check "prompts (${variant%%:*}): no dash characters" 0 "$(grep -c -e $'\xe2\x80\x94' -e $'\xe2\x80\x93' <<<"$all" || true)"
  check "prompts (${variant%%:*}): no hedge word" 0 "$(grep -ci -w -e honest -e honestly -e frankly -e truthfully -e candidly -e really <<<"$all" || true)"
  check "prompts (${variant%%:*}): ASCII only" 0 "$(LC_ALL=C grep -c -P '[^\x00-\x7F]' <<<"$all" || true)"
done

# Every file of the chart is ASCII, names included.
check "the chart's files are ASCII" 0 "$({ LC_ALL=C grep -rlP '[^\x00-\x7F]' "$chart" || true; } | count)"
check "the chart's file names are ASCII" 0 "$(find "$chart" -print | LC_ALL=C grep -cP '[^A-Za-z0-9 _./-]' || true)"

# The prompt budget: each agent's modules together, with the headroom printed so a loosening shows.
prompt_budget=3400
over=""
for agent in $(yq -N 'select(.kind == "Agent") | .metadata.name' <<<"$out"); do
  n=0
  for m in $(yq -N "select(.kind == \"Agent\" and .metadata.name == \"$agent\") | .spec.promptRefs[]" <<<"$out"); do
    n=$((n + $(module "$m" | wc -c)))
  done
  echo "     prompt size: $agent $n of $prompt_budget, headroom $((prompt_budget - n))"
  [ "$n" -le "$prompt_budget" ] || over="$over $agent=$n"
done
check "no agent's prompt is over $prompt_budget characters" "" "${over# }"
check "the worker contract is read by the shell agent" yes "$(has "$worker" 'You gather live data')"

[ "$failures" = 0 ] || exit 1
echo "all passed"
