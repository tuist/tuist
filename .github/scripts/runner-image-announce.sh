#!/usr/bin/env bash
#
# Writes a runner image release's announcement, the
# `tuist-upcoming-runner-images` ConfigMap tart-kubelet stages images from and
# the deploy's staging gate reads (runner-image-staging-gate.sh).
#
# A release announces its images as their tags resolve, standalone ones long
# before stacked ones, and each write replaces the ConfigMap's data. A key the
# release has not resolved yet keeps the image the ConfigMap names now, as long
# as its Xcode is still in profiles.json. On 2026-12-03 a write that named only
# a new release's standalone images dropped every `*.stacked` key for the 30
# seconds until a deploy's gate announced them again, and canary's Mac
# garbage-collected the two stacked goldens it had just spent 71 minutes
# staging, since no announcement named them.
#
# `announced-at-by-image` keeps a key's time while it names the same image, so
# the gate's hour counts from when the image was first announced, also across
# release runs; a key that names a new image gets the write's time.
#
# Usage: runner-image-announce.sh <namespace> <images-json> <version> <staging>
#   images-json maps `<xcode>.<variant>` to an image reference the release has
#   resolved. Reads and writes through kubectl's current context.
set -euo pipefail

namespace="${1:?usage: runner-image-announce.sh <namespace> <images-json> <version> <staging>}"
images="${2:?usage: runner-image-announce.sh <namespace> <images-json> <version> <staging>}"
version="${3:?usage: runner-image-announce.sh <namespace> <images-json> <version> <staging>}"
staging="${4:?usage: runner-image-announce.sh <namespace> <images-json> <version> <staging>}"
profiles_file="${PROFILES_FILE:-infra/runner-image/profiles.json}"
now="${NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
name=tuist-upcoming-runner-images

existing="$(kubectl --request-timeout=30s --namespace "$namespace" get configmap "$name" --ignore-not-found -o json)"
[ -n "$existing" ] || existing='{}'

# A held line (runner-image-rollout-lines.sh) keeps the image announced for
# it, so hosts do not stage a release it will not move to. Holds come from
# the file and from the server (`Tuist.Runners.LineHolds`), which keeps them
# in this ConfigMap's `tuist.dev/runner-image-held-lines` annotation, which
# this apply's field manager does not own and so leaves alone. A rollback's
# image, which the server writes under the line's key, stays as any key the
# release does not name stays.
held_file="${HELD_LINES_FILE:-$(dirname "$0")/../runner-image-held-lines.json}"
held='{}'
[ ! -f "$held_file" ] || held="$(jq -c . "$held_file")"
held="$(jq -c --argjson file "$held" '$file + ((.metadata.annotations["tuist.dev/runner-image-held-lines"] // "{}")
  | try fromjson catch {})' <<< "$existing")"
images="$(jq -c --argjson held "$held" 'with_entries(select($held[.key] == null))' <<< "$images")"

plan="$(jq -cn --argjson existing "$existing" --argjson images "$images" \
  --argjson profiles "$(jq -c . "$profiles_file")" --arg now "$now" '
  ($existing.data // {}) as $previous
  | (($existing.metadata.annotations["tuist.dev/runner-image-announced-at-by-image"] // "{}")
      | try fromjson catch {}) as $times
  | ($previous | with_entries(select(
      (.key | capture("^(?<xcode>.+)\\.(?<variant>standalone|stacked)$")) as $k
      | $k != null and ($profiles | index($k.xcode)) != null))) as $kept
  | ($kept + $images) as $data
  | {data: $data,
     times: ($data | with_entries(.value = (
       if $previous[.key] == .value and $times[.key] != null then $times[.key] else $now end))),
     kept: ($kept | keys - ($images | keys))}')"

# Each write records the workflow run and commit that made it
# (`tuist.dev/announced-by-run`, `tuist.dev/announced-from-commit`), so an
# announcement can be traced to a run without the API server's audit log.
jq -n --argjson plan "$plan" --arg namespace "$namespace" --arg name "$name" \
  --arg version "$version" --arg now "$now" --arg staging "$staging" \
  --arg run "${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-tuist/tuist}/actions/runs/${GITHUB_RUN_ID:-local}/attempts/${GITHUB_RUN_ATTEMPT:-1}" \
  --arg commit "${GITHUB_SHA:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}" '{
    apiVersion: "v1", kind: "ConfigMap",
    metadata: {name: $name, namespace: $namespace,
      labels: {"tuist.dev/upcoming-runner-images": "true"},
      annotations: {
        "tuist.dev/runner-image-release": $version,
        "tuist.dev/runner-image-announced-at": $now,
        "tuist.dev/runner-image-announced-at-by-image": ($plan.times | tojson),
        "tuist.dev/runner-image-staging": $staging} + {"tuist.dev/announced-by-run": $run, "tuist.dev/announced-from-commit": $commit}},
    data: $plan.data}' |
  kubectl --request-timeout=30s apply --server-side --field-manager=runner-image-release --force-conflicts -f - >/dev/null

jq -r --arg now "$now" '
  "Announced \(.data | length) images at \($now); new images: \([.times | to_entries[] | select(.value == $now) | .key] | join(", ")); kept until this release resolves them: \(.kept | join(", "))."' <<< "$plan"
