#!/usr/bin/env bash
set -euo pipefail
chart="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

policies() { yq -o=json -I=0 'select(.kind == "NetworkPolicy" and (.spec.policyTypes | contains(["Egress"])))' "$1" | jq -s '.'; }
ingress() { yq -o=json -I=0 'select(.kind == "NetworkPolicy" and (.spec.policyTypes | length) == 1 and .spec.policyTypes[0] == "Ingress")' "$1" | jq -s '.'; }

helm template atlas "$chart" -f "$chart/values-managed-production.yaml" --namespace atlas-production > "$work/managed.yaml"
policies "$work/managed.yaml" > "$work/managed.json"
jq -e '
  (.[0]) as $p | length == 1 and
  ($p.spec.policyTypes == ["Egress"]) and
  ($p.spec.podSelector.matchLabels["app.kubernetes.io/component"] == "web") and
  ($p.spec.egress | length == 5) and
  ($p.spec.egress[1].to[0].podSelector.matchLabels["cnpg.io/cluster"] == "atlas-postgres") and
  ($p.spec.egress[2].to[0].podSelector.matchLabels["app.kubernetes.io/component"] == "clickhouse") and
  ($p.spec.egress[3].to[0].podSelector.matchLabels["app.kubernetes.io/component"] == "vector") and
  ($p.spec.egress[4].ports == [{"protocol":"TCP","port":80},{"protocol":"TCP","port":443}]) and
  ((["10.0.0.0/8","100.64.0.0/10","127.0.0.0/8","169.254.0.0/16","172.16.0.0/12","192.168.0.0/16"] - $p.spec.egress[4].to[0].ipBlock.except) == []) and
  ((["::1/128","fc00::/7","fe80::/10"] - $p.spec.egress[4].to[1].ipBlock.except) == []) and
  # The API rejects an IPv4-mapped except entry under ::/0.
  ($p.spec.egress[4].to[1].ipBlock.except | all(startswith("::ffff:") | not))
' "$work/managed.json" > /dev/null

# ClickHouse admits only the web pods and its own backup job (CVE-2026-116366).
ingress "$work/managed.yaml" | jq -e '
  length == 1 and (.[0].spec.podSelector.matchLabels["app.kubernetes.io/component"] == "clickhouse") and
  ([.[0].spec.ingress[0].from[].podSelector.matchLabels["app.kubernetes.io/component"]] == ["web", "clickhouse"]) and
  (.[0].spec.ingress[0].ports == [{"protocol":"TCP","port":"http"},{"protocol":"TCP","port":"native"}]) and
  (.[0].spec.ingress | length == 1)
' > /dev/null || { echo "ClickHouse ingress policy is missing or too broad" >&2; exit 1; }

helm template atlas "$chart" > "$work/standalone.yaml"
[ "$(policies "$work/standalone.yaml" | jq 'length')" = 0 ] || { echo "Standalone rendered an egress policy" >&2; exit 1; }

helm template atlas-demo "$chart" -f "$chart/values-demo.yaml" --set egressPolicy.enabled=true --namespace atlas-demo > "$work/demo.yaml"
[ "$(policies "$work/demo.yaml" | jq 'length')" = 1 ] || { echo "Demo must keep only its own egress policy" >&2; exit 1; }
echo "egress policy rendering ok"
