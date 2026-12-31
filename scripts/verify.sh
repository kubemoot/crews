#!/usr/bin/env bash
# The one local command for this repository: runs what CI's short gate runs, per project, so
# local and CI cannot drift. CI calls it with a project name; the pre-push hook calls it with
# none and it verifies the projects the push changed.
#
# Usage: scripts/verify.sh [all | release-scripts | oguide-search]...
#   no argument  the projects changed since origin/main (and the working tree)
#   --push       first argument: lint only, no tests (what the pre-push hook runs). The tests of
#                the touched crew are run while developing, and CI runs the full short gate
#                before a merge, so the push does not run them a third time.
#   all          every project
#
# Projects:
#   release-scripts  brand copies, shellcheck, the script and chart render tests, ruff, the
#                    fitness suite builder tests, the CRD schema check of every rendered Kubemoot
#                    object (ci-release-scripts.yaml)
#   oguide-search    the Go search server: tidy check, lint, tests (ci-oguide-search.yaml)
# Needs: shellcheck, helm, yq, curl and python3 for release-scripts; go for oguide-search. The tests that
# source release-lib.sh get it from release-actions at the commit CI pins (cached under ~/.cache).
set -euo pipefail

# A git hook runs with GIT_DIR set, which would point every git command below (including the
# ones that clone release-actions into the cache) at this repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "${repo}"

# changed_files: paths changed since the merge base with origin/main, plus uncommitted ones.
changed_files() {
  local base
  base="$(git merge-base HEAD origin/main 2>/dev/null || echo HEAD)"
  { git diff --name-only "${base}" HEAD; git diff --name-only HEAD; git ls-files --others --exclude-standard; } | sort -u
}

# projects_for: the projects the changed paths belong to (one per line).
projects_for() {
  local f
  while IFS= read -r f; do
    case "${f}" in
      oguide-crew/search-server-go/*|oguide-crew/search-server/server.py|.golangci.yml|.github/scripts/golangci-lint.sh|.github/scripts/go-build-static.sh|.github/workflows/ci-oguide-search.yaml|.github/workflows/build-go-binary-image.yaml)
        echo oguide-search ;;
    esac
    case "${f}" in
      oguide-crew/search-server-go/*) ;;
      *) echo release-scripts ;;
    esac
  done | sort -u
}

# release_lib: path of release-lib.sh. RELEASE_LIB wins (CI's setup action sets it; CI never
# fetches). Otherwise a checkout of kubemoot/release-actions at the commit the workflow pins,
# fetched by commit id so git verifies the content, cached.
release_lib() {
  if [ -n "${RELEASE_LIB:-}" ]; then echo "${RELEASE_LIB}"; return; fi
  if [ -n "${CI:-}" ]; then echo "verify: RELEASE_LIB is not set; the release-actions setup action sets it in CI" >&2; return 1; fi
  local sha dir
  sha="$(sed -n 's|.*kubemoot/release-actions/setup@\([0-9a-f]\{40\}\).*|\1|p' .github/workflows/ci-release-scripts.yaml | sed -n 1p)"
  [ -n "${sha}" ] || { echo "verify: no release-actions pin in ci-release-scripts.yaml; set RELEASE_LIB" >&2; return 1; }
  dir="${XDG_CACHE_HOME:-${HOME}/.cache}/kubemoot-verify/release-actions-${sha}"
  if [ "$(git -C "${dir}" rev-parse HEAD 2>/dev/null || true)" != "${sha}" ]; then
    rm -rf "${dir}"
    mkdir -p "${dir}"
    git -C "${dir}" init -q
    git -C "${dir}" fetch -q --depth 1 https://github.com/kubemoot/release-actions.git "${sha}"
    git -C "${dir}" checkout -q FETCH_HEAD
  fi
  echo "${dir}/release-lib.sh"
}

# ruff_bin: ruff at the version scripts/requirements-lint.txt pins: the one on PATH when it
# matches (CI installs it), else a hash-locked install into a cached virtual environment.
ruff_bin() {
  local want venv
  want="$(sed -n 's/^ruff==\([0-9.]*\).*/\1/p' scripts/requirements-lint.txt)"
  [ -n "${want}" ] || { echo "verify: no ruff==X.Y.Z pin in scripts/requirements-lint.txt" >&2; return 1; }
  if command -v ruff >/dev/null && [ "$(ruff --version)" = "ruff ${want}" ]; then command -v ruff; return; fi
  venv="${XDG_CACHE_HOME:-${HOME}/.cache}/kubemoot-verify/crews-ruff-${want}"
  if [ ! -x "${venv}/bin/ruff" ]; then
    python3 -m venv "${venv}"
    "${venv}/bin/python" -m pip install --quiet --require-hashes -r scripts/requirements-lint.txt
  fi
  echo "${venv}/bin/ruff"
}

