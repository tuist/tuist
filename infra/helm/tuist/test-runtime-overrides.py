#!/usr/bin/env python3
"""Offline checks that tuist-ops and MDM read their operator-owned overrides by key, never
with envFrom (the server's are pinned by test-server-overrides.py).

Whoever can write a ConfigMap in the namespace (the JIT write tier) must only
reach the listed switches, not set arbitrary variables such as operator grant
keys or ERL_AFLAGS.
"""

import json
import subprocess
import unittest
from pathlib import Path

CHART = Path(__file__).resolve().parent
OPS_CHART = CHART.parent / "tuist-ops"
MDM_CHART = CHART.parent / "mdm"


def render(chart, release, values, extra=()):
    command = ["helm", "template", release, str(chart)]
    for value in values:
        command.extend(["-f", str(chart / value)])
    command.extend(extra)
    result = subprocess.run(command, capture_output=True, text=True, check=True)
    docs = subprocess.run(["yq", "-o", "json", "-I", "0", "ea", "[.]", "-"], input=result.stdout,
                          capture_output=True, text=True, check=True).stdout
    return [doc for doc in json.loads(docs) if doc]


def container(docs, kind, name):
    for doc in docs:
        if doc.get("kind") == kind and doc["metadata"]["name"] == name:
            return doc["spec"]["template"]["spec"]["containers"][0]
    raise AssertionError(f"{kind} {name} not rendered")


def keyed_refs(env, configmap):
    return {
        item["name"]: item["valueFrom"]["configMapKeyRef"]
        for item in env
        if item.get("valueFrom", {}).get("configMapKeyRef", {}).get("name") == configmap
    }


class RuntimeOverridesTests(unittest.TestCase):
    def test_tuist_ops_reads_only_its_key(self):
        docs = render(OPS_CHART, "tuist-ops", ["values-managed-production.yaml"], ["--set", "image.tag=validation"])
        ops = container(docs, "Deployment", "tuist-ops")
        self.assertEqual([s for s in ops["envFrom"] if "configMapRef" in s], [])
        self.assertEqual(set(keyed_refs(ops["env"], "tuist-ops-overrides")), {"PROJECT_ACCESS_KEY_ID"})

    def test_scepserver_reads_only_the_lifetime(self):
        # scepserver takes SCEP_SIGN_SERVER_ATTRS and SCEP_CSR_VERIFIER_EXEC
        # from env too, so the override ConfigMap must never be an envFrom.
        docs = render(MDM_CHART, "mdm", ["values-production.yaml", "values-ci.yaml"])
        scep = container(docs, "Deployment", "mdm-scep")
        self.assertEqual(scep["envFrom"], [{"configMapRef": {"name": "mdm-scep-defaults"}}])
        refs = keyed_refs(scep["env"], "mdm-scep-overrides")
        self.assertEqual(refs, {"SCEP_CERT_VALID": {"name": "mdm-scep-overrides", "key": "SCEP_CERT_VALID", "optional": True}})


if __name__ == "__main__":
    unittest.main()
