#!/usr/bin/env bash
# Tests runner-image-rollout-lines.sh: which pools become rollout lines, and
# the candidate pool, label and images each one names.
set -euo pipefail
cd "$(dirname "$0")"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# Cases that test holds name their own file; the rest must not read the
# repository's, whose lines change with operations.
echo '{}' > "$tmp/no-holds.json"
export HELD_LINES_FILE="$tmp/no-holds.json"

repo=ghcr.io/tuist/tuist-runner
a="sha256:$(printf 'a%.0s' {1..64})"
b="sha256:$(printf 'b%.0s' {1..64})"
c="sha256:$(printf 'c%.0s' {1..64})"

pool() { # pool <name> <labels-json> <image> [os]
  jq -cn --arg name "$1" --argjson labels "$2" --arg image "$3" --arg os "${4:-darwin}" \
    '{metadata: {name: $name, namespace: "tuist-runners", labels: $labels},
      spec: {image: $image, os: $os, dispatchLabel: ("shape-macos-" + ($name | sub("^pool-"; "")))}}'
}

jq -cn --argjson items "[
  $(pool pool-ber1-26-6 '{"tuist.dev/xcode-version":"26.6","tuist.dev/runner-image-variant":"stacked","tuist.dev/shape-default":"true"}' "$repo@$a"),
  $(pool pool-ber1-26-6-16vcpu '{"tuist.dev/xcode-version":"26.6","tuist.dev/runner-image-variant":"stacked"}' "$repo@$a"),
  $(pool pool-ber1-26-6-candidate '{"tuist.dev/xcode-version":"26.6","tuist.dev/runner-image-variant":"stacked","tuist.dev/shape-default":"true","tuist.dev/runner-image-candidate":"true"}' "$repo@$c"),
  $(pool pool-ber1-bundle-27 '{"tuist.dev/xcode-bundle":"bundle-27","tuist.dev/runner-image-variant":"stacked","tuist.dev/shape-default":"true"}' "$repo@$a"),
  $(pool pool-ber1-27-1-macos-27 '{"tuist.dev/xcode-version":"27.1-macos-27","tuist.dev/runner-image-variant":"standalone","tuist.dev/shape-default":"true"}' "$repo@$a"),
  $(pool pool-ber1-26-3 '{"tuist.dev/xcode-version":"26.3","tuist.dev/runner-image-variant":"stacked","tuist.dev/shape-default":"true"}' "$repo@$b"),
  $(pool pool-ber1-26-1 '{"tuist.dev/xcode-version":"26.1","tuist.dev/runner-image-variant":"stacked","tuist.dev/shape-default":"true"}' "$repo:pinned-tag"),
  $(pool pool-smoke '{"tuist.dev/shape-default":"true"}' "$repo@$a"),
  $(pool linux '{"tuist.dev/xcode-version":"26.6","tuist.dev/runner-image-variant":"stacked","tuist.dev/shape-default":"true"}' "$repo@$a" linux)
]" '{items: $items}' > "$tmp/pools.json"
echo '{"bundle-27": ["27.0", "27.1"]}' > "$tmp/bundles.json"

out="$(bash runner-image-rollout-lines.sh "$tmp/pools.json" \
  "{\"27.1-macos-27\": \"$b\"}" \
  "{\"26.6\": \"$b\", \"bundle-27\": \"$c\", \"26.3\": \"$b\", \"26.1\": \"$b\"}" \
  "$tmp/bundles.json")"

# 26.3 already runs the release's digest, 26.1 pins a tag, and the other
# shape, the candidate, the smoke pool and the Linux pool are not lines.
want="$(jq -cn --arg r "$repo" --arg a "$a" --arg b "$b" --arg c "$c" '{
  lines: [
    {line: "26.6.stacked", candidate_pool: "pool-ber1-26-6-candidate", baseline_image: "\($r)@\($a)", target_image: "\($r)@\($b)"},
    {line: "27.1-macos-27.standalone", candidate_pool: "pool-ber1-27-1-macos-27-candidate", baseline_image: "\($r)@\($a)", target_image: "\($r)@\($b)"},
    {line: "bundle-27.stacked", candidate_pool: "pool-ber1-bundle-27-candidate", baseline_image: "\($r)@\($a)", target_image: "\($r)@\($c)"}],
  probes: [
    {line: "26.6.stacked", pool: "pool-ber1-26-6-candidate", dispatch_label: "shape-macos-ber1-26-6-candidate", image: "\($r)@\($b)", xcodes: ["26.6"]},
    {line: "27.1-macos-27.standalone", pool: "pool-ber1-27-1-macos-27-candidate", dispatch_label: "shape-macos-ber1-27-1-macos-27-candidate", image: "\($r)@\($b)", xcodes: ["27.1"]},
    {line: "bundle-27.stacked", pool: "pool-ber1-bundle-27-candidate", dispatch_label: "shape-macos-ber1-bundle-27-candidate", image: "\($r)@\($c)", xcodes: ["27.0", "27.1"]}]}')"

if [ "$out" != "$want" ]; then
  echo "got:  $out" >&2
  echo "want: $want" >&2
  exit 1
fi
# A held line is left out of the rollout and the probes; the others still move.
echo '{"bundle-27.stacked": "held"}' > "$tmp/held.json"
out="$(HELD_LINES_FILE="$tmp/held.json" bash runner-image-rollout-lines.sh "$tmp/pools.json" \
  "{\"27.1-macos-27\": \"$b\"}" \
  "{\"26.6\": \"$b\", \"bundle-27\": \"$c\", \"26.3\": \"$b\", \"26.1\": \"$b\"}" \
  "$tmp/bundles.json")"
got="$(jq -c '[.lines[].line, .probes[].line]' <<< "$out")"
if [ "$got" != '["26.6.stacked","27.1-macos-27.standalone","26.6.stacked","27.1-macos-27.standalone"]' ]; then
  echo "held: got $got" >&2
  exit 1
fi
# A line the server holds is left out as well, alongside the file's.
out="$(HELD_LINES_FILE="$tmp/held.json" SERVER_HELD_LINES='{"26.6.stacked": "rolled back"}' \
  bash runner-image-rollout-lines.sh "$tmp/pools.json" \
  "{\"27.1-macos-27\": \"$b\"}" \
  "{\"26.6\": \"$b\", \"bundle-27\": \"$c\", \"26.3\": \"$b\", \"26.1\": \"$b\"}" \
  "$tmp/bundles.json")"
got="$(jq -c '[.lines[].line, .probes[].line]' <<< "$out")"
if [ "$got" != '["27.1-macos-27.standalone","27.1-macos-27.standalone"]' ]; then
  echo "server held: got $got" >&2
  exit 1
fi
echo "runner-image-rollout-lines.sh: ok"
