#!/usr/bin/env bash
#
# Checks that every managed environment pins its vmm images as
# sha-<commit>@sha256:<digest>, and that GHCR serves that digest for that tag.
# No deploy verifies these images. Nodes pull by the digest, while the updater
# replaces every sandbox and worker Pod when the tag moves, so a bump of the
# tag alone would replace them all and still run the old image.
#
# Usage: sandbox-vmm-pins.sh
set -euo pipefail
cd "$(dirname "$0")/../.."

failed=0
check() {
  local file=$1 path=$2 pin tag digest
  pin="$(yq "$path" "$file")"
  if [[ ! "$pin" =~ ^sha-[a-f0-9]{12,40}@sha256:[a-f0-9]{64}$ ]]; then
    echo "::error file=$file::$path is '$pin'; pin it as sha-<commit>@sha256:<digest>."
    failed=1
    return
  fi
  tag="${pin%%@*}"
  if ! digest="$(bash .github/scripts/ghcr-manifest-digest.sh tuist/sandboxd "$tag")"; then
    failed=1
  elif [ "$digest" != "${pin#*@}" ]; then
    echo "::error file=$file::$path pins ${pin#*@}, but GHCR serves $digest for $tag. Move the tag and its digest together; if neither moved, find out who moved the tag in the registry."
    failed=1
  else
    echo "$file: $pin"
  fi
}

for environment in staging canary production; do
  check "infra/helm/tuist/values-managed-$environment.yaml" .sandboxes.vmm.image.tag
  check "infra/helm/remote-execution/values-managed-$environment.yaml" .workers.vmm.tag
done
exit "$failed"
