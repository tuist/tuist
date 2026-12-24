"""Validate both snapshots before proposing a change to sign-up policy."""

import json
from pathlib import Path
import re
import sys


def load(directory):
    text = (directory / "domains.txt").read_bytes().decode("ascii").replace("\r\n", "\n")
    domains = text.removesuffix("\n").split("\n")
    if len(domains) < 90_000 or len(set(domains)) != len(domains):
        raise ValueError("Truncated or duplicate disposable domain list")
    if not all(re.fullmatch(r"[a-z0-9.-]+\.[a-z0-9-]+", name) for name in domains):
        raise ValueError("Unexpected disposable domain format")
    services = json.loads((directory / "mailservices.json").read_text())
    if not isinstance(services, dict) or len(services) < 250:
        raise ValueError("Unexpected or truncated mail service data")
    for service in services.values():
        hosts = service["hosts"]
        if not isinstance(hosts, list) or not all(isinstance(host, str) for host in hosts):
            raise ValueError("Invalid mail service hosts")
    if services["agentmail.to"]["hosts"] != ["agentmail.to"]:
        raise ValueError("Review changes to AgentMail hosts before updating")
    protected = {"gmail.com", "outlook.com", "hotmail.com", "icloud.com", "yahoo.com", "proton.me", "tuist.dev"}
    if protected.intersection(domains) or "mailinator.com" not in domains:
        raise ValueError("Unexpected classification of a known provider")
    return set(domains), services


current, services = load(Path("server/priv/signup"))
candidate, updated = load(Path(sys.argv[1]))
changes = len(current ^ candidate)
changed_services = sum(services.get(k) != updated.get(k) for k in services.keys() | updated.keys())
if changes > len(current) * 0.05 or changed_services > len(services) * 0.1:
    raise ValueError("Unusually large change; inspect the upstream data manually")
print(f"{changes} changed disposable domains, {changed_services} changed mail services")
