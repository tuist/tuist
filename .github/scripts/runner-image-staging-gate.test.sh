#!/usr/bin/env bash
# Test when a deploy moves runner pools to a release's images.

set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/runner-image-staging-gate.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
# Cases that test holds name their own file; the rest must not read the
# repository's, whose lines change with operations.
echo '{}' > "$scratch/no-holds.json"
export HELD_LINES_FILE="$scratch/no-holds.json"

repo=ghcr.io/tuist/tuist-runner
old="sha256:$(printf 'a%.0s' {1..64})"
new="sha256:$(printf 'b%.0s' {1..64})"
old_stacked="sha256:$(printf 'c%.0s' {1..64})"
new_stacked="sha256:$(printf 'd%.0s' {1..64})"
announced_epoch=1792670400
announced_at=2026-10-22T12:00:00Z

golden() {
  local sum
  if command -v sha256sum >/dev/null 2>&1; then
    sum="$(printf '%s' "$1" | sha256sum)"
  else
    sum="$(printf '%s' "$1" | shasum -a 256)"
  fi
  echo "tuist.dev/golden-${sum:0:16}"
}

# Reads come from the fixtures; writes are appended to writes.log as
# "<verb> <namespace> <object or patch JSON>".
cat > "$scratch/kubectl" <<BASH
#!/usr/bin/env bash
case " \$* " in
  *" get runnerpools.tuist.dev "*) cat "$scratch/pools.json" ;;
  *" get nodes "*) cat "$scratch/nodes.json" ;;
  *" get configmaps "*"runner-golden-budgets"*) cat "$scratch/budgets.json" ;;
  *" get configmaps "*) cat "$scratch/announcements.json" ;;
  *" patch configmap tuist-upcoming-runner-images "*)
    ns="\$(sed -n 's/.*--namespace \\([^ ]*\\).*/\\1/p' <<< "\$*")"
    echo "patch \$ns \${@: -1}" >> "$scratch/writes.log" ;;
  *" create -f - "*) echo "create - \$(cat)" >> "$scratch/writes.log" ;;
  *) exit 1 ;;
esac
BASH
chmod +x "$scratch/kubectl"

cat > "$scratch/pools.json" <<JSON
{"items": [
  {"metadata": {"namespace": "tuist-runners", "labels": {"tuist.dev/xcode-version": "26.6", "tuist.dev/runner-image-variant": "standalone"}}, "spec": {"image": "$repo@$old"}},
  {"metadata": {"namespace": "tuist-runners", "labels": {"tuist.dev/xcode-version": "26.6", "tuist.dev/runner-image-variant": "standalone"}}, "spec": {"image": "$repo@$old"}},
  {"metadata": {"namespace": "tuist-runners", "labels": {"tuist.dev/xcode-version": "26.6", "tuist.dev/runner-image-variant": "stacked"}}, "spec": {"image": "$repo@$old_stacked"}}
]}
JSON

# $1 staging annotation, $2 announced-at, optional $3 the
# announced-at-by-image JSON, optional $4 the stacked digest it names.
announce() {
  jq -cn --arg staging "$1" --arg at "$2" --arg by_image "${3:-}" \
    --arg standalone "$repo@$new" --arg stacked "$repo@${4:-$new_stacked}" '{items: [{
      metadata: {namespace: "tuist-runners", name: "tuist-upcoming-runner-images", annotations: ({
        "tuist.dev/runner-image-staging": $staging, "tuist.dev/runner-image-announced-at": $at}
        + if $by_image == "" then {} else {"tuist.dev/runner-image-announced-at-by-image": $by_image} end)},
      data: {"26.6.standalone": $standalone, "26.6.stacked": $stacked}}]}' > "$scratch/announcements.json"
}

