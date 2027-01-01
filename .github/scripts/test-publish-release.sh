#!/usr/bin/env bash
# Tests for publish-release.sh (crews): a throwaway repository with crew charts as git
# holds them (0.0.0 versions and image tags), release-candidate tags on the built
# commits, and a bare origin; `helm push`, `helm registry`, and cosign are stubbed, `helm
# show values` reads the candidate charts' values from a stub Harbor, `helm package` is
# real.
# Usage: RELEASE_LIB=<release-actions>/release-lib.sh bash .github/scripts/test-publish-release.sh
#        (exit 0 = all passed; in CI the release-actions setup action sets RELEASE_LIB)
set -euo pipefail
# The release bot's token; the script moves it out of the environment and uses it only for git push.
export GH_APP_TOKEN=test-release-token

here="$(cd "$(dirname "$0")" && pwd)"
command -v helm >/dev/null || { echo "helm is required"; exit 1; }
[ -f "${RELEASE_LIB:-}" ] || { echo "RELEASE_LIB must point to release-lib.sh from kubemoot/release-actions"; exit 1; }
real_helm="$(command -v helm)"

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}

root="$(mktemp -d)"
# Pushes into the scratch repositories start git's automatic gc in the background,
# which races the cleanup below ("Directory not empty"); the test needs no gc.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=gc.auto GIT_CONFIG_VALUE_0=0
trap 'rm -rf "$root"' EXIT
export LOG="${root}/calls.log" SIGNED_STATE="${root}/signed"
mkdir -p "${root}/bin" "$SIGNED_STATE"
touch "$LOG"
# cosign stub: a signature is a file in SIGNED_STATE named for the reference; verify
# finds it. COSIGN_FAIL makes signing a reference that contains it fail; COSIGN_BROKEN
# makes cosign not run.
cat > "${root}/bin/cosign" <<'EOF'
#!/usr/bin/env bash
echo "cosign $*" >> "$LOG"
[ -z "${COSIGN_BROKEN:-}" ] || exit 127
case "$1" in
  version) printf 'GitVersion:    v3.0.2\nGitCommit:     test\n' ;;
  login) exit 0 ;;
  verify) [ -f "$SIGNED_STATE/$(echo "$2" | tr '/:@' '___')" ] ;;
  sign)
    ref="${*: -1}"
    [ -z "${COSIGN_FAIL:-}" ] || [[ "$ref" != *"${COSIGN_FAIL}"* ]] || exit 1
    touch "$SIGNED_STATE/$(echo "$ref" | tr '/:@' '___')" ;;
  *) exit 1 ;;
esac
EOF
# helm stub: a push to the release registry reports the package's sha256 as its digest
# on stderr, as helm does; HELM_NO_DIGEST leaves the digest out.
cat > "${root}/bin/helm" <<EOF
#!/usr/bin/env bash
case "\$1" in
  registry) echo "helm \$*" >> "\$LOG"; exit 0 ;;
  push)
    echo "helm \$*" >> "\$LOG"
    case "\$3" in
      oci://ghcr.test/*)
        echo "Pushed: \${3#oci://}/\$(basename "\$2" .tgz)" >&2
        [ -n "\${HELM_NO_DIGEST:-}" ] || echo "Digest: sha256:\$(sha256sum "\$2" | cut -d' ' -f1)" >&2 ;;
    esac
    exit 0 ;;
  show)
    [ "\$2" = values ] || exec "${real_helm}" "\$@"
    echo "helm \$*" >> "\$LOG"
    ref=""; ver=""; prev=""
    for a in "\$@"; do
      case "\$a" in oci://*) ref="\${a##*/}" ;; esac
      [ "\$prev" = "--version" ] && ver="\$a"
      prev="\$a"
    done
    exec cat "${root}/harbor/\${ref}-\${ver}.values.yaml" 2>/dev/null ;;
