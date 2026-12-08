#!/usr/bin/env bash
#MISE description="Move the fleet MDM's service-account password out of AccountConfiguration, or back, without a deploy"
#USAGE arg "<action>" help="status, provider-on <env>, provider-off <env>, enroller-on or enroller-off"
#USAGE arg "[env]" help="For provider-on and provider-off: staging, canary or production"

# Two switches, each in a ConfigMap no chart renders, so deploys leave them
# alone (infra/mdm/README.md, "Service account password: keep it out of the
# MDM"):
#
#   provider  <provider namespace>/macos-bootstrap-overrides resetUserPassword=true
#             in each env's cluster. The rack CAPI provider reads it on every
#             bootstrap: on, it sets the fleet sudo password on a host whose
#             service account has another one and no secure token yet.
#   enroller  mdm/mdm-enroller-overrides ENROLLER_ACCOUNT_PASSWORD=per-enrollment
#             in production. The enroller sends a throwaway password hash.
#
# A Mac enrolled with a throwaway password fails its bootstrap in any env
# whose provider is off, so this task keeps the order: enroller-on refuses
# until every env's provider is on, and provider-off refuses while the
# enroller is on. Turn on providers first and the enroller last; turn off
# the enroller first. Every env, because one MDM serves the Macs of all of
# them. Editing either ConfigMap by hand skips these checks.
#
# MDM_PASSWORD_ENVS and MDM_PASSWORD_CONTEXT_<env> override the env list and
# the kube contexts (default tuist-k8s-<env>), for rehearsals.

set -euo pipefail

ACTION="${1:-}"
ENVS="${MDM_PASSWORD_ENVS:-staging canary production}"
PROVIDER_CM=macos-bootstrap-overrides
PROVIDER_KEY=resetUserPassword
ENROLLER_CM=mdm-enroller-overrides
MDM_ENV=production

context() {
  local var="MDM_PASSWORD_CONTEXT_$1"
  echo "${!var:-tuist-k8s-$1}"
}

provider_namespace() {
  case "$1" in
    production) echo tuist ;;
    *) echo "tuist-$1" ;;
  esac
}

provider_value() {
  kubectl --context "$(context "$1")" -n "$(provider_namespace "$1")" get configmap "$PROVIDER_CM" \
    --ignore-not-found -o jsonpath="{.data.$PROVIDER_KEY}"
}

enroller_mode() {
  local mode
  mode="$(kubectl --context "$(context "$MDM_ENV")" -n mdm get configmap "$ENROLLER_CM" \
    --ignore-not-found -o jsonpath='{.data.ENROLLER_ACCOUNT_PASSWORD}')"
  echo "${mode:-fleet}"
}

check_env() {
  case " $ENVS " in
    *" ${1:-} "*) ;;
    *)
      echo "env must be one of: $ENVS (got '${1:-}')" >&2
      exit 1
      ;;
  esac
}

restart_enroller() {
  local ctx
  ctx="$(context "$MDM_ENV")"
  kubectl --context "$ctx" -n mdm rollout restart deployment/mdm-enroller >/dev/null
  kubectl --context "$ctx" -n mdm rollout status deployment/mdm-enroller --timeout=180s
}

case "$ACTION" in
  status)
    for env in $ENVS; do
      value="$(provider_value "$env")"
      echo "provider $env: $PROVIDER_KEY=${value:-absent (off)}"
    done
    echo "enroller: ENROLLER_ACCOUNT_PASSWORD=$(enroller_mode)"
    ;;
  provider-on)
    check_env "${2:-}"
    kubectl --context "$(context "$2")" -n "$(provider_namespace "$2")" create configmap "$PROVIDER_CM" \
      --from-literal="$PROVIDER_KEY=true" --dry-run=client -o yaml |
      kubectl --context "$(context "$2")" apply -f - >/dev/null
    echo "provider $2: $PROVIDER_KEY=$(provider_value "$2"); the next bootstrap reads it, no restart"
    ;;
  provider-off)
    check_env "${2:-}"
    if [ "$(enroller_mode)" != fleet ]; then
      echo "the enroller still sends throwaway passwords; run enroller-off first, or a Mac enrolled meanwhile cannot be bootstrapped in $2" >&2
      exit 1
    fi
    kubectl --context "$(context "$2")" -n "$(provider_namespace "$2")" delete configmap "$PROVIDER_CM" --ignore-not-found >/dev/null
    echo "provider $2: off"
    ;;
  enroller-on)
    off=""
    for env in $ENVS; do
      [ "$(provider_value "$env")" = true ] || off="$off $env"
    done
    if [ -n "$off" ]; then
      echo "the provider password reset is off in:$off; run provider-on for each first" >&2
      exit 1
    fi
    kubectl --context "$(context "$MDM_ENV")" -n mdm create configmap "$ENROLLER_CM" \
      --from-literal=ENROLLER_ACCOUNT_PASSWORD=per-enrollment \
      --from-literal=ENROLLER_ACCOUNT_PASSWORD_PROVIDERS="$ENVS checked $(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      --dry-run=client -o yaml |
      kubectl --context "$(context "$MDM_ENV")" apply -f - >/dev/null
    restart_enroller
    echo "enroller: ENROLLER_ACCOUNT_PASSWORD=$(enroller_mode)"
    ;;
  enroller-off)
    kubectl --context "$(context "$MDM_ENV")" -n mdm delete configmap "$ENROLLER_CM" --ignore-not-found >/dev/null
    restart_enroller
    echo "enroller: ENROLLER_ACCOUNT_PASSWORD=$(enroller_mode)"
    ;;
  *)
    echo "usage: mdm-account-password status | provider-on <env> | provider-off <env> | enroller-on | enroller-off" >&2
    exit 1
    ;;
esac
