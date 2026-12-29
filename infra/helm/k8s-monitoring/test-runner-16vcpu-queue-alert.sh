#!/usr/bin/env bash
# Test the 16 vCPU queue-wait rule's shipped expression with promtool.
set -euo pipefail
directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
temporary="$(mktemp -d)"
trap 'rm -rf "${temporary}"' EXIT
source="${directory}/runner-16vcpu-queue-alert-rules.json"

jq -e 'length == 1 and all(.[];
  .condition == "C" and .for == "2m" and .labels.severity == "warning" and
  .noDataState == "OK" and .execErrState == "KeepLast" and
  (.data[] | select(.refId == "C") | .model |
    .expression == "A" and .type == "threshold" and
    .conditions[0].evaluator == {params: [300], type: "gt"}))' "${source}" >/dev/null

jq '.[0] as $rule | {groups: [{name: "Runners", interval: "1m", rules: [{
  alert: $rule.uid,
  expr: "(\($rule.data[] | select(.refId == "A") | .model.expr)) > 300",
  for: $rule.for, labels: $rule.labels
}]}]}' "${source}" > "${temporary}/rules.json"

# The gauge is the oldest dispatchable queued job's age, per pool; it grows
# 60 s a minute while one waits.
metric='tuist_runners_queue_oldest_dispatchable_age_seconds'
jq -n --arg rules "${temporary}/rules.json" --arg uid "$(jq -r '.[0].uid' "${source}")" --arg metric "${metric}" '
  def series($fleet; $env; $values): {series: "\($metric){cluster=\"tuist-production\",env=\"\($env)\",fleet=\"\($fleet)\"}", values: $values};
  {rule_files: [$rules], evaluation_interval: "1m", tests: [
    {name: "waits past five minutes", interval: "1m",
     input_series: [series("tuist-tuist-runner-pool-linux-16vcpu-64gb"; "production"; "0+60x20")],
     alert_rule_test: [
       {eval_time: "6m", alertname: $uid, exp_alerts: []},
       {eval_time: "8m", alertname: $uid, exp_alerts: [{exp_labels: {cluster: "tuist-production", env: "production", fleet: "tuist-tuist-runner-pool-linux-16vcpu-64gb", severity: "warning"}}]}]},
    {name: "placed within five minutes", interval: "1m",
     input_series: [series("tuist-tuist-runner-pool-linux-16vcpu-32gb"; "production"; "0+60x4 0x15")],
     alert_rule_test: [{eval_time: "15m", alertname: $uid, exp_alerts: []}]},
    {name: "other shapes, environments, and candidate pools", interval: "1m",
     input_series: [
       series("tuist-tuist-runner-pool-linux-8vcpu-32gb"; "production"; "0+60x20"),
       series("tuist-tuist-runner-pool-linux-16vcpu-64gb"; "staging"; "0+60x20"),
       series("tuist-tuist-runner-pool-linux-16vcpu-64gb-candidate"; "production"; "0+60x20")],
     alert_rule_test: [{eval_time: "15m", alertname: $uid, exp_alerts: []}]}
  ]}' > "${temporary}/tests.json"
promtool check rules "${temporary}/rules.json"
promtool test rules "${temporary}/tests.json"
