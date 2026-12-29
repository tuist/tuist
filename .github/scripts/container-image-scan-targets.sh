#!/usr/bin/env bash
#
# Prints, as a JSON array of {"name", "image", "sha"}, the container images
# that container-image-scan.yml scans:
#
#   SERVER_SHA  The hosted stack the production cascade
#               (server-production-deployment.yml) built for that commit:
#               ghcr.io/tuist/{tuist,registry,codebase-search,kura-controller}
#               tagged `sha-<first 12 characters>`, plus the Kura runtime the
#               deploy pins for it: the newest published `kura@X.Y.Z-canary.N`
#               tag the commit contains, as server-deployment.yml resolves it.
#               The server's `-trixie` build is included when it exists.
#   RELEASES=1  The `:latest` images self-hosting customers pull.
#
# An empty SERVER_SHA with RESOLVE_DEPLOYED=1 resolves the newest successful
# run of the cascade on main whose server image exists, which is what serves
# production unless someone rolled back by hand. Images that do not exist
# (the cascade skips the build when nothing deployable changed) are left out,
# so the result can be `[]`. Resolving the Kura tag needs the repository's
# history and tags in the working directory.
set -euo pipefail

repo="${GITHUB_REPOSITORY:-tuist/tuist}"
script_dir="$(cd "$(dirname "$0")" && pwd)"
server_sha="${SERVER_SHA:-}"

published() {
  "$script_dir/ghcr-image-published.sh" "$1" "$2" >/dev/null 2>&1
}

if [ "${RESOLVE_DEPLOYED:-0}" = "1" ] && [ -z "$server_sha" ]; then
  shas="$(gh run list -R "$repo" --workflow server-production-deployment.yml --branch main \
    --status success --limit 30 --json headSha --jq '.[].headSha')"
  for sha in $shas; do
    if published tuist/tuist "sha-${sha:0:12}" || published tuist/tuist "sha-${sha:0:12}-trixie"; then server_sha="$sha"; break; fi
  done
fi

targets=()
add() {
  targets+=("$(jq -cn --arg name "$1" --arg image "$2" --arg sha "$3" '{name: $name, image: $image, sha: $sha}')")
}

if [ -n "$server_sha" ]; then
  tag="sha-${server_sha:0:12}"
  # A deploy builds the server only in the Debian suites its environments
  # run, so either build marks the cascade as having built this commit.
  if published tuist/tuist "$tag" || published tuist/tuist "$tag-trixie"; then
    for name in tuist registry codebase-search kura-controller; do
      if published "tuist/$name" "$tag"; then
        add "$name" "ghcr.io/tuist/$name:$tag" "$server_sha"
      fi
    done
    # The Debian trixie build of the server (OpenSSL 3.5), which the
    # environments with server.image.debianSuite: trixie run.
    if published tuist/tuist "$tag-trixie"; then
      add tuist-trixie "ghcr.io/tuist/tuist:$tag-trixie" "$server_sha"
    fi
    versions="$(git tag --list 'kura@*' --merged "$server_sha" | sed 's|^kura@||' |
      grep -E '^[0-9]+\.[0-9]+\.[0-9]+-canary\.[0-9]+$' | sort -rV || true)"
    for version in $versions; do
      if published tuist/kura "$version"; then
        add kura "ghcr.io/tuist/kura:$version" "$server_sha"
        break
      fi
    done
  fi
fi

if [ "${RELEASES:-0}" = "1" ]; then
  for name in tuist kura; do
    add "$name-latest" "ghcr.io/tuist/$name:latest" "${GITHUB_SHA:-}"
  done
fi

if [ "${#targets[@]}" -eq 0 ]; then
  echo '[]'
else
  printf '%s\n' "${targets[@]}" | jq -cs .
fi
