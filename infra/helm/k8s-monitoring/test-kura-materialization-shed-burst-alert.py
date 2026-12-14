#!/usr/bin/env python3
"""Run the shipped Kura remote-execution read shed burst expression through promtool.

Counters advance every minute for three hours. The expression is checked at
2h, where each [1h] increase is exactly 60 per-minute increments.
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile

DIRECTORY = Path(__file__).resolve().parent
[rule] = json.loads((DIRECTORY / "kura-materialization-shed-burst-alert-rules.json").read_text())

condition = next(d for d in rule["data"] if d["refId"] == rule["condition"])["model"]
assert condition["type"] == "threshold" and condition["expression"] == "A"
assert condition["conditions"][0]["evaluator"] == {"params": [1000], "type": "gt"}
assert rule["notification_settings"] is None
assert rule["labels"] == {"severity": "warning"}
assert rule["ruleGroup"] == "Cache" and rule["isPaused"] is False
assert rule["noDataState"] == "OK"
query = next(d for d in rule["data"] if d["refId"] == "A")
assert query["datasourceUid"] == "cg3i1jh2k1v5sb"  # production Pulse
assert query["relativeTimeRange"]["from"] >= 3600
expr = query["model"]["expr"]

STEPS = 3 * 60
PER_HOUR = 60

# pod -> (kind, per-minute increment, fires)
CASES = {
    # Pinterest us-east on 2026-11-24: 14,945 in one hour.
    "kura-pinterest-us-east-1-1": ("reapi_materialization", 250, True),
    # n26 us-east on 2026-11-24: 58 in its worst hour, 57 that day.
    "kura-n26-us-east-1-1": ("reapi_materialization", 1, False),
    # Pinterest's quiet pod on 2026-11-17: 217 in an hour.
    "kura-pinterest-us-east-1-0": ("reapi_materialization", 4, False),
    # Boundary: 960 an hour stays quiet, 1,020 fires.
    "kura-under-eu-west-1-0": ("reapi_materialization", 16, False),
    "kura-over-eu-west-1-0": ("reapi_materialization", 17, True),
    # Other kinds are never counted, however many.
    "kura-budget-eu-west-1-0": ("reapi_request_budget", 500, False),
    "kura-writes-eu-west-1-0": ("reapi_write_decode", 500, False),
}

series = []
for pod, (kind, increment, _) in CASES.items():
    labels = f'cluster="tuist-production",pod="{pod}"'
    series.append({"series": f'kura_capacity_sheds_total_total{{{labels},kind="{kind}"}}',
                   "values": f"0+{increment}x{STEPS}"})
    region = pod.split("-")[-3] + "-" + pod.split("-")[-2]
    series.append({"series": f'kura_node_geo_info{{{labels},region="{region}",tenant_id="t"}}',
                   "values": f"1x{STEPS}"})
# A staging burst is out of scope: it has no production geo series to join.
series.append({"series": 'kura_capacity_sheds_total_total{cluster="tuist-staging",pod="kura-s-eu-west-1-0",kind="reapi_materialization"}',
               "values": f"0+500x{STEPS}"})
series.append({"series": 'kura_node_geo_info{cluster="tuist-staging",pod="kura-s-eu-west-1-0",region="eu-west",tenant_id="t"}',
               "values": f"1x{STEPS}"})


def region_of(pod):
    parts = pod.split("-")
    return f"{parts[-3]}-{parts[-2]}"


fired = [pod for pod, (_, _, fires) in CASES.items() if fires]
tests = {
    "rule_files": ["rules.json"],
    "evaluation_interval": "1m",
    "tests": [{
        "interval": "1m",
        "input_series": series,
        "promql_expr_test": [{"expr": f"({expr}) > 1000", "eval_time": "2h", "exp_samples": [
            {"labels": f'{{cluster="tuist-production",pod="{pod}",region="{region_of(pod)}"}}',
             "value": CASES[pod][1] * PER_HOUR}
            for pod in fired
        ]}],
        "alert_rule_test": [{"eval_time": "2h", "alertname": rule["uid"], "exp_alerts": [
            {"exp_labels": {"cluster": "tuist-production", "pod": pod, "region": region_of(pod),
                            "severity": "warning"}}
            for pod in fired
        ]}],
    }],
}
rules = {"groups": [{"name": rule["ruleGroup"], "interval": "1m", "rules": [
    {"alert": rule["uid"], "expr": f"({expr}) > 1000", "for": rule["for"], "labels": rule["labels"]},
]}]}

with tempfile.TemporaryDirectory() as temporary:
    temporary = Path(temporary)
    (temporary / "rules.json").write_text(json.dumps(rules))
    (temporary / "tests.json").write_text(json.dumps(tests))
    promtool = os.environ.get("PROMTOOL", "promtool")
    subprocess.run([promtool, "check", "rules", "rules.json"], cwd=temporary, check=True)
    subprocess.run([promtool, "test", "rules", "tests.json"], cwd=temporary, check=True)
print(f"shed-burst rule fires on {', '.join(fired)} and nothing else")
