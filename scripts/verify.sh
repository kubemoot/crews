#!/usr/bin/env bash
# The one local command for this repository: runs what CI's short gate runs, per project, so
# local and CI cannot drift. CI calls it with a project name; the pre-push hook calls it with
# none and it verifies the projects the push changed.
#
# Usage: scripts/verify.sh [all | release-scripts | oguide-search]...
#   no argument  the projects changed since origin/main (and the working tree)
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
  sha="$(sed -n 's|.*kubemoot/release-actions/setup@\([0-9a-f]\{40\}\).*|\1|p' .github/workflows/ci-release-scripts.yaml | head -1)"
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

verify_release_scripts() {
  local lib ruff
  lib="$(release_lib)"
  ruff="$(ruff_bin)"
  scripts/brand-sync.sh check
  scripts/brand-sync.test.sh
  shellcheck -x .github/scripts/*.sh scripts/verify.sh scripts/check-shared-statements.sh scripts/check-crd-schemas.sh scripts/check-docs-review-chart.sh scripts/kubemoot-chart-lib.sh scripts/surface-inventory.sh tests/test-surface-inventory.sh tests/test-shared-statements.sh tests/test-crd-schemas.sh tests/test-docs-review-chart.sh
  (
    export RELEASE_LIB="${lib}"
    bash .github/scripts/test-require-staging.sh
    bash .github/scripts/test-staging-verdict.sh
    bash .github/scripts/test-push-token.sh
    bash .github/scripts/test-publish-release.sh
    bash .github/scripts/test-stamp-crew.sh
    bash .github/scripts/test-go-build-static.sh
    bash .github/scripts/test-retag-image.sh
    bash .github/scripts/test-create-github-releases.sh
    bash .github/scripts/test-fitness-scenarios.sh
    bash homelab-pilot-crew/tests/test-domains.sh
    bash homelab-pilot-crew/tests/test-advisors.sh
    bash homelab-pilot-crew/tests/test-placement-policy.sh
    bash homelab-pilot-crew/tests/test-quality-policy.sh
    bash homelab-pilot-crew/tests/test-access.sh
    bash homelab-pilot-crew/tests/test-prompt-tools.sh
    bash homelab-pilot-crew/tests/test-prompt-lint.sh
    bash homelab-pilot-crew/tests/test-rbac.sh
    bash homelab-pilot-crew/tests/test-resources.sh
    bash homelab-pilot-crew/tests/test-bus-access.sh
    bash kubemoot-fitness-crew/tests/test-render.sh
    bash oguide-crew/tests/test-render.sh
    bash tests/test-model-env.sh
    bash chat-crew/tests/test-render.sh
    bash coach-crew/tests/test-render.sh
    bash docs-review-crew/tests/test-render.sh
    bash tests/test-state-assumption.sh
    bash tests/test-claims-switch.sh
    bash tests/test-prompt-files.sh
    bash tests/test-shared-statements.sh
    bash scripts/check-shared-statements.sh
    bash tests/test-docs-review-chart.sh
    bash tests/test-surface-inventory.sh
    # The Vale word lists come from the shared style (a kubemoot-docs checkout in .kubemoot-docs-style, which CI
    # makes); a developer host without it skips the check, CI fails without it.
    if [ -d .kubemoot-docs-style/.vale/styles/Kubemoot ] || [ -n "${CI:-}" ]; then
      bash scripts/check-docs-review-chart.sh
    else
      echo "verify: no .kubemoot-docs-style checkout, so check-docs-review-chart.sh is skipped (CI runs it)"
    fi
    bash tests/test-crd-schemas.sh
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

targets=("$@")
if [ "${#targets[@]}" -eq 0 ]; then
  mapfile -t targets < <(changed_files | projects_for)
  if [ "${#targets[@]}" -eq 0 ]; then echo "verify: no project changed"; exit 0; fi
elif [ "${targets[0]}" = all ]; then
  targets=(release-scripts oguide-search)
fi

for t in "${targets[@]}"; do
  echo "==> verify ${t}"
  case "${t}" in
    release-scripts) (verify_release_scripts) ;;
    oguide-search) (verify_oguide_search) ;;
    *) echo "verify: unknown project '${t}' (release-scripts, oguide-search, all)" >&2; exit 2 ;;
  esac
done
echo "verify: ${targets[*]} passed"
