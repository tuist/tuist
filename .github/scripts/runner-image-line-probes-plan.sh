#!/usr/bin/env bash
#
# Picks the macOS runner pools a deploy moved to a new image, for
# runner-image-line-probes.yml to run one probe job on each.
#
# server-deployment.yml lists the RunnerPools before and after its Helm
# upgrade. A pool is probed when it is a catalog pool that follows runner
# image releases (`tuist.dev/runner-image-variant`, and an Xcode or Xcode
# bundle label), on its line's default shape (other shapes run the same
# image), its image changed in this deploy, and some host already holds the
# new image's golden. That last rule keeps a probe from making a host pull a
# whole image (about 73 GB, a bundle 140 to 220 GiB) for a line no host has
# staged, typically one outside the hosts' golden budget: its customers'
# first job pulls it anyway, and the probe would only move that pull earlier
# and evict another line's golden. Golden labels are named as
# runner-image-staging-gate.sh names them.
#
# Usage: runner-image-line-probes-plan.sh <before.json> <after.json> <nodes.json> <bundles.json>
#   before/after: `kubectl get runnerpools.tuist.dev -A -o json` around the
#   upgrade (before may be `{"items": []}`), nodes: `kubectl get nodes -o
#   json`, bundles: {"<bundle key>": ["<xcode>", ...]} from
#   runnersFleet.bundles. Prints a JSON array of
#   {line, pool, dispatch_label, image, xcodes}, sorted by pool.
set -euo pipefail

before="${1:?usage: runner-image-line-probes-plan.sh <before.json> <after.json> <nodes.json> <bundles.json>}"
after="${2:?}"
nodes="${3:?}"
bundles="${4:?}"

golden_label() {
  local sum
  if command -v sha256sum >/dev/null 2>&1; then
    sum="$(printf '%s' "$1" | sha256sum)"
  else
    sum="$(printf '%s' "$1" | shasum -a 256)"
  fi
  echo "tuist.dev/golden-${sum:0:16}"
}

# Candidates: moved catalog pools on their default shape.
candidates="$(jq -c --slurpfile before "$before" --slurpfile bundles "$bundles" '
  ([$before[0].items[] | {key: "\(.metadata.namespace)/\(.metadata.name)", value: .spec.image}] | from_entries) as $was
  | [.items[]
     | (.metadata.labels // {}) as $l
     | select((.spec.os // "darwin") == "darwin")
     | select(($l["tuist.dev/runner-image-variant"] // "") != "")
     | select($l["tuist.dev/shape-default"] == "true")
     | select((.spec.dispatchLabel // "") != "" and (.spec.image // "") != "")
     | ($l["tuist.dev/xcode-bundle"] // "") as $bundle
     | ($l["tuist.dev/xcode-version"] // "") as $xcode
     | select($bundle != "" or $xcode != "")
     | select($was["\(.metadata.namespace)/\(.metadata.name)"] != .spec.image)
     | {line: (if $bundle != "" then $bundle else $xcode end),
        pool: .metadata.name,
        dispatch_label: .spec.dispatchLabel,
        image: .spec.image,
        # A `-macos-27` line runs that Xcode on a newer macOS; the image
        # names the Xcode alone.
        xcodes: (if $bundle != "" then ($bundles[0][$bundle] // [])
                 else [$xcode | sub("-macos-[0-9]+$"; "")] end)}]
  | sort_by(.pool)' "$after")"

held='[]'
while read -r image; do
  [ -n "$image" ] || continue
  label="$(golden_label "$image")"
  if jq -e --arg label "$label" 'any(.items[]; (.metadata.labels // {}) | has($label))' "$nodes" >/dev/null; then
    held="$(jq -c --arg image "$image" '. + [$image]' <<< "$held")"
  else
    echo "Not probing ${image}: no host holds it yet" >&2
  fi
done < <(jq -r '[.[].image] | unique[]' <<< "$candidates")

jq -c --argjson held "$held" '[.[] | select(.image as $i | $held | index($i))]' <<< "$candidates"
