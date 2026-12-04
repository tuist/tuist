#!/usr/bin/env bash
#MISE description="Set or unset a workload Cluster's ClusterClass variable on the management cluster without a deploy, pinned against Flux; or hand the Cluster back to Flux"
#USAGE arg "<env>" help="staging | canary | production | atlas"
#USAGE arg "<name>" help="Variable name, or --resume to hand the Cluster back to git"
#USAGE arg "[value]" help="New value (JSON for numbers and booleans, otherwise a string), or --unset"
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
set -euo pipefail

read -r -a kubectl <<<"${TUIST_KUBECTL:-kubectl}"
env="${1:?usage: cluster-variable <env> <name> <value|--unset> | cluster-variable <env> --resume}"
name="${2:?missing variable name or --resume}"
case "$env" in
  staging) cluster=tuist-staging ;;
  canary) cluster=tuist-canary ;;
  production) cluster=tuist ;;
  atlas) cluster=atlas-production ;;
  *) echo "unknown env: $env" >&2; exit 1 ;;
esac
ks=cluster-$env
ns=org-tuist

if [ "$name" = --resume ]; then
  if "${kubectl[@]}" -n flux-system get gitrepository flux-system >/dev/null 2>&1; then
    "${kubectl[@]}" -n flux-system annotate gitrepository flux-system \
      reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite >/dev/null
    "${kubectl[@]}" -n flux-system wait gitrepository flux-system --for=condition=Ready --timeout=2m >/dev/null
    echo "Flux will apply main at $("${kubectl[@]}" -n flux-system get gitrepository flux-system -o jsonpath='{.status.artifact.revision}')"
  fi
  "${kubectl[@]}" -n flux-system patch kustomization "$ks" --type=merge \
    --field-manager=flux-client-side-apply -p '{"spec":{"suspend":false}}' >/dev/null
  echo "Resumed $ks: Flux applies main's $cluster on its next reconcile."
  exit 0
fi

value="${3:?missing value (or --unset)}"
if [ "$name" = etcdEncryptionAtRest ] && [ "$value" = --unset ]; then
  # Its transition rule only sees changes between two declared values.
  echo "etcdEncryptionAtRest must stay declared; set it to a neighbouring value instead" >&2
  exit 1
fi

"${kubectl[@]}" -n flux-system patch kustomization "$ks" --type=merge \
  --field-manager=flux-client-side-apply -p '{"spec":{"suspend":true}}' >/dev/null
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
