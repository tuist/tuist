#!/usr/bin/env python3
"""Keeps kura-egress-fence within Cilium's per-endpoint policy map (TUIST-X8-06).

Cilium stores a port range as longest-prefix-match port prefixes, once per
protocol (a rule without one expands to TCP, UDP and SCTP) and once per
destination identity. Every KuraInstance is its own identity, so a rule whose
destinations include Kura pods costs its port entries once per instance. On
2026-12-12 an "every port but 7443" rule cost 81 entries per instance; at 235
instances the map passed bpf-policy-map-max (16384), and every Kura pod started
afterwards came up with an empty map and dropped all traffic while Cilium
reported it ready.

This renders the fence for each environment, estimates what its rules cost a
Kura endpoint at PLANNED_INSTANCES, and fails above half the map, leaving room
for the per-instance ingress policies and the rest of the cluster.

Run after `helm dependency update infra/helm/platform`. Needs helm and yq.
"""

import json
import subprocess
import sys
from pathlib import Path

CHART = Path(__file__).resolve().parent
MAP_MAX = 16384
BUDGET = MAP_MAX // 2
PLANNED_INSTANCES = 2000
# A port rule aimed at a few non-Kura pods (the OTLP receiver, Pulse) matches
# a handful of identities; a whole-identity deny across namespaces matches every
# pod identity outside the allowed ones, which grows with the cluster.
FEW_IDENTITIES = 20
PLANNED_OTHER_IDENTITIES = 2000
ENVIRONMENTS = ["values-tuist-staging.yaml", "values-tuist-canary.yaml", "values-tuist.yaml"]


def prefixes(low, high):
    """How many port prefixes Cilium needs for [low, high]."""
    count = 0
    while low <= high:
        size = 1
        while low % (size * 2) == 0 and low + size * 2 - 1 <= high:
            size *= 2
        count += 1
        low += size
    return count


def port_entries(to_ports):
    """Map entries one destination identity costs for a rule's toPorts."""
    if not to_ports:
        return 1
    total = 0
    for block in to_ports:
        for port in block.get("ports", []):
            low = int(port["port"])
            high = int(port.get("endPort") or low)
            protocols = 1 if port.get("protocol") not in (None, "ANY") else 3
            total += prefixes(low, high) * protocols
    return total


def label(key):
    return key.removeprefix("k8s:")


def selects(selector, pod):
    for key, value in (selector.get("matchLabels") or {}).items():
        if pod.get(label(key)) != value:
            return False
    for expression in selector.get("matchExpressions") or []:
        value = pod.get(label(expression["key"]))
        operator = expression["operator"]
        values = expression.get("values") or []
        if operator == "In" and value not in values:
            return False
        if operator == "NotIn" and value in values:
            return False
        if operator == "Exists" and value is None:
            return False
        if operator == "DoesNotExist" and value is not None:
            return False
    return True


def kura_pod(namespace):
    return {
        "io.kubernetes.pod.namespace": namespace,
        "app.kubernetes.io/name": "kura",
        "app.kubernetes.io/instance": "kura-acme-eu-west-1",
        "app.kubernetes.io/managed-by": "kura-controller",
        "tuist.dev/account": "acme",
        "tuist.dev/region": "eu-west",
    }


def cost(policy):
    """Estimated entries the fence's rules cost one Kura endpoint."""
    namespaces = [
        value
        for expression in policy["spec"]["endpointSelector"].get("matchExpressions", [])
        if label(expression["key"]) == "io.kubernetes.pod.namespace"
        for value in expression.get("values", [])
    ]
    pods = [kura_pod(namespace) for namespace in namespaces]
    total = 0
    for direction in ("egressDeny", "egress"):
        for rule in policy["spec"].get(direction) or []:
            entries = port_entries(rule.get("toPorts"))
            selectors = rule.get("toEndpoints") or []
            per_kura = any(selects(selector, pod) for selector in selectors for pod in pods)
            if per_kura:
                identities = PLANNED_INSTANCES
            elif selectors and not rule.get("toPorts"):
                identities = PLANNED_OTHER_IDENTITIES
            else:
                identities = FEW_IDENTITIES
            total += entries * identities
    return total


def render(values):
    rendered = subprocess.run(
        [
            "helm", "template", "platform", str(CHART), "--namespace", "platform",
            "-f", str(CHART / "values-hetzner.yaml"), "-f", str(CHART / values),
            "--set", "kuraEgressFence.enabled=true",
            "--show-only", "templates/kura-egress-fence.yaml",
        ],
        check=True, capture_output=True, text=True,
    ).stdout
    return json.loads(
        subprocess.run(["yq", "-o", "json"], input=rendered, check=True, capture_output=True, text=True).stdout
    )


def main():
    # The rule that broke production must fail this check.
    broken = {"spec": {
        "endpointSelector": {"matchExpressions": [
            {"key": "k8s:io.kubernetes.pod.namespace", "operator": "In", "values": ["kura"]}]},
        "egressDeny": [{
            "toEndpoints": [{"matchExpressions": [
                {"key": "k8s:io.kubernetes.pod.namespace", "operator": "In", "values": ["kura"]},
                {"key": "k8s:app.kubernetes.io/name", "operator": "In", "values": ["kura"]}]}],
            "toPorts": [{"ports": [{"port": "1", "endPort": 7442}, {"port": "7444", "endPort": 65535}]}],
        }],
    }}
    assert port_entries(broken["spec"]["egressDeny"][0]["toPorts"]) == 81
    assert cost(broken) > BUDGET

    failed = False
    for values in ENVIRONMENTS:
        estimate = cost(render(values))
        status = "ok" if estimate <= BUDGET else "OVER BUDGET"
        print(f"{values}: ~{estimate} policy-map entries per Kura endpoint at {PLANNED_INSTANCES} instances "
              f"(budget {BUDGET} of {MAP_MAX}): {status}")
        failed |= estimate > BUDGET
    if failed:
        print("A rule whose destinations include Kura pods must not use port ranges: it costs its port "
              "prefixes once per KuraInstance. See templates/kura-egress-fence.yaml.", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