# The shell lint, shared by the full gate and the push gate.
lint_shell_scripts() {
  shellcheck -x .github/scripts/*.sh scripts/verify.sh scripts/check-shared-statements.sh scripts/check-crd-schemas.sh scripts/check-docs-review-chart.sh scripts/kubemoot-chart-lib.sh scripts/surface-inventory.sh tests/test-surface-inventory.sh tests/test-shared-statements.sh tests/test-workspace-bucket.sh tests/test-crd-schemas.sh tests/test-docs-review-chart.sh tests/test-shell-crew-kinds.sh tests/test-moot-examples.sh
}

# run CMD...: prints the command, and runs it unless VERIFY_DRY_RUN is set (the test reads the plan).
run() {
  echo "+ $*"
  if [ -z "${VERIFY_DRY_RUN:-}" ]; then "$@"; fi
}

# push_project PROJECT: lint only. No test runs here.
push_project() {
  case "$1" in
    release-scripts)
      run scripts/brand-sync.sh check
      run lint_shell_scripts
      run "$(ruff_bin)" check . ;;
    oguide-search) (cd oguide-crew/search-server-go && run go vet ./... && run ../../.github/scripts/golangci-lint.sh) ;;
    *) echo "verify: unknown project '$1' (release-scripts, oguide-search, all)" >&2; return 2 ;;
  esac
}

verify_release_scripts() {
  local lib ruff
  lib="$(release_lib)"
  ruff="$(ruff_bin)"
  scripts/brand-sync.sh check
  scripts/brand-sync.test.sh
  lint_shell_scripts
  (
    export RELEASE_LIB="${lib}"
    # Every test script, found by glob: a hand-kept list let three tests never run.
    local t
    for t in .github/scripts/test-*.sh */tests/test-*.sh tests/test-*.sh; do
      echo "==> bash ${t}"
      bash "${t}"
    done
    bash scripts/check-shared-statements.sh
    # The Vale word lists come from the shared style (a kubemoot-docs checkout in .kubemoot-docs-style, which CI
    # makes); a developer host without it skips the check, CI fails without it.
    if [ -d .kubemoot-docs-style/.vale/styles/Kubemoot ] || [ -n "${CI:-}" ]; then
      bash scripts/check-docs-review-chart.sh
    else
      echo "verify: no .kubemoot-docs-style checkout, so check-docs-review-chart.sh is skipped (CI runs it)"
    fi
    bash scripts/check-crd-schemas.sh
  )
  "${ruff}" check .
  python3 -m unittest discover -s scripts -p 'test_*.py' -v
}

verify_oguide_search() {
  cd oguide-crew/search-server-go
  go mod tidy -diff
  ../../.github/scripts/golangci-lint.sh
  # The race detector needs cgo and a C compiler; the in-cluster runners have neither.
  local race=""
  if [ "$(go env CGO_ENABLED)" = 1 ] && command -v "$(go env CC)" >/dev/null; then race=-race; fi
  go test ${race:+"${race}"} -coverprofile=coverage.out ./...
}

push=""
if [ "${1:-}" = --push ]; then push=yes; shift; fi
targets=("$@")
if [ "${#targets[@]}" -eq 0 ]; then
  mapfile -t targets < <(changed_files | projects_for)
  if [ "${#targets[@]}" -eq 0 ]; then echo "verify: no project changed"; exit 0; fi
elif [ "${targets[0]}" = all ]; then
  targets=(release-scripts oguide-search)
fi

for t in "${targets[@]}"; do
  echo "==> verify ${t}"
  if [ -n "${push}" ]; then
    (push_project "${t}")
    continue
  fi
  case "${t}" in
    release-scripts) (verify_release_scripts) ;;
    oguide-search) (verify_oguide_search) ;;
    *) echo "verify: unknown project '${t}' (release-scripts, oguide-search, all)" >&2; exit 2 ;;
  esac
done
echo "verify: ${targets[*]} passed"