# Each argument is "<name>:<ready>:<unschedulable>:<image>,<image>…", the
# images whose goldens the Node advertises.
hosts() {
  local items=() name ready unschedulable images labels image
  for host in "$@"; do
    IFS=: read -r name ready unschedulable images <<< "$host"
    labels='{}'
    for image in ${images//,/ }; do
      labels="$(jq -c --arg key "$(golden "$image")" '. + {($key): "true"}' <<< "$labels")"
    done
    items+=("$(jq -cn --arg name "$name" --arg ready "$ready" --argjson unschedulable "$unschedulable" --argjson labels "$labels" \
      '{metadata: {name: $name, labels: $labels}, spec: {unschedulable: $unschedulable}, status: {conditions: [{type: "Ready", status: $ready}]}}')")
  done
  jq -cn '{items: $ARGS.positional | map(fromjson)}' --args "${items[@]}" > "$scratch/nodes.json"
}

# $1 expected standalone digest, $2 expected stacked digest, $3 description,
# optional $4 seconds since the announcement.
expect() {
  local actual
  : > "$scratch/writes.log"
  PATH="$scratch:$PATH" NOW=$((announced_epoch + ${4:-600})) bash "$SCRIPT" \
    "{\"26.6\": \"$new\"}" "{\"26.6\": \"$new_stacked\"}" > "$scratch/gated.json" 2>/dev/null
  actual="$(jq -c '{digests, stacked}' "$scratch/gated.json")"
  local want
  want="$(jq -cn --arg d "$1" --arg s "$2" '{digests: {"26.6": $d}, stacked: {"26.6": $s}}')"
  if [ "$actual" != "$want" ]; then
    echo "Expected $want for $3, got $actual." >&2
    exit 1
  fi
}

# $1 verb, $2 namespace, $3 key, $4 image, $5 epoch the key's time names.
expect_write() {
  if ! grep "^$1 $2 " "$scratch/writes.log" | cut -d' ' -f3- | jq -e --arg key "$3" --arg image "$4" --argjson at "$5" '
    .data[$key] == $image
    and .metadata.labels["tuist.dev/upcoming-runner-images"] == "true"
    and (.metadata.annotations["tuist.dev/runner-image-announced-at-by-image"] | fromjson | .[$key]) == ($at | todate)' \
    >/dev/null 2>&1; then
    echo "Expected a $1 in $2 naming $3=$4 at $5, got: $(cat "$scratch/writes.log")" >&2
    exit 1
  fi
}

# $1 description.
expect_no_writes() {
  if [ -s "$scratch/writes.log" ]; then
    echo "Expected no announcement for $1, got: $(cat "$scratch/writes.log")" >&2
    exit 1
  fi
}

echo '{"items": []}' > "$scratch/budgets.json"
announce wait "$announced_at"

hosts "b03:True:false:$repo@$old,$repo@$new" "b04:True:false:$repo@$old" "b05:True:false:$repo@$old_stacked"
expect "$old" "$old_stacked" "hosts that serve the pools without the new goldens"

hosts "b03:True:false:$repo@$old,$repo@$new" "b04:True:false:$repo@$old" "b05:True:false:$repo@$old_stacked,$repo@$new_stacked"
expect "$old" "$new_stacked" "the stacked image staged and the standalone one not"

hosts "b03:True:false:$repo@$old,$repo@$new" "b04:False:false:$repo@$old" "b05:True:true:$repo@$old_stacked"
expect "$new" "$new_stacked" "the only hosts missing an image NotReady or cordoned"

hosts "b06:True:false:"
expect "$new" "$new_stacked" "no host holding the current images"

# A ConfigMap that only carries the announcement label is not the release's:
# its `skip` must not move pools onto images no host staged.
announce skip "$announced_at"
jq -c '.items[0].metadata.name = "rogue"' "$scratch/announcements.json" > "$scratch/rogue.json"
mv "$scratch/rogue.json" "$scratch/announcements.json"
hosts "b03:True:false:$repo@$old" "b05:True:false:$repo@$old_stacked"
expect "$old" "$old_stacked" "a labelled ConfigMap with another name"
announce wait "$announced_at"

# A line's candidate pool runs the digest a phased rollout names, not the
# line's: it neither holds the line nor gives the line its digest.
candidate="sha256:$(printf 'e%.0s' {1..64})"
cp "$scratch/pools.json" "$scratch/pools-without-candidate.json"
jq --arg image "$repo@$candidate" '.items += [{metadata: {namespace: "tuist-runners", labels: {
  "tuist.dev/xcode-version": "26.6", "tuist.dev/runner-image-variant": "standalone",
  "tuist.dev/runner-image-candidate": "true"}}, spec: {image: $image}}]' \
  "$scratch/pools-without-candidate.json" > "$scratch/pools.json"
hosts "b03:True:false:$repo@$old,$repo@$candidate" "b05:True:false:$repo@$old_stacked,$repo@$new_stacked"
expect "$old" "$new_stacked" "a candidate pool beside a line still staging the release"
hosts "b03:True:false:$repo@$old,$repo@$new" "b04:True:false:$repo@$candidate" "b05:True:false:$repo@$old_stacked,$repo@$new_stacked"
expect "$new" "$new_stacked" "a candidate pool on hosts that never staged the release"
mv "$scratch/pools-without-candidate.json" "$scratch/pools.json"