esac
exec "${real_helm}" "\$@"
EOF
# crane stub: login reads the token, a copy adds the destination tag to the digest table, a
# digest read looks the reference up in it. CRANE_COPY_FAIL makes a copy fail.
cat > "${root}/bin/crane" <<'EOF'
#!/usr/bin/env bash
echo "crane $*" >> "$LOG"
case "$1" in
  auth) cat > /dev/null; exit 0 ;;
  copy)
    shift; [ "$1" != --insecure ] || shift
    [ -z "${CRANE_COPY_FAIL:-}" ] || exit 1
    printf '%s=%s\n' "${2##*/}" "${1##*@}" >> "$DIGESTS" ;;
  digest) shift; [ "$1" != --insecure ] || shift; grep -m1 "^${1##*/}=" "$DIGESTS" | cut -d= -f2 | grep . ;;
  *) exit 1 ;;
esac
EOF
chmod +x "${root}/bin/helm" "${root}/bin/cosign" "${root}/bin/crane"
export PATH="${root}/bin:${PATH}"
mkdir -p "${root}/harbor"
# harbor_candidate CREW VERSION IMAGE_TAG: the values.yaml the candidate chart was
# packaged with (its stamped Kubemoot image tag).
harbor_candidate() {
  printf 'global:\n  imageRegistry: ghcr.io/kubemoot\ntools:\n  sandbox:\n    image: "code-sandbox:%s"\n' "$3" \
    > "${root}/harbor/$1-$2.values.yaml"
}

git init -q --bare "${root}/origin.git"
git clone -q "${root}/origin.git" "${root}/repo" 2>/dev/null
cd "${root}/repo"
git config user.email test@example.com
git config user.name test
git checkout -q -b main
# crew_chart NAME [IMAGE_TAG]: a crew chart as git holds it (default image tag 0.0.0).
crew_chart() {
  mkdir -p "$1"
  printf 'apiVersion: v2\nname: %s\nversion: 0.0.0\nappVersion: 0.0.0\n' "$1" > "$1/Chart.yaml"
  printf 'global:\n  imageRegistry: ghcr.io/kubemoot\ntools:\n  sandbox:\n    image: "code-sandbox:%s"\n' "${2:-0.0.0}" > "$1/values.yaml"
}
crew_chart alpha
crew_chart beta
crew_chart gamma
git add -A; git commit -q -m "chore: init"
git tag -a alpha-v0.4.6 -m f; git tag -a beta-v0.30.0 -m f; git tag -a gamma-v0.2.0 -m f

# Each candidate tag marks the commit its release workflow built; no version commit follows.
echo "# alpha" > alpha/README.md; git add alpha; git commit -q -m "feat(alpha): new scenario"
git tag -a alpha-v0.5.0-rc.0 -m rc
harbor_candidate alpha 0.5.0-rc.0 0.17.0
alpha_rc=$(git rev-parse HEAD)
echo "# beta" > beta/README.md; git add beta; git commit -q -m "fix(beta): prompt wording"
git tag -a beta-v0.30.1-rc.0 -m rc
harbor_candidate beta 0.30.1-rc.0 0.16.31
echo "# alpha later" >> alpha/README.md; git commit -q -am "fix(alpha): later, not built"
git push -q origin main --tags 2>/dev/null
git fetch -q origin
main_before=$(git rev-parse origin/main)

export REGISTRY=harbor.test RELEASE_REGISTRY=ghcr.test/kubemoot GHCR_USERNAME=u GHCR_TOKEN=t
export CREWS="alpha beta gamma"
# Kubemoot's repository (its tags) and the digest of each image in Harbor, which the
# stub below reads from a "<name>:<tag>=<digest>" table instead of running crane.
git init -q "${root}/kubemoot-src"
git -C "${root}/kubemoot-src" -c user.email=t@e -c user.name=t commit -q --allow-empty -m init
git clone -q --bare "${root}/kubemoot-src" "${root}/kubemoot.git"
export KUBEMOOT_REMOTE="${root}/kubemoot.git"
kubemoot_tag() {
  git -C "${root}/kubemoot-src" tag "$1"
  git -C "${root}/kubemoot-src" push -q "${root}/kubemoot.git" "$1"
}
export DIGESTS="${root}/digests"
: > "$DIGESTS"
cat > "${root}/bin/digest-stub" <<'EOF'
#!/usr/bin/env bash
ref="${1##*/}"
grep -m1 "^${ref}=" "$DIGESTS" | cut -d= -f2 | grep .
EOF
chmod +x "${root}/bin/digest-stub"
export RL_DIGEST_CMD=digest-stub
# The variables GitHub Actions sets for a job with id-token: write.
export ACTIONS_ID_TOKEN_REQUEST_URL=https://oidc.test ACTIONS_ID_TOKEN_REQUEST_TOKEN=t GITHUB_WORKFLOW_REF=kubemoot/crews/.github/workflows/publish-release.yaml@refs/heads/main
run_publish() {
  : > "${root}/gh-$1"
  GITHUB_OUTPUT="${root}/gh-$1" OUT_DIR="${root}/out-$1" bash "${here}/publish-release.sh" > "${root}/run-$1.log" 2>&1
}

