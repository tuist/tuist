#!/usr/bin/env bash
# Test which runner images a release rebuilds and which it carries over.

set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/runner-image-release-plan.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

old="sha256:$(printf 'a%.0s' {1..64})"
new="sha256:$(printf 'b%.0s' {1..64})"

mkdir -p "$scratch/bin" "$scratch/repo/infra/runner-image"
echo '["26.6", "27.1"]' > "$scratch/repo/infra/runner-image/profiles.json"
echo '{}' > "$scratch/repo/infra/runner-image/base-xcode-versions.json"
echo '{"builder-a": ["26.6", "27.1"], "builder-b": []}' > "$scratch/repo/infra/runner-image/stacked-builders.json"

# `git tag -l` lists $scratch/tags, `git diff` prints $scratch/changed.
cat > "$scratch/bin/git" <<BASH
#!/usr/bin/env bash
case "\$1" in
  tag) cat "$scratch/tags" ;;
  diff) cat "$scratch/changed" ;;
  *) exit 1 ;;
esac
BASH
cat > "$scratch/bin/gh" <<BASH
#!/usr/bin/env bash
cat "$scratch/previous-manifest.json"
BASH
# Bases resolve to the digest in $scratch/base-<tag>, and a runner image tag
# resolves only when it is listed in $scratch/published.
cat > "$scratch/bin/oras" <<BASH
#!/usr/bin/env bash
ref="\$2"
case "\$ref" in
  ghcr.io/tuist/macos-tahoe-xcode:*) cat "$scratch/base-\${ref##*:}" ;;
  ghcr.io/tuist/macos-golden-gate-xcode:*) cat "$scratch/golden-gate-base-\${ref##*:}" ;;
  ghcr.io/tuist/tuist-runner:*) grep -qx "\${ref##*:}" "$scratch/published" && echo "$old" ;;
  *) exit 1 ;;
esac
BASH
chmod +x "$scratch/bin/"*

# $1 and $2 the 26.6 and 27.1 base digests the previous release built on, the
# rest the runner image tags it published. Its 26.6 entry predates
# `standalone_base_digest`.
previous_release() {
  echo "runner-image@0.50.0" > "$scratch/tags"
  jq -cn --arg a "$1" --arg b "$2" '[
    {xcode: "26.6", base_digest: $a, stacked: true, prebooted_simulators: [{runtime: "iOS 26.5", name: "iPhone 17"}]},
    {xcode: "27.1", base_digest: $b, standalone_base_digest: $b, stacked: true, prebooted_simulators: [{runtime: "iOS 27.1", name: "iPhone Duo"}]}
  ]' > "$scratch/previous-manifest.json"
  printf '%s\n' "${@:3}" > "$scratch/published"
}

# $1 SHOULD_RELEASE, $2 BUILD_STANDALONE, $3 PROFILES.
plan() {
  rm -f "$scratch/output"
  (cd "$scratch/repo" && PATH="$scratch/bin:$PATH" GITHUB_OUTPUT="$scratch/output" \
    SHOULD_RELEASE="$1" NEXT_VERSION_NUMBER=0.51.0 BUILD_STANDALONE="$2" PROFILES="${3:-}" bash "$SCRIPT" >/dev/null)
}

output() {
  sed -n "s/^$1=//p" "$scratch/output"
}

# $1 output, $2 expected value, $3 description.
expect() {
  local actual
  actual="$(output "$1")"
  if [ "$actual" != "$2" ]; then
    echo "Expected $1=$2 for $3, got $actual." >&2
    exit 1
  fi
}

both_published=(macos-26-6-0.50.0 macos-27-1-0.50.0)
echo "$new" > "$scratch/base-26-6"
echo "$old" > "$scratch/base-27-1"

