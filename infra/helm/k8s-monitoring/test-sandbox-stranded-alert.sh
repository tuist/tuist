#!/usr/bin/env bash
# Test the stranded Linux sandbox rule's shipped expression with promtool.
set -euo pipefail
directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
temporary="$(mktemp -d)"
trap 'rm -rf "${temporary}"' EXIT
source="${directory}/sandbox-stranded-alert-rules.json"

jq -e 'length == 1 and all(.[];
  .condition == "C" and .for == "30m" and .labels.severity == "warning" and
  .noDataState == "OK" and .execErrState == "KeepLast" and
  (.data[] | select(.refId == "C") | .model |
    .expression == "A" and .type == "threshold" and
    .conditions[0].evaluator == {params: [0], type: "gt"}))' "${source}" >/dev/null

jq '.[0] as $rule | {groups: [{name: "Sandboxes", interval: "1m", rules: [{
  alert: $rule.uid,
  expr: "(\($rule.data[] | select(.refId == "A") | .model.expr)) > 0",
  for: $rule.for, labels: $rule.labels
}]}]}' "${source}" > "${temporary}/rules.json"

# Every web pod publishes the same fleet-wide count as a gauge.
metric='tuist_sandboxes_stranded'
jq -n --arg rules "${temporary}/rules.json" --arg uid "$(jq -r '.[0].uid' "${source}")" --arg metric "${metric}" '
  def series($pod; $env; $values): {series: "\($metric){cluster=\"tuist-production\",env=\"\($env)\",pod=\"\($pod)\"}", values: $values};
  def fired: [{exp_labels: {cluster: "tuist-production", env: "production", severity: "warning"}}];
  {rule_files: [$rules], evaluation_interval: "1m", tests: [
    {name: "a daemon away for over half an hour", interval: "1m",
     input_series: [series("a"; "production"; "3x60"), series("b"; "production"; "3x60")],
     alert_rule_test: [
       {eval_time: "20m", alertname: $uid, exp_alerts: []},
       {eval_time: "40m", alertname: $uid, exp_alerts: fired}]},
    {name: "a sandboxd upgrade takes minutes", interval: "1m",
     input_series: [series("a"; "production"; "0x5 2x10 0x45")],
     alert_rule_test: [{eval_time: "50m", alertname: $uid, exp_alerts: []}]},
    {name: "a server pod restarting leaves a gap", interval: "1m",
     input_series: [series("a"; "production"; "1x20 _x2 1x40")],
     alert_rule_test: [{eval_time: "45m", alertname: $uid, exp_alerts: fired}]},
    {name: "nothing stranded, or another environment", interval: "1m",
     input_series: [series("a"; "production"; "0x60"), series("a"; "staging"; "5x60")],
     alert_rule_test: [{eval_time: "50m", alertname: $uid, exp_alerts: []}]}
  ]}' > "${temporary}/tests.json"
promtool check rules "${temporary}/rules.json"
promtool test rules "${temporary}/tests.json"
