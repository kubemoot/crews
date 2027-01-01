#!/usr/bin/env bash
# Publish the tested crew chart release candidates as public releases.
#
# main builds release candidates only: each crew chart X.Y.Z-rc.N goes to Harbor, and
# the homelab runs it. For every crew chart, this script takes the highest
# <crew>-vX.Y.Z-rc.N tag reachable from the starting point (RC_TAG, or the tip of main
# for "latest") that is not yet released, packages the chart from that tag's commit
# with the final version X.Y.Z and the Kubemoot image tags its tested candidate chart
# in Harbor ran (stamp-crew.sh, in a scratch worktree, never committed), pushes it to
# Harbor and the release registry, and tags the candidate's commit <crew>-vX.Y.Z.
# Every chart is packaged and checked before anything is pushed; each chart pushed to
# the release registry is signed there by digest with cosign, keyless, under the
# workflow's GitHub OIDC identity (rl_sign_artifact of release-lib.sh), and recorded in
# ${OUT_DIR}/subjects.tsv and the `subjects` output for the workflow's attest job
# (a chart already signed by this workflow is not signed again). A
# signing failure stops the run before any tag, so no GitHub Release is written. All
# the tags are pushed together (atomic). Each published crew gets its own release
# notes (${OUT_DIR}/<crew>.md) and a line in ${OUT_DIR}/releases.tsv, and
# ${OUT_DIR}/provenance.tsv maps each signed chart to its crew's release, which carries the
# chart's provenance as <crew>_X.Y.Z.intoto.jsonl (create-github-releases.sh). The `commits`
# output lists the candidate commit of every crew this run publishes, for the dry run's
# release/dry-run commit status (the record-dry-run job): the start point first, then each crew's.
#
# A tested candidate chart may run Kubemoot release candidate images. Each such pin
# maps to its final (rl_map_rc_images): the Kubemoot tag <image>-vX.Y.Z must exist, and
# the digest of <image>:X.Y.Z must equal the digest of the candidate's <image>:X.Y.Z-rc.N
# in Harbor (crane, on the in-cluster runner), so the final is the image the candidate
# ran. Otherwise the crew is refused: publish Kubemoot first, or rebuild the crew
# candidate (force), which then takes the final. A published chart pins finals only.
#
# An image this repository builds itself (CREW_OWN_IMAGES, default oguide-search) is pinned in the
# candidate chart by digest, stamped at package time by stamp-crew.sh from the image the release
# built into Harbor (OWN_IMAGE_REGISTRY, default ${REGISTRY}/crews). The final chart keeps that
# digest. Before anything is pushed the digest must still be in Harbor; each such image is then
# copied by digest, never rebuilt, to ${RELEASE_REGISTRY}/<name>:<final chart version> before its
# chart, and signed there by digest like the charts (it is attested, and listed in the release notes).
#
# Env:
#   RC_TAG            "latest" (default) or a release-candidate tag on main
#   DRY_RUN           "true" (default) plans and packages; pushes nothing, signs
#                     nothing, tags nothing, but checks that cosign and the signing
#                     identity are in place
#   REGISTRY          Harbor host (charts at oci://${REGISTRY}/crews)
#   RELEASE_REGISTRY  registry plus namespace, e.g. ghcr.io/kubemoot (charts at .../charts)
#   GHCR_USERNAME, GHCR_TOKEN  the workflow actor and its GITHUB_TOKEN (job with packages: write);
#                     a dry run needs neither (the caller logs helm in to Harbor)
#   KUBEMOOT_REMOTE   Kubemoot's repository (default https://github.com/kubemoot/kubemoot.git)
#   KUBEMOOT_IMAGE_REGISTRY  Harbor path of Kubemoot's images (default ${REGISTRY}/kubemoot);
#                     RL_DIGEST_CMD (default "crane digest --insecure") reads digests there
#   CREWS             crew chart directories (default below)
#   OUT_DIR           where packaged charts and notes land (default: release-files)
#   RL_HIGHLIGHTS_FILE
#                     the hand-written highlights every crew's release of this run leads with,
#                     set by the workflow (default: .github/release-highlights.md; see
#                     rl_highlights). Its marker names the final version of the run's lead
#                     release, the first crew of CREWS that is published; a marker that does not
#                     stops the run before any push.
#   HIGHLIGHTS_DIR    holds the optional hand-written highlights of each crew's release notes,
#                     <crew>.md (default: .github/release-highlights; see rl_highlights)
#   RELEASE_LIB       release-lib.sh of kubemoot/release-actions (its actions set it)
set -euo pipefail
# The release token leaves the environment before any other command runs (see push-token.sh).
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/push-token.sh"

