#!/usr/bin/env bash
set -euo pipefail

# SWIFTPM_BUILD_DIR takes precedence over --scratch-path in the CLI.
[[ -z "${SWIFTPM_BUILD_DIR:-}" ]] || { echo '::error::Unset SWIFTPM_BUILD_DIR before using this action.' >&2; exit 1; }
project=${TUIST_INSTALL_PROJECT_PATH:?project path required}
scratch=${TUIST_INSTALL_SCRATCH_PATH:?scratch path required}
cache=${TUIST_INSTALL_CACHE_PATH:?cache path required}
materialization=${TUIST_INSTALL_MATERIALIZATION:?materialization required}
backend=${TUIST_INSTALL_BACKEND:-}
[[ "$materialization" == copy || "$materialization" == symlink ]] || { echo '::error::Invalid materialization mode.' >&2; exit 1; }
# The dependency cache lives on the .build volume. Bound it the way runners bound the module
# cache with TUIST_CACHE_MAX_BYTES: the capacity less max(2 GB, 20%), at most half of it.
# A scratch directory that is not a volume (the attachment fell back) stays bounded by age only.
if [[ -z "${TUIST_DEPENDENCIES_CACHE_MAX_BYTES:-}" && "${TUIST_INSTALL_BACKEND:-}" == volume && -L "$scratch" ]]; then
  capacity=$(df -Pk "$scratch/" 2>/dev/null | awk 'NR == 2 && $2 ~ /^[0-9]+$/ { printf "%.0f", $2 * 1024 }')
  if [[ -n "$capacity" ]]; then
    TUIST_DEPENDENCIES_CACHE_MAX_BYTES=$(awk -v capacity="$capacity" 'BEGIN { room = capacity / 5; if (room < 2e9) room = 2e9; if (room > capacity / 2) room = capacity / 2; printf "%.0f", capacity - room }')
    export TUIST_DEPENDENCIES_CACHE_MAX_BYTES
  fi
fi
# Action plumbing must not make manifest fingerprints depend on checkout paths.
unset TUIST_INSTALL_PROJECT_PATH TUIST_INSTALL_SCRATCH_PATH TUIST_INSTALL_CACHE_PATH \
  TUIST_INSTALL_ACTION_PATH TUIST_INSTALL_PATH TUIST_INSTALL_CACHE TUIST_INSTALL_CACHE_KEY TUIST_INSTALL_MATERIALIZATION TUIST_INSTALL_BACKEND
cd "$project"
# The CLI's output is kept to tell a full volume apart from other failures: the volume is
# sized by the workflow's `size` input, which the error alone does not point at. A pipeline,
# not a process substitution, since macOS's bash 3.2 cannot wait for one to drain.
output=$(mktemp)
trap 'rm -f "$output"' EXIT
set +e
tuist install --path "$project" \
  --force-resolved-versions \
  --scratch-path "$scratch" \
  --cache-path "$cache" \
  --cached-directory-materialization="$materialization" 2>&1 | tee "$output"
status=${PIPESTATUS[0]}
set -e
if [[ "$status" -ne 0 && "$backend" == volume && -L "$scratch" ]] && grep -qiE 'disk full|no space left on device|ENOSPC' "$output"; then
  capacity=$(df -Pk "$scratch/" 2>/dev/null | awk 'NR == 2 && $2 ~ /^[0-9]+$/ { printf "%.0f", $2 * 1024 }')
  if [[ -n "$capacity" ]]; then
    awk -v capacity="$capacity" -v build="$scratch" 'BEGIN {
      gb = capacity / 1e9; suggested = 2 * int(gb + 0.999); if (suggested > 100) suggested = 100
      if (gb >= 99) printf "::error::The Tuist volume for %s ran out of space at its %.1f GB capacity, the largest `size` tuist/install allows. Clear the volume from the Tuist dashboard to start it fresh.\n", build, gb
      else printf "::error::The Tuist volume for %s ran out of space at its %.1f GB capacity. Raise the `size` input of tuist/install, for example `size: %dgb`.\n", build, gb, suggested
    }' >&2
  fi
fi
exit "$status"