previous_release "$old" "$old" "${both_published[@]}"
echo infra/runner-image/dispatch-poll.sh > "$scratch/changed"
plan true false
expect release true "a source change"
expect version 0.51.0 "a source change"
expect stacked-build-count 2 "a source change"
expect stacked-carry '[]' "a source change"
expect build-count 0 "a source change without standalone images"
expect carry '["26.6","27.1"]' "a source change without standalone images"
expect manifest "[{\"xcode\":\"26.6\",\"base_digest\":\"$new\",\"standalone_base_digest\":\"$old\",\"stacked\":true},{\"xcode\":\"27.1\",\"base_digest\":\"$old\",\"standalone_base_digest\":\"$old\",\"stacked\":true}]" \
  "standalone images carried over a moved base"
# Each build keeps its own base first, then the other bases of its builder.
expect stacked-matrix "{\"include\":[{\"xcode\":\"26.6\",\"base\":\"ghcr.io/tuist/macos-tahoe-xcode@$new\",\"builder\":\"builder-a\",\"keep\":\"ghcr.io/tuist/macos-tahoe-xcode@$new\\nghcr.io/tuist/macos-tahoe-xcode@$old\"},{\"xcode\":\"27.1\",\"base\":\"ghcr.io/tuist/macos-tahoe-xcode@$old\",\"builder\":\"builder-a\",\"keep\":\"ghcr.io/tuist/macos-tahoe-xcode@$old\\nghcr.io/tuist/macos-tahoe-xcode@$new\"}]}" \
  "builds on the builder stacked-builders.json names"

plan true true
expect build-count 2 "a release that builds standalone images"
expect carry '[]' "a release that builds standalone images"

: > "$scratch/changed"
plan false false
expect release true "a moved base"
expect version 0.50.1 "a moved base"
expect stacked-matrix "{\"include\":[{\"xcode\":\"26.6\",\"base\":\"ghcr.io/tuist/macos-tahoe-xcode@$new\",\"builder\":\"builder-a\",\"keep\":\"ghcr.io/tuist/macos-tahoe-xcode@$new\\nghcr.io/tuist/macos-tahoe-xcode@$old\"}]}" \
  "a moved base, keeping the carried profile's base"
expect stacked-carry '["27.1"]' "a moved base"
# The carried stacked image keeps its pre-booted simulators; the rebuilt one
# gets its build's list in runner-image-release.yml.
expect manifest "[{\"xcode\":\"26.6\",\"base_digest\":\"$new\",\"standalone_base_digest\":\"$old\",\"stacked\":true},{\"xcode\":\"27.1\",\"base_digest\":\"$old\",\"standalone_base_digest\":\"$old\",\"stacked\":true,\"prebooted_simulators\":[{\"runtime\":\"iOS 27.1\",\"name\":\"iPhone Duo\"}]}]" \
  "pre-booted simulators carried with their image"
expect build-count 0 "a moved base"

# A dispatch's `profiles` rebuilds only the profiles it names. The others keep
# the previous release's images, base digests and pre-booted simulators, even
# with changed sources and a moved base.
previous_release "$old" "$old" "${both_published[@]}"
echo infra/runner-image/dispatch-poll.sh > "$scratch/changed"
plan true false " 27.1 "
expect release true "a profiles release"
expect stacked-matrix "{\"include\":[{\"xcode\":\"27.1\",\"base\":\"ghcr.io/tuist/macos-tahoe-xcode@$old\",\"builder\":\"builder-a\",\"keep\":\"ghcr.io/tuist/macos-tahoe-xcode@$old\"}]}" \
  "a profiles release"
expect stacked-carry '["26.6"]' "a profiles release"
expect carry '["26.6","27.1"]' "a profiles release"
expect manifest "[{\"xcode\":\"26.6\",\"base_digest\":\"$old\",\"standalone_base_digest\":\"$old\",\"stacked\":true,\"prebooted_simulators\":[{\"runtime\":\"iOS 26.5\",\"name\":\"iPhone 17\"}]},{\"xcode\":\"27.1\",\"base_digest\":\"$old\",\"standalone_base_digest\":\"$old\",\"stacked\":true}]" \
  "a profiles release carrying a profile over its moved base"
if plan true false 27.9 2>/dev/null; then
  echo "Expected a profiles release naming an unknown profile to fail." >&2
  exit 1
fi
: > "$scratch/changed"

previous_release "$new" "$old" "${both_published[@]}"
plan false false
expect release false "nothing to rebuild"

