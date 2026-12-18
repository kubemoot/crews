#!/usr/bin/env bash
# Every Kubemoot object a crew chart renders is valid against the Kubemoot CRD schemas, so a
# wrong field type or an unknown field fails the pull request, not the cluster's admission.
#
# The CRDs are read from the operator chart of kubemoot/kubemoot at the commit pinned in
# scripts/kubemoot-chart.ref (the fetch scripts/kubemoot-chart-lib.sh shares with
# check-shared-statements.sh), converted to JSON schemas by kubeconform's own
# openapi2jsonschema.py, and checked by kubeconform in strict mode (an unknown field fails).
# Only the objects of the kubemoot.ai API groups are checked; core Kubernetes kinds are not
# (that would need schemas fetched from another site), and a kubemoot.ai kind without a CRD fails.
#
# What is rendered: each chart directory with a Chart.yaml (helm template, default values) and
# each line of scripts/crd-schema-renders.txt (a chart and helm arguments).
# With file arguments the check validates those manifests instead (the tests use this).
#
# Pins (nothing unpinned is downloaded): kubeconform by version and sha256 per platform, the
# converter by the kubeconform commit it is fetched at and its sha256, PyYAML by hash in
# scripts/requirements-schema.txt. KUBEMOOT_CHART_DIR names a local operator chart (wins over
# the pin); CREWS_ROOT names another repository root to render.
#
# Usage: scripts/check-crd-schemas.sh [MANIFEST...]   (exit 0 = all valid; 1 = at least one
#        object is invalid, each reported with its field; 2 = the check could not run)
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="${CREWS_ROOT:-$(cd "$here/.." && pwd)}"
cache="${XDG_CACHE_HOME:-$HOME/.cache}/kubemoot-verify"
kubeconform_version="0.8.0"
converter_commit="6ae8c45bc156ceeb1d421e9b217cfc0c7ba5828d"
converter_sha256="d145babfbb765004030764e1b4e518bfb7a4bd7f111691a08fa57983b81881f3"
group_pattern='^kubemoot\.ai/'
# shellcheck source=SCRIPTDIR/kubemoot-chart-lib.sh
. "$here/kubemoot-chart-lib.sh"

# indent: the stdin text, indented under its FAIL line.
indent() { sed 's/^/     /'; }
die() { echo "check-crd-schemas: $*" >&2; exit 2; }

# kubeconform_sha256: the pinned sha256 of the release archive for this platform.
kubeconform_sha256() {
  case "$1" in
    linux-amd64) echo 9bc2bffbf71f261128533edaf912153948b7ff238f9a531ae6d34466ec287883 ;;
    linux-arm64) echo 1f53fc8e81258197a35e8603054162a5af1de8c5af13746c71ab680d9534ed87 ;;
    darwin-arm64) echo f84f4dfbebf4a6b0b230385fa065a39ea35e02608c2b50d025dcf64775a69d67 ;;
    darwin-amd64) echo 71dbc87ac9f24099a62b93570e65aa06312ba6ac8aea63b7f86e9d999edf5a92 ;;
    *) return 1 ;;
  esac
}

# verified_download URL SHA256 DEST: fetch URL to DEST only when its sha256 matches.
verified_download() {
  local tmp
  tmp="$(mktemp)"
  curl -fsSL --retry 3 -o "$tmp" "$1" || { rm -f "$tmp"; die "cannot download $1"; }
  if [ "$(sha256sum "$tmp" | cut -d' ' -f1)" != "$2" ]; then
    rm -f "$tmp"
    die "$1 does not match its pinned sha256 $2"
  fi
  mv "$tmp" "$3"
}

# kubeconform_bin: the pinned kubeconform binary, downloaded and verified once into the cache.
kubeconform_bin() {
  local os arch platform dir
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  arch="$(uname -m)"
  case "$arch" in x86_64) arch=amd64 ;; aarch64) arch=arm64 ;; *) ;; esac
  platform="${os}-${arch}"
  dir="$cache/kubeconform-$kubeconform_version-$platform"
  if [ ! -x "$dir/kubeconform" ]; then
    local sum archive
    sum="$(kubeconform_sha256 "$platform")" || die "no pinned kubeconform for $platform"
    mkdir -p "$dir"
    archive="$dir/kubeconform.tar.gz"
    verified_download "https://github.com/yannh/kubeconform/releases/download/v$kubeconform_version/kubeconform-$platform.tar.gz" "$sum" "$archive"
    tar -xzf "$archive" -C "$dir" kubeconform
  fi
  echo "$dir/kubeconform"
}

