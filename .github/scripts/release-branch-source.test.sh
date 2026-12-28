#!/usr/bin/env bash
# Tests that a dispatched release candidate or backport builds only the head of
# its own component's protected release branch: the guard step of each workflow
# with a fake gh, and the resolvers against a local repository. Needs yq.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

failures=0
expect() {
  local want="$1" name="$2" got=fail
  shift 2
  if "$@" >"$scratch/out" 2>&1; then got=pass; fi
  if [ "$got" = "$want" ]; then
    echo "ok - $name"
  else
    echo "not ok - $name (expected $want, got $got)"
    sed 's/^/  /' "$scratch/out"
    failures=$((failures + 1))
  fi
}

mkdir "$scratch/bin"
printf '#!/bin/sh\necho "$PROTECTED"\n' >"$scratch/bin/gh"
chmod +x "$scratch/bin/gh"
guard() { # <workflow> <protected> <branch>
  local script
  script="$(yq -e '.jobs.prepare.steps[0] | select(.name == "Require a protected release branch") | .run' "$root/.github/workflows/$1.yml")" || return
  PATH="$scratch/bin:$PATH" PROTECTED="$2" BRANCH="$3" GITHUB_REPOSITORY=tuist/tuist bash -c "$script"
}

origin="$scratch/origin"
git init --quiet -b main "$origin"
commit() { git -C "$origin" -c user.name=t -c user.email=t@t commit --quiet --allow-empty -m "$1"; git -C "$origin" rev-parse HEAD; }
commit cut >/dev/null
for prefix in '' kura server pulse; do
  tag="${prefix:+$prefix@}"
  git -C "$origin" tag "${tag}1.1.0"
  git -C "$origin" tag "${tag}1.2.0-rc.1"
done

resolve() { # <component> <branch>: prints the SHA to build, from a checkout of main
  local checkout="$scratch/checkout"
  rm -rf "$checkout"
  git clone --quiet "$origin" "$checkout"
  : >"$scratch/output"
  if [ "$1" = cli-backport ]; then
    yq -e '.jobs.prepare.steps[] | select(.id == "resolve") | .run' "$root/.github/workflows/cli-backport.yml" >"$scratch/resolve"
    (cd "$checkout" && BRANCH="$2" VERSION_OVERRIDE='' GITHUB_OUTPUT="$scratch/output" bash "$scratch/resolve")
  else
    (cd "$checkout" && GITHUB_OUTPUT="$scratch/output" bash "$root/mise/tasks/$1/release/channel-version.sh" rc "$2")
  fi
}
builds() { # <component> <branch> <version> <sha>
  resolve "$1" "$2" && grep -qxF "version=$3" "$scratch/output" && grep -qxF "sha=$4" "$scratch/output"
}

for case in cli-rc:cli: kura-rc:kura:kura- server-rc:server:server- pulse-rc:pulse:pulse- cli-backport:cli-backport:; do
  IFS=: read -r workflow component prefix <<<"$case"
  line=1.2 version=1.2.0-rc.2
  if [ "$workflow" = cli-backport ]; then
    line=1.1 version=1.1.1
    # A backport line's nearest tag is its latest stable release.
    git -C "$origin" tag -d 1.2.0-rc.1 >/dev/null
  fi
  branch="releases/$prefix$line.x"

  expect pass "$workflow accepts its protected release branch" guard "$workflow" true "$branch"
  expect fail "$workflow refuses an unprotected release branch" guard "$workflow" false "$branch"
  expect fail "$workflow refuses a branch that does not exist" guard "$workflow" '' "$branch"
  for other in main feature refs/pull/1/head "refs/heads/$branch" "x/$branch" "$branch/x" releases/other-1.2.x $'x\n'"$branch" "$branch"$'\nx'; do
    expect fail "$workflow refuses $(printf '%q' "$other")" guard "$workflow" true "$other"
  done

  git -C "$origin" checkout --quiet -B "$branch" main
  head="$(commit "fix on $branch")"
  git -C "$origin" checkout --quiet main
  commit "main moves past $branch" >/dev/null
  expect pass "$workflow builds the head of $branch, not main" builds "$component" "$branch" "$version" "$head"
  expect fail "$workflow refuses a line without a branch" resolve "$component" "releases/${prefix}9.9.x"
done

[ "$failures" -eq 0 ]