# After the hour a pool moves once three quarters of its hosts hold the new
# image, and keeps holding below that (2026-11-27: a full image cache staged
# nothing, and the hour alone moved every pool onto images few hosts held).
hosts "b04:True:false:$repo@$old" "b05:True:false:$repo@$old_stacked"
expect "$old" "$old_stacked" "an announcement older than the timeout that no host staged" 7200

hosts "b01:True:false:$repo@$old,$repo@$new" "b02:True:false:$repo@$old,$repo@$new" \
  "b03:True:false:$repo@$old,$repo@$new" "b04:True:false:$repo@$old" \
  "b05:True:false:$repo@$old_stacked,$repo@$new_stacked" "b06:True:false:$repo@$old_stacked,$repo@$new_stacked" \
  "b07:True:false:$repo@$old_stacked" "b08:True:false:$repo@$old_stacked"
expect "$new" "$old_stacked" "3 of 4 hosts staged standalone and 2 of 4 stacked, after the timeout" 3600
expect "$old" "$old_stacked" "3 of 4 hosts staged standalone, inside the timeout" 3599

# The hour counts from when each key named its digest, not from the
# ConfigMap's latest write.
announce wait "$announced_at" "{\"26.6.stacked\": \"2026-10-22T12:50:00Z\"}"
hosts "b01:True:false:$repo@$old,$repo@$new" "b02:True:false:$repo@$old,$repo@$new" \
  "b03:True:false:$repo@$old,$repo@$new" "b04:True:false:$repo@$old" \
  "b05:True:false:$repo@$old_stacked,$repo@$new_stacked" "b06:True:false:$repo@$old_stacked,$repo@$new_stacked" \
  "b07:True:false:$repo@$old_stacked,$repo@$new_stacked" "b08:True:false:$repo@$old_stacked"
expect "$new" "$old_stacked" "a stacked image named 50 minutes ago and a standalone one an hour ago" 3600
expect_no_writes "keys every announcement already names"

# A release that announced one digest and then moved its tag to another
# (2026-11-26): the deploy's digest is unnamed, so the gate names it and holds.
announce wait "$announced_at" "" "$old_stacked"
expect "$new" "$old_stacked" "an announcement naming another stacked digest" 7200
expect_write patch tuist-runners "26.6.stacked" "$repo@$new_stacked" "$((announced_epoch + 7200))"
# A held line keeps what is announced for it, and its digest stays on the one
# its pools run, while the line's other variant is still gated: its sandbox
# templates and warm pools read the digest, and boot only images the hosts
# hold (2026-12-19: release 0.92.1 moved held bundle-26's to one no host had).
echo '{"26.6.stacked": "held"}' > "$scratch/held.json"
HELD_LINES_FILE="$scratch/held.json" expect "$new" "$old_stacked" "a held stacked line" 7200
expect_no_writes "a held stacked line"
if [ "$(jq -c .held "$scratch/gated.json")" != '["26.6.stacked"]' ]; then
  echo "Expected the held stacked line in held, got $(jq -c .held "$scratch/gated.json")." >&2
  exit 1
fi
# The server holds a line an operator rolled back through the announcement's
# held-lines annotation, the same way.
jq '.items[0].metadata.annotations["tuist.dev/runner-image-held-lines"] =
  ({"26.6.stacked": {image: "rolled back image", reason: "clone failures"}} | tojson)' \
  "$scratch/announcements.json" > "$scratch/server-held.json"
mv "$scratch/server-held.json" "$scratch/announcements.json"
expect "$new" "$old_stacked" "a stacked line the server holds" 7200
expect_no_writes "a stacked line the server holds"

# A newer release announced another image for the line (2026-12-03: canary
# deploys from before 0.81.0 announced 0.80.0's bundles over it every minute):
# the gate holds the line without announcing, and does not report it as
# staging, so canary does not wait for it. Versions compare as versions.
announce wait "$announced_at" "" "$old_stacked"
jq '.items[0].metadata.annotations["tuist.dev/runner-image-release"] = "0.10.0"' \
  "$scratch/announcements.json" > "$scratch/released.json"
