#!/usr/bin/env bash
# For a crew chart whose prompts are markdown files (prompts/crew, prompts/agents/<agent>,
# prompts/skills/<skill>/SKILL.md, prompts/order.yaml): every file opens with frontmatter that
# has a name equal to the module's name (CREW.md: the chart's name; AGENT.md: the name of the
# agent folder that holds it; any other file: its name without .md; a skill's: its folder name) and a one-line description,
# a module's use (default system) is one of system, turn, tool and schema, every module and skill has an order, and the rendering
# agrees with the files: each PromptModule names its file, carries its layer label, and an
# agent-layer module names the agent whose folder holds it and is loaded by that agent only (or by no agent while that agent is switched off).
# Needs helm and yq.
#
# Usage: scripts/check-prompt-files.sh CHART_DIR [helm args...]
# Exit 0 = the files and the rendering agree; 1 = at least one does not (each is printed as a
# FAIL line on stderr); 2 = the check could not run (the chart did not render).
set -euo pipefail
chart="$1"
shift
strip="$(dirname "$0")/strip-prompt-frontmatter.sh"
failures=0
no() { echo "FAIL $*" >&2; failures=$((failures + 1)); }
front() { yq --front-matter=extract -r "$1" "$2"; }

# One file: the frontmatter and its place in order.yaml. Arguments: file, module name.
check_file() {
  local file="$1" name="$2" kind="${3:-module}" desc
  [ "$(head -n 1 "$file")" = "---" ] || { no "$file does not open with frontmatter"; return; }
  [ "$(front .name "$file")" = "$name" ] || no "$file: name must be $name"
  desc="$(front .description "$file")"
  { [ -n "$desc" ] && [ "$desc" != null ] && [[ "$desc" != *$'\n'* ]]; } || no "$file: description must be one non-empty line"
  [ "$kind" = skill ] || case "$(front '.use // "system"' "$file")" in
    system | turn | tool | schema) ;;
    *) no "$file: use must be system, turn, tool or schema" ;;
  esac
  [ "$(yq ".\"$name\" // \"\"" "$chart/prompts/order.yaml")" != "" ] || no "prompts/order.yaml has no order for $name"
}

# An agent-layer module is loaded by the agent its label names, and by no other: the operator joins
# the labelled module even when promptRefs omit it, so the two must agree. Arguments: module, agent.
check_agent_module() {
  local n="$1" a="$2" loaders named
  loaders="$(yq -N "select(.kind == \"Agent\") | select(.spec.promptRefs[]? == \"$n\") | .metadata.name" <<<"$out" | sort -u | paste -sd, -)"
  named="$(yq -N "select(.kind == \"Agent\" and .metadata.name == \"$a\") | .metadata.name" <<<"$out")"
  [ -z "$loaders" ] || [ "$loaders" = "$a" ] || no "module $n: agent $a must be the only agent that loads it, got [$loaders]"
  [ -z "$named" ] || [ "$loaders" = "$a" ] || no "module $n: agent $a does not list it in promptRefs"
}

# module_name FILE: the module a prompt file renders as (see the promptName helper of the chart).
module_name() {
  case "$(basename "$1")" in
    CREW.md) yq -r .name "$chart/Chart.yaml" ;;
    AGENT.md) basename "$(dirname "$1")" ;;
    *) basename "$1" .md ;;
  esac
}

names=()
declare -A file_of path_of
while IFS= read -r file; do
  name="$(module_name "$file")"
  names+=("$name")
  file_of[$name]="$(basename "$file")"
  path_of[$name]="$file"
  case "$file" in
    "$chart"/prompts/crew/AGENT.md | "$chart"/prompts/agents/*/CREW.md) no "$file: CREW.md belongs in prompts/crew and AGENT.md in prompts/agents/<agent>" ;;
  esac
  check_file "$file" "$name"
done < <(find "$chart/prompts/crew" "$chart/prompts/agents" -name '*.md' 2>/dev/null | sort)
while IFS= read -r file; do
  name="$(basename "$(dirname "$file")")"
  names+=("$name")
  check_file "$file" "$name" skill
done < <(find "$chart/prompts/skills" -name SKILL.md 2>/dev/null | sort)

extra="$(yq 'keys | .[]' "$chart/prompts/order.yaml" | grep -vxF -f <(printf '%s\n' "${names[@]}") || true)"
[ -z "$extra" ] || no "prompts/order.yaml orders a prompt that has no file: $(tr '\n' ' ' <<<"$extra")"

out="$(helm template t "$chart" --set ragSources.enabled=false "$@" | "$strip")" || { echo "the chart did not render" >&2; [ "$failures" -eq 0 ] || exit 1; exit 2; }
rendered="$(yq -N -o=json -I=0 'select(.kind == "PromptModule") | {"n": .metadata.name, "f": .spec.file, "l": .metadata.labels["kubemoot.ai/layer"], "a": .metadata.labels["kubemoot.ai/agent"]}' <<<"$out")"
while IFS= read -r line; do
  [ -n "$line" ] || continue
  n="$(yq -p=json '.n' <<<"$line")" f="$(yq -p=json '.f' <<<"$line")" l="$(yq -p=json '.l' <<<"$line")" a="$(yq -p=json '.a' <<<"$line")"
  [ "$f" = "${file_of[$n]:-$n.md}" ] || no "module $n: spec.file must be ${file_of[$n]:-$n.md}, got $f"
  case "$l" in
    crew) [ "$a" = null ] || no "module $n: a crew module names no agent" ;;
    agent) case "${path_of[$n]:-}" in "$chart"/prompts/agents/*) ;; *) no "module $n: it has no file under prompts/agents/" ;; esac
      check_agent_module "$n" "$a" ;;
    *) no "module $n: layer must be crew or agent, got $l" ;;
  esac
done <<<"$rendered"
[ "$failures" -eq 0 ]
