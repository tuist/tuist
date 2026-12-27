#!/usr/bin/env bash
#MISE description="Install or upgrade the Tuist platform chart (cert-manager, ESO, external-dns, metrics-server, and ingress-nginx) on a workload cluster. Idempotent — safe to run on every deploy."
#USAGE arg "<kubeconfig>" help="Path to the workload cluster kubeconfig"
#USAGE arg "<cluster_name>" help="Cluster name, used for the external-dns owner ID and ingress LoadBalancer name"

# Brings a workload cluster to the desired state of the platform chart
# at HEAD: cert-manager + ClusterIssuer + external-dns +
# external-secrets + metrics-server, plus ingress-nginx.
# Designed to run from CI on every deploy so a
# half-bootstrapped cluster self-heals instead of silently breaking
# downstream installs that depend on cert-manager.io/v1 Certificate.
#
# Reads the Cloudflare DNS-01 API token from `CLOUDFLARE_API_TOKEN` if
# set. Falls back to `op read` only for local invocations from
# bootstrap-workload.

set -euo pipefail

WL_KUBECONFIG="$1"
CLUSTER_NAME="$2"
REPO_ROOT="$(git rev-parse --show-toplevel)"
CHART_PATH="$REPO_ROOT/infra/helm/platform"

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

if [ ! -r "$WL_KUBECONFIG" ]; then
  echo "ERROR: kubeconfig not readable: $WL_KUBECONFIG" >&2
  exit 1
fi

log "Platform install for $CLUSTER_NAME"

helm dependency update "$CHART_PATH" >/dev/null

KUBECONFIG="$WL_KUBECONFIG" kubectl create namespace platform \
  --dry-run=client -o yaml | KUBECONFIG="$WL_KUBECONFIG" kubectl apply -f -

# Only require / propagate the Cloudflare DNS-edit token when the Secret
# isn't already materialised on the cluster. Routine platform reconciles then
# don't have to read or pass the token at all — the bootstrap step that
# created the Secret is the only place it has to live. First-cluster
# bootstrap still needs the token (from $CLOUDFLARE_API_TOKEN in CI, or
# `op read` for local invocations).
if ! KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform get secret cloudflare-api-token >/dev/null 2>&1; then
  log "cloudflare-api-token Secret missing — provisioning it"
  if [ -z "${CLOUDFLARE_API_TOKEN:-}" ]; then
    if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
      echo "ERROR: platform/cloudflare-api-token is missing and CLOUDFLARE_API_TOKEN is not set." >&2
      echo "Restore the workload cluster bootstrap secret before running deploys." >&2
      exit 1
    fi
    CLOUDFLARE_API_TOKEN="$(op read --account tuist.1password.com \
      "op://Founders/cloudflare-tuist-dns/credential")"
  fi
  KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform create secret generic cloudflare-api-token \
    --from-literal=api-token="$CLOUDFLARE_API_TOKEN" \
    --dry-run=client -o yaml | KUBECONFIG="$WL_KUBECONFIG" kubectl apply -f -
  unset CLOUDFLARE_API_TOKEN
else
  log "cloudflare-api-token Secret already present — skipping token refresh"
fi

HELM_SET_ARGS=(
  --set "external-dns.txtOwnerId=${CLUSTER_NAME}-platform"
  --set "ingress-nginx.controller.service.annotations.load-balancer\.hetzner\.cloud/name=${CLUSTER_NAME}-ingress"
)

# External Secrets can sync its own token only through the store that token
# opens, which bootstrap-workload creates after this install. Without the store
# the sync never turns Ready and Helm waits for it until the timeout.
ONEPASSWORD_STORE=""
if KUBECONFIG="$WL_KUBECONFIG" kubectl get crd clustersecretstores.external-secrets.io >/dev/null 2>&1; then
  ONEPASSWORD_STORE="$(KUBECONFIG="$WL_KUBECONFIG" kubectl get clustersecretstore onepassword --ignore-not-found -o name)"
fi
if [ -z "$ONEPASSWORD_STORE" ]; then
  log "No onepassword ClusterSecretStore yet; the next platform install adds the token sync"
  HELM_SET_ARGS+=(--set onepasswordTokenSync.enabled=false)
fi

# Resolve the stable-egress-controller image tag at deploy time, same as the
# server deploy resolves fleet/runtime images: the highest
# stable-egress-controller@<semver> tag reachable from the deployed commit, so a
# release rolls forward on the next deploy. Requires tags (the platform job
# checks out with fetch-depth: 0). No tag reachable (e.g. before the first
# release) falls back to the chart default. Harmless when the controller is
# disabled — the template only renders when failoverController.enabled is true.
EGRESS_CONTROLLER_TAG="$(git -C "$REPO_ROOT" tag --list 'stable-egress-controller@*' --merged HEAD \
  | sed 's|^stable-egress-controller@||' \
  | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n1 || true)"
