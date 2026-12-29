#!/usr/bin/env bash
# Runs runner-image-line-probes.yml on the lines a deploy moved and waits for
# it, re-raising each line's failure as this job's own. It runs as its own
# workflow run so its dispatch watchdog can cancel a probe no runner picks up
# without cancelling the caller. A line whose probe only landed on a runner
# from before the roll is probed again until PROBE_MINUTES runs out.
#
# Env: GH_TOKEN, GITHUB_REPOSITORY, ENVIRONMENT, LINES (the JSON array
# runner-image-line-probes-plan.sh printed; empty or `[]` probes nothing), and
# optionally REF and PROBE_MINUTES.
set -euo pipefail
source "$(dirname "$0")/runners-acceptance/lib.sh"

if [ -z "${LINES:-}" ] || [ "$(jq length <<< "${LINES}")" = 0 ]; then
  pass "No macOS runner image line moved to an image a host holds; nothing to probe."
  exit 0
fi

deadline=$(($(date +%s) + ${PROBE_MINUTES:-50} * 60))
lines="$(jq -c . <<< "${LINES}")"
attempt=0
while :; do
  attempt=$((attempt + 1))
  correlation="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-0}-${ENVIRONMENT}-$(date +%s)-${attempt}"
  gh workflow run runner-image-line-probes.yml --repo "${GITHUB_REPOSITORY}" --ref "${REF:-main}" \
    -f environment="${ENVIRONMENT}" -f lines="${lines}" -f correlation_id="${correlation}"

  # Not filtered by event: GitHub's event-filtered run list can lag new runs by
  # minutes, longer than this wait. The correlation id alone is unique.
  run_id=""
  for _ in $(seq 1 36); do
    run_id="$(gh_retry gh run list --repo "${GITHUB_REPOSITORY}" --workflow runner-image-line-probes.yml \
      --limit 30 --json databaseId,displayTitle \
      --jq "[.[] | select(.displayTitle | contains(\"${correlation}\"))][0].databaseId // empty")"
    [ -n "${run_id}" ] && break
    sleep 5
  done
  [ -n "${run_id}" ] || fail "Runner image lines" "the dispatched probe run (${correlation}) never appeared"
  url="https://github.com/${GITHUB_REPOSITORY}/actions/runs/${run_id}"
  echo "Runner image line probes on ${ENVIRONMENT} (attempt ${attempt}): ${url}"

  while [ "$(gh_retry gh run view "${run_id}" --repo "${GITHUB_REPOSITORY}" --json status --jq .status)" != completed ]; do
    if [ "$(date +%s)" -ge "${deadline}" ]; then
      gh run cancel "${run_id}" --repo "${GITHUB_REPOSITORY}" || true
      fail "Runner image lines" "the probe run did not finish within ${PROBE_MINUTES:-50} minutes: ${url}"
    fi
    sleep 20
  done

  conclusion="$(gh_retry gh run view "${run_id}" --repo "${GITHUB_REPOSITORY}" --json conclusion --jq .conclusion)"
  jobs="$(gh_retry gh api "repos/${GITHUB_REPOSITORY}/actions/runs/${run_id}/jobs?per_page=100")"
  printf '### Runner image line probes on %s, attempt %s: %s\n\n[Probe run](%s)\n\n' "${ENVIRONMENT}" "${attempt}" "${conclusion}" "${url}" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
  jq -r '.jobs[] | "- \(.name): \(.conclusion // .status)"' <<< "${jobs}" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
  [ "${conclusion}" = success ] && exit 0

  # One "<title>\t<message>" per failed job's titled failure annotation, and
  # "\t" for a failed job with none (it timed out or was cancelled).
  annotations="$(jq -r '.jobs[] | select(.conclusion == "failure") | .id' <<< "${jobs}" |
    while read -r job_id; do
      found="$(gh_retry gh api "repos/${GITHUB_REPOSITORY}/check-runs/${job_id}/annotations" \
        --jq '.[] | select(.annotation_level == "failure" and (.title // "") != "") | "\(.title)\t\(.message)"')"
      if [ -n "${found}" ]; then echo "${found}"; else printf '\t\n'; fi
    done)"

  # Probe again only when the run failed on nothing but runners from before
  # the roll, and only those lines: each stale runner that takes a probe is
  # replaced by one on the new image, so the roll converges.
  stale="$(awk -F'\t' '$1 ~ /^Stale runner / { sub(/^Stale runner /, "", $1); print $1 }' <<< "${annotations}" | sort -u)"
  others="$(awk -F'\t' '$1 !~ /^Stale runner / { print }' <<< "${annotations}")"
  if [ "${conclusion}" = failure ] && [ -n "${stale}" ] && [ -z "${others}" ] &&
    [ $(($(date +%s) + 60)) -lt "${deadline}" ]; then
    lines="$(jq -c --arg stale "${stale}" '[.[] | select(.line as $l | $stale | split("\n") | index($l))]' <<< "${lines}")"
    echo "Probe hit runners from before the roll on: $(tr '\n' ' ' <<< "${stale}"); probing those lines again in 60s."
    sleep 60
    continue
  fi

  while IFS=$'\t' read -r title message; do
    if [ -n "${title}" ]; then echo "::error title=${title} (${ENVIRONMENT})::${message}"; fi
  done <<< "${annotations}"
  fail "Runner image lines" "a macOS line is broken on its new image on ${ENVIRONMENT} (${conclusion}): ${url}"
done
