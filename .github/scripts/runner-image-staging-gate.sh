#!/usr/bin/env bash
#
# Holds each catalog RunnerPool on its current runner image until the hosts
# that serve it have staged the image a release moves it to.
#
# A release announces its images (the `tuist-upcoming-runner-images`
# ConfigMap, written by runner-image-release.yml) and every macOS host pulls
# the next image of the pools it serves in the background, advertising each
# golden it holds as the Node label `tuist.dev/golden-<first 16 hex of
# sha256(image ref)>` (infra/tart-kubelet). A pool moves once every Ready,
# schedulable Node holding its current image's golden also holds the new one,
# so no job waits on the pull. Once the new image was announced more than
# RUNNER_IMAGE_STAGING_TIMEOUT_SECONDS (an hour) ago, it moves when at least
# three quarters of those Nodes hold it, so a few hosts that cannot stage do
# not hold a release back, and otherwise keeps holding and warns. It moves
# regardless when the announcement says `tuist.dev/runner-image-staging: skip`,
# or when no host holds the current image.
#
# Until 2026-11-27 the hour alone moved a pool. That day the rack's image
# cache was full and could not serve release 0.70.0, so hosts staged almost
# nothing, and a deploy at 14:54 moved 40 pools onto images 0 to 9 of 23
# hosts held. Jobs then waited up to an hour while hosts pulled about 60 GB
# each from ghcr.io.
#
# The hour counts from when the announcement first named the new image
# (`tuist.dev/runner-image-announced-at-by-image`, one time per key), falling
# back to the ConfigMap's `tuist.dev/runner-image-announced-at`. When no
# announcement names the new image (a release overwrote a tag after
# announcing it, a release's announce job failed, a rollback), the gate
# announces it itself into the pool's namespace and holds the pool, so the
# hosts stage it and a later deploy moves the pool within the hour.
#
# Except when a newer release announced another image for the line: a deploy
# names its commit's release in RUNNER_IMAGE_SEMVER, and when the
# announcement comes from a later release, the hosts are already staging that
# one, so the gate holds the pool without announcing. On 2026-12-03 canary
# deploys of commits from before runner-image 0.81.0 announced 0.80.0's
# bundles again every minute while 0.81.0's release wrote its own, and the
# rack host never finished pulling either.
#
# A fleet with a golden budget (`tuist.dev/runner-golden-budgets`,
# infra/tart-kubelet/internal/podagent/budget.go) stages on each host only the
# top `budget` image lines of its catalog pools, so a host whose budget leaves
# a pool's line out never stages its next image, and pulls it on its first Pod
# instead. Such a host does not count as serving the pool here: on 2026-11-29
# the gate held Xcode 26.0.1 on its 0.70 image, and the release's announce job
# waited past its timeout, on larch-runner-a03, whose budget of 7 left that
# line out. `budget_excluded` ranks the lines as tart-kubelet does; keep the
# two in step.
#
# Usage: runner-image-staging-gate.sh <digests-json> <stacked-digests-json>
#   Both map an Xcode version to a manifest digest, as the deploy passes them
#   to `runnersFleet.runnerImageDigests` and
#   `runnersFleet.runnerImageStackedDigests`. Prints
#   {"digests": {...}, "stacked": {...}, "staging": {...}, "held": [...]} with
#   each held Xcode set back to the digest its pools run now; `staging` maps
#   each `<xcode>.<variant>` held while its hosts stage it to the epoch its
#   image was announced, and `held` lists the `<xcode>.<variant>` lines an
#   operator holds that it set back. Says on stderr what it held and why.
#   Reads the cluster through kubectl's current context, and patches the
#   announcement ConfigMap when it announces an image.
set -euo pipefail