# shellcheck source=/dev/null
source "${RELEASE_LIB:?RELEASE_LIB must point to release-lib.sh from kubemoot/release-actions}"

RC_TAG="${RC_TAG:-latest}"
# homelab-shell-crew is not in the list: it is an experiment that runs from its release
# candidates and has no published chart.
CREWS="${CREWS:-homelab-pilot-crew kubemoot-fitness-crew oguide-crew chat-crew coach-crew docs-review-crew}"
HIGHLIGHTS_DIR="${HIGHLIGHTS_DIR:-.github/release-highlights}"
HIGHLIGHTS_FILE="${RL_HIGHLIGHTS_FILE:-.github/release-highlights.md}"
LEAD_TAG=""        # the final tag of the first crew this run publishes
RUN_HIGHLIGHTS=""  # the highlights every release of this run leads with
OUT_DIR="$(mkdir -p "${OUT_DIR:-release-files}" && cd "${OUT_DIR:-release-files}" && pwd)"
: "${REGISTRY:?REGISTRY required}"
: "${RELEASE_REGISTRY:?RELEASE_REGISTRY required}"

KUBEMOOT_REMOTE="${KUBEMOOT_REMOTE:-https://github.com/kubemoot/kubemoot.git}"
KUBEMOOT_IMAGE_REGISTRY="${KUBEMOOT_IMAGE_REGISTRY:-${REGISTRY}/kubemoot}"
CREW_OWN_IMAGES="${CREW_OWN_IMAGES:-oguide-search}"
OWN_IMAGE_REGISTRY="${OWN_IMAGE_REGISTRY:-${REGISTRY}/crews}"

here="$(cd "$(dirname "$0")" && pwd)"
die() { echo "ERROR: $*" >&2; exit 1; }
trap rl_remove_worktrees EXIT

# candidate_values CREW RC_TAG: the path of the values.yaml the candidate chart in
# Harbor was packaged with, which holds the Kubemoot image tags the candidate ran.
candidate_values() {
  local crew="$1" rc_tag="$2" file
  file="$(mktemp)"
  helm show values --insecure-skip-tls-verify "oci://${REGISTRY}/crews/${crew}" \
    --version "${rc_tag#"${crew}-v"}" > "$file" \
    || die "cannot read the candidate chart ${crew} ${rc_tag#"${crew}-v"} from Harbor"
  printf '%s\n' "$file"
}

# verify_own_images CREW VALUES FINAL: for each image this repository built that the stamped
# values pin by digest, checks that Harbor still holds that digest and records it in
# images.tsv (crew, image, digest, final version) for push_images. Refuses otherwise.
verify_own_images() {
  local crew="$1" values="$2" final="$3" name digest read_back
  for name in ${CREW_OWN_IMAGES}; do
    digest="$({ grep -oE "${name}@sha256:[0-9a-f]{64}" "$values" || true; } | sed -n 1p | sed 's/^.*@//')"
    [ -n "$digest" ] || continue
    # shellcheck disable=SC2086 # the command is a word list on purpose
    read_back="$(${RL_DIGEST_CMD:-crane digest --insecure} "${OWN_IMAGE_REGISTRY}/${name}@${digest}")" \
      || die "${crew} pins ${name}@${digest}, which Harbor does not hold; rebuild the crew candidate"
    [ "$read_back" = "$digest" ] || die "${crew} pins ${name}@${digest}, but Harbor reports ${read_back}"
    printf '%s\t%s\t%s\t%s\n' "$crew" "$name" "$digest" "$final" >> "${OUT_DIR}/images.tsv"
  done
}

