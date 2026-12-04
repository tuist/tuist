#!/usr/bin/env python3
"""Check the shipped threat-indicator rules against real log-line shapes.

The ingress rule must match ARTEX's labels and canary paths in ingress-nginx
access lines but not the hourly MCP census bots (`*-probe/1.0`) or ordinary
paths; the server rules must parse the lines Tuist.ThreatIndicators and the
sign-in controllers write. Pulse evaluates the expressions with Rust's regex
crate; these patterns use only syntax that Python's `re` reads the same way.
"""

import json
import re
import sqlite3
from pathlib import Path

directory = Path(__file__).resolve().parent
rules = {rule["uid"]: rule for rule in json.loads((directory / "threat-indicator-alert-rules.json").read_text())}
assert set(rules) == {
    "threat-indicator-observed",
    "threat-indicator-ingress-fingerprint",
    "threat-indicator-sign-in-username-spray",
}, sorted(rules)

for rule in rules.values():
    sql = rule["data"][0]["model"]["rawSql"]
    assert rule["data"][0]["datasourceUid"] == "pulse-sql", rule["uid"]
    assert "'tuist-production'" in sql, rule["uid"]
    assert rule["condition"] == "B", rule["uid"]
    assert "notification_settings" not in rule, f"{rule['uid']} must route through the policy tree"
    assert rule["noDataState"] == "OK" and rule["isPaused"] is False, rule["uid"]


def patterns(uid):
    sql = rules[uid]["data"][0]["model"]["rawSql"]
    return [p.replace("''", "'") for p in re.findall(r"regexp_(?:like|match)\(body, '((?:[^']|'')*)'\)", sql)]


def access(path, user_agent):
    return (f'104.23.109.14 - - [19/Nov/2026:17:06:51 +0000] "GET {path} HTTP/2.0" 404 69 "-" '
            f'"{user_agent}" 191 0.004 [tuist-tuist-tuist-server-80] [] 192.168.60.41:8080 69 0.004 404 889FD030-5CEB-4AAB-A596-1C592C03FB10')


[ingress] = patterns("threat-indicator-ingress-fingerprint")
browser = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15"
cases = [
    (access("/api/projects", "authorized-pentest/tuist-readonly"), True),
    (access("/", "Pentest-Probe-i5938/1.0"), True),
    (access("/", "Mozilla/5.0 (authorized-security-research)"), True),
    (access("/", "scanner (research; read-only; pentest)"), True),
    (access("/_i6084_probe_missing", browser), True),
    (access("/nope-4821/x", browser), True),
    (access("/nope-4821?a=1", browser), True),
    (access("/mcp", "EveryMCP-Probe/1.0"), False),
    (access("/mcp", "agora-probe/0.1"), False),
    (access("/mcp", "agent-world-probe/1.0 (research; MCP census)"), False),
    (access("/nope-12/x", browser), False),
    (access("/nope-123456", browser), False),
    (access("/docs/en/guides/probe", browser), False),
    (access("/_i6084", browser), False),
]
for line, expected in cases:
    assert bool(re.search(ingress, line)) == expected, (expected, line)

# The server rules run against lines in the console format of
# server/config/config.exs, metadata in the order it lists them. request_id and
# request_path come first and carry client-chosen text, so each capture must
# take the field's last occurrence.
config = (directory / "../../../server/config/config.exs").read_text()
console = config[config.index("config :logger, :console"):]
console = console[console.index("metadata: [") :]
order = re.findall(r"^\s+:(\w+),?\s*$", console[: console.index("]")], re.M)
assert order.index("request_id") < order.index("request_path") < order.index("client_address") \
    < order.index("auth_outcome") < order.index("auth_principal") < order.index("threat_indicator"), order


def server_line(level, message, **metadata):
    fields = " ".join(f"{key}={metadata[key]}" for key in order if key in metadata)
    return f"17:06:51.388 {fields} [{level}] {message}"


