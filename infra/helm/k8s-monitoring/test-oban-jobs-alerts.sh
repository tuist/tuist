#!/usr/bin/env bash
# Exercise the shipped oban_jobs metric expressions with promtool, not a second
# copy of their selectors. The Pulse SQL rule only gets its shape checked.
set -euo pipefail

directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
temporary="$(mktemp -d)"
trap 'rm -rf "${temporary}"' EXIT
source="${directory}/oban-jobs-alert-rules.json"

jq -e 'length == 3 and all(.[];
  .condition == "C" and .ruleGroup == "PostgreSQL oban_jobs" and .isPaused == false and
  .noDataState == "OK" and .execErrState == "KeepLast" and .labels.severity == "warning" and
  (.annotations.runbook_url | startswith("https://github.com/tuist/tuist/blob/main/infra/helm/k8s-monitoring/alerts.md#")) and
  (.data[] | select(.refId == "C") | .model | .expression == "A" and .type == "threshold"))
  and ([.[] | select(.data[0].datasourceUid == "pulse-sql")] | length == 1)' "${source}" >/dev/null

jq '{groups: [{name: "oban_jobs", interval: "1m", rules: map(select(.data[0].datasourceUid == "cg3i1jh2k1v5sb") | {
  alert: .uid,
  expr: ("(" + (.data[] | select(.refId == "A") | .model.expr) + ") > "
    + (.data[] | select(.refId == "C") | .model.conditions[0].evaluator.params[0] | tostring)),
  for: .for, labels: .labels
})}]}' "${source}" > "${temporary}/rules.json"

jq -n --arg rules "${temporary}/rules.json" '
  def encode: to_entries | map("\(.key)=\(.value | tojson)") | join(",");
  {cluster: "tuist-production", cnpg_instance: "tuist-tuist-pg-2", instance_role: "primary"} as $primary
  | ($primary + {cnpg_instance: "tuist-tuist-pg-1", instance_role: "replica"}) as $replica
  # Index bytes per minute, seq scans added per minute, on the primary and on a replica.
  | def series($bytes; $scans; $replica_bytes; $replica_scans): [
      {series: "cnpg_tuist_oban_jobs_args_index_bytes{\($primary | encode)}", values: $bytes},
      {series: "cnpg_tuist_oban_jobs_seq_scan{\($primary | encode)}", values: $scans},
      {series: "cnpg_tuist_oban_jobs_args_index_bytes{\($replica | encode)}", values: $replica_bytes},
      {series: "cnpg_tuist_oban_jobs_seq_scan{\($replica | encode)}", values: $replica_scans}
    ];
  [
    # name, primary bytes, primary scans, replica bytes, replica scans, firing at 40m
    ["healthy", "7e7+0x50", "0+30x50", "7e7+0x50", "0+0x50", []],
    ["index_at_threshold", "1e9+0x50", "0+0x50", "7e7+0x50", "0+0x50", []],
    ["index_large", "2e10+0x50", "0+0x50", "7e7+0x50", "0+0x50", ["oban-jobs-args-index-large"]],
    # 15 scans a second, as on 2026-12-16.
    ["seq_scan_flip", "7e7+0x50", "0+900x50", "7e7+0x50", "0+0x50", ["oban-jobs-seq-scans"]],
    # Only the primary counts: a stale replica says nothing about live traffic.
    ["replica_only", "7e7+0x50", "0+0x50", "2e10+0x50", "0+900x50", []]
  ]
  | map(. as [$name, $b, $s, $rb, $rs, $firing] | {
      name: $name, interval: "1m",
      input_series: series($b; $s; $rb; $rs),
      alert_rule_test: (
        [("oban-jobs-args-index-large", "oban-jobs-seq-scans") as $uid | {
          eval_time: "40m", alertname: $uid,
          exp_alerts: (if ($firing | index($uid)) != null
            then [{exp_labels: {cluster: "tuist-production", severity: "warning"}}] else [] end)
        }]
        # The index rule waits 30m and the scan rule 5m before firing.
        + [{eval_time: "25m", alertname: "oban-jobs-args-index-large", exp_alerts: []},
           {eval_time: "4m", alertname: "oban-jobs-seq-scans", exp_alerts: []}])
    })
  | {rule_files: [$rules], evaluation_interval: "1m", tests: .}
' > "${temporary}/tests.json"

promtool check rules "${temporary}/rules.json"
promtool test rules "${temporary}/tests.json"
