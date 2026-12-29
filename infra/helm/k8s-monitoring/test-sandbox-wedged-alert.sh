#!/usr/bin/env bash
# Test the wedged Linux sandbox VM rule's shipped expression with promtool.
set -euo pipefail
directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
temporary="$(mktemp -d)"
trap 'rm -rf "${temporary}"' EXIT
source="${directory}/sandbox-wedged-alert-rules.json"

jq -e 'length == 1 and all(.[];
  .condition == "C" and .for == "0s" and .labels.severity == "warning" and
  .noDataState == "OK" and .execErrState == "KeepLast" and
  (.data[] | select(.refId == "C") | .model |
    .expression == "A" and .type == "threshold" and
    .conditions[0].evaluator == {params: [0], type: "gt"}))' "${source}" >/dev/null

jq '.[0] as $rule | {groups: [{name: "Sandboxes", interval: "1m", rules: [{
  alert: $rule.uid,
  expr: "(\($rule.data[] | select(.refId == "A") | .model.expr)) > 0",
  for: "0m", labels: $rule.labels
}]}]}' "${source}" > "${temporary}/rules.json"

# sandboxd exports the wedged and unusable series at 0 from startup (a
# series created by its first increment shows no increase); the others
# appear on their first increment.
metric='sandboxd_sandbox_deaths_total'
jq -n --arg rules "${temporary}/rules.json" --arg uid "$(jq -r '.[0].uid' "${source}")" --arg metric "${metric}" '
  def series($pod; $env; $container; $cause; $values): {series: "\($metric){cluster=\"tuist-production\",env=\"\($env)\",container=\"\($container)\",pod=\"\($pod)\",cause=\"\($cause)\"}", values: $values};
  def fired($pod; $cause): [{exp_labels: {cluster: "tuist-production", env: "production", pod: $pod, cause: $cause, severity: "warning"}}];
  {rule_files: [$rules], evaluation_interval: "1m", tests: [
    {name: "a pause kills a wedged VM", interval: "1m",
     input_series: [series("sandboxd-a"; "production"; "sandboxd"; "wedged"; "0x10 1x30")],
     alert_rule_test: [
       {eval_time: "8m", alertname: $uid, exp_alerts: []},
       {eval_time: "12m", alertname: $uid, exp_alerts: fired("sandboxd-a"; "wedged")},
       {eval_time: "35m", alertname: $uid, exp_alerts: []}]},
    {name: "the daemon gives up on a VM it cannot stop", interval: "1m",
     input_series: [series("sandboxd-b"; "production"; "sandboxd"; "unusable"; "0x10 1x20")],
     alert_rule_test: [{eval_time: "15m", alertname: $uid, exp_alerts: fired("sandboxd-b"; "unusable")}]},
    {name: "crashes, OOM kills and other environments", interval: "1m",
     input_series: [
       series("sandboxd-a"; "production"; "sandboxd"; "oom"; "0x10 3x30"),
       series("sandboxd-a"; "production"; "sandboxd"; "exited"; "0x10 2x30"),
       series("sandboxd-a"; "production"; "sandboxd"; "wedged"; "0x40"),
       series("sandboxd-c"; "staging"; "sandboxd"; "wedged"; "0x10 1x30")],
     alert_rule_test: [{eval_time: "15m", alertname: $uid, exp_alerts: []}]}
  ]}' > "${temporary}/tests.json"
promtool check rules "${temporary}/rules.json"
promtool test rules "${temporary}/tests.json"