# package_crew CREW RC_TAG FINAL: the chart from the candidate's commit, stamped with the
# final version and the Kubemoot image tags of the tested candidate chart, each candidate
# tag mapped to its verified final.
package_crew() {
  local crew="$1" rc_tag="$2" final="$3" wt candidate pins=()
  rl_checkout_at "$(git rev-list -n 1 "$rc_tag")"
  wt="$RL_CHECKOUT"
  if [ -n "$(rl_image_placeholders "${wt}/${crew}/values.yaml")" ]; then
    candidate="$(candidate_values "$crew" "$rc_tag")"
    pins=("$candidate")
  fi
  bash "${here}/stamp-crew.sh" "${wt}/${crew}" "${final}" "${pins[@]}"
  [ -z "${candidate:-}" ] || rm -f "$candidate"
  rl_map_rc_images "${wt}/${crew}/values.yaml" "${KUBEMOOT_REMOTE}" "${KUBEMOOT_IMAGE_REGISTRY}" \
    || die "${crew} at ${rc_tag} pins a Kubemoot release candidate image that is not yet a verified final; publish Kubemoot first, or rebuild the crew candidate with force"
  if grep -nE -- ':[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+' "${wt}/${crew}/values.yaml"; then
    die "${crew} at ${rc_tag} still pins a release candidate image after mapping; publish Kubemoot first, then publish a crew candidate built after it"
  fi
  verify_own_images "$crew" "${wt}/${crew}/values.yaml" "$final"
  helm package "${wt}/${crew}" --destination "${OUT_DIR}"
}

# push_images: each image this release pins, copied by digest from Harbor to the release registry
# under the final chart version, checked to have kept its digest, then signed by that digest.
push_images() {
  local crew name digest final target logged=""
  while IFS=$'\t' read -r crew name digest final; do
    target="${RELEASE_REGISTRY}/${name}"
    echo "image ${name}@${digest} for ${crew} ${final}"
    if rl_is_dry; then
      rl_sign_artifact "$target" "$digest"
      continue
    fi
    if [ -z "$logged" ]; then
      echo "${GHCR_TOKEN:?GHCR_TOKEN required}" \
        | crane auth login "${RELEASE_REGISTRY%%/*}" -u "${GHCR_USERNAME:?GHCR_USERNAME required}" --password-stdin
      logged=1
    fi
    crane copy --insecure "${OWN_IMAGE_REGISTRY}/${name}@${digest}" "${target}:${final}" \
      || die "copying ${name}@${digest} to ${target}:${final} failed"
    [ "$(crane digest "${target}:${final}")" = "$digest" ] \
      || die "${target}:${final} does not carry the digest ${digest}"
    rl_sign_artifact "$target" "$digest"
  done < "${OUT_DIR}/images.tsv"
}

# push_chart TGZ: the chart to Harbor and the release registry, then signed by the
# digest the release registry reports for the push.
push_chart() {
  local tgz="$1" repo out digest
  echo "chart $(basename "$tgz")"
  repo="$(rl_chart_repo "$tgz")"
  if rl_is_dry; then
    rl_sign_artifact "$repo" "<digest after the push>"
    return 0
  fi
  helm push --insecure-skip-tls-verify "$tgz" "oci://${REGISTRY}/crews"
  echo "${GHCR_TOKEN:?GHCR_TOKEN required}" | helm registry login "${RELEASE_REGISTRY%%/*}" -u "${GHCR_USERNAME:?GHCR_USERNAME required}" --password-stdin
  # helm prints the pushed reference and its digest on stderr.
  out=$(helm push "$tgz" "oci://${RELEASE_REGISTRY}/charts" 2>&1) || { echo "$out" >&2; die "pushing $(basename "$tgz") to ${RELEASE_REGISTRY} failed"; }
  echo "$out"
  digest=$(sed -n 's/^Digest: //p' <<<"$out")
  rl_sign_artifact "$repo" "$digest"
}

# load_run_highlights TAG: reads the run's highlights once, checked against the lead release
# TAG; dies, after rl_highlights' reason, when the file is for another release.
load_run_highlights() {
  [ -z "$LEAD_TAG" ] || return 0
  LEAD_TAG="$1"
  RUN_HIGHLIGHTS="$(rl_highlights "$HIGHLIGHTS_FILE" "$LEAD_TAG")" || die "the release highlights do not fit ${LEAD_TAG}"
}

