#!/usr/bin/env bash
#
# Rolls a runner image release out to the accounts on the
# `runner_image_candidate_rollout` flag before everyone else.
#
# A production deploy runs it after runner-image-staging-gate.sh, on the
# digests the gate let through. For each catalog line (an Xcode or an Xcode
# bundle, and a variant) whose pools the deploy would move, it keeps the
# line's pools on the digest they run now and names the new digest as the
# line's candidate instead: the chart renders a `…-<line>-candidate` pool on
# it (`runnersFleet.runnerImageCandidateDigests`), and only flagged accounts
# dispatch there. A later deploy promotes the candidate, moving every pool of
# the line, once it has been the candidate for
# RUNNER_IMAGE_CANDIDATE_SOAK_SECONDS (30 minutes).
#
# When a line's candidate started is recorded per digest in the
# `tuist-runner-image-candidates` ConfigMap of the pools' namespace
# (`tuist.dev/runner-image-candidate-since`), so a newer release supersedes
# the candidate and starts its own soak. Annotating that ConfigMap
# `tuist.dev/runner-image-candidates-hold=true` holds every promotion, and an
# announcement that skips staging (`tuist.dev/runner-image-staging: skip`,
# an urgent release) promotes at once. Rolling a candidate back is turning
# the flag off; nothing promotes it while the ConfigMap holds.
#
# Usage: runner-image-candidates.sh <digests-json> <stacked-digests-json>
#   Both as the staging gate prints them. Prints {"digests", "stacked",
#   "candidates", "candidates_stacked"}: the first two with each line in
#   rollout set back to the digest its pools run now, the last two the
#   candidate digest of each such line, keyed like the first two. Says on
#   stderr what it did and why, and records new candidates in the ConfigMap.
set -euo pipefail

digests="${1:?usage: runner-image-candidates.sh <digests-json> <stacked-digests-json>}"
stacked="${2:?usage: runner-image-candidates.sh <digests-json> <stacked-digests-json>}"
soak="${RUNNER_IMAGE_CANDIDATE_SOAK_SECONDS:-1800}"
now="${NOW:-$(date -u +%s)}"

pools="$(kubectl --request-timeout=30s get runnerpools.tuist.dev --all-namespaces -l tuist.dev/runner-image-variant -o json)"
announcements="$(kubectl --request-timeout=30s get configmaps --all-namespaces -l tuist.dev/upcoming-runner-images=true -o json)"
records="$(kubectl --request-timeout=30s get configmaps --all-namespaces -l tuist.dev/runner-image-candidates=true -o json)"

record_name=tuist-runner-image-candidates
since_annotation=tuist.dev/runner-image-candidate-since