previous_release "$new" "$old" macos-26-6-0.50.0
plan false false
expect release true "a profile without a standalone image to carry"
expect stacked-build-count 0 "a profile without a standalone image to carry"
expect matrix "{\"include\":[{\"xcode\":\"27.1\",\"base\":\"ghcr.io/tuist/macos-tahoe-xcode@$old\"}]}" "a profile without a standalone image to carry"
expect carry '["26.6"]' "a profile without a standalone image to carry"

# A customer-facing version can build on an explicitly named prerelease
# without renaming that base or rebuilding the other profiles.
echo '["26.6", "27.1", "27.2"]' > "$scratch/repo/infra/runner-image/profiles.json"
echo '{"27.2":"27.2-rc"}' > "$scratch/repo/infra/runner-image/base-xcode-versions.json"
echo "$new" > "$scratch/base-27-2-rc"
previous_release "$new" "$old" "${both_published[@]}"
plan true false
expect build-count 1 "a new profile backed by an RC"
expect stacked-build-count 1 "a new profile backed by an RC"
expect matrix "{\"include\":[{\"xcode\":\"27.2\",\"base\":\"ghcr.io/tuist/macos-tahoe-xcode@$new\"}]}" "a new profile backed by an RC"
expect stacked-matrix "{\"include\":[{\"xcode\":\"27.2\",\"base\":\"ghcr.io/tuist/macos-tahoe-xcode@$new\",\"builder\":\"builder-b\",\"keep\":\"ghcr.io/tuist/macos-tahoe-xcode@$new\"}]}" \
  "the same RC base in both image variants, on the builder with the fewest profiles"
expect carry '["26.6","27.1"]' "a new profile backed by an RC"
expect stacked-carry '["26.6","27.1"]' "a new profile backed by an RC"

# Removing the mapping moves the same customer profile onto the final base.
output manifest > "$scratch/previous-manifest.json"
echo macos-27-2-0.50.0 >> "$scratch/published"
echo '{}' > "$scratch/repo/infra/runner-image/base-xcode-versions.json"
echo '{"builder-a": ["26.6", "27.1"], "builder-b": []}' > "$scratch/repo/infra/runner-image/stacked-builders.json"
echo "$old" > "$scratch/base-27-2"
plan false false
expect stacked-matrix "{\"include\":[{\"xcode\":\"27.2\",\"base\":\"ghcr.io/tuist/macos-tahoe-xcode@$old\",\"builder\":\"builder-b\",\"keep\":\"ghcr.io/tuist/macos-tahoe-xcode@$old\"}]}" \
  "the final base without changing the profile"
expect stacked-carry '["26.6","27.1"]' "the final base without changing the profile"

# A macOS 27 guest of an Xcode builds on that Xcode's macos-golden-gate-xcode
# base, never on its Tahoe base, which keeps its own profile.
output manifest > "$scratch/previous-manifest.json"
echo '["26.6", "27.1", "27.2", "27.2-macos-27"]' > "$scratch/repo/infra/runner-image/profiles.json"
echo '{"builder-a": ["26.6", "27.1"], "builder-b": ["27.2-macos-27"]}' > "$scratch/repo/infra/runner-image/stacked-builders.json"
echo "$new" > "$scratch/golden-gate-base-27-2"
plan false false
expect matrix "{\"include\":[{\"xcode\":\"27.2-macos-27\",\"base\":\"ghcr.io/tuist/macos-golden-gate-xcode@$new\"}]}" "a new macOS 27 profile"
expect stacked-matrix "{\"include\":[{\"xcode\":\"27.2-macos-27\",\"base\":\"ghcr.io/tuist/macos-golden-gate-xcode@$new\",\"builder\":\"builder-b\",\"keep\":\"ghcr.io/tuist/macos-golden-gate-xcode@$new\\nghcr.io/tuist/macos-tahoe-xcode@$old\"}]}" \
  "a new macOS 27 profile, keeping its builder's Tahoe base"
expect stacked-carry '["26.6","27.1","27.2"]' "a new macOS 27 profile"

echo "The runner image release plan rebuilds what it should."
