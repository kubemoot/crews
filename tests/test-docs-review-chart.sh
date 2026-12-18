#!/usr/bin/env bash
# scripts/check-docs-review-chart.sh against a small fixture chart and a fixture Vale style: the healthy chart
# passes, and each tree that is the healthy chart plus one change fails the case that change breaks and no
# other: a Secret in a template, a Secret mounted, a credential name in values or a template, a list of the
# vocabulary words, a list of the closer or hedge phrases, and a chart with nothing to read. Near misses pass.
# Run from anywhere: tests/test-docs-review-chart.sh   (exit 0 = all passed)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
check_script="$root/scripts/check-docs-review-chart.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}

# The fixture style: three rule files in the shape of the Vale existence rules.
style="$work/style"
mkdir -p "$style"
printf '%s\n' 'extends: existence' 'tokens:' '  - delve' '  - leverage' '  - seamless' '  - robust' >"$style/AIVocabulary.yml"
printf '%s\n' 'extends: existence' 'tokens:' '  - that is the point' '  - when it comes to' '  - one might argue' "  - it(?:'s| is) important to note" >"$style/Closers.yml"
printf '%s\n' 'extends: existence' 'tokens:' '  - honestly' '  - frankly' >"$style/Hedges.yml"

# base DIR: the healthy chart.
base() {
  local d="$1"
  mkdir -p "$d/templates" "$d/prompts/crew" "$d/prompts/agents/reviewer"
  printf '%s\n' 'crew:' '  name: demo' '# a Secret is never rendered' >"$d/values.yaml"
  printf '%s\n' 'apiVersion: kubemoot.ai/v1alpha1' 'kind: Agent' 'spec:' '  maxTokens: 2048' '  access: {tokenReview: true}' >"$d/templates/agent.yaml"
  printf '%s\n' '---' 'name: crew' '---' '' 'ASSERT the reviewer names what a reader notices' >"$d/prompts/crew/CREW.md"
  printf '%s\n' 'ASSERT the reviewer quotes the passage exactly' >"$d/prompts/agents/reviewer/AGENT.md"
}
# tree NAME: a copy of the healthy chart.
tree() { mkdir -p "$work/$1"; cp -a "$work/base/." "$work/$1/"; echo "$work/$1"; }
# verdict DIR: the case ids that fail, sorted and joined by a space, or "pass", or "exit N".
verdict() {
  local err rc=0
  err="$(STYLE_DIR="${STYLE:-$style}" bash "$check_script" "$1" 2>&1 >/dev/null)" || rc=$?
  if [ "$rc" = 0 ]; then echo pass
  elif [ "$rc" = 1 ]; then sed -n 's/^FAIL \([a-z/-]*\):.*/\1/p' <<<"$err" | sort -u | tr '\n' ' ' | sed 's/ $//'
  else echo "exit $rc"; fi
}

base "$work/base"
check "the healthy chart passes" pass "$(verdict "$work/base")"

t="$(tree secret-template)"; printf '%s\n' 'apiVersion: v1' 'kind: Secret' >"$t/templates/secret.yaml"
check "a Secret template fails secret-in-chart" "docs-review-crew-holds-no-secret/secret-in-chart" "$(verdict "$t")"
t="$(tree secret-mount)"; printf '%s\n' '  env:' '    valueFrom: {secretKeyRef: {name: x, key: y}}' >>"$t/templates/agent.yaml"
check "a mounted Secret fails secret-in-chart" "docs-review-crew-holds-no-secret/secret-in-chart" "$(verdict "$t")"
t="$(tree values-key)"; printf '%s\n' '  apiKey: abc' >>"$t/values.yaml"
check "an API key in values fails credential-in-values" "docs-review-crew-holds-no-secret/credential-in-values" "$(verdict "$t")"
t="$(tree values-secret-name)"; printf '%s\n' 'pullSecret: harbor' >>"$t/values.yaml"
check "a Secret named in values fails credential-in-values" "docs-review-crew-holds-no-secret/credential-in-values" "$(verdict "$t")"
t="$(tree template-token)"; printf '%s\n' '  bearerToken: "{{ .Values.x }}"' >>"$t/templates/agent.yaml"
check "a token in a template fails credential-in-values" "docs-review-crew-holds-no-secret/credential-in-values" "$(verdict "$t")"
t="$(tree no-templates)"; rm -r "$t/templates"
check "a chart with no template fails nothing-read" "docs-review-crew-holds-no-secret/nothing-read" "$(verdict "$t")"

t="$(tree vocab-list)"; printf '%s\n' 'ASSERT the reviewer flags delve, leverage and robust wherever they appear' >>"$t/prompts/agents/reviewer/AGENT.md"
check "three vocabulary words in a paragraph fail vocabulary-list" "docs-rules-one-source/vocabulary-list" "$(verdict "$t")"
t="$(tree vocab-list-lines)"; printf '%s\n' '' '- Delve' '- Seamless' '- ROBUST' >>"$t/prompts/crew/CREW.md"
check "a list of vocabulary words, one a line, fails vocabulary-list" "docs-rules-one-source/vocabulary-list" "$(verdict "$t")"
t="$(tree phrase-list)"; printf '%s\n' 'ASSERT the reviewer flags that is the point, when it comes to and honestly' >>"$t/prompts/agents/reviewer/AGENT.md"
check "three closer or hedge phrases fail phrase-list" "docs-rules-one-source/phrase-list" "$(verdict "$t")"
t="$(tree no-prompts)"; rm -r "$t/prompts"
check "a chart with no prompt file fails nothing-read" "docs-rules-one-source/nothing-read" "$(verdict "$t")"

# Near misses the rules allow.
t="$(tree near-vocab)"; printf '%s\n' 'ASSERT the reviewer names a reader who finds the text robust or seamless' '' 'ASSERT delve is one word and leverage another, in other paragraphs' >>"$t/prompts/agents/reviewer/AGENT.md"
check "two words in a paragraph, or three across paragraphs, pass" pass "$(verdict "$t")"
t="$(tree near-substring)"; printf '%s\n' 'ASSERT a robustness finding, a delved page and leveraged claims are named by what a reader notices' >>"$t/prompts/agents/reviewer/AGENT.md"
check "words inside longer words pass" pass "$(verdict "$t")"

# The check cannot run without the style or the chart.
check "a missing style is exit 2" "exit 2" "$(STYLE="$work/none" verdict "$work/base")"
check "a missing chart is exit 2" "exit 2" "$(verdict "$work/none")"

if [ "$failures" -gt 0 ]; then echo "$failures failed" >&2; exit 1; fi
