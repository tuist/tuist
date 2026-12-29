#!/usr/bin/env bash
# Restarts Pulse datanodes onto the StatefulSet's update revision one at a
# time without taking their regions offline. Before each restart it moves the
# datanode's leader regions to the other datanodes with ADMIN migrate_region
# (the WAL is in Kafka and the data in object storage, so a move only flushes
# and reopens), lowers the StatefulSet partition to that datanode, waits for it
# to come back Ready, and moves the same regions back, so placement is
# unchanged afterwards.
#
# Acts only where the chart holds the StatefulSet at partition = replicas
# (cluster.datanode.drainedRolloutEnvironments); elsewhere it exits and the
# StatefulSet rolls itself. Datanodes already on the update revision are
# skipped, so a rerun resumes a failed rollout. It ends holding the partition
# again, so later template changes wait for the next run.
set -euo pipefail
if (($#)); then
  echo "usage: $0" >&2
  exit 2
fi
# shellcheck source=.github/scripts/pulse-probe.sh
source "$(dirname "${BASH_SOURCE[0]}")/pulse-probe.sh"
statefulset=pulse-datanode
# A move flushes the region and replays its WAL tail on the target.
replay_timeout=${PULSE_MIGRATION_TIMEOUT_SECONDS:-120}

read -r replicas partition < <(k get statefulset "$statefulset" -o json | jq -r '
  [.spec.replicas, (.spec.updateStrategy.rollingUpdate.partition // 0)] | @tsv')
if [[ "$partition" -lt "$replicas" ]]; then
  echo "pulse-datanode is not held (partition ${partition} of ${replicas} replicas); the StatefulSet rolls itself."
  exit 0
fi

revision() { k get statefulset "$statefulset" -o jsonpath='{.status.updateRevision}'; }
pod_current() {
  k get pod "$statefulset-$1" -o json 2>/dev/null | jq -e --arg revision "$(revision)" '
    .metadata.deletionTimestamp == null and
    .metadata.labels["controller-revision-hash"] == $revision and
    any(.status.conditions[]?; .type == "Ready" and .status == "True")' > /dev/null
}
stale=()
for ((ordinal = replicas - 1; ordinal >= 0; ordinal--)); do
  pod_current "$ordinal" || stale+=("$ordinal")
done
if [[ ${#stale[@]} -eq 0 ]]; then
  echo "Every datanode runs revision $(revision)."
  exit 0
fi

start_probe

# Physical regions only: region_peers also lists every metric-engine logical
# table under its physical table's route, with region IDs that do not exist.
# Fails rather than printing nothing when the query fails: listing the
# catalog's tables can time out against metasrv while datanodes restart, and
# an empty answer would read as "nothing to drain".
leaders() {
  local rows attempt
  for attempt in 1 2 3 4 5; do
    if rows=$(sql "SELECT p.region_id FROM information_schema.region_peers p
      JOIN information_schema.tables t ON p.table_catalog = t.table_catalog
        AND p.table_schema = t.table_schema AND p.table_name = t.table_name
      WHERE p.is_leader = 'Yes' AND p.peer_id = $1
        AND t.create_options NOT LIKE '%on_physical_table=%'
      ORDER BY p.region_id"); then
      jq -r '.[0]' <<< "$rows"
      return 0
    fi
    sleep $((attempt * 5))
  done
  echo "::error::Could not list datanode $1's leader regions." >&2
  return 1
}
leader_of() {
  sql "SELECT peer_id FROM information_schema.region_peers
    WHERE region_id = $1 AND is_leader = 'Yes'" | jq -r '.[0]' | head -n 1
}

# Moves one region and waits for the procedure. Submission is retried while
# the target is not yet accepting regions (it just restarted). A procedure
# that rolls back leaves the region on its source; it is submitted again, up
# to three times, because the target can fail to open a region on a transient
# object-storage error (an HTTP 408 from Tigris on 2026-12-15 failed canary's
# and production's deploys with every datanode healthy).
migrate() {
  local region=$1 from=$2 to=$3 started=$SECONDS attempt
  for attempt in 1 2 3; do
    migrate_once "$region" "$from" "$to" && break
    (($? == 2)) || return 1
    if ((attempt == 3)); then
      echo "::error::Moving region $region from datanode $from to $to rolled back three times."
      return 1
    fi
    echo "::warning::Moving region $region from datanode $from to $to rolled back; retrying (attempt $((attempt + 1)) of 3)."
    sleep $((attempt * 10))
  done
  # No procedure means there was nothing to do; either way the leader moved.
  if [[ "$(leader_of "$region")" != "$to" ]]; then
    echo "::error::Region $region is not led by datanode $to after its move."
    return 1
  fi
  echo "  region $region: datanode $from -> $to in $((SECONDS - started))s"
}

# One submission. Returns 2 when the procedure rolled back and the region is
# still led by its source, so another attempt is safe; 1 on anything else.
migrate_once() {
  local region=$1 from=$2 to=$3 deadline=$((SECONDS + 300)) pid state status err
  err=$(mktemp)
  while :; do
    # stderr stays out of $pid: anything a tool prints there (mise's
    # environment hook once printed a warning) would reach jq as the result.
    if pid=$(sql "ADMIN migrate_region($region, $from, $to, $replay_timeout)" 2> "$err"); then
      pid=$(jq -r '.[0] // empty' <<< "$pid")
      break
    fi
    if ((SECONDS >= deadline)); then
      echo "::error::Could not move region $region from datanode $from to $to: $(cat "$err")"
      rm -f "$err"
      return 1
    fi
    sleep 5
  done
  rm -f "$err"
  while [[ -n "$pid" ]]; do
    state=$(sql "ADMIN procedure_state('$pid')" | jq -r '.[0]')
    status=$(jq -r .status <<< "$state")
    case "$status" in
      Done) return 0 ;;
      Running|Retrying|RollingBack) ;;
      *)
        if [[ "$(leader_of "$region")" == "$from" ]]; then
          echo "::warning::Moving region $region from datanode $from to $to failed: $state"
          return 2
        fi
        echo "::error::Moving region $region from datanode $from to $to failed: $state"
        return 1 ;;
    esac
    if ((SECONDS >= deadline)); then
      echo "::error::Moving region $region from datanode $from to $to did not finish: $state"
      return 1
    fi
    sleep 2
  done
}

all_ready() {
  k get statefulset "$statefulset" -o json | jq -e '.status.readyReplicas == .spec.replicas' > /dev/null
}

for ordinal in "${stale[@]}"; do
  if ! all_ready; then
    echo "::error::A datanode is not Ready; refusing to move regions onto it."
    exit 1
  fi
  targets=()
  for ((other = 0; other < replicas; other++)); do
    [[ "$other" -ne "$ordinal" ]] && targets+=("$other")
  done
  list=$(leaders "$ordinal")
  regions=()
  [[ -z "$list" ]] || mapfile -t regions <<< "$list"
  echo "Draining datanode $ordinal: ${#regions[@]} leader regions."
  moved=()
  for index in "${!regions[@]}"; do
    target=${targets[$((index % ${#targets[@]}))]}
    migrate "${regions[$index]}" "$ordinal" "$target"
    moved+=("${regions[$index]}:$target")
  done
  list=$(leaders "$ordinal")
  left=$(grep -c . <<< "$list" || true)
  if [[ "$left" -ne 0 ]]; then
    echo "::error::Datanode $ordinal still leads $left regions; not restarting it."
    exit 1
  fi

  echo "Restarting datanode $ordinal onto revision $(revision)."
  k patch statefulset "$statefulset" --type merge \
    -p "{\"spec\":{\"updateStrategy\":{\"rollingUpdate\":{\"partition\":$ordinal}}}}" > /dev/null
  deadline=$((SECONDS + 900))
  until pod_current "$ordinal"; do
    if ((SECONDS >= deadline)); then
      echo "::error::Datanode $ordinal did not come back Ready on the update revision."
      exit 1
    fi
    sleep 5
  done

  echo "Returning ${#moved[@]} regions to datanode $ordinal."
  for entry in "${moved[@]}"; do
    migrate "${entry%%:*}" "${entry##*:}" "$ordinal"
  done
done

# Every pod is updated, so the StatefulSet completes the rollout and advances
# currentRevision; then hold it again for the next template change.
k patch statefulset "$statefulset" --type merge \
  -p "{\"spec\":{\"updateStrategy\":{\"rollingUpdate\":{\"partition\":0}}}}" > /dev/null
deadline=$((SECONDS + 300))
until k get statefulset "$statefulset" -o json | jq -e '
    .status.currentRevision == .status.updateRevision and
    .status.updatedReplicas == .spec.replicas and .status.readyReplicas == .spec.replicas' > /dev/null; do
  if ((SECONDS >= deadline)); then
    echo "::error::pulse-datanode did not complete its rollout."
    exit 1
  fi
  sleep 5
done
k patch statefulset "$statefulset" --type merge \
  -p "{\"spec\":{\"updateStrategy\":{\"rollingUpdate\":{\"partition\":$replicas}}}}" > /dev/null
echo "Restarted datanodes ${stale[*]} onto revision $(revision) with their regions moved away first." |
  tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
