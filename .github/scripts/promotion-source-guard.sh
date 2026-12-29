#!/usr/bin/env bash
# The tag ruleset controls creation and movement. Lightweight tags have no
# creator field, so also require the corresponding Tuist Automation release.
set -euo pipefail

repo="repos/$GITHUB_REPOSITORY"
gh api "$repo/branches/$BRANCH" | jq -e --arg sha "$SHA" \
  '.protected == true and .commit.sha == $sha' >/dev/null || {
  echo "::error::$BRANCH must be protected and still point at $SHA."
  exit 1
}

gh api "$repo/releases/tags/$RC_TAG" | jq -e --arg tag "$RC_TAG" --arg sha "$SHA" '
  .author.id == 294819955 and .tag_name == $tag and .target_commitish == $sha and
  .prerelease == true and .draft == false and .published_at != null
' >/dev/null || {
  echo "::error::Expected a published Tuist Automation prerelease for $RC_TAG at $SHA."
  exit 1
}
