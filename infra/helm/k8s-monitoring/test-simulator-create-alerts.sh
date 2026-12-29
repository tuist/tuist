#!/usr/bin/env bash
# Check the cloud simulator rules' shape. They read ClickHouse
# simulator_creates and simulator_restores, which promtool cannot run; alerts.md says how each was
# checked against production rows.
set -euo pipefail
directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source="${directory}/simulator-create-alert-rules.json"

jq -e '
  def query($ref): .data[] | select(.refId == $ref);
  def sql($ref): query($ref) | .model.rawSql;
  def condition: query("C") | .model;
  # A rule'"'"'s A and B count the same creates: only their SELECT differs.
  def same_population: [sql("A"), sql("B")] | map(sub("^SELECT platform, .* AS value FROM"; "FROM")) | unique | length == 1;
  def people: test("account_id (!= 0|NOT IN \\(0, 3\\))") and test("boot_source != .refill.");
  length == 4 and all(.[];
    .condition == "C" and .labels.severity == "warning" and .noDataState == "OK" and .execErrState == "Error" and
    ([.data[] | select(.refId != "C") | .datasourceUid] | unique == ["cg1vnyjs65blsc"])) and
  all(.[:3][];
    all(.data[] | select(.refId != "C"); .model.rawSql | test("FROM tuist.simulator_creates WHERE inserted_at > now\\(\\) - INTERVAL ") and test("GROUP BY platform$"))) and
  (.[0] | .uid == "sandboxes-simulator-creates-failing" and .for == "10m" and same_population and
    (condition | .type == "math" and .expression == "$A > 0.1 && $B >= 5") and
    (query("A") | .relativeTimeRange.from == 21600) and
    (sql("A") | people and test("INTERVAL 6 HOUR") and test("NOT probe") and test("outcome IN \\(.ready., .failed.\\)") and test("countIf\\(outcome = .failed.\\) / count\\(\\)"))) and
  (.[1] | .uid == "sandboxes-simulator-creates-fleet-busy" and .for == "0s" and
    (condition | .expression == "A" and .type == "threshold" and .conditions[0].evaluator == {params: [0], type: "gt"}) and
    (query("A") | .relativeTimeRange.from == 900) and
    (sql("A") | people and test("INTERVAL 15 MINUTE") and test("outcome = .refused. AND error_code IN \\(.fleet_busy., .no_node.\\)") and (test("probe") | not))) and
  (.[2] | .uid == "sandboxes-simulator-time-to-ready" and .for == "30m" and same_population and
    (condition | .type == "math" and .expression == "$A < 0.9 && $B >= 10") and
    # Only the time-to-ready target leaves out the tuist account (3).
    (sql("A") | people and test("account_id NOT IN \\(0, 3\\)") and test("INTERVAL 24 HOUR") and test("NOT probe") and test("simulator_limit"))) and
  (.[3] | .uid == "sandboxes-simulator-restores-refused" and .for == "0s" and
    (condition | .expression == "A" and .type == "threshold" and .conditions[0].evaluator == {params: [0], type: "gt"}) and
    (query("A") | .relativeTimeRange.from == 900) and
    (sql("A") | test("FROM tuist.simulator_restores WHERE inserted_at > now\\(\\) - INTERVAL 15 MINUTE AND outcome = .refused. AND error_code IN \\(.fleet_busy., .no_node.\\)"))) and
  all(.[0], .[1] | .data[] | select(.refId != "C"); .model.rawSql | test("account_id != 0 "))
' "${source}" >/dev/null
