#!/usr/bin/env bash
#
# Plans where a macos-xcode-image.yml build runs and what it publishes.
#
# Tags: the full version with dots turned into dashes, so a 26.4.0 → 26.4.1
# Apple bump is a new tag, not a same-tag replacement. Downstream images and
# the chart's digest pins reference these tags.
#   26.4.1      → 26-4-1
#   27.0-beta-6 → 27-0-beta-6, and the channel tag 27-0-beta, the one
#                 profiles.json names (beta 1 carries no number, so its
#                 slug already is the channel and has none)
# A bundle publishes `<bundle>-<last Xcode>` and moves the `<bundle>` channel.
#
# Builder: when the image is the Layer 1 base of an active runner image
# profile, the build runs on the macOS 27 builder stacked-builders.json pins
# that profile to, and its push keeps the image in that builder's Tart cache.
# The release's stacked build then clones the base from disk instead of pulling
# it back (27.5 minutes for bundle-26's 171 GB in runner-image-release
# 47096697289). `keep` lists the image this build clones, then the bases of the
# builder's other profiles, for reclaim-tart-disk. The floor leaves about
# 40 GB per Xcode the build adds (the Xcode with its simulator runtimes and
# its .xip) and room for a base pull; the default 300 GB floor would evict the
# builder's other bases on a host that holds them. Any other image builds on
# any `vm-image-builder` with the default floor.
#
# Usage: MACOS_VERSION=26 XCODE_VERSION="26.7" BUNDLE_TAG=bundle-26 \
#          BASE_IMAGE=ghcr.io/tuist/macos-tahoe-xcode:bundle-26 macos-xcode-image-route.sh
# `base-tags` names the `tuist-runner:base-<profile>` tag each of those profiles
# keeps its base under, which the rack's image cache prewarms
# (.github/scripts/ghcr-mount-base.sh).
#
# SIP=enabled builds the shared simulator tier's Xcode image on a SIP-on
# Golden Gate base (macos-golden-gate-base.yml -f sip=enabled): it publishes
# `<tag>-sip-on`, which no profile names, so it moves no channel, tags no base
# and starts no release. It runs on runner-image-builder-2, where that base was
# built and stays cached, keeping that builder's profile bases.
#
# Writes tag, channel_tag, runs-on, keep, free-floor-gb, populate-cache and
# base-tags to GITHUB_OUTPUT.
# Resolves digests with `oras resolve`, so it needs a GHCR login for the
# private macos-golden-gate-xcode.

set -euo pipefail

profiles_file="infra/runner-image/profiles.json"
builders_file="infra/runner-image/stacked-builders.json"

last_xcode="$(awk '{print $NF}' <<< "$XCODE_VERSION")"
slug="${last_xcode//./-}"
if [ -n "${BUNDLE_TAG:-}" ]; then
  tag="${BUNDLE_TAG}-${slug}"
  channel_tag="$BUNDLE_TAG"
else
  tag="$slug"
  channel_tag=""
  if [[ "$slug" =~ ^(.+-(beta|rc|release-candidate))-[0-9]+$ ]]; then
    channel_tag="${BASH_REMATCH[1]}"
  fi
fi

sip="${SIP:-disabled}"
if [ "$sip" = enabled ]; then
  if [ "${MACOS_VERSION:-26}" != 27 ] || [ -n "${BUNDLE_TAG:-}" ]; then
    echo "::error::sip=enabled builds single-Xcode Golden Gate images only (macos_version 27, no bundle_tag)" >&2; exit 1
  fi
  if ! [[ "${BASE_IMAGE:-}" =~ ^ghcr\.io/tuist/macos-golden-gate-base:[0-9-]+-sip-on$ ]]; then
    echo "::error::sip=enabled needs base_image set to a SIP-on base (ghcr.io/tuist/macos-golden-gate-base:<version>-sip-on), not '${BASE_IMAGE:-}'" >&2; exit 1
  fi
  tag="${tag}-sip-on"
  channel_tag=""
fi

