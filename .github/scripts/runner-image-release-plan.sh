#!/usr/bin/env bash
#
# Plans a macOS runner image release. Every profile in profiles.json gets two
# images: a stacked one (`:macos-<xcode>-<semver>-stacked`, the runner layer as
# an overlay on its base), which every runner pool runs, and a standalone one
# (`:macos-<xcode>-<semver>`), which only hosts older than macOS 27 can boot.
#
# A profile's stacked image is rebuilt when the image's sources changed in a
# releasable commit, when its Layer 1 base digest moved, or when the previous
# release published none for it. runner-image-base.sh names the base: a
# macos-tahoe-xcode tag, or another macOS release's for a `-macos-<major>`
# profile. Its standalone image is rebuilt only when BUILD_STANDALONE is true
# or the previous release published none for it.
# Every other image keeps its previous release's image under the new version.
#
# Each stacked build runs on the macOS 27 builder whose runner label
# stacked-builders.json gives its profile, so a builder clones the same few
# bases release after release and keeps them cached instead of pulling a
# 60 GB base for most builds. A profile the file does not name goes to the
# label with the fewest profiles.
#
# Env:
#   SHOULD_RELEASE       `release:check runner-image` verdict for HEAD
#   NEXT_VERSION_NUMBER  `release:check runner-image` next version
#   BUILD_STANDALONE     `true` to rebuild every standalone image
#   PROFILES             optional comma list of profiles: rebuild their stacked
#                        images and carry every other profile unchanged
#
# Requires git with tags, jq, gh, and oras logged in to ghcr.io.
set -euo pipefail

profiles_file="infra/runner-image/profiles.json"
base_versions_file="infra/runner-image/base-xcode-versions.json"
builders_file="infra/runner-image/stacked-builders.json"
runner_repository="ghcr.io/tuist/tuist-runner"

latest_tag="$(git tag -l | grep -E '^runner-image@[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n1 || true)"
previous="${latest_tag#runner-image@}"

previous_manifest='[]'
sources_changed=true
if [ -n "$latest_tag" ]; then
  previous_manifest="$(gh release download "$latest_tag" --pattern build-manifest.json --output - 2>/dev/null || echo '[]')"
  changed_sources="$(git diff --name-only "$latest_tag" HEAD -- infra/runner-image infra/linux-runner-image/cmd/tuist-cache-volume infra/linux-runner-image/job-runner infra/simstream .github/actions/build-runner-image-binaries \
    infra/certificate-trust/policy.json infra/certificate-trust/pem-store.sh infra/certificate-trust/controls/ \
    ':(exclude)infra/runner-image/profiles.json' \
    ':(exclude)infra/runner-image/base-xcode-versions.json' \
    ':(exclude)infra/runner-image/stacked-builders.json' \
    ':(exclude)infra/runner-image/cliff.toml' \
    ':(exclude)infra/runner-image/shared-tenants' \
    ':(glob,exclude)infra/runner-image/**/*.md' \
    ':(glob,exclude)infra/simstream/**/*.md')"
  if [ "$SHOULD_RELEASE" != "true" ] || [ -z "$changed_sources" ]; then
    sources_changed=false
  fi
fi

selected="$(jq -c --arg profiles "${PROFILES:-}" '$profiles | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))' <<< 'null')"
unknown="$(jq -r --slurpfile all "$profiles_file" '.[] | select(. as $p | $all[0] | index([$p]) | not)' <<< "$selected")"
if [ -n "$unknown" ]; then
  echo "::error::PROFILES names profiles that profiles.json does not: ${unknown//$'\n'/, }" >&2
  exit 1
fi

manifest='[]'
while IFS= read -r xcode; do
  profile="macos-${xcode//./-}"
  base_ref="$("$(dirname "$0")/runner-image-base.sh" "$xcode" "$base_versions_file")"
  base_repository="${base_ref%:*}"
  digest="$(oras resolve "$base_ref")"
  previous_entry="$(jq -c --arg xcode "$xcode" 'map(select(.xcode == $xcode))[0] // {}' <<< "$previous_manifest")"
  previous_digest="$(jq -r '.base_digest // ""' <<< "$previous_entry")"
  previous_stacked="$(jq -r '.stacked // false' <<< "$previous_entry")"
  # PROFILES (a dispatch's `profiles`) rebuilds only the profiles it names and
  # carries every other one exactly as the previous release published it,
  # even when its sources or base moved, so its lines see the same digests.
  if [ "$selected" != '[]' ] && ! jq -e --arg xcode "$xcode" 'index([$xcode])' <<< "$selected" >/dev/null; then
    if [ "$previous_stacked" != "true" ] || ! oras resolve "${runner_repository}:${profile}-${previous}" >/dev/null 2>&1; then
      echo "::error::${xcode} has no image in runner-image@${previous} to carry; add it to PROFILES." >&2
      exit 1
    fi
    standalone_digest="$(jq -r --arg digest "$previous_digest" '.standalone_base_digest // $digest' <<< "$previous_entry")"
    prebooted="$(jq -c '.prebooted_simulators // null' <<< "$previous_entry")"
    manifest="$(jq -c --arg xcode "$xcode" --arg repository "$base_repository" --arg digest "$previous_digest" --arg standalone_digest "$standalone_digest" \
      --argjson prebooted "$prebooted" \
      '. + [{xcode: $xcode, base_repository: $repository, base_digest: $digest, standalone_base_digest: $standalone_digest, action: "carry", stacked_action: "carry", prebooted: $prebooted}]' <<< "$manifest")"
    continue
  fi
  if [ "$selected" != '[]' ] || [ "$sources_changed" = "true" ] || [ "$previous_digest" != "$digest" ] || [ "$previous_stacked" != "true" ]; then
    stacked_action=build
  else
    stacked_action=carry
  fi
  if [ "${BUILD_STANDALONE:-false}" = "true" ] || [ -z "$previous" ] ||
    ! oras resolve "${runner_repository}:${profile}-${previous}" >/dev/null 2>&1; then
    action=build
    standalone_digest="$digest"
  else
    action=carry
    standalone_digest="$(jq -r --arg digest "$previous_digest" '.standalone_base_digest // $digest' <<< "$previous_entry")"
  fi
  # A carried stacked image keeps the pre-booted simulators its release recorded;
  # a rebuilt one gets the list its build reports (runner-image-release.yml).
  prebooted="null"
  if [ "$stacked_action" = carry ]; then
    prebooted="$(jq -c '.prebooted_simulators // null' <<< "$previous_entry")"
  fi
  manifest="$(jq -c --arg xcode "$xcode" --arg repository "$base_repository" --arg digest "$digest" --arg standalone_digest "$standalone_digest" \
    --arg action "$action" --arg stacked_action "$stacked_action" --argjson prebooted "$prebooted" \
    '. + [{xcode: $xcode, base_repository: $repository, base_digest: $digest, standalone_base_digest: $standalone_digest, action: $action, stacked_action: $stacked_action, prebooted: $prebooted}]' <<< "$manifest")"