if [ -n "$EGRESS_CONTROLLER_TAG" ]; then
  log "Resolved stable-egress-controller image tag: $EGRESS_CONTROLLER_TAG"
  HELM_SET_ARGS+=(--set "ciliumEgressGateway.server.failoverController.image.tag=$EGRESS_CONTROLLER_TAG")
fi

# The Hetzner load balancers in front of the main and gRPC ingress controllers
# reach them through NodePorts on the nodes' public addresses, which any client
# can reach too and send its own PROXY header, claiming a Cloudflare address to
# pass `cloudflareOnly` or any address to dodge a per-address rate limit. A
# load balancer connects from its own address, so each controller believes the
# PROXY header only from its load balancer (`proxy-real-ip-cidr`). The address
# is read from the Service rather than typed per environment, and checked again
# after the upgrade, which is what can replace a load balancer.
# Values key and Service of each controller that sits behind one.
PROXY_CONTROLLERS=(
  "ingress-nginx platform-ingress-nginx-controller"
  "grpc-ingress-nginx platform-grpc-ingress-nginx-controller"
)

# Prints the IPv4 address of a Service's load balancer, nothing when the
# Service does not exist (a first install, or a controller this cluster does
# not run). Fails when the Service exists without an IPv4 address or cannot be
# read: running on without the setting would silently trust every peer again.
load_balancer_ip() {
  local service=$1 out name ip
  if ! out="$(KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform get service "$service" --ignore-not-found \
    -o jsonpath='{.metadata.name} {.status.loadBalancer.ingress[0].ip}')"; then
    echo "ERROR: could not read Service platform/$service" >&2
    return 1
  fi
  read -r name ip <<<"$out" || true
  [ -z "$name" ] && return 0
  if [[ ! "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "ERROR: Service platform/$service has no IPv4 load balancer address (got '${ip:-}')" >&2
    return 1
  fi
  echo "$ip"
}

# Fills PROXY_SET_ARGS with each existing controller's load balancer address.
resolve_proxy_set_args() {
  local entry key service ip
  PROXY_SET_ARGS=()
  for entry in "${PROXY_CONTROLLERS[@]}"; do
    read -r key service <<<"$entry"
    ip="$(load_balancer_ip "$service")" || exit 1
    if [ -n "$ip" ]; then
      log "$key trusts PROXY headers only from its load balancer $ip"
      PROXY_SET_ARGS+=(--set-string "$key.controller.config.proxy-real-ip-cidr=$ip/32")
    fi
  done
}

# Whether every controller with a load balancer already trusts exactly it.
# Read errors exit rather than return: this runs as an `if` condition, where
# `set -e` does not apply.
proxy_trust_current() {
  local entry key service ip trusted
  for entry in "${PROXY_CONTROLLERS[@]}"; do
    read -r key service <<<"$entry"
    ip="$(load_balancer_ip "$service")" || exit 1
    [ -z "$ip" ] && continue
    trusted="$(KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform get configmap "$service" \
      -o jsonpath='{.data.proxy-real-ip-cidr}')" || exit 1
    if [ "$trusted" != "$ip/32" ]; then
      log "$key trusts '${trusted:-any peer}', but its load balancer is $ip"
      return 1
    fi
  done
}

resolve_proxy_set_args

HELM_VALUES_ARGS=(-f "$CHART_PATH/values-hetzner.yaml")
CLUSTER_VALUES_FILE="$CHART_PATH/values-${CLUSTER_NAME}.yaml"

if [ -f "$CLUSTER_VALUES_FILE" ]; then
  log "Loading platform values overlay $(basename "$CLUSTER_VALUES_FILE")"
  HELM_VALUES_ARGS+=(-f "$CLUSTER_VALUES_FILE")
fi

# etcd-defrag uses a single quota for the cluster. Keep the 2 GiB trigger
# during a mixed control-plane rollout or if any member is missing.
if KUBECONFIG="$WL_KUBECONFIG" kubectl -n kube-system get pods -l component=etcd -o json |
  jq -e '.items | length == 3 and all(.[]; .spec.containers[0].command | index("--quota-backend-bytes=4294967296") != null)' >/dev/null; then
  HELM_VALUES_ARGS+=(--set-string etcdDefrag.quotaBytes=4294967296)
fi

# Sized for a cold cluster: cert-manager CRDs, webhooks, and, on app
# clusters, ingress-nginx admission hooks and LB provision can take
# several minutes. 15m absorbs that with headroom; steady-state runs
# finish in under a minute and exit as soon as helm finds nothing to
# roll out.
HELM_TIMEOUT="15m"

# Helm installs chart CRDs only on `install`, not on `upgrade`. It also refuses
# to install when a recovery bootstrap has already created the CRDs without
# Helm ownership annotations. Reconcile cert-manager CRDs independently before
# templating our ClusterIssuer, and keep them outside the Helm release.
cert_manager_chart="$(
  find "$CHART_PATH/charts" -maxdepth 1 -name 'cert-manager-*.tgz' |
    sort |
    tail -n 1
)"

if [ -z "$cert_manager_chart" ]; then
  echo "ERROR: cert-manager chart dependency not found under $CHART_PATH/charts" >&2
  exit 1
fi

if KUBECONFIG="$WL_KUBECONFIG" kubectl get crd clusterissuers.cert-manager.io >/dev/null 2>&1; then
  log "Reconciling cert-manager CRDs"
else
  log "ClusterIssuer CRD missing; applying cert-manager CRDs"
fi

helm template platform "$cert_manager_chart" \
  --namespace platform \
  --set installCRDs=false \
  --set crds.enabled=true \
  --show-only templates/crds.yaml | KUBECONFIG="$WL_KUBECONFIG" kubectl apply -f -
KUBECONFIG="$WL_KUBECONFIG" kubectl wait \
  --for=condition=Established crd/clusterissuers.cert-manager.io --timeout=2m

# The ingress-nginx admission cert jobs are Helm hooks. Re-running them on
# every server deploy makes the deploy path depend on a short-lived certgen
# Job even when ingress-nginx is already installed. Clean up a hook Job
# stranded by an interrupted/failed upgrade, then skip hooks only when the
# platform release and admission Secret already exist; fresh installs still
# run hooks so the Secret and webhook CA bundle are created normally.
KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform delete job \
  -l app.kubernetes.io/name=ingress-nginx,app.kubernetes.io/component=admission-webhook \
  --ignore-not-found --cascade=foreground --timeout=2m || true

HELM_EXTRA_ARGS=()

ADMISSION_SECRETS=(platform-ingress-nginx-admission)

if KUBECONFIG="$WL_KUBECONFIG" helm status platform --namespace platform >/dev/null 2>&1; then
  HAVE_ALL_ADMISSION_SECRETS=true

  admission_webhook_matches_secret() {
    local secret="$1"
    local secret_ca
    local webhook_cas
    local ca

    secret_ca="$(
      KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform get secret "$secret" \
        -o jsonpath='{.data.ca}' 2>/dev/null || true
    )"
    if [ -z "$secret_ca" ]; then
      return 1
    fi

    webhook_cas="$(
      KUBECONFIG="$WL_KUBECONFIG" kubectl get validatingwebhookconfiguration "$secret" \
        -o jsonpath='{range .webhooks[*]}{.clientConfig.caBundle}{"\n"}{end}' 2>/dev/null || true
    )"
    if [ -z "$webhook_cas" ]; then
      return 1
    fi

    while IFS= read -r ca; do
      if [ -z "$ca" ] || [ "$ca" != "$secret_ca" ]; then
        return 1
      fi
    done <<< "$webhook_cas"
  }

  for secret in "${ADMISSION_SECRETS[@]}"; do
    if ! KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform get secret "$secret" >/dev/null 2>&1; then
      HAVE_ALL_ADMISSION_SECRETS=false
      break
    fi
    if ! admission_webhook_matches_secret "$secret"; then
      log "Admission webhook $secret is missing or has a stale CA bundle; running Helm hooks"
      HAVE_ALL_ADMISSION_SECRETS=false
      break
    fi
  done

  if [ "$HAVE_ALL_ADMISSION_SECRETS" = true ]; then
    HELM_EXTRA_ARGS+=(--no-hooks)
  fi
