#!/usr/bin/env python3
"""Check the nginx worker-crash rule against real nginx log-line shapes.

The master logs `[alert] <pid>#<tid>: worker process <pid> exited on signal <n>`
to the error log, which ingress-nginx writes to the container's stderr. The rule
must count those lines per service and signal, and ignore access lines whose
client-chosen path or user agent carries the same words, normal worker exits,
other clusters and lines outside the window. Pulse evaluates the expression with
Rust's regex crate; the pattern uses only syntax Python's `re` reads the same way.
"""

import json
import re
import sqlite3
from pathlib import Path

directory = Path(__file__).resolve().parent
[rule] = json.loads((directory / "ingress-nginx-worker-crash-alert-rules.json").read_text())
assert rule["uid"] == "nginx-worker-process-crashed"
assert rule["data"][0]["datasourceUid"] == "pulse-sql"
assert rule["condition"] == "B" and rule["data"][1]["model"]["expression"] == "$A > 0"
assert "notification_settings" not in rule, "must route through the policy tree"
assert rule["noDataState"] == "OK" and rule["isPaused"] is False

sql = rule["data"][0]["model"]["rawSql"]
assert "'tuist-production'" in sql


def run(rows):
    """Evaluate the query in SQLite, with DataFusion's functions mapped."""
    q = re.sub(r"regexp_match\(body, '((?:[^']|'')*)'\)\[1\]", r"rx(body, '\1')", sql)
    q = re.sub(r"json_get_string\(resource_attributes, '(\w+)'\)", r"json_extract(resource_attributes, '$.\1')", q)
    q = re.sub(r"now\(\) - INTERVAL '(\d+) minutes'", r"datetime('now', '-\1 minutes')", q)
    assert "regexp_" not in q and "INTERVAL" not in q, q
    db = sqlite3.connect(":memory:")
    db.create_function("rx", 2, lambda body, pattern: (m := re.search(pattern, body)) and m.group(1))
    db.execute("CREATE TABLE opentelemetry_logs (timestamp TEXT, resource_attributes TEXT, body TEXT)")
    for age, cluster, service, body in rows:
        db.execute("INSERT INTO opentelemetry_logs VALUES (datetime('now', ?), ?, ?)", (
            f"-{age} minutes", json.dumps({"cluster": cluster, "service_name": service}), body))
    return {(s, sig): n for s, sig, n in db.execute(q).fetchall()}


def crash(pid, signal, core=" (core dumped)"):
    return f"2026/12/13 10:06:51 [alert] 31#31: worker process {pid} exited on signal {signal}{core}"


def access(path, user_agent):
    return (f'104.23.109.14 - - [13/Dec/2026:10:06:51 +0000] "GET {path} HTTP/2.0" 404 69 "-" '
            f'"{user_agent}" 191 0.004 [tuist-tuist-tuist-server-80] [] 192.168.60.41:8080 69 0.004 404 889FD030')


prod = "tuist-production"
rows = [
    (1, prod, "ingress-nginx", crash(4012, 11)),
    (2, prod, "ingress-nginx", crash(4013, 11)),
    (3, prod, "ingress-nginx", crash(4014, 9, core="")),
    (1, prod, "kura-eu-central-ingress-nginx", crash(77, 6)),
    # Graceful reloads exit with a code, not a signal.
    (1, prod, "ingress-nginx", "2026/12/13 10:06:51 [notice] 31#31: worker process 4015 exited with code 0"),
    # Client-chosen text in access lines must not fire the rule.
    (1, prod, "ingress-nginx", access("/x", crash(1, 11))),
    (1, prod, "ingress-nginx", access("/worker%20process%201%20exited%20on%20signal%2011", "curl/8")),
    (1, prod, "tuist", "17:06:51.388 request_id=" + crash(5, 11) + " [info] Request completed"),
    # Outside the window or the cluster.
    (20, prod, "ingress-nginx", crash(4016, 11)),
    (1, "tuist-staging", "ingress-nginx", crash(4017, 11)),
]
got = run(rows)
want = {("ingress-nginx", "11"): 2, ("ingress-nginx", "9"): 1, ("kura-eu-central-ingress-nginx", "6"): 1}
assert got == want, got

print("nginx worker crash alert: checks passed")
