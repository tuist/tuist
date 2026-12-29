#!/usr/bin/env bash
# Decides whether a production cascade run may deploy an environment: only
# when the commit last deployed there by this workflow is an ancestor of (or
# equal to) the run's commit. Consecutive cascade runs overlap, so without it
# an older run that reached the environment's lock after a newer one (or after
# a hotfix) would roll the environment back. Run it inside that lock: checked
# earlier, another run could deploy between the check and the deploy.
#
# Usage: cascade-order-guard.sh <deploy job name suffix>
#   "Deploy to tuist" (production) or "Deploy to tuist-canary".
# Env: GH_TOKEN, REPO, RUN_ID, HEAD_SHA, GITHUB_OUTPUT. Writes proceed=true or
# proceed=false. Anything it cannot resolve proceeds, like the deployable-base
# check in server-production-deployment.yml.
set -euo pipefail

suffix=$1
proceed() {
  echo "proceed=$1" >> "$GITHUB_OUTPUT"
  exit 0
}

# Every status and conclusion: a run cancelled at a later stage, or still
# running one, may already have deployed this environment. Sort by updated_at
# descending so we can stop fetching older batches once no remaining run can
# hold a job completed after last_at (a run's updated_at is always >= every
# job's completed_at in that run).
if ! runs="$(gh api "repos/$REPO/actions/workflows/server-production-deployment.yml/runs?branch=main&per_page=50" \
  --jq '.workflow_runs[] | "\(.id) \(.head_sha) \(.updated_at // "")"')"; then
  echo "::warning::Could not list previous runs; deploying."
  proceed true
fi

# The last deploy is the latest-finishing successful deploy job, not the
# newest run: runs reach an environment in lock order, not creation order.
# Fetch in batches of 10 in updated_at-descending order and stop once every
# remaining run has updated_at <= last_at (missing updated_at sorts first so it
# is always checked).
jobs_dir="$(mktemp -d)"
trap 'rm -rf "$jobs_dir"' EXIT
export REPO JOBS_DIR="$jobs_dir"
export JOBS_JQ="[.jobs[] | select(.conclusion == \"success\" and (.name | endswith(\"$suffix\"))) | .completed_at] | max // empty"

sorted_runs=()
while IFS= read -r line; do
  [ -n "$line" ] && sorted_runs+=("$line")
done < <(
  awk -v self="$RUN_ID" '$1 != "" && $1 != self {
    # Runs without updated_at sort ahead ("~") so they are never skipped.
    key = ($3 == "" ? "~" : $3)
    print key "\t" $1 "\t" $2 "\t" $3
  }' <<< "$runs" | LC_ALL=C sort -r -k1,1 | cut -f2-4
)

last_at=""
last_sha=""
total=${#sorted_runs[@]}
idx=0
while [ "$idx" -lt "$total" ]; do
  # Early-stop: if we already found a deploy at last_at and the newest
  # remaining run was last updated at or before last_at, no remaining run can
  # have a job that completed after last_at.
  IFS=$'\t' read -r _ _ next_updated <<< "${sorted_runs[$idx]}"
  if [ -n "$last_at" ] && [ -n "$next_updated" ] && [[ ! "$next_updated" > "$last_at" ]]; then
    break
  fi

  batch=()
  batch_ids=()
  for ((i = 0; i < 10 && idx < total; i++, idx++)); do
    IFS=$'\t' read -r run_id sha updated <<< "${sorted_runs[$idx]}"
    if [ -n "$last_at" ] && [ -n "$updated" ] && [[ ! "$updated" > "$last_at" ]]; then
      break
    fi
    batch+=("${run_id}"$'\t'"${sha}")
    batch_ids+=("$run_id")
  done
  [ "${#batch_ids[@]}" -gt 0 ] || break

  printf '%s\n' "${batch_ids[@]}" |
    xargs -P 10 -L 1 bash -c 'gh api "repos/$REPO/actions/runs/$0/jobs?per_page=100" --jq "$JOBS_JQ" \
      > "$JOBS_DIR/$0" 2> /dev/null || touch "$JOBS_DIR/$0.failed"'

  for run_id in "${batch_ids[@]}"; do
    if [ -e "$jobs_dir/$run_id.failed" ]; then
      echo "::warning::Could not read jobs of run $run_id; deploying."
      proceed true
    fi
  done

  for entry in "${batch[@]}"; do
    IFS=$'\t' read -r run_id sha <<< "$entry"
    at="$(cat "$jobs_dir/$run_id")"
    if [ -n "$at" ] && [[ "$at" > "$last_at" ]]; then
      last_at=$at
      last_sha=$sha
    fi
  done
done

if [ -z "$last_sha" ]; then
  echo "::warning::No '$suffix' in the last 50 runs; deploying."
  proceed true
fi
# ahead: HEAD_SHA descends from last_sha; identical: the same commit.
if ! status="$(gh api "repos/$REPO/compare/$last_sha...$HEAD_SHA" --jq .status)"; then
  echo "::warning::Could not compare $last_sha with $HEAD_SHA; deploying."
  proceed true
fi
case "$status" in
  ahead | identical)
    echo "'$suffix' last deployed $last_sha ($last_at); $HEAD_SHA contains it, so this run deploys."
    proceed true
    ;;
esac
echo "::notice title=Skipped an older commit::'$suffix' last deployed $last_sha ($last_at), which $HEAD_SHA does not contain ($status), so this run does not deploy there. The newer deploy already includes this commit's changes."
proceed false
