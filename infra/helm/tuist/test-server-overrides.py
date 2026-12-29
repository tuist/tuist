#!/usr/bin/env python3
"""The operator-owned `<release>-server-overrides` ConfigMap and Secret reach
the server only through the keys the chart names, so a key nobody reviewed
(an extra S3 CA, a database URL) cannot be slipped in there and outlive every
deploy unreported.
"""

import json
import subprocess
import unittest
from pathlib import Path

CHART = Path(__file__).resolve().parent
OVERRIDES = "tuist-tuist-server-overrides"
# Keep in step with the switches Tuist.RuntimeOverrides reports and the ones
# server/docs/signature-algorithms.md documents.
CONFIG_MAP_KEYS = {"TUIST_INTERNAL_TLS_CAP", "TUIST_SHARD_STORAGE_PRIVATE_TLS", "TUIST_OPERATOR_GRANT_ALGORITHMS"}
SECRET_KEYS = {"TUIST_OPERATOR_GRANT_ADDITIONAL_PUBLIC_KEYS"}


def server_container(values):
    command = ["helm", "template", "tuist", str(CHART), "-n", "tuist"]
    for value in (*values, "values-ci.yaml"):
        command.extend(["-f", str(CHART / value)])
    manifest = subprocess.run(command, check=True, capture_output=True, text=True).stdout
    documents = json.loads(subprocess.run(["yq", "ea", "-o=json", "[.]", "-"], input=manifest, check=True,
                                          capture_output=True, text=True).stdout)
    [deployment] = [d for d in documents if d and d["kind"] == "Deployment"
                    and d["metadata"]["name"] == "tuist-tuist-server"]
    [container] = [c for c in deployment["spec"]["template"]["spec"]["containers"] if c["name"] == "server"]
    return container


def override_keys(container):
    """Env name -> (source kind, key, optional) for every entry read from the overrides."""
    found = {}
    for entry in container.get("env", []):
        for kind in ("configMapKeyRef", "secretKeyRef"):
            ref = entry.get("valueFrom", {}).get(kind)
            if ref and ref["name"] == OVERRIDES:
                found[entry["name"]] = (kind, ref["key"], ref.get("optional"))
    return found


class ServerOverridesTests(unittest.TestCase):
    def test_managed_servers_read_only_the_named_keys(self):
        for env in ("staging", "canary", "production"):
            with self.subTest(env=env):
                container = server_container(["values-managed-common.yaml", f"values-managed-{env}.yaml"])
                whole = [ref for ref in container.get("envFrom", [])
                         if OVERRIDES in (ref.get("configMapRef", {}).get("name"), ref.get("secretRef", {}).get("name"))]
                self.assertEqual(whole, [], "the whole overrides object reaches the server through envFrom")

                expected = {key: ("configMapKeyRef", key, True) for key in CONFIG_MAP_KEYS}
                expected |= {key: ("secretKeyRef", key, True) for key in SECRET_KEYS}
                # Rendered with the Pulse client TLS env only while that client uses TLS.
                if any(e["name"] == "TUIST_PULSE_CA_CERT_PEM" for e in container.get("env", [])):
                    expected["TUIST_PULSE_TLS_OVERRIDE"] = ("configMapKeyRef", "TUIST_PULSE_TLS_OVERRIDE", True)
                self.assertEqual(override_keys(container), expected)

    def test_self_hosted_servers_never_read_the_overrides(self):
        container = server_container(["values-self-hosted-ci.yaml"])
        self.assertEqual(override_keys(container), {})
        self.assertNotIn(OVERRIDES, json.dumps(container.get("envFrom", [])))


if __name__ == "__main__":
    unittest.main()
