#!/usr/bin/env bash
#MISE description="Load a workload cluster's External Secrets 1Password token from its vault, restart External Secrets and check that every secret syncs with it."
#USAGE arg "<env>" help="staging, canary or production"
#USAGE flag "--break-glass" help="Write the token with the admin kubeconfig, for when the token in the cluster no longer works (people only)"

# Runs after the ESO_SERVICE_ACCOUNT_TOKEN item in the tuist-k8s-<env> vault
# changed: see "Rotate an ESO token" in infra/credential-rotation.md. It needs
# no access to Secrets, so an agent can run it: on staging as is, on canary and
# production with an elevation a person approved.

set -euo pipefail
export LC_ALL=C

ENV="${1:?usage: reload-eso-token.sh <staging|canary|production> [--break-glass]}"
case "$ENV" in
  staging|canary|production) ;;
  *) echo "ERROR: env must be staging, canary or production" >&2; exit 64 ;;
esac
case "${2:-}" in
  ""|--break-glass) ;;
  *) echo "ERROR: unknown option $2" >&2; exit 64 ;;
esac

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

if [ "${2:-}" = "--break-glass" ]; then
  KUBECONFIG="$(mktemp)"
  export KUBECONFIG
  trap 'rm -f "$KUBECONFIG"' EXIT
  op document get "kubeconfig: tuist-$ENV" --account tuist.1password.com \
    --vault "tuist-k8s-$ENV-admin" > "$KUBECONFIG"
  k() { kubectl "$@"; }
else
  k() { kubectl --context "tuist-k8s-$ENV" "$@"; }
fi

# ExternalSecrets that read the 1Password store, as `namespace/name ready
# refreshTime`. Generators are left out, since a sync would replace what they
# generated, and so are CreatedOnce and a periodic refreshInterval of 0, which
# never sync again.
synced_from_1password() {
  k get externalsecrets.external-secrets.io -A -o json | jq -r '.items[]
    | select(.spec.secretStoreRef.name == "onepassword" and .spec.refreshPolicy != "CreatedOnce")
    | select(.spec.refreshPolicy == "OnChange" or ((.spec.refreshInterval // "1h") | test("^(0[a-z]*)+$") | not))
    | select([(.spec.dataFrom // [])[].sourceRef.generatorRef] | any | not)
    | [.metadata.namespace + "/" + .metadata.name,
       (((.status.conditions // [])[] | select(.type == "Ready") | .status) // "Unknown"),
       (.status.refreshTime // "never")] | join(" ")' | sort
}

# Force-syncs the named ExternalSecrets and waits until each is Ready with a
# newer refresh than before, since Ready alone may still describe the last one.
sync_and_wait() {
  local timeout="$1" before name deadline pending
  shift
  before="$(synced_from_1password)"
  for name in "$@"; do
    k -n "${name%%/*}" annotate externalsecrets.external-secrets.io "${name#*/}" \
      force-sync="$(date +%s%N)" --overwrite >/dev/null
  done
  deadline=$((SECONDS + timeout))
  while :; do
    # Unchanged lines have not refreshed; changed ones must be Ready.
    pending="$(comm -13 <(printf '%s\n' "$before") <(synced_from_1password) \
      | awk '$2 == "True" {print $1}' | sort | comm -13 - <(printf '%s\n' "$@" | sort))"
    [ -z "$pending" ] && return 0
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "ERROR: not synced after ${timeout}s:" >&2
      printf '%s\n' "$pending" >&2
      return 1
    fi
    sleep 5
  done
}

TOKEN_SYNC=onepassword/onepassword-sa-token

if [ "${2:-}" = "--break-glass" ]; then
  log "Writing the vault's token into $ENV"
  TOKEN="$(op read --account tuist.1password.com "op://tuist-k8s-$ENV/ESO_SERVICE_ACCOUNT_TOKEN/credential")"
  k -n onepassword create secret generic onepassword-sa-token \
    --from-literal=token="$TOKEN" --dry-run=client -o yaml | k apply -f -
  unset TOKEN
else
  log "Syncing the token from the vault into $ENV"
  if ! sync_and_wait 120 "$TOKEN_SYNC"; then
    echo "The cluster still holds the previous token. If that one no longer works, a person has to run this with --break-glass." >&2
    exit 1
  fi
fi

# Its 1Password client keeps the token it started with.
log "Restarting External Secrets"
k -n platform rollout restart deployment platform-external-secrets
k -n platform rollout status deployment platform-external-secrets --timeout=180s

mapfile -t names < <(synced_from_1password | cut -d' ' -f1)
log "Syncing ${#names[@]} ExternalSecrets with the new token"
sync_and_wait 900 "${names[@]}"
echo "All ${#names[@]} ExternalSecrets synced."
