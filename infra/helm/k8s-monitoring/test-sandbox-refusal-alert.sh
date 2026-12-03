#!/usr/bin/env bash
# Test the Linux sandbox refusal rule's shipped expression with promtool.
set -euo pipefail
directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
temporary="$(mktemp -d)"
trap 'rm -rf "${temporary}"' EXIT
source="${directory}/sandbox-refusal-alert-rules.json"

jq -e 'length == 1 and all(.[];
  .condition == "C" and .for == "5m" and .labels.severity == "warning" and
  .noDataState == "OK" and .execErrState == "KeepLast" and
  (.data[] | select(.refId == "C") | .model |
    .expression == "A" and .type == "threshold" and
    .conditions[0].evaluator == {params: [2], type: "gt"}))' "${source}" >/dev/null

jq '.[0] as $rule | {groups: [{name: "Sandboxes", interval: "1m", rules: [{
  alert: $rule.uid,
  expr: "(\($rule.data[] | select(.refId == "A") | .model.expr)) > 2",
  for: $rule.for, labels: $rule.labels
}]}]}' "${source}" > "${temporary}/rules.json"

# The counter is per server pod; a refusal adds 1 on the pod that placed it.
metric='tuist_sandboxes_refusals_total'
jq -n --arg rules "${temporary}/rules.json" --arg uid "$(jq -r '.[0].uid' "${source}")" --arg metric "${metric}" '
  def series($pod; $platform; $env; $values): {series: "\($metric){cluster=\"tuist-production\",env=\"\($env)\",pod=\"\($pod)\",platform=\"\($platform)\",operation=\"restore\"}", values: $values};
  def fired: [{exp_labels: {cluster: "tuist-production", env: "production", severity: "warning"}}];
  {rule_files: [$rules], evaluation_interval: "1m", tests: [
    {name: "refusals keep coming across pods", interval: "1m",
     input_series: [series("a"; "linux"; "production"; "0+1x30"), series("b"; "linux"; "production"; "0+1x30")],
     alert_rule_test: [
       {eval_time: "3m", alertname: $uid, exp_alerts: []},
       {eval_time: "10m", alertname: $uid, exp_alerts: fired}]},
    {name: "an isolated refusal", interval: "1m",
     input_series: [series("a"; "linux"; "production"; "0x5 1x25")],
     alert_rule_test: [{eval_time: "15m", alertname: $uid, exp_alerts: []}]},
    {name: "refusals stop", interval: "1m",
     input_series: [series("a"; "linux"; "production"; "0+1x10 10x40")],
     alert_rule_test: [{eval_time: "40m", alertname: $uid, exp_alerts: []}]},
    {name: "macOS and other environments", interval: "1m",
     input_series: [series("a"; "darwin"; "production"; "0+1x30"), series("a"; "linux"; "staging"; "0+1x30")],
     alert_rule_test: [{eval_time: "20m", alertname: $uid, exp_alerts: []}]}
  ]}' > "${temporary}/tests.json"
promtool check rules "${temporary}/rules.json"
promtool test rules "${temporary}/tests.json"
