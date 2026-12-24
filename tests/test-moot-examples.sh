#!/usr/bin/env bash
# A Moot is cluster-scoped, so no `kind: Moot` example in any README carries metadata.namespace.
# Every fenced yaml block of every README.md is read; a block that holds such an example, or one
# yq cannot read while it says `kind: Moot`, fails with the file's name. The sources of the install
# notes (templates/NOTES.txt and templates/*.tpl) are read too: they print no namespaced Moot
# manifest, no `<namespace>/moot` and no claim that a namespace without a Moot has no door. Needs yq.
# Run from anywhere: tests/test-moot-examples.sh   (exit 0 = all passed)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}

# yaml_blocks FILE DIR: write each fenced yaml block of FILE to DIR/<n>.yaml, its indent removed.
yaml_blocks() {
  awk -v dir="$2" '
    inside && /^[ \t]*```[ \t]*$/ { inside = 0; close(out); next }
    inside { print substr($0, indent + 1) > out; next }
    /^[ \t]*```(yaml|yml)[ \t]*$/ { inside = 1; indent = index($0, "`") - 1; out = dir "/" (++n) ".yaml" }
  ' "$1"
}

# bad_examples ROOT: one line for each README.md under ROOT and each of its bad Moot examples.
bad_examples() {
  local readme dir block found
  while IFS= read -r readme; do
    dir="$(mktemp -d "$work/blocks.XXXXXX")"
    yaml_blocks "$readme" "$dir"
    for block in "$dir"/*.yaml; do
      if [ ! -f "$block" ] || ! grep -q '^kind: Moot[[:space:]]*$' "$block"; then continue; fi
      if ! found="$(yq -N 'select(.kind == "Moot" and (.metadata | has("namespace"))) | .metadata.name' "$block" 2>&1)"; then
        echo "${readme#"$1"/}: a Moot example is not readable YAML: $found"
      elif [ -n "$found" ]; then
        echo "${readme#"$1"/}: the Moot example $found carries metadata.namespace; a Moot is cluster-scoped"
      fi
    done
  done < <(find "$1" -name .git -prune -o -name README.md -print | sort)
}

# bad_notes ROOT: one line for each stale Moot statement in the install note sources under ROOT.
# A manifest is read as the `kind: Moot` line and the three lines after it.
bad_notes() {
  local file
  while IFS= read -r file; do
    awk -v file="${file#"$1"/}" '
      /kind: Moot/ { window = 4 }
      window > 0 && /namespace:/ { print file ": the Moot manifest carries a namespace; a Moot is cluster-scoped" }
      window > 0 { window-- }
      /}}\/moot([^-a-z]|$)/ { print file ": names the Moot <namespace>/moot; it is named for the namespace" }
      /no Moot gets no door/ { print file ": says a namespace with no Moot gets no door; the default Moot serves it" }
    ' "$file"
  done < <(find "$1" -name .git -prune -o \( -path '*/templates/NOTES.txt' -o -path '*/templates/*.tpl' \) -print | sort)
}

check "no README has a namespaced Moot example" "" "$(bad_examples "$root")"
check "no install note describes a namespaced Moot" "" "$(bad_notes "$root")"

# fixture DIR METADATA: a README with one indented Moot example whose metadata holds METADATA.
fixture() {
  mkdir -p "$1"
  # shellcheck disable=SC2016 # the backticks are the fixture's markdown fence
  printf '# x\n\n  ```yaml\n  apiVersion: kubemoot.ai/v1alpha1\n  kind: Moot\n  metadata:\n%b  spec: {}\n  ```\n' "$2" >"$1/README.md"
}
fixture "$work/good/crew" '    name: pilot\n'
check "a cluster-scoped example passes" "" "$(bad_examples "$work/good")"
fixture "$work/bad/crew" '    name: moot\n    namespace: pilot\n'
check "a namespaced example is named with its file" \
  "crew/README.md: the Moot example moot carries metadata.namespace; a Moot is cluster-scoped" \
  "$(bad_examples "$work/bad")"
fixture "$work/broken/crew" '    name: [pilot\n'
check "an unreadable example is named" 1 "$(bad_examples "$work/broken" | grep -c '^crew/README.md: a Moot example is not readable' || true)"

# note DIR TEXT: a chart under DIR whose install notes are TEXT.
note() {
  mkdir -p "$1/crew/templates"
  printf '%b\n' "$2" >"$1/crew/templates/NOTES.txt"
}
note "$work/notes-good" '  kind: Moot\n  metadata: {name: {{ .Release.Namespace }}}\nasked at {{ .Release.Namespace }}/moot-door'
check "true install notes pass" "" "$(bad_notes "$work/notes-good")"
note "$work/notes-inline" '  kind: Moot\n  metadata: {name: moot, namespace: x}'
check "a namespaced manifest in the notes is named" 1 "$(bad_notes "$work/notes-inline" | grep -c '^crew/templates/NOTES.txt: the Moot manifest carries a namespace' || true)"
note "$work/notes-ref" 'Apply the Moot ({{ .Release.Namespace }}/moot) once'
check "a <namespace>/moot name in the notes is named" 1 "$(bad_notes "$work/notes-ref" | grep -c 'names the Moot <namespace>/moot' || true)"
note "$work/notes-door" 'A namespace with no Moot gets no door for this crew.'
check "a no-door claim in the notes is named" 1 "$(bad_notes "$work/notes-door" | grep -c 'gets no door' || true)"

[ "$failures" = 0 ] || exit 1
echo "all passed"