# converter_python: python3 with PyYAML, a hash-locked virtual environment in the cache.
converter_python() {
  local want venv
  want="$(sed -n 's/^pyyaml==\([0-9.]*\).*/\1/p' "$here/requirements-schema.txt")"
  [ -n "$want" ] || die "no pyyaml==X.Y.Z pin in scripts/requirements-schema.txt"
  venv="$cache/crews-pyyaml-$want"
  if [ ! -x "$venv/bin/python" ]; then
    python3 -m venv "$venv"
    "$venv/bin/python" -m pip install --quiet --require-hashes -r "$here/requirements-schema.txt"
  fi
  echo "$venv/bin/python"
}

# converter_script: kubeconform's openapi2jsonschema.py at the pinned commit, verified by sha256.
converter_script() {
  local file="$cache/openapi2jsonschema-$converter_commit.py"
  [ -f "$file" ] || verified_download "https://raw.githubusercontent.com/yannh/kubeconform/$converter_commit/scripts/openapi2jsonschema.py" "$converter_sha256" "$file"
  echo "$file"
}

# schema_dir CHART: the JSON schemas of the CRDs of CHART (a directory name per chart commit
# and CRD set), converted once.
schema_dir() {
  local chart="$1" key dir tmp py script
  [ -d "$chart/crds" ] || die "$chart holds no crds directory; bump scripts/kubemoot-chart.ref to a commit on kubemoot main"
  key="$(cat "$chart"/crds/*.yaml | sha256sum | cut -c1-16)"
  dir="$cache/crd-schemas-$key"
  if [ ! -d "$dir" ]; then
    py="$(converter_python)"
    script="$(converter_script)"
    tmp="$(mktemp -d)"
    (cd "$tmp" && FILENAME_FORMAT='{kind}_{version}' "$py" -I "$script" "$chart"/crds/*.yaml >/dev/null) || die "the CRDs of $chart do not convert to JSON schemas"
    mv "$tmp" "$dir"
  fi
  echo "$dir"
}

# kubemoot_objects: the kubemoot.ai documents of a multi-document YAML stream on stdin.
kubemoot_objects() {
  yq "select(.apiVersion | test(\"$group_pattern\"))"
}

# validate LABEL: validate the kubemoot.ai objects on stdin; prints the failures under LABEL.
validate() {
  local label="$1" out
  if out="$(kubemoot_objects | "$kubeconform" -strict -summary -schema-location "$schemas/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" - 2>&1)"; then
    echo "ok   $label: $(tail -1 <<<"$out" | sed 's/^Summary: //')"
  else
    echo "FAIL $label" >&2
    indent <<<"$out" >&2
    failures=$((failures + 1))
  fi
}

# render_chart CHART ARGS...: the chart rendered with helm, in the repository root.
render_chart() {
  local chart="$1"
  shift
  (cd "$repo" && helm template t "$chart" -n recursive-dogfooding "$@")
}

# validate_render CHART ARGS...: render, then validate; a render that fails counts as a failure.
validate_render() {
  local label="$*" rendered
  if ! rendered="$(render_chart "$@" 2>&1)"; then
    echo "FAIL $label: helm template failed" >&2
    indent <<<"$rendered" >&2
    failures=$((failures + 1))
    return
  fi
  validate "$label" <<<"$rendered"
}

# validate_charts: the default render of every chart directory, then each line of the renders file.
validate_charts() {
  local chartfile chart line args
  for chartfile in "$repo"/*/Chart.yaml; do
    [ -f "$chartfile" ] || continue
    chart="$(basename "$(dirname "$chartfile")")"
    validate_render "$chart"
  done
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    read -ra args <<<"$line"
    validate_render "${args[@]}"
  done <"$here/crd-schema-renders.txt"
}

command -v helm >/dev/null || die "helm is required"
command -v yq >/dev/null || die "yq is required"
chart="$(chart_dir)" || exit 2
schemas="$(schema_dir "$chart")"
kubeconform="$(kubeconform_bin)"
failures=0

if [ "$#" -gt 0 ]; then
  for manifest in "$@"; do validate "file $manifest" <"$manifest"; done
else
  validate_charts
fi
[ "$failures" -eq 0 ] || exit 1
echo "every Kubemoot object validates against the CRD schemas"
