#!/usr/bin/env bash
# What an archetype or the base layer already says, a crew does not say again. For every crew
# chart of this repository, no prompt file under prompts/crew or prompts/agents holds a statement
# line identical, after whitespace normalization, to one in the archetype files or the base files
# of the Kubemoot operator chart, and no such file carries the file name of an archetype or base
# file (a crew file of the same name replaces that file entirely), except a replacement declared
# in scripts/declared-prompt-overrides.txt (one path per line, relative to the repository root).
# A statement line is any line of a file's text (after its frontmatter) that is not a structural
# line (DEFINE, DESCRIPTION, a heading, a section marker, a template action) and has four words
# or more: an ADL ASSERT, NEVER, ALWAYS or WHEN line, or a prose sentence.
#
# The archetype and base files are read from the operator chart of kubemoot/kubemoot at the
# commit pinned in scripts/kubemoot-chart.ref, fetched by commit id (so git verifies the content)
# into a cache. KUBEMOOT_CHART_DIR names a local operator chart directory and wins over the pin;
# CREWS_ROOT names another repository root to check (the tests use both).
#
# Usage: scripts/check-shared-statements.sh   (exit 0 = no repeated statement or file name;
#        1 = at least one, each printed as a FAIL line on stderr; 2 = the check could not run)
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="${CREWS_ROOT:-$(cd "$here/.." && pwd)}"
chart_subdir="operator/chart/kubemoot-operator"
layers="the archetype or base files"
failures=0
no() { echo "FAIL $*" >&2; failures=$((failures + 1)); }

# chart_dir: the operator chart directory, from KUBEMOOT_CHART_DIR or the pinned commit.
chart_dir() {
  if [ -n "${KUBEMOOT_CHART_DIR:-}" ]; then echo "$KUBEMOOT_CHART_DIR"; return; fi
  local sha dir
  sha="$(tr -d ' \n' <"$here/kubemoot-chart.ref")"
  [ -n "$sha" ] || { echo "scripts/kubemoot-chart.ref holds no commit" >&2; return 1; }
  dir="${XDG_CACHE_HOME:-$HOME/.cache}/kubemoot-verify/kubemoot-chart-$sha"
  if [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)" != "$sha" ]; then
    rm -rf "$dir"
    mkdir -p "$dir"
    git -C "$dir" init -q
    if ! git -C "$dir" fetch -q --depth 1 --filter=blob:none https://github.com/kubemoot/kubemoot.git "$sha"; then
      echo "the pinned kubemoot commit $sha is unreachable; bump scripts/kubemoot-chart.ref to a commit on kubemoot main" >&2
      return 1
    fi
    git -C "$dir" sparse-checkout set "$chart_subdir/archetypes" "$chart_subdir/prompts"
    git -C "$dir" checkout -q FETCH_HEAD
  fi
  echo "$dir/$chart_subdir"
}

# statements FILE: the normalized statement lines of one markdown file, one per line.
statements() {
  awk '
    NR == 1 && $0 == "---" { front = 1; next }
    front { if ($0 == "---") front = 0; next }
    {
      gsub(/[ \t\r]+/, " ")
      sub(/^ /, ""); sub(/ $/, "")
      if ($0 ~ /^(DEFINE |DESCRIPTION |#|<!--|\{\{|---)/) next
      if (split($0, words, " ") < 4) next
      print
    }' "$1"
}

chart="$(chart_dir)" || exit 2
[ -d "$chart/archetypes" ] && [ -d "$chart/prompts/kubemoot" ] || { echo "$chart holds no archetypes or prompts/kubemoot" >&2; exit 2; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
shared_files="$work/shared-files"
shared_names="$work/shared-names"
shared_statements="$work/shared-statements"
find "$chart/archetypes" "$chart/prompts/kubemoot" -name '*.md' | sort >"$shared_files"
[ -s "$shared_files" ] || { echo "no archetype or base file found in $chart" >&2; exit 2; }
while IFS= read -r f; do statements "$f"; done <"$shared_files" | sort -u >"$shared_statements"
while IFS= read -r f; do basename "$f"; done <"$shared_files" | sort -u >"$shared_names"

overrides="$work/overrides"
{ grep -v '^[[:space:]]*\(#\|$\)' "$repo/scripts/declared-prompt-overrides.txt" 2>/dev/null || true; } >"$overrides"

# A declared replacement must exist and must replace a file, or the declaration is stale.
while IFS= read -r declared; do
  [ -f "$repo/$declared" ] || { no "$declared is declared as a replacement but does not exist"; continue; }
  grep -qxF "$(basename "$declared")" "$shared_names" || no "$declared is declared as a replacement but none of $layers has its name"
done <"$overrides"

# crew_files: the prompt files whose names are checked; statement_files adds the prompt text that
# lives in the chart helpers and in the Skills.
crew_files() { { find "$repo"/*/prompts/crew "$repo"/*/prompts/agents -name '*.md' 2>/dev/null || true; } | sort; }
statement_files() { { crew_files; find "$repo"/*/prompts/skills -name SKILL.md 2>/dev/null || true; ls "$repo"/*/templates/_helpers.tpl 2>/dev/null || true; } | sort; }
[ -n "$(crew_files)" ] || { echo "no crew prompt file found under $repo" >&2; exit 2; }
while IFS= read -r file; do
  rel="${file#"$repo"/}"
  if grep -qxF "$(basename "$file")" "$shared_names" && ! grep -qxF "$rel" "$overrides"; then
    no "$rel: its name is the name of one of $layers, which it would replace; rename it or declare the replacement"
  fi
done < <(crew_files)
while IFS= read -r file; do
  while IFS= read -r hit; do
    no "${file#"$repo"/}: repeats a statement $layers already say: $hit"
  done < <(grep -Fx -f "$shared_statements" < <(statements "$file") || true)
done < <(statement_files)

[ "$failures" -eq 0 ] || exit 1
echo "no crew prompt repeats a statement or a file name of $layers"
