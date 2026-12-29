#!/usr/bin/env bash
# Fails the run when a probe job waits longer than its bound for a runner.
# GitHub keeps a job nobody picks up queued for a day and timeout-minutes does
# not count that wait, so without this a broken dispatch path would hang the
# run instead of failing it. A stuck job cannot be cancelled on its own, so the
# watchdog cancels the run after reporting.
#
# Env: GH_TOKEN, GITHUB_REPOSITORY, GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT,
# MACOS_PICKUP_MINUTES, LINUX_PICKUP_MINUTES, and EXPECTED_PROBE_JOBS, the number
# of probe jobs the run creates. Jobs that wait on another job only appear once
# it finishes, so the watchdog keeps watching until all of them exist.
#
# Optional: TUIST_URL and LIMIT_WAIT_MINUTES. With both set, a job Tuist says is
# waiting for the account's own concurrency limit gets LIMIT_WAIT_MINUTES
# instead of its bound: the account being busy is not a broken dispatch path.
# Needs `id-token: write`.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

# Whether every job ID given waits for the account's concurrency limit. Any
# answer Tuist does not give reads as no, so a broken server still fails the run.
held_by_limit() {
  local oidc token id held
  [ -n "${TUIST_URL:-}" ] && [ -n "${LIMIT_WAIT_MINUTES:-}" ] && [ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] || return 1
  oidc="$(curl -sS -m 15 -H "Authorization: bearer ${ACTIONS_ID_TOKEN_REQUEST_TOKEN}" \
    "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=tuist" | jq -r '.value // empty')" || return 1
  token="$(jq -n --arg token "${oidc}" '{token: $token}' |
    curl -sS -m 15 -X POST -H 'content-type: application/json' --data-binary @- \
      "${TUIST_URL}/api/auth/oidc/token" | jq -r '.access_token // empty')" || return 1
  [ -n "${token}" ] || return 1
  for id in "$@"; do
    held="$(curl -sS -m 15 -H "Authorization: Bearer ${token}" \
      "${TUIST_URL}/api/accounts/tuist/runners/jobs/${id}" | jq -r '.waiting_for_concurrency_limit // false')" || return 1
    [ "${held}" = true ] || return 1
  done
}

started=$(date +%s)
while :; do
  jobs="$(gh_retry gh api "repos/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}/attempts/${GITHUB_RUN_ATTEMPT}/jobs?per_page=100")"
  report="$(jq -r --argjson macos "${MACOS_PICKUP_MINUTES}" --argjson linux "${LINUX_PICKUP_MINUTES}" --argjson docker "${DOCKER_CACHE_PROBES:-false}" '
    now as $now
    | [.jobs[] | select((.name | test("^(macOS|Linux) ")) and (.name | endswith(" / Publication window") | not))
       | select($docker or (.name | startswith("Linux Docker cache ") | not))
       | (if (.name | startswith("macOS")) then $macos else $linux end) as $bound
       | {id, name, label: (.labels | join(",")),
          waiting: (.status | IN("queued", "waiting", "pending")),
          waited: ((if .started_at and (.status | IN("queued", "waiting", "pending") | not) then (.started_at | fromdateiso8601) else $now end) - (.created_at | fromdateiso8601)),
          bound: ($bound * 60)}]
    | {count: length,
       stuck: [.[] | select(.waiting and .waited > .bound)],
       waiting: [.[] | select(.waiting)],
       started: [.[] | select(.waiting | not)]}' <<< "${jobs}")"

  if [ "$(jq '.stuck | length' <<< "${report}")" -gt 0 ]; then
    mapfile -t stuck_ids < <(jq -r '.stuck[].id' <<< "${report}")
    if held_by_limit "${stuck_ids[@]}"; then
      if [ "$(jq --argjson minutes "${LIMIT_WAIT_MINUTES}" '[.stuck[] | select(.waited > $minutes * 60)] | length' <<< "${report}")" -eq 0 ]; then
        jq -r '.stuck[] | "\(.name): waiting for the account'"'"'s concurrency limit (\(.waited | floor)s so far)"' <<< "${report}"
        sleep 60
        continue
      fi
      echo "::warning title=Dispatch inconclusive::the account was at its concurrency limit for ${LIMIT_WAIT_MINUTES} minutes, so these probes never ran: $(jq -r '[.stuck[].name] | join(", ")' <<< "${report}")"
      gh run cancel "${GITHUB_RUN_ID}" --repo "${GITHUB_REPOSITORY}" || true
      exit 0
    fi
    jq -r '.stuck[] | "\(.name)\t\(.label)\t\(.waited | floor)"' <<< "${report}" | while IFS=$'\t' read -r name label waited; do
      echo "::error title=Dispatch::${name}: no runner picked up runs-on ${label} within $((waited / 60)) minutes"
      if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        printf '### Dispatch failed\n\n%s: no runner picked up `runs-on: %s` within %s minutes.\n\n' "${name}" "${label}" "$((waited / 60))" >> "${GITHUB_STEP_SUMMARY}"
      fi
    done
    gh run cancel "${GITHUB_RUN_ID}" --repo "${GITHUB_REPOSITORY}" || true
    exit 1
  fi

  count="$(jq '.count' <<< "${report}")"
  if [ "${count}" -ge "${EXPECTED_PROBE_JOBS:-1}" ] && [ "$(jq '.waiting | length' <<< "${report}")" -eq 0 ]; then
    jq -r '.started[] | "\(.name): picked up after \(.waited | floor)s"' <<< "${report}" | while read -r line; do pass "${line}"; done
    exit 0
  fi
  if [ "${count}" -eq 0 ] && [ $(($(date +%s) - started)) -gt 300 ]; then
    fail "Dispatch" "no probe job was created within 5 minutes"
  fi
  sleep 15
done
