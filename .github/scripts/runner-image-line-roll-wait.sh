#!/usr/bin/env bash
# Waits until the macOS runner pools a deploy moved have no runner left that
# could take a job on the old image, so runner-image-line-probes.yml reaches
# the new one. The runners-controller replaces stale-image Pods a few at a
# time, and an idle one keeps polling meanwhile: on 2026-12-07 the bundle-27
# probe ran two minutes after the deploy on a runner still on the old image.
# A Pod the host reports `claimed` is busy with a job and never takes the
# probe; any other Pod on another image than its line's blocks.
#
# Reports only: past ROLL_WAIT_SECONDS (default 1200) it warns and exits 0,
# and the probe then reports whatever runner it gets.
#
# Usage: runner-image-line-roll-wait.sh <lines.json>
#   lines: the JSON array runner-image-line-probes-plan.sh printed.
# Env: ROLL_WAIT_SECONDS, ROLL_POLL_SECONDS (default 20).
set -euo pipefail

lines="${1:?usage: runner-image-line-roll-wait.sh <lines.json>}"
[ "$(jq length <<< "$lines")" != 0 ] || exit 0
deadline=$(($(date +%s) + ${ROLL_WAIT_SECONDS:-1200}))

while :; do
  if pods="$(kubectl get pods -A -l tuist.dev/runner=true -o json)"; then
    blocking="$(jq -r --argjson lines "$lines" '
      ($lines | map({key: .pool, value: .image}) | from_entries) as $want
      | [.items[]
          | select(.metadata.deletionTimestamp == null)
          | (.metadata.labels["tuist.dev/runner-pool"] // "") as $pool
          | select($want[$pool] != null and .spec.containers[0].image != $want[$pool])
          | select(.metadata.annotations["tuist.dev/runner-heartbeat-state"] != "claimed")
          | "\($pool)/\(.metadata.name)"]
      | join(" ")' <<< "$pods")"
    if [ -z "$blocking" ]; then
      echo "Every moved line serves only its new image."
      exit 0
    fi
    echo "Waiting for idle runners on the old image: $blocking"
  else
    echo "::warning::Could not list runner Pods; retrying."
  fi
  if [ "$(date +%s)" -ge "$deadline" ]; then
    echo "::warning::Runners on the old image still idle after ${ROLL_WAIT_SECONDS:-1200}s; probing anyway, so a probe may land on one: ${blocking:-unknown}"
    exit 0
  fi
  sleep "${ROLL_POLL_SECONDS:-20}"
done