mv "$scratch/released.json" "$scratch/announcements.json"
RUNNER_IMAGE_SEMVER=0.9.0 expect "$new" "$old_stacked" "a line a newer release announced another image for" 7200
expect_no_writes "a line a newer release announced another image for"
if jq -e '.staging | has("26.6.stacked")' "$scratch/gated.json" >/dev/null; then
  echo "Expected a superseded line not to be reported as staging, got $(cat "$scratch/gated.json")." >&2
  exit 1
fi
RUNNER_IMAGE_SEMVER=0.10.1 expect "$new" "$old_stacked" "a deploy of a release newer than the announcement's" 7200
expect_write patch tuist-runners "26.6.stacked" "$repo@$new_stacked" "$((announced_epoch + 7200))"
RUNNER_IMAGE_SEMVER=0.10.0 expect "$new" "$old_stacked" "a deploy of the release that announced" 7200
expect_write patch tuist-runners "26.6.stacked" "$repo@$new_stacked" "$((announced_epoch + 7200))"

# `staging` names each line held while its hosts stage it, with the time its
# image was announced, so canary can wait from then.
announce wait "$announced_at" "{\"26.6.stacked\": \"2026-10-22T12:50:00Z\"}"
hosts "b03:True:false:$repo@$old" "b05:True:false:$repo@$old_stacked"
expect "$old" "$old_stacked" "hosts staging both lines"
want_staging="{\"26.6.standalone\":$announced_epoch,\"26.6.stacked\":$((announced_epoch + 3000))}"
if [ "$(jq -cS .staging "$scratch/gated.json")" != "$(jq -cS . <<< "$want_staging")" ]; then
  echo "Expected staging $want_staging, got $(cat "$scratch/gated.json")." >&2
  exit 1
fi
hosts "b03:True:false:$repo@$old" "b05:True:false:$repo@$old_stacked,$repo@$new_stacked"
expect "$old" "$new_stacked" "hosts staging only the standalone line"
if [ "$(jq -c '.staging | keys' "$scratch/gated.json")" != '["26.6.standalone"]' ]; then
  echo "Expected only 26.6.standalone staging, got $(cat "$scratch/gated.json")." >&2
  exit 1
fi
hosts "b01:True:false:$repo@$old,$repo@$new" "b02:True:false:$repo@$old,$repo@$new" \
  "b03:True:false:$repo@$old,$repo@$new" "b04:True:false:$repo@$old" \
  "b05:True:false:$repo@$old_stacked,$repo@$new_stacked" "b06:True:false:$repo@$old_stacked,$repo@$new_stacked" \
  "b07:True:false:$repo@$old_stacked,$repo@$new_stacked" "b08:True:false:$repo@$old_stacked"

announce skip "$announced_at"
expect "$new" "$new_stacked" "a release that skips staging"

announce wait ""
expect "$new" "$new_stacked" "an announcement without a time"

echo '{"items": []}' > "$scratch/announcements.json"
expect "$old" "$old_stacked" "no announcement of the new images"
expect_write create - "26.6.standalone" "$repo@$new" "$((announced_epoch + 600))"
expect_write patch tuist-runners "26.6.stacked" "$repo@$new_stacked" "$((announced_epoch + 600))"

# A host whose golden budget leaves a pool's line out never stages its next
# image (2026-11-29: larch-runner-a03 held 26.0.1 on its 0.70 image all night
# past the release's timeout), so it does not count as serving the pool. The
# budget ranks lines by warm floor first, and bundle pools are lines too.
fleet=tuist-tuist-rack-fleet
bundle_old="sha256:$(printf 'e%.0s' {1..64})"
bundle_new="sha256:$(printf 'f%.0s' {1..64})"
other="sha256:$(printf '1%.0s' {1..64})"
cat > "$scratch/pools.json" <<JSON
{"items": [
  {"metadata": {"namespace": "tuist-runners", "labels": {"tuist.dev/xcode-version": "26.6", "tuist.dev/runner-image-variant": "stacked"}},
   "spec": {"os": "darwin", "fleetSelector": "$fleet", "image": "$repo@$old_stacked", "replicas": 1, "autoscaling": {"enabled": true, "minWarmPoolFloor": 0}}},
  {"metadata": {"namespace": "tuist-runners", "labels": {"tuist.dev/xcode-bundle": "bundle-27", "tuist.dev/runner-image-variant": "stacked"}},
   "spec": {"os": "darwin", "fleetSelector": "$fleet", "image": "$repo@$bundle_old", "replicas": 1, "autoscaling": {"enabled": true, "minWarmPoolFloor": 0}}},
  {"metadata": {"namespace": "tuist-runners", "labels": {"tuist.dev/xcode-version": "27.2", "tuist.dev/runner-image-variant": "stacked"}},
   "spec": {"os": "darwin", "fleetSelector": "$fleet", "image": "$repo@$other", "replicas": 2, "autoscaling": {"enabled": true, "minWarmPoolFloor": 1}}}
]}
JSON
jq -cn --arg s "$repo@$new_stacked" --arg b "$repo@$bundle_new" --arg at "$announced_at" '{items: [{
  metadata: {namespace: "tuist-runners", name: "tuist-upcoming-runner-images",
    annotations: {"tuist.dev/runner-image-staging": "wait", "tuist.dev/runner-image-announced-at": $at}},
  data: {"26.6.stacked": $s, "bundle-27.stacked": $b}}]}' > "$scratch/announcements.json"