done < <(jq -r '.[]' "$profiles_file")

build_count="$(jq '[.[] | select(.action == "build")] | length' <<< "$manifest")"
stacked_build_count="$(jq '[.[] | select(.stacked_action == "build")] | length' <<< "$manifest")"

release=true
if [ "$SHOULD_RELEASE" = "true" ]; then
  version="$NEXT_VERSION_NUMBER"
elif [ "$build_count" -gt 0 ] || [ "$stacked_build_count" -gt 0 ]; then
  IFS=. read -r major minor patch <<< "$previous"
  version="${major}.${minor}.$((patch + 1))"
else
  release=false
  version="$previous"
fi

matrix="$(jq -c \
  '{include: [.[] | select(.action == "build") | {xcode, base: "\(.base_repository)@\(.base_digest)"}]}' <<< "$manifest")"
carry="$(jq -c '[.[] | select(.action == "carry") | .xcode]' <<< "$manifest")"
# The macOS 27 builder label of every profile: the one stacked-builders.json
# names it under, or else the label with the fewest profiles so far.
builders="$(jq -c --slurpfile named "$builders_file" '
  ($named[0] | keys_unsorted) as $labels
  | if ($labels | length) == 0 then error("stacked-builders.json names no builder") else . end
  | [.[].xcode] as $xcodes
  | (reduce $xcodes[] as $xcode ({};
      .[$xcode] = ([$labels[] | select(. as $label | $named[0][$label] | index([$xcode]))] | first))) as $assigned
  | reduce ($xcodes[] | select($assigned[.] == null)) as $xcode ($assigned;
      . as $so_far
      | .[$xcode] = ($labels | min_by(. as $label | [$so_far[] | select(. == $label)] | length)))
' <<< "$manifest")"
# `keep` lists the build's base, then the bases of the builder's other
# profiles, rebuilt or carried, which its disk reclaim keeps cached for this
# and later releases.
stacked_matrix="$(jq -c --argjson builders "$builders" '
  map(.base = "\(.base_repository)@\(.base_digest)" | .builder = $builders[.xcode]) as $profiles
  | {include: [$profiles[] | select(.stacked_action == "build") | . as $build | {
      xcode,
      base,
      builder,
      keep: (reduce ([$build.base] + [$profiles[] | select(.builder == $build.builder) | .base])[] as $base
        ([]; if index([$base]) then . else . + [$base] end) | join("\n"))
    }]}' <<< "$manifest")"
stacked_carry="$(jq -c '[.[] | select(.stacked_action == "carry") | .xcode]' <<< "$manifest")"
build_manifest="$(jq -c '[.[] | {xcode, base_digest, standalone_base_digest, stacked: true} + (if .prebooted then {prebooted_simulators: .prebooted} else {} end)]' <<< "$manifest")"

summary="$(
  echo "Runner image release: ${release} (${previous:-none} -> ${version})"
  jq -r --argjson builders "$builders" '.[] | "- \(.xcode): stacked \(.stacked_action) on \($builders[.xcode]) (\(.base_digest)), standalone \(.action) (\(.standalone_base_digest))"' <<< "$manifest"
)"
echo "$summary"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "$summary" >> "$GITHUB_STEP_SUMMARY"
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "release=${release}"
    echo "version=${version}"
    echo "previous=${previous}"
    echo "build-count=${build_count}"
    echo "matrix=${matrix}"
    echo "carry=${carry}"
    echo "stacked-build-count=${stacked_build_count}"
    echo "stacked-matrix=${stacked_matrix}"
    echo "stacked-carry=${stacked_carry}"
    echo "manifest=${build_manifest}"
  } >> "$GITHUB_OUTPUT"
fi