# Dry run.
DRY_RUN=true run_publish dry && status=0 || status=$?
check "dry run succeeds" 0 "$status"
out="$(cat "${root}/run-dry.log")"
check "plans alpha" 1 "$(grep -c 'alpha: alpha-v0.5.0-rc.0 -> alpha-v0.5.0' <<<"$out")"
check "plans beta" 1 "$(grep -c 'beta: beta-v0.30.1-rc.0 -> beta-v0.30.1' <<<"$out")"
check "skips a crew with no candidate" 1 "$(grep -c 'gamma: no release candidate' <<<"$out")"
check "packages alpha from its candidate commit" 1 "$(tar -xzOf "${root}/out-dry/alpha-0.5.0.tgz" alpha/Chart.yaml | grep -c '^version: 0.5.0$')"
check "stamps the final appVersion" 1 "$(tar -xzOf "${root}/out-dry/alpha-0.5.0.tgz" alpha/Chart.yaml | grep -c '^appVersion: 0.5.0$')"
check "pins the Kubemoot image the candidate ran" 1 "$(tar -xzOf "${root}/out-dry/alpha-0.5.0.tgz" alpha/values.yaml | grep -c '"code-sandbox:0.17.0"')"
check "beta pins its own candidate's image" 1 "$(tar -xzOf "${root}/out-dry/beta-0.30.1.tgz" beta/values.yaml | grep -c '"code-sandbox:0.16.31"')"
check "no 0.0.0 left in the final chart" 0 "$(tar -xzOf "${root}/out-dry/alpha-0.5.0.tgz" | grep -c '0\.0\.0' || true)"
check "reads the candidate charts from Harbor" 2 "$(grep -c '^helm show values .*oci://harbor.test/crews/' "$LOG")"
check "git keeps 0.0.0" "0.0.0|0.0.0" "$(sed -n 's/^version: //p' alpha/Chart.yaml)|$(grep -o 'code-sandbox:[0-9.]*' alpha/values.yaml | cut -d: -f2)"
check "leaves out later work" 0 "$(tar -xzOf "${root}/out-dry/alpha-0.5.0.tgz" alpha/README.md | grep -c 'alpha later' || true)"
check "alpha notes are alpha only" 0 "$(grep -c 'beta' "${root}/out-dry/alpha.md" || true)"
check "alpha notes list its feature" 1 "$(grep -c '^- New scenario (' "${root}/out-dry/alpha.md")"
# A crew's highlights lead its notes only.
mkdir -p .github/release-highlights
printf '<!-- release: 0.5.0 -->\nAlpha learns a scenario.\n\n### New\n\n- The new scenario.\n' > .github/release-highlights/alpha.md
DRY_RUN=true run_publish hl && status=0 || status=$?
check "a dry run with a crew highlights file succeeds" 0 "$status"
check "alpha notes carry its highlights before the list" 1 "$(awk '/^- The new scenario\./{h=NR} /^## Changes since/{c=NR} END{print (h && c && h < c) ? 1 : 0}' "${root}/out-hl/alpha.md")"
check "beta notes carry no highlights" 0 "$(grep -c 'Alpha learns' "${root}/out-hl/beta.md" || true)"
rm -rf .github/release-highlights
# The run's highlights lead every release; their marker names the lead release (alpha).
printf '<!-- release: 0.5.0 -->\nTwo crews move.\n\n### Fixed\n\n- Both of them.\n' > .github/release-highlights.md
DRY_RUN=true run_publish runhl && status=0 || status=$?
check "a dry run with run highlights succeeds" 0 "$status"
check "they lead every release" "Two crews move.|Two crews move." \
  "$(head -n 1 "${root}/out-runhl/alpha.md")|$(head -n 1 "${root}/out-runhl/beta.md")"