# $1 budget; each further argument is "<name>:<image>,<image>…" on the fleet.
budget_hosts() {
  local items=() name images labels image
  jq -cn --arg fleet "$fleet" --arg budget "$1" \
    '{items: [{metadata: {namespace: "tuist-runners"}, data: {($fleet): $budget}}]}' > "$scratch/budgets.json"
  shift
  for host in "$@"; do
    IFS=: read -r name images <<< "$host"
    labels="$(jq -cn --arg fleet "$fleet" '{"tuist.dev/fleet": $fleet}')"
    for image in ${images//,/ }; do
      labels="$(jq -c --arg key "$(golden "$image")" '. + {($key): "true"}' <<< "$labels")"
    done
    items+=("$(jq -cn --arg name "$name" --argjson labels "$labels" \
      '{metadata: {name: $name, labels: $labels}, spec: {}, status: {conditions: [{type: "Ready", status: "True"}]}}')")
  done
  jq -cn '{items: $ARGS.positional | map(fromjson)}' --args "${items[@]}" > "$scratch/nodes.json"
}
# $1 expected 26.6 stacked digest, $2 expected bundle digest, $3 description.
expect_budget() {
  local actual want
  actual="$(PATH="$scratch:$PATH" NOW=$((announced_epoch + 600)) bash "$SCRIPT" \
    '{}' "{\"26.6\": \"$new_stacked\", \"bundle-27\": \"$bundle_new\"}" 2>/dev/null | jq -c '{digests, stacked}')"
  want="$(jq -cn --arg s "$1" --arg b "$2" '{digests: {}, stacked: {"26.6": $s, "bundle-27": $b}}')"
  if [ "$actual" != "$want" ]; then
    echo "Expected $want for $3, got $actual." >&2
    exit 1
  fi
}

# Budget 1 keeps only 27.2, the line with a warm floor: neither host stages
# 26.6 or the bundle, so neither holds those pools back.
budget_hosts 1 "a03:$repo@$old_stacked,$repo@$bundle_old,$repo@$other" "a02:$repo@$old_stacked,$repo@$bundle_old,$repo@$other"
expect_budget "$new_stacked" "$bundle_new" "hosts whose budget leaves both lines out"

# Budget 3 keeps every line, so the hosts are waited on as before.
budget_hosts 3 "a03:$repo@$old_stacked,$repo@$bundle_old,$repo@$other" "a02:$repo@$old_stacked,$repo@$bundle_old,$repo@$other"
expect_budget "$old_stacked" "$bundle_old" "hosts whose budget keeps both lines"

# Budget 2 keeps 27.2, then the line the host holds the next golden of: a02
# holds the new bundle, so it keeps the bundle and leaves 26.6 out; a03 holds
# neither and keeps 26.6 (same day, same replicas, ordered by image).
budget_hosts 2 "a03:$repo@$old_stacked,$repo@$bundle_old,$repo@$other" "a02:$repo@$old_stacked,$repo@$bundle_old,$repo@$bundle_new,$repo@$other"
expect_budget "$old_stacked" "$bundle_new" "a budget that keeps a different line on each host"

# A cluster the gate cannot read fails it, so the deploy moves the pools.
printf '#!/usr/bin/env bash\nexit 1\n' > "$scratch/kubectl"
if PATH="$scratch:$PATH" bash "$SCRIPT" "{\"26.6\": \"$new\"}" "{\"26.6\": \"$new_stacked\"}" >/dev/null 2>&1; then
  echo "Expected the gate to fail when the cluster cannot be read." >&2
  exit 1
fi

echo "All runner image staging gate tests passed."
