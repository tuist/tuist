#!/usr/bin/env bash
#MISE description="Set or unset a workload Cluster's ClusterClass variable on the management cluster without a deploy, pinned against Flux; show a pin; or hand the Cluster back to Flux"
#USAGE arg "<env>" help="staging | canary | production | atlas"
#USAGE arg "<name>" help="Variable name, --status to show the pin, or --resume to hand the Cluster back to git"
#USAGE arg "[value]" help="New value (JSON for numbers and booleans, otherwise a string), or --unset; --yes after --resume skips the confirmation"
#USAGE arg "[reason]" help="Why the Cluster is pinned (required when setting a value)"
#
# Flux (infra/flux/mgmt/cluster-<env>.yaml) re-applies each Cluster CR from
# main every ten minutes and on every push, so a bare `kubectl patch` on the
# Cluster lasts until the next reconcile. This suspends that Kustomization
# first, with the field manager Flux leaves alone (a manager whose name starts
# with "kubectl" is taken over by the parent Kustomization's next apply, which
# drops the suspend), then patches the one variable. The Cluster stays pinned
# until `--resume`; resume only once main declares the same value, or Flux
# applies main's value and rolls the control plane again. Uses the current
# kubeconfig context: the management cluster's admin kubeconfig.
#
# A pin blocks every change from main to that Cluster, so the Kustomization
# carries who pinned it, when and why (tuist.dev/pinned-*), and an alert fires
# when a cluster-* Kustomization stays suspended for a day ("Workload Cluster
# pinned against Flux" in infra/helm/k8s-monitoring/alerts.md).
set -euo pipefail

read -r -a kubectl <<<"${TUIST_KUBECTL:-kubectl}"
usage="usage: cluster-variable <env> <name> <value|--unset> <reason> | <env> --status | <env> --resume [--yes]"
env="${1:?$usage}"
name="${2:?$usage}"
case "$env" in
  staging) cluster=tuist-staging ;;
  canary) cluster=tuist-canary ;;
  production) cluster=tuist ;;
  atlas) cluster=atlas-production ;;
  *) echo "unknown env: $env" >&2; exit 1 ;;
esac
ks=cluster-$env
ns=org-tuist
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
manifest="infra/k8s/clusters/workloads/$env/cluster.yaml"

pin() { "${kubectl[@]}" -n flux-system get kustomization "$ks" -o json; }
show_pin() {
  pin | jq -r '
    (.metadata.annotations // {}) as $a
    | "suspended:  \(.spec.suspend // false)",
      "pinned by:  \($a["tuist.dev/pinned-by"] // "(not stamped; suspended by hand?)")",
      "pinned at:  \($a["tuist.dev/pinned-at"] // "-")",
      "reason:     \($a["tuist.dev/pinned-reason"] // "-")",
      "changes:",
      ($a["tuist.dev/pinned-changes"] // "" | split("\n")[] | select(. != "") | "  " + .)'
}

if [ "$name" = --status ]; then
  show_pin
  exit 0
fi

if [ "$name" = --resume ]; then
  # What Flux will apply: the commit its source holds, after a fetch.
  revision=""
  if "${kubectl[@]}" -n flux-system get gitrepository flux-system >/dev/null 2>&1; then
    "${kubectl[@]}" -n flux-system annotate gitrepository flux-system \
      reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite >/dev/null
    "${kubectl[@]}" -n flux-system wait gitrepository flux-system --for=condition=Ready --timeout=2m >/dev/null
    revision="$("${kubectl[@]}" -n flux-system get gitrepository flux-system -o jsonpath='{.status.artifact.revision}')"
    revision="${revision##*:}"
  fi
  if [ -n "$revision" ]; then
    git -C "$repo" fetch -q origin "$revision"
  else
    git -C "$repo" fetch -q origin main
    revision="$(git -C "$repo" rev-parse origin/main)"
  fi
  show_pin
  echo
  echo "Resuming applies $manifest at ${revision:0:12} to the live $cluster."
  main_json="$(git -C "$repo" show "$revision:$manifest" | "${kubectl[@]}" create --dry-run=client -o json -f -)"
  live_json="$("${kubectl[@]}" -n "$ns" get cluster "$cluster" -o json)"
  # Variables first, compared by name. kubectl diff cannot show these: Flux
  # takes over the fields this tool wrote (manager kubectl-patch) before it
  # applies, so it removes or resets them, while a dry run leaves them alone.
  variables="$(jq -rn --argjson live "$live_json" --argjson main "$main_json" '
    def vars($o): ($o.spec.topology.variables // []) | map({key: .name, value: .value}) | from_entries;
    vars($live) as $l | vars($main) as $m
    | ([$l, $m] | map(keys) | add | unique)[] as $n
    | select(($l | has($n)) != ($m | has($n)) or $l[$n] != $m[$n])
    | "  \($n): \(if $l | has($n) then $l[$n] | tojson else "(unset)" end) -> \(if $m | has($n) then $m[$n] | tojson else "(unset)" end)"')"
  echo "Variables:"
  printf '%s\n' "${variables:-  none}"
  echo "Everything else (server-side dry run with Flux's field manager):"
  set +e
  diff="$("${kubectl[@]}" diff --server-side --field-manager=kustomize-controller --force-conflicts -f - <<<"$main_json" 2>&1)"
  status=$?
  set -e
  case "$status" in
    0) echo "  none" ;;
    1) printf '%s\n' "$diff" ;;
    *) printf '%s\n' "$diff" >&2; echo "kubectl diff failed; not resuming" >&2; exit 1 ;;
  esac
  [ -z "$variables" ] || status=1
  if [ "$status" = 1 ] && [ "${3:-}" != --yes ]; then
    if [ ! -t 0 ]; then
      echo "Main differs from the live Cluster; rerun with --yes to resume anyway." >&2
      exit 1
    fi
    read -r -p "Resume and let Flux apply this (it may roll the control plane)? [y/N] " answer
    [ "$answer" = y ] || { echo "Still pinned."; exit 1; }
  fi
  "${kubectl[@]}" -n flux-system patch kustomization "$ks" --type=merge \
    --field-manager=flux-client-side-apply -p '{"spec":{"suspend":false},"metadata":{"annotations":{
      "tuist.dev/pinned-by":null,"tuist.dev/pinned-at":null,"tuist.dev/pinned-reason":null,"tuist.dev/pinned-changes":null}}}' >/dev/null
  echo "Resumed $ks: Flux applies main's $cluster on its next reconcile."
  exit 0
