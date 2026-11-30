#!/usr/bin/env bash
# Builds one template both ways, with the Dockerfile's `rootfs` stage (which
# runs guest-contract.sh inside the image) and with sbx-imagebuild (which runs
# nothing from it), and fails unless the two rootfs file inventories match.
# Then packs the sbx-imagebuild rootfs into an installer image, so the KVM
# validations boot exactly what the builder made.
#
#   imagebuild-parity.sh TEMPLATE GUEST_IMAGE WORK_DIR INSTALLER_TAG
#
# GUEST_IMAGE is `guest` (the Dockerfile's own stage, the default template) or
# an image reference pinned by digest. Needs docker with a buildx builder that
# exports OCI layouts (docker-container driver), sudo and loop devices: run it
# on a disposable GitHub-hosted runner (sandbox-orbs-validation.yml).
set -euo pipefail
template=$1 guest=$2 work=$3 installer=$4
context=$(cd "$(dirname "$0")/.." && pwd)
kernel=$(sed -n 's/^ARG KERNEL_URL=.*vmlinux-//p' "$context/Dockerfile")
# BUILD_NETWORK=host for a Docker without a bridge network (an Amp orb).
network=${BUILD_NETWORK:-default}
mkdir -p "$work"
work=$(cd "$work" && pwd)
evidence=${EVIDENCE_DIR:-$work/evidence}
mkdir -p "$evidence"
mounts=()
cleanup() {
  for m in "${mounts[@]}"; do sudo umount "$m" || true; done
}
trap cleanup EXIT

# The installer stage, not the rootfs stage: exporting the rootfs stage copies
# its whole build filesystem file by file (it ran past 80 minutes on a hosted
# runner), while the installer holds Alpine and /template.
echo "::group::Dockerfile template build"
docker buildx build --network "$network" --platform linux/amd64 \
  --build-arg GUEST_IMAGE="$guest" --build-arg TEMPLATE_NAME="$template" \
  --output "type=local,dest=$work/dockerfile" "$context"
echo "::endgroup::"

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
docker buildx build --network "$network" --platform linux/amd64 --target imagebuild --load -t sbx-imagebuild:parity "$context"
docker buildx prune -af >/dev/null || true
echo "::endgroup::"

echo "::group::sbx-imagebuild"
start=$(date +%s)
docker run --rm --network none -v "$work:/w" sbx-imagebuild:parity \
  -layout /w/layout -out /w/imagebuild -template "$template" -kernel "$kernel"
echo "sbx-imagebuild took $(( $(date +%s) - start ))s" | tee "$evidence/imagebuild-time.txt"
sudo rm -rf "$work/layout"
echo "::endgroup::"

inventory() {
  local image=$1 mnt=$2
  mkdir -p "$mnt"
  sudo mount -o loop,ro "$image" "$mnt"
  mounts+=("$mnt")
  sudo python3 -I "$context/scripts/rootfs-inventory.py" "$mnt"
  # Kept to explain an ENV difference; the inventory only hashes it.
  cat "$mnt/etc/profile.d/00-image-env.sh" > "$evidence/image-env-${mnt##*-}.sh"
}
inventory "$work/dockerfile/template/rootfs.ext4" "$work/mnt-dockerfile" > "$evidence/inventory-dockerfile.txt"
inventory "$work/imagebuild/rootfs.ext4" "$work/mnt-imagebuild" > "$evidence/inventory-imagebuild.txt"
cleanup
mounts=()
wc -l "$evidence"/inventory-*.txt
cp "$work/dockerfile/template/metadata.json" "$evidence/metadata-dockerfile.json"
cp "$work/imagebuild/metadata.json" "$evidence/metadata-imagebuild.json"

# useradd's backups (passwd- and the like) record whichever edit came last,
# so they differ by construction; the builder makes one edit per file. The
# image environment script is compared on its own below.
skip='^/etc/((passwd|group|shadow|gshadow|subuid|subgid)-|profile\.d/00-image-env\.sh)\t'
diff <(grep -Pv "$skip" "$evidence/inventory-dockerfile.txt") \
  <(grep -Pv "$skip" "$evidence/inventory-imagebuild.txt") > "$evidence/inventory.diff" || {
  echo "inventories differ ($(grep -c '^[<>]' "$evidence/inventory.diff") lines):" >&2
  head -100 "$evidence/inventory.diff" >&2
  exit 1
}

# The Dockerfile's guest-contract.sh writes `export -p` from inside a build,
# which also holds what is not image configuration: build ARGs a stage
# inherits from the stage it starts from, and BuildKit's tracing variables
# for that build (OTEL_*, TRACEPARENT). sbx-imagebuild writes the image
# config's ENV only. Every line it writes must match, and every extra line of
# the Dockerfile's must be one of those.
build_vars=$(sed -nE 's/^ARG ([A-Za-z_][A-Za-z0-9_]*).*/\1/p' "$context/Dockerfile" | sort -u | paste -sd'|')
env_dockerfile=$evidence/image-env-dockerfile.sh env_imagebuild=$evidence/image-env-imagebuild.sh
if missing=$(grep -vxFf "$env_dockerfile" "$env_imagebuild"); then
  echo "sbx-imagebuild exports what the Dockerfile build does not:" >&2
  echo "$missing" >&2
  exit 1
fi
if unexpected=$(grep -vxFf "$env_imagebuild" "$env_dockerfile" | grep -vE "^export (${build_vars}|OTEL_[A-Z_]+|TRACEPARENT)="); then
  echo "the Dockerfile build exports image variables sbx-imagebuild lacks:" >&2
  echo "$unexpected" >&2
  exit 1
fi
echo "image env: $(wc -l < "$env_imagebuild") variables match; left out of the Dockerfile's: $(grep -vxFf "$env_imagebuild" "$env_dockerfile" | sed -E 's/^export ([^=]+)=.*/\1/' | paste -sd' ')"

for key in name kernel runner_uid runner_gid; do
  a=$(jq -c ".$key" "$work/dockerfile/template/metadata.json")
  b=$(jq -c ".$key" "$work/imagebuild/metadata.json")
  [[ $a == "$b" ]] || { echo "metadata $key: $a vs $b" >&2; exit 1; }
done
echo "inventories match: $(wc -l < "$evidence/inventory-imagebuild.txt") paths"

# The installer the KVM validations run: the Dockerfile's final stage, with
# the builder's rootfs and metadata and the kernel the rootfs stage fetched.
pack=$work/installer
mkdir -p "$pack/template"
sudo mv "$work/imagebuild/rootfs.ext4" "$work/imagebuild/metadata.json" "$pack/template/"
sudo mv "$work/dockerfile/template/vmlinux" "$work/dockerfile/template/vmlinux.config" "$pack/template/"
sudo rm -rf "$work/dockerfile"
cp "$context/install-template.sh" "$pack/"
cat > "$pack/Dockerfile" <<'DOCKERFILE'
FROM alpine:3.21
RUN apk add --no-cache coreutils e2fsprogs e2fsprogs-extra
COPY template /template
COPY install-template.sh /install-template.sh
ENTRYPOINT ["/install-template.sh"]
DOCKERFILE
docker buildx build --network "$network" --platform linux/amd64 --load -t "$installer" "$pack"
sudo rm -rf "$pack"
echo "installer $installer holds the sbx-imagebuild rootfs"