write_notes() {
  local crew="$1" final="$2" src="$3" prev="$4"
  {
    [ -z "$RUN_HIGHLIGHTS" ] || printf '%s\n\n## Install\n\n' "$RUN_HIGHLIGHTS"
    echo "Kubemoot crew chart ${crew} ${final}."
    echo
    echo '```bash'
    echo "helm install ${crew} oci://${RELEASE_REGISTRY}/charts/${crew} --version ${final}"
    echo '```'
    echo
    RL_HIGHLIGHTS_FILE="${HIGHLIGHTS_DIR}/${crew}.md" rl_notes_document "$prev" "$src" "${crew}-v${final}" "$crew"
    awk -F'\t' -v c="$crew" -v r="$RELEASE_REGISTRY" '$1 == c { printf "\nImage: `%s/%s@%s`, signed and attested; the chart pins it by digest.\n", r, $2, $3 }' \
      "${OUT_DIR}/images.tsv"
  } > "${OUT_DIR}/${crew}.md"
}

# record_commit SHA: the commits this run covers (the start point, each crew's candidate), written to the `commits` output as soon
# as each is known (a later refusal still leaves them), for the dry run's release/dry-run status.
PUBLISH_COMMITS=()
record_commit() {
  PUBLISH_COMMITS+=("$1")
  [ -z "${GITHUB_OUTPUT:-}" ] || echo "commits=${PUBLISH_COMMITS[*]}" >> "$GITHUB_OUTPUT"
}

# publish_crew CREW POINT: package the crew's latest unreleased candidate, if any, and
# record its final tag and release. Nothing is pushed here.
publish_crew() {
  local crew="$1" point="$2" prefix rc_tag final src prev
  prefix="${crew}-v"
  rc_tag=$(rl_latest_rc "$prefix" "$point")
  if [ -z "$rc_tag" ]; then echo "${crew}: no release candidate"; return 0; fi
  final=$(rl_final_of "${rc_tag#"$prefix"}")
  if rl_tag_exists "${prefix}${final}"; then echo "${crew}: ${prefix}${final} already released"; return 0; fi
  src=$(git rev-list -n 1 "$rc_tag")
  prev=$(rl_latest_final "$prefix" "$src")
  echo "${crew}: ${rc_tag} -> ${prefix}${final}"
  record_commit "$src"
  load_run_highlights "${prefix}${final}"
  package_crew "$crew" "$rc_tag" "$final"
  rl_make_tag "${prefix}${final}" "$rc_tag"
  write_notes "$crew" "$final" "$src" "$prev"
  rl_add_release "${OUT_DIR}" "${prefix}${final}" "${crew} ${final}" "${crew}.md"
}

# write_provenance_map: each signed chart's provenance goes on its crew's GitHub Release.
write_provenance_map() {
  local name digest crew tag
  : > "${OUT_DIR}/provenance.tsv"
  while IFS=$'\t' read -r name digest; do
    # An image subject is attested with the charts but has no chart release to carry it.
    case "$name" in */charts/*) ;; *) continue ;; esac
    crew="${name##*/}"
    tag="$(awk -F'\t' -v p="^${crew}-v[0-9]+\\.[0-9]+\\.[0-9]+$" '$1 ~ p { print $1 }' "${OUT_DIR}/releases.tsv")"
    if [ -z "$tag" ] || [ "$(wc -l <<<"$tag")" -ne 1 ]; then
      die "no single GitHub Release for the signed chart ${name}"
    fi
    printf '%s\t%s\t%s\t%s\n' "$tag" "${crew}_${tag#"${crew}-v"}.intoto.jsonl" "$name" "$digest" \
      >> "${OUT_DIR}/provenance.tsv"
  done < "${OUT_DIR}/subjects.tsv"
}

main() {
  local point crew tgz
  point=$(rl_resolve_point "$RC_TAG")
  # The start point is the commit the Staging gate checks, so the dry run is recorded there too.
  record_commit "$point"
  echo "Publishing crew charts from ${RC_TAG} (commit ${point}); dry run: ${DRY_RUN:-true}"
  rl_sign_preflight "${OUT_DIR}"
  : > "${OUT_DIR}/releases.tsv"
  : > "${OUT_DIR}/images.tsv"
  for crew in ${CREWS}; do
    publish_crew "$crew" "$point"
  done
  [ "${#RL_NEW_TAGS[@]}" -gt 0 ] || die "nothing to publish: every crew's latest candidate is already released"
  # Every chart is packaged and checked before the first push; the images a chart pins go first.
  push_images
  for tgz in "${OUT_DIR}"/*.tgz; do
    push_chart "$tgz"
  done
  write_provenance_map
  rl_push_new_tags
  [ -z "${GITHUB_OUTPUT:-}" ] || echo "subjects=$(rl_sign_subjects_json)" >> "$GITHUB_OUTPUT"
}

main "$@"
