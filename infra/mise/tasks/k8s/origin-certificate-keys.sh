#!/usr/bin/env bash
#MISE description="Switch a workload cluster's Let's Encrypt Certificates between ECDSA P-384 and RSA-2048 keys without a deploy, or report their key types"
#USAGE arg "<kubeconfig>" help="Path to the workload cluster kubeconfig"
#USAGE arg "[action]" default="apply" help="set (write the mode, then apply), apply (touch each Certificate so the policy sets its key) or status (print each Certificate's key spec, readiness and issue time)"
#USAGE arg "[mode]" help="For set: ecdsa-p384, or rsa-2048 to revert"

# The platform chart's MutatingAdmissionPolicy (templates/
# origin-certificate-keys.yaml) reads its mode from the ConfigMap
# platform/origin-certificate-keys, which no chart owns, so `set` switches a
# cluster (and reverts it) without a deploy and deploys leave it alone. The
# policy only acts on writes, so `set`, and k8s:install-platform after every
# upgrade, run `apply` to rewrite every existing Let's Encrypt Certificate
# through it. cert-manager then reissues the ones whose key no longer matches.
# Without the ConfigMap, `apply` does nothing.

set -euo pipefail

export KUBECONFIG="$1"
ACTION="${2:-apply}"
POLICY=tuist-origin-certificate-keys
CONFIGMAP=origin-certificate-keys

letsencrypt_certificates() {
  kubectl get certificates.cert-manager.io -A -o json |
    jq -r '.items[] | select(.spec.issuerRef.name | startswith("letsencrypt")) | "\(.metadata.namespace) \(.metadata.name)"'
}

if [ "$ACTION" = set ]; then
  case "${3:-}" in
    ecdsa-p384 | rsa-2048) ;;
    *)
      # No "off": deleting the ConfigMap while Certificates hold ECDSA keys
      # strands them (see the chart template). Set rsa-2048, wait until
      # `status` shows every Certificate Ready on RSA, then delete it by hand.
      echo "set takes ecdsa-p384 or rsa-2048, got '${3:-}'" >&2
      exit 1
      ;;
  esac
  # A merge patch keeps data.exclude. Whether the policy is installed shows
  # in apply's dry-run probe: people and agents hold `edit`, which cannot
  # read cluster-scoped admission policies.
  kubectl -n platform create configmap "$CONFIGMAP" --from-literal=mode="$3" 2>/dev/null ||
    kubectl -n platform patch configmap "$CONFIGMAP" --type=merge -p "{\"data\":{\"mode\":\"$3\"}}" >/dev/null
  ACTION=apply
fi

case "$ACTION" in
  apply)
    mode="$(kubectl -n platform get configmap "$CONFIGMAP" --ignore-not-found -o jsonpath='{.data.mode}')"
    if [ -z "$mode" ]; then
      echo "No origin key mode in this cluster; leaving Certificates alone."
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
        echo "ERROR: the $POLICY policy is not rewriting Certificates after 60s; is the platform chart with it deployed?" >&2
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
    echo "unknown action: $ACTION (set, apply or status)" >&2
    exit 1
    ;;
esac