fi

value="${3:?missing value (or --unset)}"
reason="${4:?missing reason: say why the Cluster is pinned}"
if [ "$name" = etcdEncryptionAtRest ] && [ "$value" = --unset ]; then
  # A member rendered without it cannot read the cluster's encrypted Secrets.
  echo "etcdEncryptionAtRest must stay declared; see \"Encryption at rest\" in infra/k8s/clusters/README.md" >&2
  exit 1
fi

# Who: the person (git identity, else the login) and the Kubernetes user.
person="$(git -C "$repo" config user.email 2>/dev/null || true)"
person="${person:-${USER:-unknown}}"
kube_user="$("${kubectl[@]}" auth whoami -o jsonpath='{.status.userInfo.username}' 2>/dev/null || true)"
by="$person${kube_user:+ as $kube_user}"
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# The first pin's who, when and why stay until --resume, so the alert's
# 24 hours count from it; every change is appended to pinned-changes.
annotations="$(pin | jq -c --arg by "$by" --arg now "$now" --arg reason "$reason" \
  --arg change "$name=$value" '
  (.metadata.annotations // {}) as $a
  | {
      "tuist.dev/pinned-by": ($a["tuist.dev/pinned-by"] // $by),
      "tuist.dev/pinned-at": ($a["tuist.dev/pinned-at"] // $now),
      "tuist.dev/pinned-reason": ($a["tuist.dev/pinned-reason"] // $reason),
      "tuist.dev/pinned-changes": ((($a["tuist.dev/pinned-changes"] // "") | if . == "" then "" else . + "\n" end)
        + "\($now) \($by): \($change) (\($reason))")
    }')"
"${kubectl[@]}" -n flux-system patch kustomization "$ks" --type=merge \
  --field-manager=flux-client-side-apply \
  -p "$(jq -nc --argjson a "$annotations" '{spec: {suspend: true}, metadata: {annotations: $a}}')" >/dev/null
echo "Suspended $ks: Flux no longer applies main to $cluster until --resume."

# One JSON patch, guarded by resourceVersion and the entry's name, so a
# concurrent change or a reordered list fails instead of editing another entry.
cr="$("${kubectl[@]}" -n "$ns" get cluster "$cluster" -o json)"
patch="$(jq -c --arg name "$name" --arg value "$value" '
  (.spec.topology.variables | map(.name) | index($name)) as $i
  | ($value | try fromjson catch $value) as $v
  | [{op: "test", path: "/metadata/resourceVersion", value: .metadata.resourceVersion}]
  + if $value == "--unset" then
      if $i == null then error("\($name) is not set") else
      [{op: "test", path: "/spec/topology/variables/\($i)/name", value: $name},
       {op: "remove", path: "/spec/topology/variables/\($i)"}] end
    elif $i == null then
      [{op: "add", path: "/spec/topology/variables/-", value: {name: $name, value: $v}}]
    else
      [{op: "test", path: "/spec/topology/variables/\($i)/name", value: $name},
       {op: "replace", path: "/spec/topology/variables/\($i)/value", value: $v}]
    end' <<<"$cr")"
"${kubectl[@]}" -n "$ns" patch cluster "$cluster" --type=json -p "$patch" >/dev/null
echo "Patched $cluster: $name ${value/#--unset/unset}. Watch the control plane roll:"
echo "  kubectl -n $ns get kubeadmcontrolplane -l cluster.x-k8s.io/cluster-name=$cluster -w"