case "${MACOS_VERSION:-26}" in
  26) repository=ghcr.io/tuist/macos-tahoe-xcode ;;
  27) repository=ghcr.io/tuist/macos-golden-gate-xcode ;;
  *) repository="" ;;
esac

# `<repository>@<digest>` of an image reference, as `tart list` names a cached
# image, or nothing when it does not resolve.
cached_name() {
  local digest
  if digest="$(oras resolve "$1" 2>/dev/null)" && [ -n "$digest" ]; then
    local name="${1%@*}"
    [[ "$name" == */*:* ]] && name="${name%:*}"
    echo "${name}@${digest}"
  else
    echo "::warning::macos-xcode-image-route: cannot resolve $1; its cached copy may be evicted" >&2
  fi
}

builder=""
own_profiles=()
for profile in $(jq -r '.[]' "$profiles_file"); do
  base="$("$(dirname "$0")/runner-image-base.sh" "$profile")"
  if [ -n "$repository" ] && { [ "$base" = "${repository}:${tag}" ] || { [ -n "$channel_tag" ] && [ "$base" = "${repository}:${channel_tag}" ]; }; }; then
    own_profiles+=("$profile")
    if [ -z "$builder" ]; then
      builder="$(jq -r --arg profile "$profile" 'to_entries[] | select(.value | index([$profile])) | .key' "$builders_file" | head -n1)"
    fi
  fi
done

[ "$sip" = enabled ] && builder=runner-image-builder-2

keep=()
if [ -n "$builder" ]; then
  runs_on="$(jq -cn --arg builder "$builder" '["self-hosted", "macos", "bare-metal", "macos-27", $builder]')"
  free_floor_gb=$((80 + 40 * $(wc -w <<< "$XCODE_VERSION")))
  populate_cache=$([ "$sip" = enabled ] && echo false || echo true)
  # reclaim-tart-disk never evicts the first image, the one this build clones:
  # ours by digest, as stacked builds cache them, and a macOS base by the tag
  # it is pulled by.
  case "${BASE_IMAGE:-}" in
    ghcr.io/tuist/*) clone_source="$(cached_name "$BASE_IMAGE")" ;;
    "") clone_source="$([ "${MACOS_VERSION:-26}" = 27 ] && echo ghcr.io/tuist/macos-golden-gate-base || echo ghcr.io/cirruslabs/macos-tahoe-base):latest" ;;
    *) clone_source="$BASE_IMAGE" ;;
  esac
  keep+=("${clone_source:-$BASE_IMAGE}")
  for profile in $(jq -r --arg builder "$builder" '.[$builder][]' "$builders_file"); do
    # The bases this build replaces go once it is published.
    printf '%s\n' "${own_profiles[@]}" | grep -qxF "$profile" && continue
    name="$(cached_name "$("$(dirname "$0")/runner-image-base.sh" "$profile")")"
    if [ -n "$name" ] && ! printf '%s\n' ${keep[@]+"${keep[@]}"} | grep -qxF "$name"; then
      keep+=("$name")
    fi
  done
  echo "Builds the base of ${own_profiles[*]} on ${builder}, keeping ${keep[*]:-nothing} cached"
else
  runs_on='["self-hosted", "macos", "bare-metal", "vm-image-builder"]'
  free_floor_gb=300
  populate_cache=false
  echo "No active profile builds on ${repository:-this guest}:${tag}; any vm-image-builder takes it"
fi

{
  echo "tag=${tag}"
  echo "channel_tag=${channel_tag}"
  echo "runs-on=${runs_on}"
  echo "free-floor-gb=${free_floor_gb}"
  echo "populate-cache=${populate_cache}"
  base_tags=()
  for profile in ${own_profiles[@]+"${own_profiles[@]}"}; do base_tags+=("base-${profile//./-}"); done
  echo "base-tags=${base_tags[*]}"
  echo "keep<<KEEP_EOF"
  [ "${#keep[@]}" -eq 0 ] || printf '%s\n' "${keep[@]}"
  echo "KEEP_EOF"
} >> "$GITHUB_OUTPUT"