# Records $3 as the candidate of key $2 in namespace $1 from now on, and in
# $records so later keys of this run merge with it.
record() {
  local namespace="$1" key="$2" image="$3" existing times patch
  existing="$(jq -c --arg ns "$namespace" --arg name "$record_name" \
    '[.items[] | select(.metadata.namespace == $ns and .metadata.name == $name)] | first' <<< "$records")"
  times="$(jq -c --arg ann "$since_annotation" --arg key "$key" --argjson now "$now" '
    ((.metadata.annotations[$ann] // "{}") | try fromjson catch {}) + {($key): ($now | todate)}' <<< "$existing")"
  patch="$(jq -cn --arg ann "$since_annotation" --arg times "$times" --arg key "$key" --arg image "$image" '{
    metadata: {labels: {"tuist.dev/runner-image-candidates": "true"}, annotations: {($ann): $times}},
    data: {($key): $image}}')"
  if [ "$existing" = "null" ]; then
    jq -c --arg ns "$namespace" --arg name "$record_name" \
      '. + {apiVersion: "v1", kind: "ConfigMap"} | .metadata += {namespace: $ns, name: $name}' <<< "$patch" |
      kubectl --request-timeout=30s create -f - >/dev/null
    existing="$(jq -c --arg ns "$namespace" --arg name "$record_name" '.metadata += {namespace: $ns, name: $name}' <<< "$patch")"
  else
    kubectl --request-timeout=30s --namespace "$namespace" patch configmap "$record_name" --type merge -p "$patch" >/dev/null
  fi
  records="$(jq -c --arg ns "$namespace" --arg name "$record_name" --argjson existing "$existing" --argjson patch "$patch" '
    .items = ([.items[] | select(.metadata.namespace != $ns or .metadata.name != $name)]
      + [$existing * $patch])' <<< "$records")"
}

# How the jobs routed to a candidate pool since its start ended, split by the
# image that ran them (`Tuist.Runners.ImageCandidates.outcomes/2`): the line's
# runners take the same accounts' jobs too, so they are the control. Read in
# a server Pod, since only the server's database knows which runner ran a job.
outcomes() {
  local pool="$1" since="$2"
  kubectl --request-timeout=60s --namespace "$server_namespace" exec deploy/tuist-tuist-server -c server -- \
    /app/bin/tuist rpc "IO.puts(\"OUTCOMES=\" <> Jason.encode!(Tuist.Runners.ImageCandidates.outcomes(\"$pool\", DateTime.from_unix!($since))))" \
    2>/dev/null | sed -n 's/^OUTCOMES=//p' | jq -ce 'select(.candidate.jobs != null and .control.jobs != null)'
}

# Whether a soaked candidate may be promoted: "promote <why>" or "<why not>".
# A candidate whose failure rate is above its control's by more than chance
# (one-sided two-proportion test at RUNNER_IMAGE_CANDIDATE_Z) and by at least
# RUNNER_IMAGE_CANDIDATE_MIN_EXCESS failures stays the candidate. One with too
# few jobs on either side to tell is promoted on the line probes once soaked,
# unless the candidate already failed RUNNER_IMAGE_CANDIDATE_MIN_EXCESS jobs:
# that one keeps soaking until RUNNER_IMAGE_CANDIDATE_MAX_SOAK_SECONDS. Waiting
# for volume the flagged accounts never bring held every line a day: on
# 2026-12-07 runner-image@0.83.0's bundle-27 candidate ran 1 job in its first
# two hours, against no control job, while sandboxes (which boot only the
# line's own pools) waited for it. Not
# being able to read outcomes keeps the candidate: promotion must never be
# what a broken read defaults to.
judge() {
  local namespace="$1" line="$2" variant="$3" since="$4" pool result
  pool="$(jq -r --arg ns "$namespace" --arg line "$line" --arg variant "$variant" '
    [.items[] | select(.metadata.namespace == $ns
      and .metadata.labels["tuist.dev/runner-image-candidate"] == "true"
      and .metadata.labels["tuist.dev/runner-image-variant"] == $variant
      and ((.metadata.labels["tuist.dev/xcode-version"] // .metadata.labels["tuist.dev/xcode-bundle"]) == $line))
     | .metadata.name] | first // ""' <<< "$pools")"
  if [ -z "$pool" ]; then
    echo "promote no candidate pool ran it"
    return
  fi
  if ! result="$(outcomes "$pool" "$since")"; then
    echo "its job outcomes could not be read"
    return
  fi
  jq -r --argjson min_jobs "$min_jobs" --argjson min_excess "$min_excess" --argjson z "$z" \
    --argjson age $((now - since)) --argjson max_soak "$max_soak" '
    .candidate as $c | .control as $k
    | "candidate \($c.failures)/\($c.jobs) failed, control \($k.failures)/\($k.jobs)" as $seen
    | if $c.jobs < $min_jobs or $k.jobs < $min_jobs then
        if $age >= $max_soak then "promote too few jobs to compare (\($seen)) after the longest soak"
        elif $c.failures >= $min_excess then "too few jobs to compare yet, and the candidate already failed \($c.failures) (\($seen))"
        else "promote too few jobs to compare (\($seen)) and none of them points at the image" end
      else
        ($c.failures / $c.jobs) as $cr | ($k.failures / $k.jobs) as $kr
        | (($c.failures + $k.failures) / ($c.jobs + $k.jobs)) as $p
        | ([($p * (1 - $p) * (1 / $c.jobs + 1 / $k.jobs)), 0] | max | sqrt) as $se
        | ($c.failures - $c.jobs * $kr) as $excess
        | if $cr - $kr > $z * $se and $excess >= $min_excess
          then "its failure rate regressed against the control (\($seen))"
          else "promote its failure rate matches the control (\($seen))" end
      end' <<< "$result"
}

server_namespace="${SERVER_NAMESPACE:-tuist}"
min_jobs="${RUNNER_IMAGE_CANDIDATE_MIN_JOBS:-30}"
min_excess="${RUNNER_IMAGE_CANDIDATE_MIN_EXCESS:-5}"
z="${RUNNER_IMAGE_CANDIDATE_Z:-2.33}"
max_soak="${RUNNER_IMAGE_CANDIDATE_MAX_SOAK_SECONDS:-86400}"

# The lines the deploy would move: one row per namespace, line and variant,
# from the line's own pools (not its candidate pool), on digest-pinned images.
transitions="$(jq -r --argjson standalone "$digests" --argjson stacked "$stacked" '
  [.items[]
    | select(.metadata.labels["tuist.dev/runner-image-candidate"] != "true")
    | {namespace: .metadata.namespace,
       line: (.metadata.labels["tuist.dev/xcode-version"] // .metadata.labels["tuist.dev/xcode-bundle"] // ""),
       variant: .metadata.labels["tuist.dev/runner-image-variant"],
       current: .spec.image}
    | select(.line != "" and (.current | test("@sha256:[a-f0-9]{64}$")))]
  | unique_by([.namespace, .line, .variant])[]
  | .digest = ((if .variant == "stacked" then $stacked else $standalone end)[.line] // "")
  | select(.digest != "")
  | .next = (.current | sub("@sha256:[a-f0-9]{64}$"; "")) + "@" + .digest
  | select(.next != .current)
  | [.namespace, .line, .variant, .current, .next] | @tsv' <<< "$pools")"

rollouts='[]'
while IFS=$'\t' read -r namespace line variant current next; do
  [ -n "$line" ] || continue
  key="${line}.${variant}"
  if jq -e --arg key "$key" --arg next "$next" \
    'any(.items[]; .data[$key] == $next and .metadata.annotations["tuist.dev/runner-image-staging"] == "skip")' \
    <<< "$announcements" >/dev/null; then
    echo "$key: the release skips staging; promoting $next to every account." >&2
    continue
  fi
  IFS=$'\t' read -r since hold <<< "$(jq -r --arg ns "$namespace" --arg name "$record_name" --arg key "$key" \
    --arg next "$next" --arg ann "$since_annotation" '
    [.items[] | select(.metadata.namespace == $ns and .metadata.name == $name)] | first
    | [(if . != null and (.data // {})[$key] == $next
          then (((.metadata.annotations[$ann] // "{}") | try fromjson catch {})[$key] // "" | try fromdateiso8601 catch "")
          else "" end),
       (if . != null and .metadata.annotations["tuist.dev/runner-image-candidates-hold"] == "true" then "hold" else "" end)]
    | map(tostring) | @tsv' <<< "$records")"
  if [ -z "$since" ]; then
    echo "$key: $next becomes the candidate; flagged accounts take it, everyone else keeps $current." >&2
    record "$namespace" "$key" "$next"
  elif [ "$hold" = "hold" ]; then
    echo "$key: promotions are held ($record_name); $next stays the candidate." >&2
  elif [ $((now - since)) -ge "$soak" ]; then
    verdict="$(judge "$namespace" "$line" "$variant" "$since")"
    case "$verdict" in
      promote*)
        echo "$key: $next has been the candidate for $((now - since))s; ${verdict#promote }; promoting it to every account." >&2
        continue ;;
      *)
        echo "$key: $next has been the candidate for $((now - since))s; $verdict; keeping everyone else on $current." >&2 ;;
    esac
  else
    echo "$key: $next has been the candidate for $((now - since))s of ${soak}s; keeping everyone else on $current." >&2
  fi
  rollouts="$(jq -c --arg line "$line" --arg variant "$variant" --arg current "${current##*@}" --arg next "${next##*@}" \
    '. + [{line: $line, variant: $variant, current: $current, next: $next}]' <<< "$rollouts")"
done <<< "$transitions"

jq -cn --argjson standalone "$digests" --argjson stacked "$stacked" --argjson rollouts "$rollouts" '
  reduce $rollouts[] as $r ({digests: $standalone, stacked: $stacked, candidates: {}, candidates_stacked: {}};
    if $r.variant == "stacked"
    then .stacked[$r.line] = $r.current | .candidates_stacked[$r.line] = $r.next
    else .digests[$r.line] = $r.current | .candidates[$r.line] = $r.next end)'
