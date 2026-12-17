#!/usr/bin/env bash
# Builds one template both ways, with the Dockerfile's `rootfs` stage (which
# runs guest-contract.sh inside the image) and with sbx-imagebuild (which runs
# nothing from it), and fails unless the two rootfs file inventories match.
# Then packs the sbx-imagebuild rootfs into an installer image the way
# sandbox-image.yml does, so the KVM validations boot what a release publishes.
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

start=$(date +%s)
bash "$context/scripts/imagebuild.sh" "$template" "$guest" "$work/imagebuild-work" "$work/imagebuild"
echo "sbx-imagebuild took $(( $(date +%s) - start ))s, image export included" | tee "$evidence/imagebuild-time.txt"

inventory() {
  local image=$1 mnt=$2
  mkdir -p "$mnt"
  sudo mount -o loop,ro "$image" "$mnt"
  mounts+=("$mnt")
  sudo python3 -I "$context/scripts/rootfs-inventory.py" "$mnt"
  # Kept to explain an ENV difference; the inventory only hashes it.
  cat "$mnt/etc/profile.d/00-image-env.sh" > "$evidence/image-env-${mnt##*-}.sh"
  # useradd stamps today as the last password change and sbx-imagebuild the
  # image's creation day (reproducible builds), so that field is blanked.
  sudo awk -F: -v OFS=: '{ $3 = "" } 1' "$mnt/etc/shadow" > "$evidence/shadow-${mnt##*-}.txt"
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
# image environment script is compared on its own below, and /etc/shadow
# apart from its last-changed days.
skip='^/etc/((passwd|group|shadow|gshadow|subuid|subgid)-|shadow|profile\.d/00-image-env\.sh)\t'
diff <(grep -Pv "$skip" "$evidence/inventory-dockerfile.txt") \
  <(grep -Pv "$skip" "$evidence/inventory-imagebuild.txt") > "$evidence/inventory.diff" || {
  echo "inventories differ ($(grep -c '^[<>]' "$evidence/inventory.diff") lines):" >&2
  head -100 "$evidence/inventory.diff" >&2
  exit 1
}
diff "$evidence/shadow-dockerfile.txt" "$evidence/shadow-imagebuild.txt" >&2 || {
  echo "/etc/shadow differs beyond last-changed days" >&2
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

# The installer the KVM validations run, built as sandbox-image.yml publishes
# it: the Dockerfile's final stage over the builder's output.
sudo rm -rf "$work/dockerfile"
docker buildx build --network "$network" --platform linux/amd64 \
  --build-context imagebuild-template="$work/imagebuild" --build-arg TEMPLATE_SOURCE=imagebuild-template \
  --load -t "$installer" "$context"
sudo rm -rf "$work/imagebuild"
echo "installer $installer holds the sbx-imagebuild rootfs"
