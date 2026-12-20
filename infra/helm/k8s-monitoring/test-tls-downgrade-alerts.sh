#!/usr/bin/env bash
# Exercise the shipped TLS runtime override rules with promtool: each no-deploy
# downgrade switch fires, a cleared switch and unrelated ConfigMaps do not, and
# a shard store that never reached TLS is not reported as a downgrade.
set -euo pipefail

directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
temporary="$(mktemp -d)"
trap 'rm -rf "${temporary}"' EXIT
source="${directory}/tls-downgrade-alert-rules.json"

jq -e 'length == 3 and all(.[];
  .condition == "C" and .ruleGroup == "TLS runtime overrides" and .isPaused == false and
  .noDataState == "OK" and .data[0].datasourceUid == "cg3i1jh2k1v5sb" and
  (.labels.severity | IN("warning", "critical")) and
  (.data[] | select(.refId == "C") | .model | .expression == "A" and .conditions[0].evaluator == {params: [0], type: "gt"}))' \
  "${source}" >/dev/null

jq '{groups: [{name: "tls", interval: "1m", rules: map({
  alert: .uid, expr: ("(" + (.data[] | select(.refId == "A") | .model.expr) + ") > 0"), for: .for, labels: .labels})}]}' \
  "${source}" > "${temporary}/rules.json"

c='cluster="tuist-production"'
cat > "${temporary}/tests.yaml" <<EOF
rule_files: [${temporary}/rules.json]
evaluation_interval: 1m
tests:
  # TUIST_INTERNAL_TLS_CAP set: fires. A cleared switch publishes 0 and stays quiet.
  - interval: 1m
    input_series:
      - series: 'tuist_runtime_override_active{${c},pod="a",switch="TUIST_INTERNAL_TLS_CAP",value="serve"}'
        values: '1x20'
      - series: 'tuist_runtime_override_active{${c},pod="a",switch="TUIST_SHARD_STORAGE_PRIVATE_TLS",value=""}'
        values: '0x20'
    alert_rule_test:
      - eval_time: 1m
        alertname: tls-runtime-override-server
        exp_alerts: []
      - eval_time: 5m
        alertname: tls-runtime-override-server
        exp_alerts:
          - exp_labels: {cluster: tuist-production, switch: TUIST_INTERNAL_TLS_CAP, value: serve, severity: critical}
  # The Pulse revert ConfigMaps fire; the chart's own ConfigMaps do not.
  - interval: 1m
    input_series:
      - series: 'kube_configmap_info{${c},namespace="observability",configmap="pulse-kafka-jre-override"}'
        values: '1x20'
      - series: 'kube_configmap_info{${c},namespace="observability",configmap="pulse-frontend-tls"}'
        values: '1x20'
      - series: 'kube_configmap_info{${c},namespace="tuist",configmap="pulse-tls-override"}'
        values: '1x20'
    alert_rule_test:
      - eval_time: 5m
        alertname: tls-runtime-override-configmap
        exp_alerts:
          - exp_labels: {cluster: tuist-production, namespace: observability, configmap: pulse-kafka-jre-override, severity: critical}
  # A shard store that drops off TLS fires; one that was never on TLS does not.
  - interval: 1m
    input_series:
      - series: 'tuist_shards_private_tls_healthy{${c},pod="a",store="rustfs-gra-v1"}'
        values: '1x10 0x20'
      - series: 'tuist_shards_private_tls_healthy{${c},pod="a",store="rustfs-new-v1"}'
        values: '0x30'
    alert_rule_test:
      - eval_time: 12m
        alertname: tls-shard-storage-plaintext
        exp_alerts: []
      - eval_time: 20m
        alertname: tls-shard-storage-plaintext
        exp_alerts:
          - exp_labels: {cluster: tuist-production, store: rustfs-gra-v1, severity: warning}
EOF

promtool check rules "${temporary}/rules.json"
promtool test rules "${temporary}/tests.yaml"
