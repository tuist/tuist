#!/usr/bin/env bash
#MISE description="Rewrite a workload cluster's Secrets under its current encryption config, or count how etcd stores them"
#USAGE arg "<command>" help="rewrite | verify"
#USAGE arg "[expect]" help="verify only: secretbox (every Secret encrypted) or identity (every Secret plaintext)"

# Steps of "Encryption at rest" in infra/k8s/clusters/README.md. Both commands
# need the cluster's admin kubeconfig (Secret writes, and exec into etcd), so a
# person runs them; no elevation grants Secret writes.
#
#   rewrite  Reads every Secret and writes it back unchanged, so the API server
#            stores it with its first provider. Run it once every control-plane
#            member has the step's configuration.
#   verify   Reads /registry/secrets/ from etcd through a control-plane etcd Pod
#            and counts values by storage prefix. It prints key names and
#            counts only. Values pass through this pipe (plaintext ones too,
#            until they are encrypted), so do not redirect its input or output.
#
# TUIST_ETCDCTL replaces the etcdctl invocation (the local simulation uses it).

set -euo pipefail

command="${1:-}"
secretbox_prefix="k8s:enc:secretbox:v1:key1:"

etcdctl_cmd() {
  if [[ -n "${TUIST_ETCDCTL:-}" ]]; then
    # shellcheck disable=SC2086
    $TUIST_ETCDCTL "$@"
    return
  fi
  local pod
  pod="$(kubectl -n kube-system get pods -l component=etcd -o jsonpath='{.items[0].metadata.name}')"
  kubectl -n kube-system exec "$pod" -- etcdctl \
    --endpoints=https://127.0.0.1:2379 \
    --cacert=/etc/kubernetes/pki/etcd/ca.crt \
    --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
    --key=/etc/kubernetes/pki/etcd/healthcheck-client.key \
    "$@"
}

case "$command" in
  rewrite)
    failed=0
    for ns in $(kubectl get namespaces -o jsonpath='{.items[*].metadata.name}'); do
      # A conflict or a NotFound means a controller wrote or deleted the Secret
      # in the meantime; that write went through the same configuration.
      if ! errors="$(kubectl -n "$ns" get secrets -o json | kubectl replace -f - 2>&1 >/dev/null)"; then
        if grep -v -e 'the object has been modified' -e 'not found' <<<"$errors" | grep -q .; then
          echo "rewrite failed in namespace $ns:" >&2
          grep -v -e 'the object has been modified' -e 'not found' <<<"$errors" >&2
          failed=1
        fi
      fi
      echo "rewrote Secrets in $ns"
    done
    exit "$failed"
    ;;
  verify)
    expect="${2:-}"
    case "$expect" in secretbox | identity) ;; *)
      echo "usage: etcd-encryption verify secretbox|identity" >&2
      exit 2
      ;;
    esac
    etcdctl_cmd get /registry/secrets/ --prefix -w json | jq -r --arg prefix "$secretbox_prefix" --arg expect "$expect" '
      [.kvs // [] | .[] | {key: (.key | @base64d), encrypted: ((.value | @base64d) | startswith($prefix))}] as $all
      | ($all | map(select(.encrypted)) | length) as $enc
      | ($all | map(select(.encrypted | not)) | length) as $plain
      | "secrets: \($all | length), secretbox: \($enc), plaintext: \($plain)",
        ($all[] | select(.encrypted != ($expect == "secretbox")) | "  not \($expect): \(.key)"),
        (if ($expect == "secretbox" and $plain > 0) or ($expect == "identity" and $enc > 0) then "FAIL" else "OK" end)
    ' | tee /dev/stderr | tail -1 | grep -qx OK
    ;;
  *)
    echo "usage: etcd-encryption rewrite | verify secretbox|identity" >&2
    exit 2
    ;;
esac
