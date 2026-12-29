#!/usr/bin/env bash
#
# Lists the Linux shape lines a Linux runner image release moves, for the
# server's runner image rollout (`POST /api/internal/runners/image-releases`,
# `Tuist.Runners.ImageRollouts`).
#
# A line is one shape's pool of the default Ubuntu release
# (`tuist.dev/os-default`), named `linux.<shape>`. It moves when it runs an
# image by digest other than the release's. Other Ubuntu releases, account
# image pools (`spec.imagePool`) and candidate pools are not lines: a deploy
# still moves the other releases' pools at once. Its candidate pool is
# `<pool>-candidate`, which the server creates when wave 0 opens.
#
# Usage: linux-runner-image-rollout-lines.sh <pools.json> <image@sha256>
#   pools: `kubectl get runnerpools.tuist.dev -A -o json`. Prints
#   {"lines": [...], "probes": [...]}, as runner-image-rollout-lines.sh does:
#   the rollout's lines ({line, candidate_pool, baseline_image, target_image})
#   and the probe plan ({line, pool, dispatch_label, image}).
set -euo pipefail

pools="${1:?usage: linux-runner-image-rollout-lines.sh <pools.json> <image@sha256>}"
image="${2:?}"
[[ "$image" =~ ^ghcr\.io/tuist/tuist-linux-runner@sha256:[a-f0-9]{64}$ ]] ||
  { echo "Not a Linux runner image digest: $image" >&2; exit 1; }

jq -c --arg image "$image" '
  [.items[]
   | (.metadata.labels // {}) as $l
   | select(.spec.os == "linux" and .spec.imagePool != true)
   | select($l["tuist.dev/os-default"] == "true" and $l["tuist.dev/runner-image-candidate"] != "true")
   | select(($l["tuist.dev/shape"] // "") | test("^[0-9]+vcpu-[0-9]+gb$"))
   | select(.spec.image | test("^ghcr\\.io/tuist/tuist-linux-runner@sha256:[a-f0-9]{64}$"))
   | select(.spec.image != $image)
   | select((.spec.dispatchLabel // "") != "")
   | {line: "linux.\($l["tuist.dev/shape"])",
      candidate_pool: "\(.metadata.name)-candidate",
      baseline_image: .spec.image,
      target_image: $image,
      dispatch_label: "\(.spec.dispatchLabel)-candidate"}]
  | unique_by(.line)
  | {lines: map({line, candidate_pool, baseline_image, target_image}),
     probes: map({line, pool: .candidate_pool, dispatch_label, image: .target_image})}' "$pools"
