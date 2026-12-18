#!/usr/bin/env bash
# The two kubemoot architecture rules that name the docs-review-crew chart (kubemoot/architecture/adl/docs.adl,
# CHECKED IN crews):
#   docs-review-crew-holds-no-secret  no template renders a Secret or mounts one, and no value or template
#                                     names a token, an API key, a password or a credential
#   docs-rules-one-source             no prompt module, agent prompt or skill of the chart repeats the Vale word
#                                     lists of kubemoot-docs: three or more words of the AI vocabulary rule, or
#                                     three or more phrases of the closer or hedge rules, in one paragraph
# The word lists are read from the Vale style at STYLE_DIR (the Kubemoot style directory of kubemoot-docs, at the
# commit docs-style.yaml pins), so the lists exist once and this check never holds a copy.
# Usage: scripts/check-docs-review-chart.sh [CHART_DIR]   (default docs-review-crew)
#   env STYLE_DIR (default .kubemoot-docs-style/.vale/styles/Kubemoot)
# Exit: 0 holds; 1 a case is broken (each printed as a FAIL line on stderr); 2 the check could not run.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
chart="${1:-$(cd "$here/.." && pwd)/docs-review-crew}"
style="${STYLE_DIR:-$(cd "$here/.." && pwd)/.kubemoot-docs-style/.vale/styles/Kubemoot}"
secret_rule="docs-review-crew-holds-no-secret"
source_rule="docs-rules-one-source"
failures=0
no() { echo "FAIL $1: $2" >&2; failures=$((failures + 1)); }

[[ -d "$chart" ]] || { echo "check-docs-review-chart: no chart at ${chart}" >&2; exit 2; }
for rule in AIVocabulary Closers Hedges; do
  [[ -f "$style/$rule.yml" ]] || { echo "check-docs-review-chart: no Vale rule ${rule}.yml in ${style}" >&2; exit 2; }
done

# live_lines FILE: the lines of a template or values file without comment lines.
live_lines() { grep -vE '^[[:space:]]*(#|\{\{-?[[:space:]]*/\*)' "$1" || true; }

check_secrets() {
  local files=() f hit
  while IFS= read -r f; do files+=("$f"); done < <(find "$chart/templates" -type f 2>/dev/null | sort)
  if ((${#files[@]} == 0)); then
    no "$secret_rule/nothing-read" "the chart has no template, so nothing was checked"
    return
  fi
  for f in "${files[@]}"; do
    hit="$(live_lines "$f" | grep -iE 'kind:[[:space:]]*"?Secret"?[[:space:]]*$|secretKeyRef|secretName|secretRef|secretVolumes|secretProjection' || true)"
    [[ -z "$hit" ]] || no "$secret_rule/secret-in-chart" "${f#"$chart"/} renders or mounts a Secret"
    hit="$(live_lines "$f" | sed -E "s/tokenReview//Ig" | grep -iE 'api[-_]?key|password|credential|token([^s]|$)' || true)"
    [[ -z "$hit" ]] || no "$secret_rule/credential-in-values" "${f#"$chart"/} names a token, an API key, a password or a credential"
  done
  if [[ -f "$chart/values.yaml" ]]; then
    hit="$(live_lines "$chart/values.yaml" | sed -E "s/tokenReview//Ig" | grep -iE 'secret|token([^s]|$)|api[-_]?key|password|credential' || true)"
    [[ -z "$hit" ]] || no "$secret_rule/credential-in-values" "values.yaml names a Secret, a token, an API key, a password or a credential"
  fi
}

# tokens RULEFILE: the plain words and phrases of a Vale existence rule (a token with a regular-expression
# character is left out), lower case, one per line.
tokens() {
  sed -n "s/^  - //p" "$1" | tr -d "'\"" | grep -vE '[][\\^$|*+?(){}.]' | tr '[:upper:]' '[:lower:]'
}

# repeats RULEFILE PROMPTFILE: the number of distinct tokens of the rule that one paragraph of the file holds, at most.
repeats() {
  awk -v tokfile="$1" 'BEGIN { RS = "\n"; while ((getline t < tokfile) > 0) toks[++n] = " " t " "; best = 0; RS = "" }
    { p = tolower($0); gsub(/[^a-z0-9\x27-]+/, " ", p); p = " " p " "; c = 0
      for (i = 1; i <= n; i++) if (index(p, toks[i]) > 0) c++
      if (c > best) best = c }
    END { print best }' "$2"
}

check_one_source() {
  local files=() f tmp n
  while IFS= read -r f; do files+=("$f"); done < <(find "$chart/prompts" -type f -name '*.md' 2>/dev/null | sort)
  if ((${#files[@]} == 0)); then
    no "$source_rule/nothing-read" "the chart has no prompt module, agent prompt or skill, so nothing was checked"
    return
  fi
  tmp="$(mktemp -d)"
  tokens "$style/AIVocabulary.yml" >"$tmp/vocabulary"
  { tokens "$style/Closers.yml"; tokens "$style/Hedges.yml"; } >"$tmp/phrases"
  for f in "${files[@]}"; do
    n="$(repeats "$tmp/vocabulary" "$f")"
    ((n < 3)) || no "$source_rule/vocabulary-list" "${f#"$chart"/} holds ${n} words of the AI vocabulary rule in one paragraph"
    n="$(repeats "$tmp/phrases" "$f")"
    ((n < 3)) || no "$source_rule/phrase-list" "${f#"$chart"/} holds ${n} phrases of the closer and hedge rules in one paragraph"
  done
  rm -rf "$tmp"
}

check_secrets
check_one_source
((failures == 0)) || exit 1
echo "check-docs-review-chart: the chart holds no secret and repeats no Vale list"
