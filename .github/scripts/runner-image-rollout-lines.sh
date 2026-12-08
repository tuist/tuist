#!/usr/bin/env bash
#
# Lists the macOS catalog lines a runner image release moves, for the server's
# runner image rollout (`POST /api/internal/runners/image-releases`,
# `Tuist.Runners.ImageReleases`) and the line probes that vouch for each
# line's candidate (runner-image-line-probes.yml).
#
# A line is an Xcode or Xcode bundle and a variant (`<key>.<variant>`), read
# from its default-shape RunnerPool (`tuist.dev/shape-default`). It moves when
# the release names a digest for it that its pool does not run. Its candidate
# pool is `<pool>-candidate` on the `<dispatchLabel>-candidate` label, which
# the server creates when the rollout opens wave 0.
#
# Usage: runner-image-rollout-lines.sh <pools.json> <digests-json> <stacked-digests-json> <bundles.json>
#   pools: `kubectl get runnerpools.tuist.dev -A -o json`; digests as the
#   release resolves them per Xcode or bundle key; bundles:
#   {"<bundle key>": ["<xcode>", ...]}. Prints {"lines": [...], "probes": [...]}:
#   the rollout's lines ({line, candidate_pool, baseline_image, target_image})
#   and the probe plan ({line, pool, dispatch_label, image, xcodes}).
set -euo pipefail

pools="${1:?usage: runner-image-rollout-lines.sh <pools.json> <digests-json> <stacked-digests-json> <bundles.json>}"
digests="${2:?}"
stacked="${3:?}"
bundles="${4:?}"

jq -c --argjson standalone "$digests" --argjson stacked "$stacked" --slurpfile bundles "$bundles" '
  [.items[]
   | (.metadata.labels // {}) as $l
   | select((.spec.os // "darwin") == "darwin")
   | select($l["tuist.dev/shape-default"] == "true" and $l["tuist.dev/runner-image-candidate"] != "true")
   | ($l["tuist.dev/runner-image-variant"] // "") as $variant
   | ($l["tuist.dev/xcode-bundle"] // "") as $bundle
   | ($l["tuist.dev/xcode-version"] // "") as $xcode
   | (if $bundle != "" then $bundle else $xcode end) as $key
   | select($variant != "" and $key != "" and (.spec.dispatchLabel // "") != "")
   | select(.spec.image | test("@sha256:[a-f0-9]{64}$"))
   | ((if $variant == "stacked" then $stacked else $standalone end)[$key] // "") as $digest
   | select($digest != "")
   | ((.spec.image | sub("@sha256:[a-f0-9]{64}$"; "")) + "@" + $digest) as $target
   | select($target != .spec.image)
   | {line: "\($key).\($variant)",
      candidate_pool: "\(.metadata.name)-candidate",
      baseline_image: .spec.image,
      target_image: $target,
      dispatch_label: "\(.spec.dispatchLabel)-candidate",
      # A `-macos-27` line runs that Xcode on a newer macOS; the image names
      # the Xcode alone.
      xcodes: (if $bundle != "" then ($bundles[0][$bundle] // [])
               else [$xcode | sub("-macos-[0-9]+$"; "")] end)}]
  | unique_by(.line)
  | {lines: map({line, candidate_pool, baseline_image, target_image}),
     probes: map({line, pool: .candidate_pool, dispatch_label, image: .target_image, xcodes})}' "$pools"