check "the install command follows them" 1 "$(awk '/^- Both of them\./{h=NR} /^helm install alpha /{i=NR} END{print (h && i && h < i) ? 1 : 0}' "${root}/out-runhl/alpha.md")"
printf '<!-- release: 0.30.1 -->\nStale.\n' > .github/release-highlights.md
: > "$LOG"
DRY_RUN=true run_publish stalehl && status=0 || status=$?
check "highlights for another release than the lead fail a dry run" "1|1" \
  "${status}|$(grep -c 'is for release 0.30.1, not 0.5.0' "${root}/run-stalehl.log")"
# A first crew with nothing to publish is not the lead: the next one is.
CREWS="gamma beta" DRY_RUN=true run_publish skiplead && status=0 || status=$?
check "the first published crew is the lead when an earlier one has no candidate" "0|Stale." \
  "${status}|$(head -n 1 "${root}/out-skiplead/beta.md")"
printf 'No marker.\n' > .github/release-highlights.md
DRY_RUN=false run_publish nomarker && status=0 || status=$?
check "unmarked highlights fail a real run before any push" "1|1|0" \
  "${status}|$(grep -c 'must open with <!-- release: 0.5.0 -->' "${root}/run-nomarker.log")|$(grep -c '^helm push' "$LOG" || true)"
rm -f .github/release-highlights.md
: > "$LOG"
# This repository's highlights are valid for the version their marker names, and the workflow names them.
highlights_version="$(sed -nE '1s/^<!-- release: ([0-9]+\.[0-9]+\.[0-9]+) -->$/\1/p' "${here}/../release-highlights.md")"
# shellcheck disable=SC2016 # expanded by the inner bash
check "the highlights file passes rl_highlights for the version it names" 1 \
  "$(bash -c 'source "$1"; text="$(rl_highlights "$2" "$3")" && [ -n "$text" ] && echo 1' _ "$RELEASE_LIB" "${here}/../release-highlights.md" "${highlights_version:-none}")"
check "publish-release.yaml names the highlights file" 1 \
  "$(grep -c '^ *RL_HIGHLIGHTS_FILE: \.github/release-highlights\.md$' "${here}/../workflows/publish-release.yaml")"
check "dry run pushes nothing" 0 "$(grep -c '^helm push' "$LOG" || true)"
check "dry run tags nothing" "" "$(git tag -l alpha-v0.5.0)"
check "dry run checks cosign and the signing identity" 1 \
  "$(grep -c '^signing: cosign v3.0.2, identity https://github.com/kubemoot/crews/.github/workflows/publish-release.yaml@refs/heads/main, issuer https://token.actions.githubusercontent.com$' <<<"$out")"
