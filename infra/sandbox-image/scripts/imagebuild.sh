#!/usr/bin/env bash
# Builds one template's rootfs.ext4 and metadata.json with sbx-imagebuild,
# which runs nothing from the guest image. The Dockerfile's final stage packs
# OUT_DIR when built with
#   --build-context imagebuild-template=OUT_DIR
#   --build-arg TEMPLATE_SOURCE=imagebuild-template
#
#   imagebuild.sh TEMPLATE GUEST_IMAGE WORK_DIR OUT_DIR
#
# GUEST_IMAGE is `guest` (the Dockerfile's own stage, the default template) or
# an image reference pinned by digest. Needs docker with a buildx builder that
# exports OCI layouts (docker-container driver). WORK_DIR holds the image
# layout while the builder reads it and is removed afterwards. The buildx
# cache is pruned. ROOTFS_SOURCE, when set, is recorded in metadata.json
# (.github/scripts/sandbox-rootfs-source.sh).
set -euo pipefail
template=$1 guest=$2 work=$3 out=$4
context=$(cd "$(dirname "$0")/.." && pwd)
kernel=$(sed -n 's/^ARG KERNEL_URL=.*vmlinux-//p' "$context/Dockerfile")
# BUILD_NETWORK=host for a Docker without a bridge network (an Amp orb).
network=${BUILD_NETWORK:-default}
mkdir -p "$work" "$out"
work=$(cd "$work" && pwd) out=$(cd "$out" && pwd)

echo "::group::OCI layout of $guest"
if [[ $guest == guest ]]; then
  # Uncompressed: gzipping the stage's layers costs minutes and the builder
  # reads plain tar layers.
  docker buildx build --network "$network" --platform linux/amd64 --target guest \
    --output "type=oci,dest=$work/layout,tar=false,compression=uncompressed" "$context"
else
  printf 'FROM %s\n' "$guest" | docker buildx build --network "$network" --platform linux/amd64 \
    --output "type=oci,dest=$work/layout,tar=false" -
fi
docker buildx build --network "$network" --platform linux/amd64 --target imagebuild --load -t sbx-imagebuild:local "$context"
# The guest's layers now sit in the layout, the builder's cache and the tar
# sbx-imagebuild writes; drop the cache before the rootfs needs the space.
docker buildx prune -af >/dev/null || true
echo "::endgroup::"

echo "::group::sbx-imagebuild $template"
start=$(date +%s)
docker run --rm --network none -v "$work/layout:/layout:ro" -v "$out:/out" sbx-imagebuild:local \
  -layout /layout -out /out -template "$template" -kernel "$kernel" -rootfs-source "${ROOTFS_SOURCE:-}" -embedded-executor
echo "sbx-imagebuild took $(( $(date +%s) - start ))s"
rm -rf "$work/layout"
cat "$out/metadata.json"
echo "::endgroup::"
