#!/usr/bin/env bash
# Applies the release's pre-sync ExternalSecrets (rendered with
# externalSecretsPresync, marked `tuist.dev/presync`) and waits until ESO has
# fetched every one of them again. As pre-upgrade hooks, Helm re-created these
# on every upgrade and waited for them one after another before touching any
# workload (2.6 minutes in production). Applied here, ahead of the upgrade and
# while the deploy does other work, they sync together, and the upgrade then
# finds them current and only adopts them into the release.
#
# Each apply sets ESO's `force-sync` annotation to <token>, so every deploy
# fetches the values again, as the hooks did. An ExternalSecret counts as
# synced once it is Ready with a refresh newer than the one before the apply.
# A missing 1Password item keeps it from syncing and fails the deploy here,
# before the upgrade, as it failed the hook.
#
# Usage: external-secrets-presync.sh <rendered-json-array> <release> <namespace> <token>
set -euo pipefail
render="${1:?rendered JSON array required}"
release="${2:?release required}"
namespace="${3:?namespace required}"
token="${4:?force-sync token required}"
timeout_seconds="${EXTERNAL_SECRETS_PRESYNC_TIMEOUT_SECONDS:-900}"
sleep_step="${EXTERNAL_SECRETS_PRESYNC_SLEEP:-3}"

objects="$(jq -c --arg release "$release" --arg ns "$namespace" --arg token "$token" '
  [.[] | select(.kind == "ExternalSecret" and .metadata.annotations["tuist.dev/presync"] == "true")
    | .metadata.namespace = (.metadata.namespace // $ns)
    # What Helm checks before it adopts an object it did not create.
    | .metadata.annotations += {"meta.helm.sh/release-name": $release, "meta.helm.sh/release-namespace": $ns, "force-sync": $token}
    | .metadata.labels += {"app.kubernetes.io/managed-by": "Helm"}]' "$render")"
mapfile -t names < <(jq -r '.[].metadata.name' <<< "$objects")
if [ "${#names[@]}" -eq 0 ]; then
  echo "No ExternalSecrets to sync ahead of the upgrade."
  exit 0
fi

k() { kubectl --request-timeout=30s -n "$namespace" "$@"; }
# name -> last refresh, for the ExternalSecrets that exist.
refreshes_from() {
  local live=$1
  [ -n "$live" ] || { echo '{}'; return; }
  jq -c '(if .kind == "List" then .items else [.] end)
      | map({key: .metadata.name, value: {refresh: (.status.refreshTime // ""),
          ready: ((.status.conditions // []) | map(select(.type == "Ready")) | first // {})}}) | from_entries' <<< "$live"
}
refreshes() {
  refreshes_from "$(k get externalsecrets.external-secrets.io "${names[@]}" --ignore-not-found -o json)"
}

live="$(k get externalsecrets.external-secrets.io "${names[@]}" --ignore-not-found -o json)"
before="$(refreshes_from "$live")"
live_items() {
  [ -n "$live" ] || return 0
  jq -c '(if .kind == "List" then .items else [.] end)[]' <<< "$live"
}
# Once per ExternalSecret: drop what Helm set when it created it as a hook,
# or the upgrade would strip it and ESO would sync once more.
mapfile -t hooked < <(live_items | jq -r 'select(.metadata.annotations["helm.sh/hook"] != null) | .metadata.name')
if [ "${#hooked[@]}" -gt 0 ]; then
  k annotate externalsecrets.external-secrets.io "${hooked[@]}" helm.sh/hook- helm.sh/hook-weight- helm.sh/hook-delete-policy- >/dev/null
fi
# A server-side apply removes only the fields its own Apply manager set, and
# Helm's upgrades own these specs as an Update manager. A template key the
# chart drops would outlive the apply, which still replaces the atomic `data`
# list, and ESO would fail on a template reading data that is gone. So replace
# each existing spec whole first, in parallel before the single apply below.
mapfile -t existing < <(live_items | jq -r '.metadata.name')
if [ "${#existing[@]}" -gt 0 ]; then
  patch_pids=()
  for n in "${existing[@]}"; do
    patch_body="$(jq -c --arg n "$n" '[.[] | select(.metadata.name == $n) | {op: "replace", path: "/spec", value: .spec}]' <<< "$objects")"
    k patch externalsecrets.external-secrets.io "$n" --type=json --field-manager=helm -p "$patch_body" >/dev/null &
    patch_pids+=("$!")
  done
  patch_failed=0
  for pid in "${patch_pids[@]}"; do
    wait "$pid" || patch_failed=1
  done
  [ "$patch_failed" -eq 0 ] || exit 1
fi
# As Helm's own field manager, so the upgrade owns what this applies and
# never conflicts with it, whether it applies client- or server-side.
jq -c '.[]' <<< "$objects" | k apply --server-side --field-manager=helm --force-conflicts -f - >/dev/null
echo "Syncing ${#names[@]} ExternalSecrets ahead of the upgrade: ${names[*]}"

deadline=$((SECONDS + timeout_seconds))
while :; do
  now="$(refreshes)"
  mapfile -t pending < <(jq -r --argjson before "$before" --argjson now "$now" '
    $ARGS.positional[] as $n
    | ($now[$n] // {}) as $s
    | select(($s.ready.status // "") != "True" or ($s.refresh // "") == "" or $s.refresh == ($before[$n].refresh // ""))
    | $n' --args "${names[@]}" <<< 'null')
  if [ "${#pending[@]}" -eq 0 ]; then
    echo "All ${#names[@]} ExternalSecrets synced."
    exit 0
  fi
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "::error title=ExternalSecrets did not sync::${#pending[@]} ExternalSecrets did not sync within ${timeout_seconds}s; the release was not upgraded."
    for n in "${pending[@]}"; do
      jq -r --arg n "$n" '"  \($n): \(.[$n].ready.reason // "no status") \(.[$n].ready.message // "")"' <<< "$now"
    done
    exit 1
  fi
  sleep "$sleep_step"
done
