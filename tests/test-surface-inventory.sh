#!/usr/bin/env bash
# Tests scripts/surface-inventory.sh against a fixture, and that the committed inventory matches the charts.
# Usage: bash tests/test-surface-inventory.sh   (exit 0 = all passed)
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../scripts/surface-inventory.sh"
inventory="${here}/../scripts/surface-inventory.txt"
fail=0

check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1 (want '$2', got '$3')"; fail=1; fi
}

scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT
mkdir -p "${scratch}/one" "${scratch}/two" "${scratch}/plain"
touch "${scratch}/one/Chart.yaml" "${scratch}/two/Chart.yaml"
printf 'image:\n  tag: x\nlist:\n  - a: 1\n  - a: 2\nflag: true\n' > "${scratch}/one/values.yaml"
printf 'x: 1\n' > "${scratch}/plain/values.yaml"
tab=$'\t'
want="chart-value${tab}one${tab}flag|chart-value${tab}one${tab}image|chart-value${tab}one${tab}image.tag|chart-value${tab}one${tab}list|chart-value${tab}one${tab}list.[]|chart-value${tab}one${tab}list.[].a"
check "key paths of a chart, list items as [], a chart without values and a directory without Chart.yaml add nothing" \
  "${want}" "$(bash "${script}" "${scratch}" | paste -sd'|')"
check "the committed inventory matches the charts" "$(cat "${inventory}")" "$(bash "${script}")"

exit "${fail}"
