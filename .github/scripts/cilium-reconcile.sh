#!/usr/bin/env bash
# Rolls every Cilium workload that is not running its ConfigMap's current
# content. Used by .github/workflows/cilium-apply.yml after an upgrade and
# again after an automatic rollback; the workflow explains why the state is
# kept in a pod-template annotation rather than diffed within the run.
#
# FORCE_RESTART=true rolls every workload even when it is current.
#
# When GITHUB_OUTPUT is set, writes agent_rolled=true as soon as the agent
# DaemonSet's pod template changes (before waiting on it, so a timed-out roll
# still counts), and finished_at=<UTC time> once every rollout has finished.
set -euo pipefail

output() { if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1" >> "$GITHUB_OUTPUT"; fi; }

reconcile() {
  local cm="$1" kind="$2" name="$3" desired applied
  if ! kubectl -n kube-system get configmap "$cm" >/dev/null 2>&1; then
    echo "== $kind/$name: configmap/$cm absent, skipping"
    return 0
  fi
  if ! kubectl -n kube-system get "$kind" "$name" >/dev/null 2>&1; then
    echo "== $kind/$name: not deployed here, skipping"
    return 0
  fi

  desired="$(kubectl -n kube-system get configmap "$cm" \
    -o json | jq -S -c '.data' | sha256sum | awk '{print $1}')"
  applied="$(kubectl -n kube-system get "$kind" "$name" -o json \
    | jq -r '.spec.template.metadata.annotations["tuist.dev/config-hash"] // empty')"

  echo "== $kind/$name (from $cm)"
  echo "   desired: $desired"
  echo "   running: ${applied:-<unrecorded>}"

  if [ "$desired" = "$applied" ] && [ "${FORCE_RESTART:-false}" != "true" ]; then
    echo "   already current, skipping rollout"
    return 0
  fi

  kubectl -n kube-system patch "$kind" "$name" --type merge -p \
    "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"tuist.dev/config-hash\":\"${desired}\"}}}}}"
  if [ "$kind/$name" = daemonset/cilium ]; then output agent_rolled=true; fi
  # A forced roll with an unchanged annotation does not mutate the
  # pod template, so ask for the restart explicitly in that case.
  if [ "$desired" = "$applied" ]; then
    echo "   already current, but force_restart was requested"
    kubectl -n kube-system rollout restart "$kind" "$name"
  fi
  kubectl -n kube-system rollout status "$kind" "$name" --timeout="$(rollout_minutes "$kind" "$name")m"
}

# 15 minutes, or for a DaemonSet a minute per batch of two nodes (its
# maxUnavailable) when that is longer: a DaemonSet rolls node by node, and
# production's 70 nodes take 35 batches where canary's 16 took 8 in two
# minutes. A timeout here fails the run and rolls back a healthy change.
rollout_minutes() {
  local kind="$1" name="$2" nodes
  if [ "$kind" != daemonset ]; then echo 15; return; fi
  nodes="$(kubectl -n kube-system get daemonset "$name" -o jsonpath='{.status.desiredNumberScheduled}')"
  echo $(( (${nodes:-0} + 1) / 2 > 15 ? (${nodes:-0} + 1) / 2 : 15 ))
}

# Agent first: it is the dataplane, and the rest are useless if it
# does not come back. Operator also reads cilium-config; envoy and
# relay own their own.
reconcile cilium-config       daemonset  cilium
reconcile cilium-envoy-config daemonset  cilium-envoy
reconcile cilium-config       deployment cilium-operator
reconcile hubble-relay-config deployment hubble-relay

output "finished_at=$(date -u +%Y-%m-%dT%H:%M:%S)"
