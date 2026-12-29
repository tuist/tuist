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
    (cd "$checkout" && GITHUB_OUTPUT="$scratch/output" bash "$root/mise/tasks/$1/release/channel-version.sh" "${3:-rc}" "$2")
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

# Run each promotion's decision step with the real resolver outputs. Stub only
# GitHub's read endpoints, matching the expected component and latest RC.
cat >"$scratch/bin/gh" <<'EOF'
#!/bin/sh
case "$2" in
  "repos/tuist/tuist/branches/$EXPECTED_BRANCH") echo "$BRANCH_JSON" ;;
  "repos/tuist/tuist/releases/tags/$EXPECTED_TAG") echo "$RELEASE_JSON" ;;
  *) exit 1 ;;
esac
EOF
promote() {
  (cd "$root" && PATH="$scratch/bin:$PATH" GITHUB_REPOSITORY=tuist/tuist \
    EXPECTED_BRANCH="$branch" EXPECTED_TAG="$tag" BRANCH_JSON="$1" RELEASE_JSON="$2" \
    BRANCH="$(sed -n 's/^branch=//p' "$scratch/output")" RC_TAG="$(sed -n 's/^rc_tag=//p' "$scratch/output")" \
    SHA="$(sed -n 's/^sha=//p' "$scratch/output")" SHOULD_PUBLISH="$(sed -n 's/^should_publish=//p' "$scratch/output")" \
    bash "$scratch/decision")
}
for prefix in '' kura server pulse; do
  component=${prefix:-cli}
  branch="releases/${prefix:+$prefix-}1.2.x"
  tag="${prefix:+$prefix@}1.2.0-rc.2"
  head=$(git -C "$origin" rev-parse "$branch")
  git -C "$origin" tag "$tag" "$head"
  yq -e '.jobs.prepare.steps[-1].run' "$root/.github/workflows/$component-promote.yml" >"$scratch/decision"
  protected=$(jq -nc --arg sha "$head" '{protected:true,commit:{sha:$sha}}')
  release=$(jq -nc --arg sha "$head" --arg tag "$tag" '{author:{id:294819955},target_commitish:$sha,tag_name:$tag,prerelease:true,draft:false,published_at:"2026-12-01"}')
  resolve "$component" '' promote
  expect pass "$component schedule accepts the published RC" promote "$protected" "$release"
  expect fail "$component refuses unprotected branch" promote "$(jq '.protected=false' <<<"$protected")" "$release"
  expect fail "$component refuses moved branch" promote "$(jq '.commit.sha="other"' <<<"$protected")" "$release"
  expect fail "$component refuses tag alone" promote "$protected" '{}'
  expect fail "$component refuses wrong publisher" promote "$protected" "$(jq '.author.id=1' <<<"$release")"
  expect fail "$component refuses mismatched release" promote "$protected" "$(jq '.target_commitish="other"' <<<"$release")"
  resolve "$component" "$branch" promote
  expect pass "$component dispatch accepts the published RC" promote "$protected" "$release"
  expect fail "$component dispatch refuses draft" promote "$protected" "$(jq '.draft=true' <<<"$release")"
  git -C "$origin" tag "${prefix:+$prefix@}1.2.0" "$head"
  resolve "$component" '' promote
  expect pass "$component skips when already promoted" promote '{}' '{}'
  : >"$scratch/output"
  expect fail "$component refuses missing decision" promote '{}' '{}'
done

[ "$failures" -eq 0 ]
