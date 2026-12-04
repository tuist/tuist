#!/usr/bin/env bash
#MISE description="Rewrite a workload cluster's Let's Encrypt Certificates through the platform's origin key policy, or report their key types"
#USAGE arg "<kubeconfig>" help="Path to the workload cluster kubeconfig"
#USAGE arg "[action]" default="apply" help="apply (touch each Certificate so the policy sets its key) or status (print each Certificate's key spec, readiness and issue time)"

# The platform chart's MutatingAdmissionPolicy (originCertificateKeys,
# templates/origin-certificate-keys.yaml) only acts on writes, so after it
# changes, k8s:install-platform runs `apply` to rewrite every existing Let's
# Encrypt Certificate through it. cert-manager then reissues the ones whose
# key no longer matches. Without the policy, `apply` does nothing.

set -euo pipefail

export KUBECONFIG="$1"
ACTION="${2:-apply}"
POLICY=tuist-origin-certificate-keys

letsencrypt_certificates() {
  kubectl get certificates.cert-manager.io -A -o json |
    jq -r '.items[] | select(.spec.issuerRef.name | startswith("letsencrypt")) | "\(.metadata.namespace) \(.metadata.name)"'
}

case "$ACTION" in
  apply)
    mode="$(kubectl get mutatingadmissionpolicy "$POLICY" --ignore-not-found \
      -o jsonpath='{.metadata.annotations.tuist\.dev/origin-key-policy}')"
    if [ -z "$mode" ]; then
      echo "No origin key policy in this cluster; leaving Certificates alone."
      exit 0
    fi
    # The API server enforces a new or changed policy a moment after the
    # object is written, and a Certificate touched before that keeps its old
    # key. Wait until a server-side dry run comes back rewritten to this mode.
    probe='{"apiVersion":"cert-manager.io/v1","kind":"Certificate","metadata":{"name":"origin-key-policy-probe","namespace":"default"},"spec":{"secretName":"origin-key-policy-probe","dnsNames":["probe.invalid"],"issuerRef":{"kind":"ClusterIssuer","name":"letsencrypt-probe"}}}'
    for attempt in $(seq 1 60); do
      probed="$(kubectl create --dry-run=server -o jsonpath='{.metadata.annotations.tuist\.dev/origin-key-policy}' -f - <<<"$probe")"
      [ "$probed" = "$mode" ] && break
      if [ "$attempt" = 60 ]; then
        echo "ERROR: the $POLICY policy is not rewriting Certificates after 60s" >&2
        exit 1
      fi
      sleep 1
    done
    echo "Rewriting Let's Encrypt Certificates through the $mode key policy"
    letsencrypt_certificates | while read -r ns name; do
      # A separate annotation: the policy's own marks the Certificates it
      # manages, and writing it here would enrol excluded ones.
      kubectl -n "$ns" annotate certificate.cert-manager.io "$name" --overwrite \
        "tuist.dev/origin-key-policy-applied=$mode" >/dev/null
      kubectl -n "$ns" get certificate.cert-manager.io "$name" \
        -o jsonpath='{.metadata.namespace}/{.metadata.name}: {.spec.privateKey.algorithm} {.spec.privateKey.size}{"\n"}'
    done
    ;;
  status)
    # Reads only Certificates, never Secrets, so the view tier can run it.
    # The key actually served is what `openssl s_client` shows.
    kubectl get certificates.cert-manager.io -A -o json | jq -r '
      .items[] | select(.spec.issuerRef.name | startswith("letsencrypt")) |
      "\(.metadata.namespace)/\(.metadata.name): \(.spec.privateKey.algorithm // "RSA(default)") \(.spec.privateKey.size // "") rotation=\(.spec.privateKey.rotationPolicy // "Never(default)") ready=\(([.status.conditions[]? | select(.type == "Ready") | .status] | first) // "Unknown") notBefore=\(.status.notBefore // "-")"'
    ;;
  *)
    echo "unknown action: $ACTION (apply or status)" >&2
    exit 1
    ;;
esac
