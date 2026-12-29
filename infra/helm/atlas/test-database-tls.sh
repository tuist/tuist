#!/usr/bin/env bash
# Rendering-only checks of Atlas's PostgreSQL certificate verification. Never contacts a cluster.
set -euo pipefail
for tool in helm yq jq; do
  command -v "$tool" >/dev/null || { echo "Required tool missing: $tool" >&2; exit 1; }
done
if ! yq --version | grep -Eq 'mikefarah/yq.*version v4\.'; then
  echo 'Database TLS rendering checks require mikefarah/yq version 4.' >&2
  exit 1
fi
chart="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
render() {
  local name="$1"
  shift
  helm template atlas "$chart" --namespace atlas-test "$@" |
    yq eval-all -o=json '.' | jq --slurp '.' > "$work/$name.json"
}

# Managed production: both containers that read runtime.exs verify against
# CNPG's CA, mounted from its ca.crt key only.
render managed --values "$chart/values-managed-production.yaml"
jq --exit-status '
  [ .[] | select(.kind == "Deployment" and .metadata.name == "atlas") | .spec.template.spec ] as $pods |
  ($pods | length == 1) and
  ($pods[0].volumes | map(select(.name == "postgresql-ca")) ==
    [{"name": "postgresql-ca", "secret": {"secretName": "atlas-postgres-ca",
      "items": [{"key": "ca.crt", "path": "ca.crt"}]}}]) and
  ([ $pods[0] | (.containers[], .initContainers[]) | select(.name == "atlas" or .name == "migrate") ] as $c |
    ($c | length == 2) and all($c[];
      ([ .env[] | select(.name == "DATABASE_SSL_CA_CERT_FILE") | .value ] ==
        ["/var/run/secrets/postgresql-ca/ca.crt"]) and
      ([ .volumeMounts[]? | select(.name == "postgresql-ca") ] ==
        [{"name": "postgresql-ca", "mountPath": "/var/run/secrets/postgresql-ca", "readOnly": true}])))
' "$work/managed.json" > /dev/null || {
  echo 'Managed Atlas must verify PostgreSQL against atlas-postgres-ca in both containers.' >&2
  exit 1
}

# External databases (standalone, demo, managed without its CNPG cluster or TLS)
# get no CNPG CA: the Secret would not exist and the pod would never start.
render standalone
render standalone-ssl --set env.DATABASE_SSL=true
render demo --values "$chart/values-demo.yaml"
render managed-plain --values "$chart/values-managed-production.yaml" --set env.DATABASE_SSL=0
for name in standalone standalone-ssl demo managed-plain; do
  jq --exit-status '
    [ .. | objects | select(.name? == "postgresql-ca" or .name? == "DATABASE_SSL_CA_CERT_FILE") ] | length == 0
  ' "$work/$name.json" > /dev/null || {
    echo "Atlas render '$name' must not reference the CNPG CA." >&2
    exit 1
  }
done

echo 'Atlas database TLS configuration passed: managed CNPG verification, no CA for external databases.'
