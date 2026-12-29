#!/usr/bin/env bash
# Tests external-secrets-presync.sh against a fake kubectl whose
# ExternalSecrets move through states/<n>.json, one state per read.
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export PRESYNC_TEST_WORK="$work"
mkdir "$work/bin"
cat > "$work/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
w="$PRESYNC_TEST_WORK"
echo "$*" >> "$w/calls"
if [[ "$*" == *' apply '* ]]; then
  cat >> "$w/applied"
elif [[ "$*" == *' patch '* ]]; then
  # The JSON patch is the last argument.
  jq -c --arg n "$6" '{name: $n, patch: .}' <<< "${@: -1}" >> "$w/patched"
elif [[ "$*" == *' get '* ]]; then
  # Before the apply the cluster holds state 0; each read after it moves on.
  n=0
  if [ -e "$w/applied" ]; then
    n=$(cat "$w/reads" 2>/dev/null || echo 0)
    n=$((n + 1))
    echo "$n" > "$w/reads"
  fi
  last=$(ls "$w/states" | sed 's/\.json$//' | sort -n | tail -1)
  [ "$n" -le "$last" ] || n=$last
  jq -c 'if length == 0 then empty else {kind: "List", items: .} end' "$w/states/$n.json"
fi
STUB
chmod +x "$work/bin/kubectl"
export PATH="$work/bin:$PATH" EXTERNAL_SECRETS_PRESYNC_SLEEP=0

es() { # es <name> <refresh> <ready status> [reason] [hook: still annotated as a Helm hook]
  jq -cn --arg n "$1" --arg r "$2" --arg s "$3" --arg why "${4:-SecretSynced}" --arg hook "${5:-}" \
    '{metadata: ({name: $n} + if $hook != "" then {annotations: {"helm.sh/hook": "pre-upgrade"}} else {} end),
      status: {refreshTime: $r, conditions: [{type: "Ready", status: $s, reason: $why, message: "m"}]}}'
}
reset() { rm -rf "$work/states" "$work/calls" "$work/applied" "$work/patched" "$work/reads"; mkdir "$work/states"; }
state() { local i=$1; shift; jq -s . <<< "$*" > "$work/states/$i.json"; }
run() { bash "$root/.github/scripts/external-secrets-presync.sh" "$work/render.json" tuist tuist run-7 > "$work/out" 2>&1; }

jq -n '[
  {apiVersion: "external-secrets.io/v1", kind: "ExternalSecret", metadata: {name: "config", annotations: {"tuist.dev/presync": "true"}, labels: {a: "b"}},
    spec: {target: {template: {data: {KEPT: "{{ .kept }}"}}}, data: [{secretKey: "kept"}]}},
  {apiVersion: "external-secrets.io/v1", kind: "ExternalSecret", metadata: {name: "fleet", annotations: {"tuist.dev/presync": "true"}}},
  {apiVersion: "external-secrets.io/v1", kind: "ExternalSecret", metadata: {name: "new", annotations: {"tuist.dev/presync": "true"}}},
  {apiVersion: "external-secrets.io/v1", kind: "ExternalSecret", metadata: {name: "unmarked"}},
  {apiVersion: "v1", kind: "ConfigMap", metadata: {name: "cm", annotations: {"tuist.dev/presync": "true"}}}
]' > "$work/render.json"

# Before the apply, config and fleet are Ready from an earlier refresh. Ready
# alone must not count: config syncs at the second read after the apply,
# `new` appears and syncs at the third, fleet at the fourth.
reset
state 0 "$(es config t0 True SecretSynced hook)" "$(es fleet t0 True)"
state 1 "$(es config t0 True)" "$(es fleet t0 True)"
state 2 "$(es config t1 True)" "$(es fleet t0 True)"
state 3 "$(es config t1 True)" "$(es fleet t0 True)" "$(es new t1 True)"
state 4 "$(es config t1 True)" "$(es fleet t2 True)" "$(es new t1 True)"
run
grep -q 'All 3 ExternalSecrets synced' "$work/out"
test "$(cat "$work/reads")" -eq 4
grep -qx -- '--request-timeout=30s -n tuist annotate externalsecrets.external-secrets.io config helm.sh/hook- helm.sh/hook-weight- helm.sh/hook-delete-policy-' "$work/calls"
test "$(grep -c ' annotate ' "$work/calls")" -eq 1
grep -qx -- '--request-timeout=30s -n tuist apply --server-side --field-manager=helm --force-conflicts -f -' "$work/calls"
test "$(jq -s 'map(.metadata.name) | sort | join(",")' -r "$work/applied")" = config,fleet,new
jq -se 'all(.metadata.namespace == "tuist"
  and .metadata.annotations["force-sync"] == "run-7"
  and .metadata.annotations["meta.helm.sh/release-name"] == "tuist"
  and .metadata.annotations["meta.helm.sh/release-namespace"] == "tuist"
  and .metadata.labels["app.kubernetes.io/managed-by"] == "Helm")' "$work/applied" >/dev/null
jq -se '.[] | select(.metadata.name == "config") | .metadata.labels.a == "b"' "$work/applied" >/dev/null
# Only a whole-spec replace drops template keys the chart no longer renders,
# which a server-side apply as Helm keeps; `new` does not exist yet.
test "$(jq -sc 'map(.name) | sort' "$work/patched")" = '["config","fleet"]'
jq -se 'map(select(.name == "config"))[0].patch == [{op: "replace", path: "/spec", value: {target: {template: {data: {KEPT: "{{ .kept }}"}}}, data: [{secretKey: "kept"}]}}]' "$work/patched" >/dev/null
test "$(grep -n ' patch ' "$work/calls" | tail -1 | cut -d: -f1)" -lt "$(grep -n ' apply ' "$work/calls" | cut -d: -f1)"
echo 'ok - waits for a refresh newer than the apply on every marked ExternalSecret'
echo 'ok - replaces each existing spec whole before the apply'
echo 'ok - drops leftover hook annotations once and applies as Helm'"'"'s field manager'

# A fresh refresh that failed (a missing 1Password item) keeps it pending,
# and an ExternalSecret ESO never refreshes fails the deploy at the timeout.
reset
state 0 "$(es config t0 True)" "$(es fleet t0 True)"
state 1 "$(es config t1 False SecretSyncedError)" "$(es fleet t0 True)" "$(es new t1 True)"
if EXTERNAL_SECRETS_PRESYNC_TIMEOUT_SECONDS=1 EXTERNAL_SECRETS_PRESYNC_SLEEP=1 run; then
  echo "not ok - expected a failure"; cat "$work/out"; exit 1
fi
grep -q '2 ExternalSecrets did not sync' "$work/out"
grep -q '  config: SecretSyncedError' "$work/out"
grep -q '  fleet: SecretSynced' "$work/out"
! grep -q '  new:' "$work/out"
echo 'ok - fails when an ExternalSecret is not freshly synced in time, naming it'

# Nothing marked: no kubectl at all.
reset
echo '[{"kind": "ExternalSecret", "metadata": {"name": "unmarked"}}]' > "$work/render.json"
run
test ! -e "$work/calls"
echo 'ok - does nothing when the release renders no pre-sync ExternalSecrets'
