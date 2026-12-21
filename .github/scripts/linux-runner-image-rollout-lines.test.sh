#!/usr/bin/env bash
# Tests linux-runner-image-rollout-lines.sh: which Linux pools become rollout
# lines, and the candidate pool and images each one names.
set -euo pipefail
cd "$(dirname "$0")"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

repo=ghcr.io/tuist/tuist-linux-runner
a="sha256:$(printf 'a%.0s' {1..64})"
b="sha256:$(printf 'b%.0s' {1..64})"

pool() { # pool <name> <labels-json> <image> [os] [imagePool]
  jq -cn --arg name "$1" --argjson labels "$2" --arg image "$3" --arg os "${4:-linux}" --argjson ip "${5:-false}" \
    '{metadata: {name: $name, labels: $labels},
      spec: {image: $image, os: $os, imagePool: $ip, dispatchLabel: ("shape-" + ($name | sub("^pool-"; "")))}}'
}

jq -cn --argjson items "[
  $(pool pool-linux-4vcpu-16gb '{"tuist.dev/shape":"4vcpu-16gb","tuist.dev/os-default":"true"}' "$repo@$a"),
  $(pool pool-linux-2vcpu-8gb '{"tuist.dev/shape":"2vcpu-8gb","tuist.dev/os-default":"true"}' "$repo@$b"),
  $(pool pool-linux-8vcpu-32gb '{"tuist.dev/shape":"8vcpu-32gb","tuist.dev/os-default":"true"}' "$repo:pinned"),
  $(pool pool-linux-4vcpu-16gb-ubuntu-22-04 '{"tuist.dev/shape":"4vcpu-16gb","tuist.dev/os-version":"ubuntu-22.04"}' "$repo@$a"),
  $(pool pool-linux-4vcpu-16gb-images '{"tuist.dev/shape":"4vcpu-16gb"}' "$repo@$a" linux true),
  $(pool pool-linux-4vcpu-16gb-candidate '{"tuist.dev/shape":"4vcpu-16gb","tuist.dev/os-default":"true","tuist.dev/runner-image-candidate":"true"}' "$repo@$b"),
  $(pool pool-macos-26-6 '{"tuist.dev/shape":"4vcpu-16gb","tuist.dev/os-default":"true"}' "$repo@$a" darwin)
]" '{items: $items}' > "$tmp/pools.json"

out="$(bash linux-runner-image-rollout-lines.sh "$tmp/pools.json" "$repo@$b")"

# 2vcpu-8gb already runs the release, 8vcpu-32gb pins a tag, and the other
# release, the image pool, the candidate and the macOS pool are not lines.
want="$(jq -cn --arg r "$repo" --arg a "$a" --arg b "$b" '{
  lines: [{line: "linux.4vcpu-16gb", candidate_pool: "pool-linux-4vcpu-16gb-candidate", baseline_image: "\($r)@\($a)", target_image: "\($r)@\($b)"}],
  probes: [{line: "linux.4vcpu-16gb", pool: "pool-linux-4vcpu-16gb-candidate", dispatch_label: "shape-linux-4vcpu-16gb-candidate", image: "\($r)@\($b)"}]}')"

if [ "$out" != "$want" ]; then
  echo "got:  $out" >&2
  echo "want: $want" >&2
  exit 1
fi

if bash linux-runner-image-rollout-lines.sh "$tmp/pools.json" "$repo:latest" 2>/dev/null; then
  echo "accepted a tag as the release's image" >&2
  exit 1
fi
echo "linux-runner-image-rollout-lines.sh: ok"
