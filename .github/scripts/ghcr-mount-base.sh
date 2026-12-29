#!/usr/bin/env bash
#
# Mounts the layers of a runner image's base that the target repository lacks
# from the base's own repository, so the `tart push` that follows skips them.
#
# Tart checks the target repository for each layer (a HEAD per blob) and
# uploads the ones it lacks, but never mounts them from another repository.
# The first push of an image on a new Layer 1 base therefore re-uploaded the
# whole base: 65 minutes for bundle-27-macos-27's 103 GB. GHCR honours the
# registry API's cross-repository mount, which takes about two minutes for a
# whole bundle base (131 GB, run 47094435217) and uploads nothing.
#
# Best effort: any failure is a warning and exits 0, and the push then uploads
# what is missing as it did before.
#
# With a tag, it also writes the base's manifest, byte for byte, under that tag
# in the target. The rack's image cache (zot) reuses only blobs the same
# repository holds when it syncs an image (`StatBlob` on the local repository,
# never another one's), so the first runner image on a new base fetched all of
# it from ghcr.io: about 98 minutes for bundle-26's 135 new GB in release
# 0.80.0, against 3 minutes for 0.81.0 on the same base. The cache prewarms
# `tuist-runner:base-<profile>` (rackFleet.imageCache.prewarm), so it holds the
# base before the runner image built on it is pushed.
#
# Usage: ghcr-mount-base.sh <base image> <target repository> [tag]
#   e.g. ghcr-mount-base.sh ghcr.io/tuist/macos-tahoe-xcode@sha256:… tuist/tuist-runner
# Reads the registry credential from GHCR_USERNAME and GHCR_PASSWORD.
set -uo pipefail

base="${1:?usage: ghcr-mount-base.sh <base image> <target repository>}"
target="${2:?usage: ghcr-mount-base.sh <base image> <target repository>}"
tag="${3:-}"

warn() {
  echo "::warning::ghcr-mount-base: $*; the push uploads the base's missing layers instead"
  exit 0
}

reference="${base#ghcr.io/}"
if [[ "$reference" == *@* ]]; then
  source="${reference%@*}"
  ref="${reference#*@}"
else
  source="${reference%:*}"
  ref="${reference##*:}"
fi
[ "$source" != "$reference" ] || warn "cannot parse ${base}"
[ "$source" != "$target" ] || exit 0

curl_args=(--silent --show-error --max-time 60 --retry 3)

token="$(curl "${curl_args[@]}" --fail -u "${GHCR_USERNAME:-}:${GHCR_PASSWORD:-}" \
  "https://ghcr.io/token?service=ghcr.io&scope=repository:${target}:pull,push&scope=repository:${source}:pull" |
  sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
[ -n "$token" ] || warn "no registry token for ${target} and ${source}"

# Kept in a file: the tag below must name these exact bytes, which a command
# substitution would strip of their trailing newline.
manifest_file="$(mktemp)"
trap 'rm -f "$manifest_file"' EXIT
curl "${curl_args[@]}" --fail -H "Authorization: Bearer ${token}" \
  -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
  "https://ghcr.io/v2/${source}/manifests/${ref}" > "$manifest_file" || warn "cannot read the manifest of ${base}"
manifest="$(cat "$manifest_file")"

# The config digest is in the list too; mounting it is harmless.
digests="$(grep -oE '"digest" *: *"sha256:[a-f0-9]{64}"' <<< "$manifest" | grep -oE 'sha256:[a-f0-9]{64}' | sort -u)"
[ -n "$digests" ] || warn "the manifest of ${base} lists no blobs"

start="$(date +%s)"
present=0
mounted=0
for digest in $digests; do
  code="$(curl "${curl_args[@]}" -o /dev/null -w '%{http_code}' --head \
    -H "Authorization: Bearer ${token}" "https://ghcr.io/v2/${target}/blobs/${digest}")"
  if [ "$code" = 200 ]; then
    present=$((present + 1))
    continue
  fi
  headers="$(curl "${curl_args[@]}" -D - -o /dev/null -X POST -H "Authorization: Bearer ${token}" \
    -H 'Content-Length: 0' "https://ghcr.io/v2/${target}/blobs/uploads/?mount=${digest}&from=${source}")"
  code="$(head -n1 <<< "$headers" | tr -d '\r' | awk '{ print $2 }')"
  if [ "$code" = 201 ]; then
    mounted=$((mounted + 1))
    continue
  fi
  # 202 opens an ordinary upload session instead of mounting: cancel it.
  location="$(tr -d '\r' <<< "$headers" | awk -F': ' 'tolower($1) == "location" { print $2 }')"
  if [ -n "$location" ]; then
    case "$location" in http*) ;; *) location="https://ghcr.io${location}" ;; esac
    curl "${curl_args[@]}" -o /dev/null -X DELETE -H "Authorization: Bearer ${token}" "$location" || true
  fi
  warn "mounting ${digest} from ${source} answered ${code:-nothing} after ${mounted} mounts"
done
echo "Mounted ${mounted} blobs of ${base} into ${target} in $(($(date +%s) - start))s; ${present} were there already."

[ -n "$tag" ] || exit 0
# Tart writes JSON with escaped slashes ("application\/vnd.oci…"), and GHCR
# answers 400 to a Content-Type that keeps the backslash.
media_type="$(grep -oE '"mediaType" *: *"[^"]*manifest[^"]*"' "$manifest_file" | head -n1 |
  sed -E 's/.*"([^"]*)"$/\1/; s#\\/#/#g')"
code="$(curl "${curl_args[@]}" -o /dev/null -w '%{http_code}' -X PUT -H "Authorization: Bearer ${token}" \
  -H "Content-Type: ${media_type:-application/vnd.oci.image.manifest.v1+json}" --data-binary "@${manifest_file}" \
  "https://ghcr.io/v2/${target}/manifests/${tag}")"
[ "$code" = 201 ] || warn "tagging ${base} as ${target}:${tag} answered ${code:-nothing}"
echo "Tagged ${base} as ${target}:${tag}."
