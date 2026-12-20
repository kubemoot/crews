#!/usr/bin/env bash
# Shared helpers for the homelab-shell crew's render tests. Source it after setting chart to the
# chart directory. Needs helm and yq.
# shellcheck disable=SC2034  # failures is read by the scripts that source this
: "${chart:?set chart to the chart directory before sourcing lib.sh}"
command -v helm >/dev/null || { echo "helm is required"; exit 1; }
command -v yq >/dev/null || { echo "yq is required"; exit 1; }

# A command that fails (a helm error, say) prints a FAIL line with its command instead of ending
# the script silently under set -e. -E lets the trap fire inside $( ).
set -E
trap 'echo "FAIL: command failed (exit $?) at ${BASH_SOURCE[1]:-?}:${BASH_LINENO[0]}: $BASH_COMMAND" >&2' ERR

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}
render() { helm template t "$chart" "$@" | "$chart/../scripts/strip-prompt-frontmatter.sh"; }
# The render's failure message, with the failure itself not ending the script.
# shellcheck disable=SC2069  # stderr is the point: it goes to the capture, stdout is dropped
failure() { helm template t "$chart" "$@" 2>&1 >/dev/null || true; }
has() { if grep -q -F -- "$2" <<<"$1"; then echo yes; else echo no; fi; }
count() { grep -c . || true; }
# One document of a render: kind, name, then a yq expression over it.
doc() { yq -N "select(.kind == \"$2\" and .metadata.name == \"$3\") | $4" <<<"$1" | sed '/^$/d'; }
