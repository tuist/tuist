#!/usr/bin/env bash
#
# Prints the key of the xcresult processor release built from <commit>: a
# hash of the Git tree/blob ids of every input the macOS release is built from.
# Two commits with the same key build the same release.
#
# Excludes server paths that neither `mix compile` nor `mix release` on macOS
# reads (tests, frontend assets, static web files, non-strings docs prose,
# Dockerfiles, mise tasks, laws, READMEs) so changes there reuse the existing
# release and skip the macOS rebuild and canary Tart VM rollout.
#
# Usage: xcresult-processor-release-key.sh <commit>
set -euo pipefail

commit="${1:?usage: xcresult-processor-release-key.sh <commit>}"

required_inputs=(
  server/config
  server/lib
  server/mise.lock
  server/mise.toml
  server/mix.exs
  server/mix.lock
  server/native
  server/rel
  server/src
  server/priv/docs/strings
  condukt/mix.exs
  condukt/lib
  condukt/priv
  noora/mix.exs
  noora/lib
  noora/css/tokens.css
  tuist_common/mix.exs
  tuist_common/lib
  mldsa/mix.exs
  mldsa/Makefile
  mldsa/lib
  mldsa/c_src
  tuist_ex/mix.exs
  tuist_ex/lib
  mise.toml
  mise.lock
  .github/actions/xcresult-processor-release
  .github/actions/mix-deps-get
  .github/actions/mise-install
)

optional_inputs=(
  noora/priv
  tuist_ex/compile.exs
)

{
  echo v2
  for path in "${required_inputs[@]}"; do
    printf '%s %s\n' "$path" "$(git rev-parse "${commit}:${path}")"
  done
  for path in "${optional_inputs[@]}"; do
    if oid="$(git rev-parse --verify --quiet "${commit}:${path}")"; then
      printf '%s %s\n' "$path" "$oid"
    fi
  done
  # Hash every entry in server/priv except web-only static assets, non-strings
  # docs prose, local test secrets, and documentation/smoke scripts. Including
  # everything else by default ensures newly added runtime or compile-time priv
  # directories automatically invalidate the release key.
  while IFS= read -r entry; do
    name="${entry#*$'\t'}"
    case "$name" in
      static | secrets | docs | AGENTS.md | seed_once_smoke.exs) continue ;;
    esac
    oid="$(awk '{ print $3 }' <<< "$entry")"
    printf 'server/priv/%s %s\n' "$name" "$oid"
  done < <(git ls-tree "${commit}:server/priv" | LC_ALL=C sort -k4)
} | sha256sum | cut -c1-32
