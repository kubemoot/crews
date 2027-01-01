#!/usr/bin/env bash
# The push gate (scripts/verify.sh --push) lints and runs no test.
set -euo pipefail
cd "$(dirname "$0")/../.."
fails=0
check() { # NAME PROJECT WANTED-TEXT
  local out
  out="$(VERIFY_DRY_RUN=1 scripts/verify.sh --push "$2" 2>&1)" || { echo "FAIL $1: exit"; fails=$((fails + 1)); return; }
  case "${out}" in *"$3"*) ;; *) echo "FAIL $1: no '$3' in: ${out}"; fails=$((fails + 1)) ;; esac
  if grep -Eq '^\+ .*(go test|unittest|bash .*test-|\.test\.sh|check-crd-schemas|check-shared-statements)' <<<"${out}"; then
    echo "FAIL $1: the push gate runs a test: ${out}"; fails=$((fails + 1))
  fi
}
check "the release scripts are linted" release-scripts "+ lint_shell_scripts"
check "the Python lint runs" release-scripts " check ."
check "the search server vets and lints" oguide-search "+ go vet ./..."
if VERIFY_DRY_RUN=1 scripts/verify.sh --push no-such-project >/dev/null 2>&1; then
  echo "FAIL an unknown project is refused"; fails=$((fails + 1))
fi
# The full gate still runs the tests.
grep -q '==> bash ' scripts/verify.sh || { echo "FAIL the full gate lost its script tests"; fails=$((fails + 1)); }
grep -q 'go test' scripts/verify.sh || { echo "FAIL the full gate lost its Go tests"; fails=$((fails + 1)); }
[ "${fails}" -eq 0 ] && echo "verify-push: all checks passed"
exit "${fails}"