digests="${1:?usage: runner-image-staging-gate.sh <digests-json> <stacked-digests-json>}"
stacked="${2:?usage: runner-image-staging-gate.sh <digests-json> <stacked-digests-json>}"
timeout="${RUNNER_IMAGE_STAGING_TIMEOUT_SECONDS:-3600}"
# A held line (`.github/runner-image-held-lines.json`, or the
# `tuist.dev/runner-image-held-lines` annotation the server keeps on the
# announcement for a line an operator rolled back, Tuist.Runners.LineHolds;
# see runner-image-rollout-lines.sh) is neither staged nor announced here, so
# a deploy never re-announces the release over an image an operator is staging
# for the line. Its catalog pools render the image `tuist-runner-line-images`
# records, and the gate sets the line's digest back to the image they run, for
# what does not read that ConfigMap: the line's sandbox templates and warm
# pools, whose VMs boot only images the hosts hold. On 2026-12-19 release
# 0.92.1 passed held bundle-26's new digest through to them: no host held it,
# every bundle-26 sandbox template went unserved, and its warm pool failed a
# Pod every 3 seconds. `held` lists the lines it set back.
held_file="${HELD_LINES_FILE:-$(dirname "$0")/../runner-image-held-lines.json}"
held='{}'
[ ! -f "$held_file" ] || held="$(jq -c . "$held_file")"
now="${NOW:-$(date -u +%s)}"

pools="$(kubectl --request-timeout=30s get runnerpools.tuist.dev --all-namespaces -l tuist.dev/runner-image-variant -o json)"
nodes="$(kubectl --request-timeout=30s get nodes -o json)"
# The announcement and budget ConfigMaps live next to the RunnerPools, so
# they are listed only in the pools' namespaces: runner-image-release.yml's
# OIDC identity may list ConfigMaps there and nowhere else.
pool_namespaces="$(kubectl --request-timeout=30s get runnerpools.tuist.dev --all-namespaces -o json |
  jq -r '[.items[].metadata.namespace] | unique[]')"
configmaps_labeled() { # configmaps_labeled <label selector>
  local ns
  for ns in $pool_namespaces; do
    kubectl --request-timeout=30s --namespace "$ns" get configmaps -l "$1" -o json || exit 1
  done | jq -cs '{items: map(.items[])}'
}
# Only the announcer's own ConfigMap counts; another carrying the label names
# no image (tuist-ci-runner-announcements in infra/k8s/mgmt/ci-deployers.yaml).
announcements="$(configmaps_labeled tuist.dev/upcoming-runner-images=true |
  jq -c '.items |= map(select(.metadata.name == "tuist-upcoming-runner-images"))')"
budgets="$(configmaps_labeled tuist.dev/runner-golden-budgets=true)"
held="$(jq -c --argjson file "$held" '[.items[].metadata.annotations["tuist.dev/runner-image-held-lines"] // "{}"
  | try fromjson catch {}] | add // {} | $file + .' <<< "$announcements")"

golden_label() {
  local sum
  if command -v sha256sum >/dev/null 2>&1; then
    sum="$(printf '%s' "$1" | sha256sum)"
  else
    sum="$(printf '%s' "$1" | shasum -a 256)"
  fi
  echo "tuist.dev/golden-${sum:0:16}"
}

