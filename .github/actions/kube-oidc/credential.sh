#!/usr/bin/env bash
# client-go exec credential plugin (see action.yml). Prints an ExecCredential
# holding a GitHub Actions OIDC token for the audience in $1. Never prints the
# token anywhere else: client-go reads stdout, stderr goes to the job log.
set -euo pipefail

audience="${1:?usage: credential.sh <audience>}"
: "${ACTIONS_ID_TOKEN_REQUEST_URL:?the job needs permissions: id-token: write}"
: "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:?the job needs permissions: id-token: write}"

# The request token goes to curl on stdin (printf is a shell builtin), not
# on its command line, where other processes on the runner could read it.
response="$(printf 'Authorization: bearer %s\n' "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" |
  curl -fsS --retry 3 --retry-all-errors --max-time 20 -H @- \
    "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=${audience}")"
token="$(jq -r '.value // empty' <<<"$response")"
[ -n "$token" ] || { echo "GitHub returned no ID token" >&2; exit 1; }

# Expire the cached credential a minute before the token does, so client-go
# asks for a new one instead of sending an expired token mid-deploy.
payload="$(cut -d. -f2 <<<"$token" | tr '_-' '/+')"
case $((${#payload} % 4)) in
  2) payload="${payload}==" ;;
  3) payload="${payload}=" ;;
esac
exp="$(base64 -d <<<"$payload" | jq -r '.exp')"
expiry="$(date -u -d "@$((exp - 60))" +%Y-%m-%dT%H:%M:%SZ)"

jq -n --arg token "$token" --arg expiry "$expiry" '{
  apiVersion: "client.authentication.k8s.io/v1",
  kind: "ExecCredential",
  status: {token: $token, expirationTimestamp: $expiry}
}'