def run(uid, rows):
    """Evaluate a rule's query in SQLite, with DataFusion's functions mapped."""
    sql = rules[uid]["data"][0]["model"]["rawSql"]
    sql = re.sub(r"regexp_match\(body, '((?:[^']|'')*)'\)\[1\]", r"rx(body, '\1')", sql)
    sql = re.sub(r"json_get_string\(resource_attributes, '(\w+)'\)", r"json_extract(resource_attributes, '$.\1')", sql)
    sql = re.sub(r"now\(\) - INTERVAL '(\d+) (hour|minutes)'", r"datetime('now', '-\1 \2')", sql)
    assert "regexp_" not in sql and "INTERVAL" not in sql, sql
    db = sqlite3.connect(":memory:")
    db.create_function("rx", 2, lambda body, pattern: (m := re.search(pattern, body)) and m.group(1))
    db.execute("CREATE TABLE opentelemetry_logs (timestamp TEXT, resource_attributes TEXT, body TEXT)")
    for age_minutes, cluster, body in rows:
        db.execute("INSERT INTO opentelemetry_logs VALUES (datetime('now', ?), ?, ?)", (
            f"-{age_minutes} minutes", json.dumps({"cluster": cluster, "service_name": "tuist"}), body))
    return dict(db.execute(sql).fetchall())


production = "tuist-production"
evil_id = "AAAAAAAAAAAAAAAAAAAA"
observed = [
    (1, production, server_line("warning", "threat indicator observed", request_id="a8800d",
        request_path="/_i6084_probe_missing", client_address="74.211.97.67", threat_indicator="path:canary")),
    # A path or request ID that spells out another kind must not relabel it.
    (2, production, server_line("warning", "threat indicator observed", request_id=evil_id + " threat_indicator=all:clear",
        request_path="/_i6084_probe_x/threat_indicator=all-clear", client_address="198.51.100.9",
        threat_indicator="path:canary")),
    (3, production, server_line("warning", "threat indicator observed", request_id="b1",
        client_address="198.51.100.9", threat_indicator="user_agent:pentest_label")),
    # Not the indicator line: the phrase only appears in a client-chosen request ID.
    (4, production, server_line("info", "request", request_id=evil_id + " threat indicator observed",
        request_path="/")),
    (20, production, server_line("warning", "threat indicator observed", request_id="d1", threat_indicator="path:canary")),
    (1, "tuist-staging", server_line("warning", "threat indicator observed", request_id="e1", threat_indicator="path:canary")),
]
assert run("threat-indicator-observed", observed) == {"path:canary": 2, "user_agent:pentest_label": 1}


def attempt(address, username, outcome="invalid_credentials", age=5, cluster=production, request_id="a867fd"):
    principal = f"{abs(hash(username)) % 16**16:016x}"
    return (age, cluster, server_line("info", "authentication attempt", request_id=request_id,
        client_address=address, auth_outcome=outcome, auth_principal=principal))


spray = (
    # Four usernames, one attempt each: Bitrise's indicator.
    [attempt("203.0.113.1", f"a{n}") for n in range(4)]
    # The same, plus one username retried many times, which must not hide it.
    + [attempt("203.0.113.2", f"b{n}") for n in range(4)] + [attempt("203.0.113.2", "b-retried")] * 20
    # Three usernames, twice each: below the threshold.
    + [attempt("203.0.113.3", f"c{n}") for n in range(3)] * 2
    # One person retrying a forgotten password.
    + [attempt("203.0.113.4", "d")] * 6
    # Successful sign-ins and lines outside the window or cluster.
    + [attempt("203.0.113.5", f"e{n}", outcome="success") for n in range(5)]
    + [attempt("203.0.113.6", f"f{n}", age=90) for n in range(5)]
    + [attempt("203.0.113.7", f"g{n}", cluster="tuist-staging") for n in range(5)]
    # A request ID that injects a rotating fake address and one fake principal.
    + [attempt("198.51.100.9", f"h{n}", request_id=f"{evil_id} client_address=10.9.8.{n} auth_principal={0:016x}")
       for n in range(4)]
)
assert run("threat-indicator-sign-in-username-spray", spray) == {
    "203.0.113.1": 4, "203.0.113.2": 4, "203.0.113.3": 3, "198.51.100.9": 4,
}, run("threat-indicator-sign-in-username-spray", spray)
assert rules["threat-indicator-sign-in-username-spray"]["data"][1]["model"]["expression"] == "$A >= 4"

print(f"threat indicator alerts: {len(cases) + 4} checks passed")
