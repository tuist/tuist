#!/usr/bin/env bash
# Builds ghcr.io/tuist/rustfs:<RUSTFS_TAG>-tuist.<TUIST_BUILD> after running the
# patched quota tests, and writes the image reference to <out>/image.env.
set -euo pipefail
out=${1:?usage: build.sh <output directory>}
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
source "$here/source.env"
image="ghcr.io/tuist/rustfs:${RUSTFS_TAG}-tuist.${TUIST_BUILD}"
mkdir -p "$out"
args=(
  --build-arg "RUST_IMAGE=$RUST_IMAGE"
  --build-arg "BASE_IMAGE=$BASE_IMAGE"
  --build-arg "RUSTFS_REPOSITORY=$RUSTFS_REPOSITORY"
  --build-arg "RUSTFS_TAG=$RUSTFS_TAG"
  --build-arg "RUSTFS_COMMIT=$RUSTFS_COMMIT"
  --label "org.opencontainers.image.source=https://github.com/tuist/tuist"
  --label "org.opencontainers.image.revision=${TUIST_REVISION:-unknown}"
)
docker build "${args[@]}" --target test "$here"
docker build "${args[@]}" --tag "$image" "$here"
version=$(docker run --rm --entrypoint /usr/bin/rustfs "$image" --version)
echo "$version"
grep -q "$RUSTFS_TAG" <<<"$version"
echo "IMAGE=$image" >"$out/image.env"
