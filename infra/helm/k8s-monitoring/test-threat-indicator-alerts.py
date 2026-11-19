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

indicator, = patterns("threat-indicator-observed")
line = ("17:06:51.388 request_id=a8800d client_address=74.211.97.67 threat_indicator=user_agent:pentest_label "
        "method=GET request_path=/ [warning] threat indicator observed")
assert re.search(indicator, line).group(1) == "user_agent:pentest_label"
assert "LIKE '%threat indicator observed%'" in rules["threat-indicator-observed"]["data"][0]["model"]["rawSql"]

address, principal, outcome = patterns("threat-indicator-sign-in-username-spray")
line = ("16:38:55.382 request_id=a867fd client_address=103.242.199.65 auth_outcome=invalid_credentials "
        "auth_principal=0a1b2c3d4e5f6071 [info] authentication attempt")
assert re.search(address, line).group(1) == "103.242.199.65"
assert re.search(principal, line).group(1) == "0a1b2c3d4e5f6071"
assert re.search(outcome, line).group(1) == "invalid_credentials"
# auth_principal must not capture request_id's hex.
assert re.search(principal, "request_id=abc123 auth_outcome=success [info] authentication attempt") is None

print(f"threat indicator alerts: {len(cases) + 6} checks passed")
