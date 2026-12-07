#!/usr/bin/env bash
#
# Prints the key of the xcresult processor release built from <commit>: a
# hash of the Git tree ids of every input the release is built from. Two
# commits with the same key build the same release.
#
# Usage: xcresult-processor-release-key.sh <commit>
set -euo pipefail

commit="${1:?usage: xcresult-processor-release-key.sh <commit>}"
inputs=(server condukt noora tuist_common mldsa tuist_ex mise.toml mise.lock
  .github/actions/xcresult-processor-release .github/actions/mix-deps-get .github/actions/mise-install)

for path in "${inputs[@]}"; do
  printf '%s %s\n' "$path" "$(git rev-parse "${commit}:${path}")"
done | { echo v1; cat; } | sha256sum | cut -c1-32