fi

# Dump platform-namespace state when helm exits non-zero. The caller's
# workflow-level diagnostics step targets the application namespace, so a
# failure here would otherwise produce no actionable signal about the
# platform namespace (stuck certgen hook, image pull, RBAC, ...).
dump_diagnostics() {
  local rc=$?
  if [ "$rc" -eq 0 ]; then
    return 0
  fi
  echo "::group::platform install diagnostics ($CLUSTER_NAME)"
  echo "--- helm history platform ---"
  KUBECONFIG="$WL_KUBECONFIG" helm history platform -n platform --max 5 2>&1 || true
  echo "--- nodes ---"
  KUBECONFIG="$WL_KUBECONFIG" kubectl get nodes -o wide 2>&1 || true
  # Surface taints separately: kubectl get nodes -o wide hides taints, and
  # the most common reason for a stuck certgen hook is a Pending pod that
  # tolerates none of the taints on the cluster's only schedulable node
  # (e.g. a half-bootstrapped cluster with just the control-plane node).
  echo "--- node taints ---"
  KUBECONFIG="$WL_KUBECONFIG" kubectl get nodes \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.taints}{"\n"}{end}' 2>&1 || true
  echo "--- jobs in platform ns ---"
  KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform get jobs -o wide 2>&1 || true
  echo "--- pods in platform ns ---"
  KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform get pods -o wide 2>&1 || true
  echo "--- recent events (last 50) ---"
  KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform get events \
    --sort-by=.lastTimestamp 2>&1 | tail -50 || true
  echo "--- ingress-nginx admission hook jobs ---"
  for job in $(KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform get jobs \
    -l app.kubernetes.io/name=ingress-nginx -o name 2>/dev/null); do
    echo "--- describe $job ---"
    KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform describe "$job" 2>&1 || true
    for pod in $(KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform get pods \
      -l "job-name=${job##*/}" -o name 2>/dev/null); do
      echo "--- describe $pod ---"
      KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform describe "$pod" 2>&1 || true
      echo "--- logs $pod ---"
      KUBECONFIG="$WL_KUBECONFIG" kubectl -n platform logs "$pod" \
        --all-containers --tail=200 2>&1 || true
    done
  done
  echo "::endgroup::"
  return "$rc"
}
trap dump_diagnostics EXIT