check "dry run plans signing each chart" 2 "$(grep -cE '^sign ghcr.test/kubemoot/charts/(alpha|beta)@.*\(dry run: not signed\)$' <<<"$out")"
check "dry run signs nothing" 0 "$(grep -cE '^cosign (sign|login)' "$LOG" || true)"
check "dry run records no signed subject" "[]" "$(sed -n 's/^subjects=//p' "${root}/gh-dry")"
check "dry run maps no provenance" 0 "$(wc -l < "${root}/out-dry/provenance.tsv" | tr -d ' ')"
check "dry run outputs the start point, then each published crew's candidate commit" "$(git rev-parse origin/main) $(git rev-list -n 1 alpha-v0.5.0-rc.0) $(git rev-list -n 1 beta-v0.30.1-rc.0)" "$(sed -n 's/^commits=//p' "${root}/gh-dry" | tail -n 1)"
GITHUB_ACTIONS=true ACTIONS_ID_TOKEN_REQUEST_URL='' DRY_RUN=true run_publish nooidc && status=0 || status=$?
check "a dry run in GitHub Actions without an OIDC token fails" "1|1" "${status}|$(grep -c 'needs permissions id-token: write' "${root}/run-nooidc.log")"
: > "$LOG"
ACTIONS_ID_TOKEN_REQUEST_URL='' DRY_RUN=false run_publish nooidcreal && status=0 || status=$?
check "a real run without an OIDC token fails before any push" "1|0" "${status}|$(grep -c '^helm push' "$LOG" || true)"
GHCR_TOKEN='' DRY_RUN=false run_publish notoken && status=0 || status=$?
check "a real run without a registry token fails before any push" "1|0" "${status}|$(grep -c '^helm push' "$LOG" || true)"
: > "$LOG"
GH_APP_TOKEN='' DRY_RUN=false run_publish nomint && status=0 || status=$?
check "a real run without the release token fails before any push" "1|0|1" "${status}|$(grep -c '^helm push' "$LOG" || true)|$(grep -c 'no release token' "${root}/run-nomint.log")"
GHCR_USERNAME='' GHCR_TOKEN='' DRY_RUN=true run_publish dryntoken && status=0 || status=$?
check "a dry run needs no registry token" 0 "${status}"
# GHCR is written with the workflow's own token, never a stored one.
check "no workflow reads a GHCR secret" "" "$(grep -n 'secrets.GHCR' "${here}"/../workflows/*.yaml || true)"
check "publish and attest hold packages: write" 2 "$(grep -c '^      packages: write' "${here}/../workflows/publish-release.yaml")"
COSIGN_BROKEN=1 DRY_RUN=true run_publish nocosign && status=0 || status=$?
check "a run where cosign does not run fails" "1|1" "${status}|$(grep -c 'cosign is required' "${root}/run-nocosign.log")"

# Unexpected input: a crew pinning a release-candidate image is refused before any push.
git checkout -q -b pin main
echo "# gamma" > gamma/README.md; git add gamma; git commit -q -m "fix(gamma): wording"
git tag -a gamma-v0.2.1-rc.0 -m rc
harbor_candidate gamma 0.2.1-rc.0 0.16.32-rc.1
git push -q origin pin:main --tags 2>/dev/null; git fetch -q origin
DRY_RUN=false run_publish rcpin && status=0 || status=$?
check "refuses a crew that pins a candidate image with no Kubemoot final" 1 "$status"
check "says why" 1 "$(grep -q 'publish Kubemoot first' "${root}/run-rcpin.log" && echo 1)"
check "pushes no chart when one crew is refused" 0 "$(grep -c '^helm push' "$LOG" || true)"
# The same candidate once Kubemoot has published, with a different image under the final tag.
kubemoot_tag code-sandbox-v0.16.32
printf '%s\n' "code-sandbox:0.16.32-rc.1=sha256:aaa" "code-sandbox:0.16.32=sha256:bbb" > "$DIGESTS"
DRY_RUN=true run_publish rcdiff && status=0 || status=$?
check "refuses a candidate whose final has a different digest" 1 "$status"
check "says to rebuild with force" 1 "$(grep -q 'rebuild the crew candidate with force' "${root}/run-rcdiff.log" && echo 1)"
# And with the same digest: the pin maps to the final.
printf '%s\n' "code-sandbox:0.16.32-rc.1=sha256:aaa" "code-sandbox:0.16.32=sha256:aaa" > "$DIGESTS"
DRY_RUN=true run_publish rcmatch && status=0 || status=$?
check "publishes a candidate whose final has the same digest" 0 "$status"
check "maps the candidate pin to its final" "1|0" \
  "$(tar -xzOf "${root}/out-rcmatch/gamma-0.2.1.tgz" gamma/values.yaml | grep -c '"code-sandbox:0.16.32"')|$(tar -xzOf "${root}/out-rcmatch/gamma-0.2.1.tgz" gamma/values.yaml | grep -c -- '-rc\.' || true)"
printf '%s\n' "code-sandbox:0.16.32=sha256:aaa" > "$DIGESTS"
DRY_RUN=true run_publish rcnodigest && status=0 || status=$?
check "refuses when the candidate's digest cannot be read" 1 "$status"
: > "$DIGESTS"
git push -q -f origin main:main 2>/dev/null; git push -q origin --delete gamma-v0.2.1-rc.0 2>/dev/null
git tag -d gamma-v0.2.1-rc.0 >/dev/null; git checkout -q main; git fetch -q --prune origin

