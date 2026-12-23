#!/usr/bin/env bash
# Test the cloud simulator create rules' shipped expressions with promtool.
set -euo pipefail
directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
temporary="$(mktemp -d)"
trap 'rm -rf "${temporary}"' EXIT
source="${directory}/simulator-create-alert-rules.json"

jq -e 'length == 3 and all(.[]; .condition == "C" and .labels.severity == "warning" and
  .noDataState == "OK" and .execErrState == "Error") and
  (.[0] | .uid == "sandboxes-simulator-creates-failing" and .for == "10m" and
    (.data[] | select(.refId == "C") | .model | .type == "math" and .expression == "$A > 0.1 && $B >= 5")) and
  (.[1] | .uid == "sandboxes-simulator-creates-fleet-busy" and .for == "0s" and
    (.data[] | select(.refId == "C") | .model | .expression == "A" and .type == "threshold" and
      .conditions[0].evaluator == {params: [0], type: "gt"})) and
  # The time-to-ready rule reads ClickHouse rows, which promtool cannot run:
  # its A and B share one population, the last day of people creating.
  (.[2] | .uid == "sandboxes-simulator-time-to-ready" and .for == "30m" and
    (.data[] | select(.refId == "C") | .model | .type == "math" and .expression == "$A < 0.9 && $B >= 10") and
    ([.data[] | select(.refId == "A" or .refId == "B") | .datasourceUid] == ["cg1vnyjs65blsc", "cg1vnyjs65blsc"]) and
    ([.data[] | select(.refId == "A" or .refId == "B") | .model.rawSql | sub("SELECT platform, .* AS value FROM"; "FROM")] | unique | length == 1) and
    (.data[] | select(.refId == "A") | .model.rawSql | test("NOT probe") and test("simulator_limit") and test("boot_source != .refill.") and test("account_id != 0")))' "${source}" >/dev/null

# Grafana's math condition joins A and B on their labels; `and` does in PromQL.
jq '{groups: [{name: "Sandboxes", interval: "1m", rules: [
  (.[0] as $rule | {alert: $rule.uid,
    expr: "((\($rule.data[] | select(.refId == "A") | .model.expr)) > 0.1) and ((\($rule.data[] | select(.refId == "B") | .model.expr)) >= 5)",
    for: $rule.for, labels: $rule.labels}),
  (.[1] as $rule | {alert: $rule.uid,
    expr: "(\($rule.data[] | select(.refId == "A") | .model.expr)) > 0",
    for: $rule.for, labels: $rule.labels})
]}]}' "${source}" > "${temporary}/rules.json"

# The counter is per server pod and per outcome, code and boot source.
failing="$(jq -r '.[0].uid' "${source}")"
busy="$(jq -r '.[1].uid' "${source}")"
jq -n --arg rules "${temporary}/rules.json" --arg failing "${failing}" --arg busy "${busy}" '
  def series($pod; $env; $platform; $boot; $outcome; $code; $values): {series: "tuist_sandboxes_simulators_creates_total{cluster=\"tuist-production\",env=\"\($env)\",pod=\"\($pod)\",platform=\"\($platform)\",boot_source=\"\($boot)\",outcome=\"\($outcome)\",code=\"\($code)\"}", values: $values};
  def fired($platform): [{exp_labels: {cluster: "tuist-production", env: "production", platform: $platform, severity: "warning"}}];
  {rule_files: [$rules], evaluation_interval: "1m", tests: [
    {name: "a third of creates fail", interval: "1m",
     input_series: [
       series("a"; "production"; "ios"; "cold"; "ready"; ""; "0+2x90"),
       series("b"; "production"; "ios"; "cold"; "failed"; "device_not_found"; "0+1x90")],
     alert_rule_test: [
       {eval_time: "5m", alertname: $failing, exp_alerts: []},
       {eval_time: "30m", alertname: $failing, exp_alerts: fired("ios")}]},
    {name: "every create fails, so there is no ready series", interval: "1m",
     input_series: [series("a"; "production"; "android"; "cold"; "failed"; "simulator_failed"; "0+1x90")],
     alert_rule_test: [{eval_time: "30m", alertname: $failing, exp_alerts: fired("android")}]},
    {name: "too few creates to judge", interval: "1m",
     input_series: [
       series("a"; "production"; "ios"; "cold"; "failed"; "device_not_found"; "0x30 1x30 2x30"),
       series("a"; "production"; "ios"; "warm"; "ready"; ""; "0x30 1x60")],
     alert_rule_test: [{eval_time: "80m", alertname: $failing, exp_alerts: []}]},
    {name: "refusals, refills and staging are not failures", interval: "1m",
     input_series: [
       series("a"; "production"; "ios"; "packed"; "ready"; ""; "0+1x90"),
       series("a"; "production"; "ios"; "cold"; "refused"; "fleet_busy"; "0+5x90"),
       series("a"; "production"; "ios"; "refill"; "failed"; "simulator_failed"; "0+5x90"),
       series("a"; "staging"; "ios"; "cold"; "failed"; "simulator_failed"; "0+5x90")],
     alert_rule_test: [{eval_time: "60m", alertname: $failing, exp_alerts: []}]},
    {name: "creates refused fleet_busy", interval: "1m",
     input_series: [series("a"; "production"; "ios"; "cold"; "refused"; "fleet_busy"; "0x10 1x10 1x30")],
     alert_rule_test: [
       {eval_time: "5m", alertname: $busy, exp_alerts: []},
       {eval_time: "15m", alertname: $busy, exp_alerts: fired("ios")},
       {eval_time: "40m", alertname: $busy, exp_alerts: []}]},
    {name: "allowance refusals, refills and staging are not fleet_busy", interval: "1m",
     input_series: [
       series("a"; "production"; "ios"; ""; "refused"; "allowance_exhausted"; "0+1x30"),
       series("a"; "production"; "ios"; "refill"; "refused"; "fleet_busy"; "0+1x30"),
       series("a"; "staging"; "android"; "cold"; "refused"; "no_node"; "0+1x30")],
     alert_rule_test: [{eval_time: "20m", alertname: $busy, exp_alerts: []}]}
  ]}' > "${temporary}/tests.json"
promtool check rules "${temporary}/rules.json"
promtool test rules "${temporary}/tests.json"