upgrade_platform() {
  local cmd=(
    helm upgrade --install platform "$CHART_PATH"
    --namespace platform
    "${HELM_VALUES_ARGS[@]}"
    "${HELM_SET_ARGS[@]}"
  )
  if [ "${#PROXY_SET_ARGS[@]}" -gt 0 ]; then
    cmd+=("${PROXY_SET_ARGS[@]}")
  fi
  if [ "${#HELM_EXTRA_ARGS[@]}" -gt 0 ]; then
    cmd+=("${HELM_EXTRA_ARGS[@]}")
  fi
  cmd+=(
    --wait
    --timeout "$HELM_TIMEOUT"
  )
  KUBECONFIG="$WL_KUBECONFIG" "${cmd[@]}"
}

upgrade_platform

# A first install creates the load balancers, and an upgrade can replace one.
# Either way the controller must trust the address the Service has now, or a
# `cloudflareOnly` host answers 403 to everyone (a stale address) or trusts
# every peer (none). Upgrade once more with the current addresses, then fail
# loudly if they still disagree.
if ! proxy_trust_current; then
  resolve_proxy_set_args
  upgrade_platform
  if ! proxy_trust_current; then
    echo "ERROR: ingress controllers do not trust their load balancers' current addresses" >&2
    exit 1
  fi
fi

# The origin key policy acts only on writes: rewrite the existing Let's
# Encrypt Certificates through it, so Certificates a deploy rewrote (ingress-shim
# resyncs, chart upgrades) keep the mode in platform/origin-certificate-keys.
# A no-op when that ConfigMap does not exist.
log "Applying the origin certificate key policy"
bash "$REPO_ROOT/infra/mise/tasks/k8s/origin-certificate-keys.sh" "$WL_KUBECONFIG" apply

# The Kura gateways on rack nodes (infra/helm/rack-cache-gateways), from the
# same values, as a release nothing waits on. A rack is down for days at a
# time, and the wait above holds a DaemonSet until every pod it wants is Ready,
# so a gateway on a dark rack node in the platform release would fail every
# deploy. The DaemonSet controller rolls it out when the node is up. Rendered
# for every cluster, so a cluster the rack has left drops its gateway.
GATEWAYS_CHART_PATH="$REPO_ROOT/infra/helm/rack-cache-gateways"
log "Reconciling the rack cache gateways for $CLUSTER_NAME"
helm dependency update "$GATEWAYS_CHART_PATH" >/dev/null
KUBECONFIG="$WL_KUBECONFIG" helm upgrade --install rack-cache-gateways "$GATEWAYS_CHART_PATH" \
  --namespace platform \
  -f "$CHART_PATH/values.yaml" \
  "${HELM_VALUES_ARGS[@]}" \
  --wait=hookOnly