# Unexpected input: a candidate chart missing from Harbor is refused before any push.
git checkout -q -b missing main
echo "# gamma" > gamma/README.md; git add gamma; git commit -q -m "fix(gamma): wording"
git tag -a gamma-v0.2.1-rc.1 -m rc
git push -q origin missing:main --tags 2>/dev/null; git fetch -q origin
DRY_RUN=true run_publish nochart && status=0 || status=$?
check "refuses a candidate missing from Harbor" 1 "$status"
check "names the missing chart" 1 "$(grep -c 'cannot read the candidate chart gamma 0.2.1-rc.1' "${root}/run-nochart.log")"
git push -q -f origin main:main 2>/dev/null; git push -q origin --delete gamma-v0.2.1-rc.1 2>/dev/null
git tag -d gamma-v0.2.1-rc.1 >/dev/null; git checkout -q main; git fetch -q --prune origin

# Unexpected input: a candidate's Harbor values without the Kubemoot image are refused.
git checkout -q -b noimage main
echo "# gamma" > gamma/README.md; git add gamma; git commit -q -m "fix(gamma): wording"
git tag -a gamma-v0.2.1-rc.2 -m rc
printf 'global:\n  imageRegistry: ghcr.io/kubemoot\n' > "${root}/harbor/gamma-0.2.1-rc.2.values.yaml"
git push -q origin noimage:main --tags 2>/dev/null; git fetch -q origin
DRY_RUN=true run_publish noimage && status=0 || status=$?
check "refuses a candidate chart without the image" 1 "$status"
git push -q -f origin main:main 2>/dev/null; git push -q origin --delete gamma-v0.2.1-rc.2 2>/dev/null
git tag -d gamma-v0.2.1-rc.2 >/dev/null; git checkout -q main; git fetch -q --prune origin

# A candidate whose values carry a typed final pin is packaged as it is, without a
# Harbor read.
git checkout -q -b legacy main
crew_chart gamma 0.14.4; git commit -q -am "fix(gamma): typed pin"
git tag -a gamma-v0.2.1-rc.3 -m rc
git push -q origin legacy:main --tags 2>/dev/null; git fetch -q origin
: > "$LOG"
DRY_RUN=true run_publish legacy && status=0 || status=$?
check "publishes a candidate with a typed final pin" 0 "$status"
check "keeps the typed pin" 1 "$(tar -xzOf "${root}/out-legacy/gamma-0.2.1.tgz" gamma/values.yaml | grep -c '"code-sandbox:0.14.4"')"
check "reads no Harbor values for it" 0 "$(grep -c 'crews/gamma' "$LOG" || true)"
git push -q -f origin main:main 2>/dev/null; git push -q origin --delete gamma-v0.2.1-rc.3 2>/dev/null
git tag -d gamma-v0.2.1-rc.3 >/dev/null; git checkout -q main; git fetch -q --prune origin
: > "$LOG"