# Prints {"<node>": ["<image>", …]}: for each Node in a fleet with a golden
# budget, the next images of the catalog lines its budget leaves out. As
# tart-kubelet's rankImageLines: the fleet's macOS catalog pools (an Xcode or
# Xcode bundle label) are grouped by the image they move to next (the
# announcement's `<line>.<variant>` entry in the pool's namespace, else their
# current image), and ranked by sandbox template, then warm floor, then days
# since the pools' last demand, then whether the Node holds that golden, then
# replicas, then image. The Node keeps the top `budget` lines.
budget_excluded() {
  local all_pools labels image
  all_pools="$(kubectl --request-timeout=30s get runnerpools.tuist.dev --all-namespaces -o json)"
  labels='{}'
  while read -r image; do
    [ -n "$image" ] || continue
    labels="$(jq -c --arg image "$image" --arg label "$(golden_label "$image")" '. + {($image): $label}' <<< "$labels")"
  done < <(jq -r --argjson ann "$announcements" '[.items[].spec.image] + [$ann.items[].data // {} | .[]] | unique[]' <<< "$all_pools")
  # The pools and Nodes go in on stdin: as arguments they can exceed ARG_MAX.
  printf '%s\n%s\n' "$all_pools" "$nodes" | jq -nc --argjson ann "$announcements" --argjson budgets "$budgets" \
    --argjson labels "$labels" --argjson now "$now" '
    input as $pools | input as $nodes
    | def repo: sub("[@:][^/]*$"; "");
    def days: if . == null then 4611686018427387903
      else ($now - (sub("\\.[0-9]+"; "") | fromdateiso8601)) / 86400 | if . < 0 then ceil else floor end end;
    ([$budgets.items[].data // {} | to_entries[] | select(.value | test("^[0-9]+$"))]
      | reduce .[] as $e ({}; if has($e.key) then . else . + {($e.key): ($e.value | tonumber)} end)) as $budget
    | ([$ann.items[] | {ns: .metadata.namespace, data: (.data // {})}]
      | reduce .[] as $a ({}; .[$a.ns] += $a.data)) as $upcoming
    | [$pools.items[]
      | (.metadata.labels // {}) as $l
      | ($l["tuist.dev/xcode-version"] // $l["tuist.dev/xcode-bundle"] // "") as $line
      | select($line != "" and (.spec.image // "") != "" and ((.spec.os // "") | . == "" or . == "darwin"))
      | (($upcoming[.metadata.namespace] // {})[$line + "." + ($l["tuist.dev/runner-image-variant"] // "")] // "") as $u
      | {fleet: .spec.fleetSelector,
         next: (if ($l["tuist.dev/runner-image-variant"] // "") != "" and $u != "" and $u != .spec.image
                  and ($u | repo) == (.spec.image | repo) then $u else .spec.image end),
         sandbox: ($l["tuist.dev/macos-sandbox-template"] == "true"),
         floor: (if .spec.autoscaling.enabled == true then (.spec.autoscaling.minWarmPoolFloor // 0) else 0 end),
         replicas: (.spec.replicas // 0),
         demand: .status.lastDemandAt}] as $catalog
    | [$nodes.items[]
      | .metadata.name as $node
      | (.metadata.labels // {}) as $held
      | (.metadata.labels["tuist.dev/fleet"] // "") as $fleet
      | select($budget | has($fleet))
      | [$catalog[] | select(.fleet == $fleet)]
      | group_by(.next)
      | map({next: .[0].next, sandbox: any(.[]; .sandbox), floor: (map(.floor) | add),
             replicas: (map(.replicas) | add), age: (map(.demand | select(. != null)) | max | days),
             held: ($held[$labels[.[0].next]] != null)})
      | sort_by([(if .sandbox then 0 else 1 end), (if .floor > 0 then 0 else 1 end), .age,
                 (if .held then 0 else 1 end), -.replicas, .next])
      | {($node): [.[$budget[$fleet]:][].next]}]
    | add // {}'
}
excluded="$(budget_excluded)"

announcement_name=tuist-upcoming-runner-images
announced_by_image=tuist.dev/runner-image-announced-at-by-image

# Names $3 under key $2 in namespace $1's announcement ConfigMap, stamped with
# the gate's time, and records the write in $announcements so later keys of
# this run merge with it. A merge patch leaves the release's keys and field
# ownership alone; the release's next server-side apply takes these keys over.
announce() {
  local namespace="$1" key="$2" image="$3" existing times patch
  existing="$(jq -c --arg ns "$namespace" --arg name "$announcement_name" \
    '[.items[] | select(.metadata.namespace == $ns and .metadata.name == $name)] | first' <<< "$announcements")"
  times="$(jq -c --arg ann "$announced_by_image" --arg key "$key" --argjson now "$now" '
    ((.metadata.annotations[$ann] // "{}") | try fromjson catch {}) + {($key): ($now | todate)}' <<< "$existing")"
  patch="$(jq -cn --arg ann "$announced_by_image" --arg times "$times" --arg key "$key" --arg image "$image" '{
    metadata: {labels: {"tuist.dev/upcoming-runner-images": "true"}, annotations: {($ann): $times}},
    data: {($key): $image}}')"
  if [ "$existing" = "null" ]; then
    jq -c --arg ns "$namespace" --arg name "$announcement_name" \
      '. + {apiVersion: "v1", kind: "ConfigMap"} | .metadata += {namespace: $ns, name: $name}' <<< "$patch" |
      kubectl --request-timeout=30s create -f - >/dev/null
    existing="$(jq -c --arg ns "$namespace" --arg name "$announcement_name" '.metadata += {namespace: $ns, name: $name}' <<< "$patch")"
  else
    kubectl --request-timeout=30s --namespace "$namespace" patch configmap "$announcement_name" --type merge -p "$patch" >/dev/null
  fi
  announcements="$(jq -c --arg ns "$namespace" --arg name "$announcement_name" --argjson existing "$existing" --argjson patch "$patch" '
    .items = ([.items[] | select(.metadata.namespace != $ns or .metadata.name != $name)]
      + [$existing * $patch])' <<< "$announcements")"
}

# A line's candidate pool (`tuist.dev/runner-image-candidate`) runs the image
# the deploy names as its candidate, not the release's digest, so it neither
# moves nor holds the line here.
transitions="$(jq -r --argjson standalone "$digests" --argjson stacked "$stacked" --argjson held "$held" '
  [.items[] | select(.metadata.labels["tuist.dev/runner-image-candidate"] != "true") | {
    namespace: .metadata.namespace,
    xcode: (.metadata.labels["tuist.dev/xcode-version"] // .metadata.labels["tuist.dev/xcode-bundle"]),
    variant: .metadata.labels["tuist.dev/runner-image-variant"],
    current: .spec.image
  }]
  | unique[]
  | select($held[.xcode + "." + .variant] == null)
  | select(.current | test("@sha256:[a-f0-9]{64}$"))
  | .digest = ((if .variant == "stacked" then $stacked else $standalone end)[.xcode] // "")
  | select(.digest != "")
  | .next = (.current | sub("@sha256:[a-f0-9]{64}$"; "")) + "@" + .digest
  | select(.next != .current)
  | [.namespace, .xcode, .variant, .current, .next] | @tsv' <<< "$pools")"

holds='[]'
while IFS=$'\t' read -r namespace xcode variant current next; do
  [ -n "$xcode" ] || continue
  key="${xcode}.${variant}"
  announcement="$(jq -r --arg key "$key" --arg next "$next" --arg ann "$announced_by_image" '
    [.items[] | select(.data[$key] == $next)] | first
    | if . == null then "none"
      else [
        (.metadata.annotations["tuist.dev/runner-image-staging"] // "wait"),
        (((.metadata.annotations[$ann] // "{}") | try fromjson catch {})[$key]
          // .metadata.annotations["tuist.dev/runner-image-announced-at"] // ""
          | try fromdateiso8601 catch 0)
      ] | @tsv
      end' <<< "$announcements")"
  if [ "$announcement" = "none" ] && [ -n "${RUNNER_IMAGE_SEMVER:-}" ]; then
    newer="$(jq -r --arg ns "$namespace" --arg key "$key" '
      [.items[] | select(.metadata.namespace == $ns and (.data[$key] // "") != "")
        | .metadata.annotations["tuist.dev/runner-image-release"] // ""] | first // ""' <<< "$announcements")"
    if [ -n "$newer" ] && [ "$newer" != "$RUNNER_IMAGE_SEMVER" ] &&
      [ "$(printf '%s\n%s\n' "$newer" "$RUNNER_IMAGE_SEMVER" | sort -V | tail -n1)" = "$newer" ]; then
      echo "Xcode $xcode ($variant): release $newer announced another image after this deploy's $RUNNER_IMAGE_SEMVER; holding on $current." >&2
      holds="$(jq -c --arg xcode "$xcode" --arg variant "$variant" --arg digest "${current##*@}" \
        '. + [{xcode: $xcode, variant: $variant, digest: $digest}]' <<< "$holds")"
      continue
    fi
  fi
  if [ "$announcement" = "none" ]; then
    echo "Xcode $xcode ($variant): no announcement names $next; announcing it." >&2
    announce "$namespace" "$key" "$next"
    announcement="$(printf 'wait\t%s' "$now")"
  fi
  IFS=$'\t' read -r staging announced_at <<< "$announcement"
  if [ "$staging" = "skip" ]; then
    echo "Xcode $xcode ($variant): the release skips staging; moving." >&2
    continue
  fi
  IFS='|' read -r serving missing outside <<< "$(jq -r --arg current "$(golden_label "$current")" --arg next "$(golden_label "$next")" \
    --arg image "$next" --argjson excluded "$excluded" '
    [.items[]
      | select(.spec.unschedulable != true)
      | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))
      | select(.metadata.labels[$current] != null)]
    | [.[] | select(($excluded[.metadata.name] // []) | index($image))] as $outside
    | [.[] | select(($excluded[.metadata.name] // []) | index($image) | not)]
    | [length, ([.[] | select(.metadata.labels[$next] == null) | .metadata.name] | join(",")),
       ($outside | map(.metadata.name) | join(","))]
    | map(tostring) | join("|")' <<< "$nodes")"
  if [ -n "$outside" ]; then
    echo "Xcode $xcode ($variant): not waiting on ${outside//,/ }, whose golden budget leaves this line out." >&2
  fi
  if [ -z "$missing" ]; then
    echo "Xcode $xcode ($variant): every host serving it holds $next; moving." >&2
    continue
  fi
  unstaged="$(tr ',' '\n' <<< "$missing" | wc -l | tr -d ' ')"
  if [ $((now - announced_at)) -ge "$timeout" ]; then
    if [ $(((serving - unstaged) * 4)) -ge $((serving * 3)) ]; then
      echo "Xcode $xcode ($variant): announced over ${timeout}s ago and $((serving - unstaged)) of $serving hosts serving it hold $next; moving." >&2
      continue
    fi
    echo "::warning::Xcode $xcode ($variant): $((serving - unstaged)) of $serving hosts serving it hold $next over ${timeout}s after its announcement; holding on $current. Check the rack's image cache." >&2
  fi
  echo "Xcode $xcode ($variant): holding on $current; still staging $next on: ${missing//,/ }" >&2
  holds="$(jq -c --arg xcode "$xcode" --arg variant "$variant" --arg digest "${current##*@}" --argjson at "$announced_at" \
    '. + [{xcode: $xcode, variant: $variant, digest: $digest, announced_at: $at}]' <<< "$holds")"
done <<< "$transitions"

# Each held line the release names another digest for, set back to the one
# its catalog pools run.
held_pins="$(jq -c --argjson standalone "$digests" --argjson stacked "$stacked" --argjson held "$held" '
  [.items[] | select(.metadata.labels["tuist.dev/runner-image-candidate"] != "true") | {
    xcode: (.metadata.labels["tuist.dev/xcode-version"] // .metadata.labels["tuist.dev/xcode-bundle"]),
    variant: .metadata.labels["tuist.dev/runner-image-variant"],
    current: .spec.image
  }]
  | map(select($held[.xcode + "." + .variant] != null and (.current | test("@sha256:[a-f0-9]{64}$")))
    | .digest = (.current | sub("^.*@"; ""))
    | select(((if .variant == "stacked" then $stacked else $standalone end)[.xcode] // "") as $release
      | $release != "" and $release != .digest))
  | group_by([.xcode, .variant]) | map(first | {xcode, variant, digest})' <<< "$pools")"
while IFS=$'\t' read -r xcode variant digest; do
  [ -n "$xcode" ] || continue
  echo "Xcode $xcode ($variant): held; its sandbox templates and warm pools stay on $digest, which its pools run." >&2
done < <(jq -r '.[] | [.xcode, .variant, .digest] | @tsv' <<< "$held_pins")

jq -cn --argjson standalone "$digests" --argjson stacked "$stacked" --argjson holds "$holds" --argjson pins "$held_pins" '
  reduce $pins[] as $pin ({digests: $standalone, stacked: $stacked, staging: {}, held: []};
    (if $pin.variant == "stacked" then .stacked[$pin.xcode] = $pin.digest
     else .digests[$pin.xcode] = $pin.digest end)
    | .held += [$pin.xcode + "." + $pin.variant])
  | reduce $holds[] as $hold (.;
    (if $hold.variant == "stacked" then .stacked[$hold.xcode] = $hold.digest
     else .digests[$hold.xcode] = $hold.digest end)
    | if $hold.announced_at != null then .staging[$hold.xcode + "." + $hold.variant] = $hold.announced_at else . end)'
