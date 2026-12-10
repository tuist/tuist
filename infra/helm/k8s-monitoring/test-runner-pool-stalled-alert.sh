#!/usr/bin/env bash
# Test the runner pool stall rule's shipped expression with promtool.
set -euo pipefail
directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
temporary="$(mktemp -d)"
trap 'rm -rf "${temporary}"' EXIT
source="${directory}/runner-pool-stalled-alert-rules.json"

jq -e 'length == 1 and all(.[];
  .condition == "C" and .for == "10m" and .labels.severity == "critical" and
  .labels.affected_service == "Runners" and
  .notification_settings.receiver == "Incidents" and
  .noDataState == "OK" and .execErrState == "KeepLast" and
  (.data[] | select(.refId == "C") | .model |
    .expression == "A" and .type == "threshold" and
    .conditions[0].evaluator == {params: [1800], type: "gt"}))' "${source}" >/dev/null

jq '.[0] as $rule | {groups: [{name: "Runners", interval: "1m", rules: [{
  alert: $rule.uid,
  expr: "(\($rule.data[] | select(.refId == "A") | .model.expr)) > 1800",
  for: $rule.for, labels: $rule.labels
}]}]}' "${source}" > "${temporary}/rules.json"

# The age gauge is the oldest dispatchable queued job per pool; it grows 60 s a
# minute while one waits. The dispatch counter counts polling-Pod requests by
# outcome; "served" is a runner taking a job.
jq -n --arg rules "${temporary}/rules.json" --arg uid "$(jq -r '.[0].uid' "${source}")" '
  def labels($fleet; $env): "cluster=\"tuist-production\",env=\"\($env)\",fleet=\"tuist-tuist-runner-pool-\($fleet)\"";
  def age($fleet; $env; $values): {series: "tuist_runners_queue_oldest_dispatchable_age_seconds{\(labels($fleet; $env))}", values: $values};
  def dispatch($fleet; $outcome; $values): {series: "tuist_runners_dispatch_request_count{\(labels($fleet; "production")),outcome=\"\($outcome)\"}", values: $values};
  def stalled($fleet): {exp_labels: {cluster: "tuist-production", env: "production", fleet: "tuist-tuist-runner-pool-\($fleet)", severity: "critical", affected_service: "Runners"}};
  {rule_files: [$rules], evaluation_interval: "1m", tests: [
    {name: "a pool that starts nothing while a job waits pages", interval: "1m",
     input_series: [
       age("linux-16vcpu-32gb"; "production"; "0+60x60"),
       dispatch("linux-16vcpu-32gb"; "served"; "7x60"),
       dispatch("linux-16vcpu-32gb"; "empty"; "0+20x60")],
     alert_rule_test: [
       {eval_time: "40m", alertname: $uid, exp_alerts: []},
       {eval_time: "42m", alertname: $uid, exp_alerts: [stalled("linux-16vcpu-32gb")]}]},
    {name: "a slow pool that still starts jobs does not page", interval: "1m",
     input_series: [
       age("macos-ber1-bundle-27"; "production"; "0+60x60"),
       dispatch("macos-ber1-bundle-27"; "served"; "0+0.2x60")],
     alert_rule_test: [{eval_time: "55m", alertname: $uid, exp_alerts: []}]},
    {name: "a pool with no dispatch requests at all pages", interval: "1m",
     input_series: [age("linux-2vcpu-8gb"; "production"; "0+60x60")],
     alert_rule_test: [{eval_time: "45m", alertname: $uid, exp_alerts: [stalled("linux-2vcpu-8gb")]}]},
    {name: "serves on a sibling pool do not hide a stall", interval: "1m",
     input_series: [
       age("linux-16vcpu-64gb"; "production"; "0+60x60"),
       dispatch("linux-4vcpu-16gb"; "served"; "0+3x60")],
     alert_rule_test: [{eval_time: "45m", alertname: $uid, exp_alerts: [stalled("linux-16vcpu-64gb")]}]},
    {name: "the pool pages once its last serve leaves the 30-minute window", interval: "1m",
     input_series: [
       age("linux-16vcpu-32gb"; "production"; "0+60x80"),
       dispatch("linux-16vcpu-32gb"; "served"; "0+1x20 20x60")],
     alert_rule_test: [
       {eval_time: "55m", alertname: $uid, exp_alerts: []},
       {eval_time: "62m", alertname: $uid, exp_alerts: [stalled("linux-16vcpu-32gb")]}]},
    {name: "a wait under 30 minutes does not page", interval: "1m",
     input_series: [age("linux-16vcpu-32gb"; "production"; "0+60x25 0x40")],
     alert_rule_test: [{eval_time: "60m", alertname: $uid, exp_alerts: []}]},
    {name: "staging does not page", interval: "1m",
     input_series: [age("linux-16vcpu-32gb"; "staging"; "0+60x60")],
     alert_rule_test: [{eval_time: "55m", alertname: $uid, exp_alerts: []}]}
  ]}' > "${temporary}/tests.json"
promtool check rules "${temporary}/rules.json"
promtool test rules "${temporary}/tests.json"
