#!/usr/bin/env bash
# Tests scripts/surface-inventory.sh against fixtures, and that the committed inventory matches the charts.
# Usage: bash tests/test-surface-inventory.sh   (exit 0 = all passed)
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../scripts/surface-inventory.sh"
inventory="${here}/../scripts/surface-inventory.txt"
fail=0
tab=$'\t'

check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1 (want '$2', got '$3')"; fail=1; fi
}
lines() { paste -sd'|'; }
# val CHART PATH / sch CHART PATH: the expected lines.
val() { printf 'chart-value%s%s%s%s' "${tab}" "$1" "${tab}" "$2"; }
sch() { printf 'chart-schema%s%s%s%s' "${tab}" "$1" "${tab}" "$2"; }

scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT
mkdir -p "${scratch}/one" "${scratch}/two" "${scratch}/plain"
touch "${scratch}/one/Chart.yaml" "${scratch}/two/Chart.yaml"
printf 'image:\n  tag: x\nlist:\n  - a: 1\n  - a: 2\nflag: true\n' > "${scratch}/one/values.yaml"
printf 'x: 1\n' > "${scratch}/plain/values.yaml"
want="$(val one flag)|$(val one image)|$(val one image.tag)|$(val one list)|$(val one 'list.[]')|$(val one 'list.[].a')"
check "key paths of a chart, list items as [], a chart without values and a directory without Chart.yaml add nothing" \
  "${want}" "$(bash "${script}" "${scratch}" | lines)"

# A key with a dot never collides with the nested path.
rm -rf "${scratch:?}"/*
mkdir -p "${scratch}/dots"
touch "${scratch}/dots/Chart.yaml"
printf 'a.b: 1\na:\n  b: 2\n' > "${scratch}/dots/values.yaml"
check "a dotted key is quoted and differs from the nested path" \
  "$(val dots '"a.b"')|$(val dots a)|$(val dots a.b)" "$(bash "${script}" "${scratch}" | lines)"

# Every values*.yaml and the schema.
printf 'p: 1\n' > "${scratch}/dots/values-extra.yaml"
printf '{"properties":{"top":{"properties":{"inner":{}}},"dotted.key":{}}}\n' > "${scratch}/dots/values.schema.json"
got="$(bash "${script}" "${scratch}" | lines)"
check "another values file counts under chart/file" "1" "$(grep -c "$(val dots/values-extra.yaml p)" <<<"${got//|/$'\n'}")"
want="$(sch dots dotted.key | sed 's/dotted.key/"dotted.key"/')|$(sch dots top)|$(sch dots top.inner)"
check "schema property paths are listed" "${want}" "$(bash "${script}" "${scratch}" | grep '^chart-schema' | lines)"

# Invalid YAML fails.
printf 'a: [unclosed\n' > "${scratch}/dots/values.yaml"
if bash "${script}" "${scratch}" >/dev/null 2>&1; then bad=0; else bad=1; fi
check "invalid YAML exits non-zero" "1" "${bad}"

check "the committed inventory matches the charts" "$(cat "${inventory}")" "$(bash "${script}")"

exit "${fail}"
