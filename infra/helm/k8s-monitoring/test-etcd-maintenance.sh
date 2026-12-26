#!/usr/bin/env bash
set -euo pipefail

rules="$(dirname "$0")/etcd-maintenance-alert-rules.json"
query() {
  jq -er --arg uid "etcd-$1-prod" '.[] | select(.uid == $uid) | .data[0].model.expr' "$rules"
}

# Check mixed quotas on both sides of each threshold to the nearest byte.
testfile=$(mktemp)
trap 'rm -f "$testfile"' EXIT
cat >"$testfile" <<EOF
tests:
  - interval: 1m
    input_series:
      - series: 'etcd_mvcc_db_total_size_in_bytes{cluster="test",job="tuist-etcd",instance="old"}'
        values: '1825361100 1825361101'
      - series: 'etcd_server_quota_backend_bytes{cluster="test",job="tuist-etcd",instance="old"}'
        values: '2147483648 2147483648'
      - series: 'etcd_mvcc_db_total_size_in_bytes{cluster="test",job="tuist-etcd",instance="new"}'
        values: '3006477107 3006477108'
      - series: 'etcd_server_quota_backend_bytes{cluster="test",job="tuist-etcd",instance="new"}'
        values: '4294967296 4294967296'
      - series: 'kube_job_status_failed{cluster="test",namespace="kube-system",job_name="etcd-defrag-123"}'
        values: '1'
      - series: 'kube_job_status_failed{cluster="test",namespace="other",job_name="etcd-defrag-456"}'
        values: '1'
      - series: 'kube_job_status_failed{cluster="test",namespace="kube-system",job_name="other-123"}'
        values: '1'
      - series: 'kube_cronjob_status_last_successful_time{cluster="test",namespace="kube-system",cronjob="etcd-defrag"}'
        values: '60+0x92'
      - series: 'etcd_debugging_server_alarms{cluster="tuist-production",job="tuist-etcd",alarm_type="NOSPACE",instance="a"}'
        values: '_ 1 0'
      - series: 'etcd_debugging_server_alarms{cluster="tuist-production",job="tuist-etcd",alarm_type="NOSPACE",instance="b"}'
        values: '_ 1 0'
      - series: 'etcd_debugging_server_alarms{cluster="tuist-production",job="tuist-etcd",alarm_type="NOSPACE",instance="c"}'
        values: '_ 1 0 4 3 3 3 4'
      - series: 'etcd_debugging_server_alarms{cluster="tuist-production",job="tuist-etcd",alarm_type="CORRUPT"}'
        values: '1 1 1'
    promql_expr_test:
      - expr: '$(query nospace)'
        eval_time: 0m
        exp_samples: []
      - expr: '$(query nospace)'
        eval_time: 1m
        exp_samples:
          - {labels: '{cluster="tuist-production"}', value: 1}
      - expr: '$(query nospace)'
        eval_time: 2m
        exp_samples:
          - {labels: '{cluster="tuist-production"}', value: 0}
      # Repeated activations followed by a single disarm leave a positive gauge.
      - expr: '$(query nospace)'
        eval_time: 6m
        exp_samples:
          - {labels: '{cluster="tuist-production"}', value: 0}
      - expr: '$(query nospace)'
        eval_time: 7m
        exp_samples:
          - {labels: '{cluster="tuist-production"}', value: 1}
      - expr: '$(query quota-warning)'
        eval_time: 0m
        exp_samples:
          - {labels: '{cluster="test",instance="old"}', value: 1}
          - {labels: '{cluster="test",instance="new"}', value: 0}
      - expr: '$(query quota-warning)'
        eval_time: 1m
        exp_samples:
          - {labels: '{cluster="test",instance="old"}', value: 1}
          - {labels: '{cluster="test",instance="new"}', value: 1}
      - expr: '$(query quota-critical)'
        eval_time: 0m
        exp_samples:
          - {labels: '{cluster="test",instance="old"}', value: 0}
          - {labels: '{cluster="test",instance="new"}', value: 0}
      - expr: '$(query quota-critical)'
        eval_time: 1m
        exp_samples:
          - {labels: '{cluster="test",instance="old"}', value: 1}
          - {labels: '{cluster="test",instance="new"}', value: 0}
      - expr: '$(query defrag-failed)'
        eval_time: 0m
        exp_samples:
          - {labels: '{cluster="test",job_name="etcd-defrag-123"}', value: 1}
      - expr: '$(query defrag-stale)'
        eval_time: 91m
        exp_samples:
          - {labels: '{cluster="test"}', value: 0}
      - expr: '$(query defrag-stale)'
        eval_time: 92m
        exp_samples:
          - {labels: '{cluster="test"}', value: 1}
EOF
promtool test rules "$testfile"

# The rule group is not the folder. Match the live Alerts folder and keep
# all other environments out of the incident receiver.
jq '{route: {receiver: "default", routes: [del(.object_matchers) +
    {matchers: (.object_matchers | map("\(.[0])\(.[1])\(.[2] | tojson)"))}]},
    receivers: [{name: "default"}, {name: "Incidents"}]}' \
  "$(dirname "$rules")/etcd-nospace-notification-route.json" >"$testfile"
title=$(jq -er '.[] | select(.uid == "etcd-nospace-prod") | .title' "$rules")
for env in production canary staging; do
  receiver=default
  if [[ $env == production ]]; then receiver=Incidents; fi
  amtool config routes test --config.file="$testfile" --verify.receivers="$receiver" \
    "alertname=\"$title\"" 'grafana_folder="Alerts"' 'severity="critical"' "cluster=\"tuist-$env\""
done