# A signing failure stops the release before any tag, so no GitHub Release is written.
COSIGN_FAIL=charts/beta DRY_RUN=false run_publish signfail && status=0 || status=$?
check "a signing failure fails the release" "1|1" "${status}|$(grep -c 'signing ghcr.test/kubemoot/charts/beta@sha256:.* failed' "${root}/run-signfail.log")"
check "and pushes no final tag" 0 "$(git ls-remote --tags origin | grep -cE 'refs/tags/(alpha-v0.5.0|beta-v0.30.1)$' || true)"
: > "$LOG"
HELM_NO_DIGEST=1 DRY_RUN=false run_publish nodigest && status=0 || status=$?
check "a push that reports no digest fails" "1|1" "${status}|$(grep -c 'refusing to sign ghcr.test/kubemoot/charts/alpha without a sha256 digest' "${root}/run-nodigest.log")"
check "and signs nothing" 0 "$(grep -c '^cosign sign' "$LOG" || true)"
# Forget the signatures of the failed runs: a repackaged chart can have the same digest.
rm -f "${SIGNED_STATE:?}"/*
: > "$LOG"

# A real release.
DRY_RUN=false run_publish real && status=0 || status=$?
check "the release succeeds" 0 "$status"
[ "$status" -eq 0 ] || sed 's/^/    /' "${root}/run-real.log"
git fetch -q origin --tags
check "final tag on the candidate commit" "$alpha_rc" "$(git rev-list -n 1 alpha-v0.5.0 2>/dev/null)"
check "pushes two charts to both registries" 4 "$(grep -c '^helm push' "$LOG")"
check "writes two releases" 2 "$(wc -l < "${root}/out-real/releases.tsv" | tr -d ' ')"
check "pushes the final chart to Harbor" 1 "$(grep -c '^helm push .*alpha-0.5.0.tgz oci://harbor.test/crews$' "$LOG")"
check "commits nothing to main" "$main_before" "$(git rev-parse origin/main)"
check "logs cosign in to the release registry" 1 "$(grep -c '^cosign login ghcr.test -u u --password-stdin$' "$LOG")"
for crew in alpha-0.5.0 beta-0.30.1; do
  check "signs ${crew} by the digest the push reported" 1 \
    "$(grep -cx "cosign sign --yes ghcr.test/kubemoot/charts/${crew%-*}@sha256:$(sha256sum "${root}/out-real/${crew}.tgz" | cut -d' ' -f1)" "$LOG")"
done
check "signs nothing by tag" 0 "$(grep '^cosign sign' "$LOG" | grep -vc '@sha256:' || true)"
check "outputs the signed charts as the attest matrix" "2|ghcr.test/kubemoot/charts/alpha" \
  "$(sed -n 's/^subjects=//p' "${root}/gh-real" | python3 -c 'import json,sys; s=json.load(sys.stdin); print(len(s), s[0]["name"], sep="|")')"
for crew in alpha-0.5.0 beta-0.30.1; do
  check "maps the ${crew%-*} chart's provenance to its own release" \
    "${crew%-*}-v${crew##*-}|${crew%-*}_${crew##*-}.intoto.jsonl|ghcr.test/kubemoot/charts/${crew%-*}|sha256:$(sha256sum "${root}/out-real/${crew}.tgz" | cut -d' ' -f1)" \
    "$(grep "^${crew%-*}-v" "${root}/out-real/provenance.tsv" | tr '\t' '|')"
done

# Nothing left to publish.
DRY_RUN=false run_publish again && status=0 || status=$?
check "refuses when nothing is new" 1 "$status"

# A crew that pins an image this repository built (oguide-search): git holds oguide-search:0.0.0,
# the candidate chart in Harbor pins the digest of the build, and the release copies that image
# by digest to the release registry before its chart, signs it, and attests it.
img_digest="sha256:$(printf 'd%.0s' {1..64})"
git checkout -q -b own main
mkdir -p delta
printf 'apiVersion: v2\nname: delta\nversion: 0.0.0\nappVersion: 0.0.0\n' > delta/Chart.yaml
printf 'global:\n  imageRegistry: ghcr.io/kubemoot\nsearch:\n  image: "oguide-search:0.0.0"\n' > delta/values.yaml
git add delta; git commit -q -m "feat(delta): a crew with its own image"
git tag -a delta-v0.1.0-rc.0 -m rc
printf 'global:\n  imageRegistry: ghcr.io/kubemoot\nsearch:\n  image: "oguide-search@%s"\n' "$img_digest" \
  > "${root}/harbor/delta-0.1.0-rc.0.values.yaml"
git push -q origin own:main --tags 2>/dev/null; git fetch -q origin
export CREWS="alpha beta gamma delta"
printf '%s\n' "oguide-search@${img_digest}=${img_digest}" > "$DIGESTS"
: > "$LOG"
DRY_RUN=true run_publish owndry && status=0 || status=$?
check "a dry run packages a crew that pins its own image" 0 "$status"
check "the final chart pins the digest the candidate pinned" 1 \
  "$(tar -xzOf "${root}/out-owndry/delta-0.1.0.tgz" delta/values.yaml | grep -c "\"oguide-search@${img_digest}\"")"
check "the final chart holds no 0.0.0 image" 0 "$(tar -xzOf "${root}/out-owndry/delta-0.1.0.tgz" | grep -c '0\.0\.0' || true)"
check "the dry run records the image" "delta|oguide-search|${img_digest}|0.1.0" "$(tr '\t' '|' < "${root}/out-owndry/images.tsv")"
check "the dry run plans signing the image by digest" 1 \
  "$(grep -cF "sign ghcr.test/kubemoot/oguide-search@${img_digest} (dry run: not signed)" "${root}/run-owndry.log")"
check "the dry run copies nothing and logs in nowhere" 0 "$(grep -c '^crane ' "$LOG" || true)"
check "the release notes name the image" 1 "$(grep -cF "Image: \`ghcr.test/kubemoot/oguide-search@${img_digest}\`" "${root}/out-owndry/delta.md")"
check "git keeps the 0.0.0 placeholder" 1 "$(grep -c '"oguide-search:0.0.0"' delta/values.yaml)"
: > "$DIGESTS"
DRY_RUN=true run_publish ownmissing && status=0 || status=$?
check "refuses a candidate whose image Harbor no longer holds" "1|1" \
  "${status}|$(grep -c 'which Harbor does not hold' "${root}/run-ownmissing.log")"
printf '%s\n' "oguide-search@${img_digest}=sha256:$(printf 'e%.0s' {1..64})" > "$DIGESTS"
DRY_RUN=true run_publish ownother && status=0 || status=$?
check "refuses an image whose digest Harbor reports differently" 1 "$status"
printf '%s\n' "oguide-search@${img_digest}=${img_digest}" > "$DIGESTS"
rm -f "${SIGNED_STATE:?}"/*; : > "$LOG"
CRANE_COPY_FAIL=1 DRY_RUN=false run_publish ownfail && status=0 || status=$?
check "a failed image copy fails the release before any chart is pushed" "1|0" "${status}|$(grep -c '^helm push' "$LOG" || true)"
rm -f "${SIGNED_STATE:?}"/*; : > "$LOG"
DRY_RUN=false run_publish ownreal && status=0 || status=$?
check "the release with an own image succeeds" 0 "$status"
[ "$status" -eq 0 ] || sed 's/^/    /' "${root}/run-ownreal.log"
check "the image is copied by digest from Harbor to the release registry under the final version" 1 \
  "$(grep -cxF "crane copy --insecure harbor.test/crews/oguide-search@${img_digest} ghcr.test/kubemoot/oguide-search:0.1.0" "$LOG")"
check "the release registry login reads the token from stdin" 1 "$(grep -cx 'crane auth login ghcr.test -u u --password-stdin' "$LOG")"
check "the image is signed by its digest" 1 "$(grep -cxF "cosign sign --yes ghcr.test/kubemoot/oguide-search@${img_digest}" "$LOG")"
check "the image is in place before its chart is pushed" 1 \
  "$([ "$(grep -n '^crane copy' "$LOG" | sed -n 1p | cut -d: -f1)" -lt "$(grep -n '^helm push .*delta-0.1.0.tgz oci://harbor' "$LOG" | sed -n 1p | cut -d: -f1)" ] && echo 1 || echo 0)"
check "the attest matrix holds the chart and the image" "2" \
  "$(sed -n 's/^subjects=//p' "${root}/gh-ownreal" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')"
check "provenance is mapped for the chart only" "1|delta-v0.1.0" \
  "$(wc -l < "${root}/out-ownreal/provenance.tsv" | tr -d ' ')|$(cut -f1 "${root}/out-ownreal/provenance.tsv")"

# The crews published by default: the shell crew is an experiment and is left out.
default_crews="$(grep '^CREWS=' "${here}/publish-release.sh")"
check "the default crews leave the shell crew out" 0 "$(grep -cw homelab-shell-crew <<<"${default_crews}")"
check "the default crews still hold Homelab Pilot" 1 "$(grep -cw homelab-pilot-crew <<<"${default_crews}")"

if [ "$failures" -ne 0 ]; then echo "${failures} test(s) failed"; exit 1; fi
echo "all publish-release tests passed"
