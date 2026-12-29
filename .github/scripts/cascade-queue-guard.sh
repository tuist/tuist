#!/usr/bin/env bash
# Decides whether a production cascade run may ask for a stage lock: only
# when no newer run is already waiting for or holding it. GitHub keeps one
# pending job per concurrency group and lets whichever job arrives last
# replace it, so an older run whose builds were slower would otherwise push a
# newer run out of the queue and take the stage itself (2026-12-02:
# c8ceeaab26 replaced ac7ca47080 at canary). Skipping loses nothing: the newer
# run's diff starts from the last deploy, so it carries this run's changes.
#
# Usage: cascade-queue-guard.sh <stage job name prefix> <queue job name>,
# e.g. "Canary / " "Queue for canary".
# Env: GH_TOKEN, REPO, RUN_ID, GITHUB_OUTPUT. Writes proceed=true or
# proceed=false. Anything it cannot resolve proceeds.
set -euo pipefail

prefix=$1
queue=$2
stage=${prefix% / }
proceed() {
  echo "proceed=$1" >> "$GITHUB_OUTPUT"
  exit 0
}

# Runs are created in push order on main, so a higher run ID is a newer push
# (or a dispatch, which redeploys main's head). A run waiting on a lock shows
# as pending, not in_progress, so filter on completed instead.
if ! runs="$(gh api "repos/$REPO/actions/workflows/server-production-deployment.yml/runs?branch=main&per_page=30" \
  --jq ".workflow_runs[] | select(.id > $RUN_ID and .status != \"completed\") | .id")"; then
  echo "::warning::Could not list newer runs; requesting the lock."
  proceed true
fi

while read -r run_id; do
  [ -n "$run_id" ] || continue
  # A newer run waits at the lock with its stage's first jobs pending. The
  # stage's first job sits inside a nested reusable workflow, which GitHub may
  # not list until the lock frees, so a newer run whose queue job passed and
  # whose stage shows no job at all (not even a skipped one) waits too.
  if ! active="$(gh api "repos/$REPO/actions/runs/$run_id/jobs?filter=latest&per_page=100" \
    --jq "[.jobs[] | select(.name == \"$stage\" or (.name | startswith(\"$prefix\")))] as \$stage
      | any(\$stage[]; .status != \"completed\")
        or (\$stage == [] and any(.jobs[]; .name == \"$queue\" and .conclusion == \"success\"))")"; then
    echo "::warning::Could not read jobs of run $run_id; requesting the lock."
    proceed true
  fi
  if [ "$active" = "true" ]; then
    echo "::notice title=Superseded at the lock::Newer run $run_id is already waiting for or in '${prefix% / }'; it carries this run's changes, so this run does not queue."
    proceed false
  fi
done <<< "$runs"

echo "No newer run is waiting for or in '${prefix% / }'; requesting the lock."
proceed true
