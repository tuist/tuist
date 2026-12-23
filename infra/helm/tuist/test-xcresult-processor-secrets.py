#!/usr/bin/env python3
"""The xcresult processor parses customer uploads, so it gets only the secrets it reads."""

import json
import subprocess
import unittest
from pathlib import Path

CHART = Path(__file__).resolve().parent
PREFIX = "tuist-tuist-"
OWN_SECRET = PREFIX + "xcresult-processor-external-secrets"
SERVER_SECRET = PREFIX + "server-config-external-secrets"

# Adding a name to either list puts that secret within reach of a bug in the
# parsing of untrusted archives.
REQUIRED = {"TUIST_SENTRY_DSN", "TUIST_SECRET_KEY_ENCRYPTION_KEYS"}
OPTIONAL = {"TUIST_SECRET_KEY_ENCRYPTION", "TUIST_SENTRY_PULSE_PUBLIC_DSN"}
# The 1Password items and fields those are made of.
SOURCES = {
    "TUIST_SENTRY_DSN": {"SENTRY/dsn", "SENTRY/dsn_atlas"},
    "TUIST_SECRET_KEY_ENCRYPTION_KEYS": {"SECRET_KEYS/encryption_keys"},
    "TUIST_SECRET_KEY_ENCRYPTION": {"SECRET_KEYS/encryption"},
    "sentry_pulse_public_token": {"PULSE_SENTRY_XCRESULT/token"},
}
KEY_REFS = {
    "DATABASE_URL": "processor-external-secrets/xcresult-processor-database-url",
    "TAILSCALE_AUTH_KEY": "capi-scaleway-applesilicon-tailscale/auth-key",
    "TUIST_CLICKHOUSE_CA_CERT_PEM": "clickhouse-credentials/ca.crt",
    "TUIST_CLICKHOUSE_URL": "clickhouse-credentials/url-tailnet-tls",
    "TUIST_LICENSE": "server-external-secrets/server-license-certificate-base64",
    "TUIST_LICENSE_CERTIFICATE_BASE64": "server-external-secrets/server-license-certificate-base64",
    "TUIST_S3_ACCESS_KEY_ID": "object-storage-external-secrets/object-storage-access-key",
    "TUIST_S3_SECRET_ACCESS_KEY": "object-storage-external-secrets/object-storage-secret-key",
}


def render(chart, environment, *settings):
    command = ["helm", "template", "tuist", str(chart)]
    for values in ("values-managed-common.yaml", f"values-managed-{environment}.yaml", "values-ci.yaml"):
        command.extend(["-f", str(CHART / values)])
    for setting in settings:
        command.extend(["--set", setting])
    manifests = subprocess.run(command, check=True, capture_output=True, text=True).stdout
    documents = subprocess.run(["yq", "ea", "-o=json", "[.]", "-"], input=manifests,
                               check=True, capture_output=True, text=True).stdout
    return {(d["kind"], d["metadata"]["name"]): d for d in json.loads(documents) if d}


class XcresultProcessorSecretsTests(unittest.TestCase):
    def check(self, environment, *settings):
        release = render(CHART, environment, *settings)
        processor = render(CHART.parent / "xcresult-processor", environment, "tuistRelease=tuist", *settings)
        spec = release["ExternalSecret", OWN_SECRET]["spec"]
        self.assertNotIn("dataFrom", spec)
        self.assertEqual(set(spec["target"]["template"]), {"engineVersion", "data"})
        for entry in spec["data"]:
            self.assertIn(entry["remoteRef"]["key"], SOURCES.get(entry["secretKey"], set()), entry["secretKey"])
        synced = set(spec["target"]["template"]["data"])
        self.assertLessEqual(REQUIRED, synced)
        self.assertLessEqual(synced, REQUIRED | OPTIONAL)

        pod = processor["Deployment", PREFIX + "xcresult-processor"]["spec"]["template"]["spec"]
        [container] = pod["containers"]
        self.assertEqual(container["envFrom"], [{"secretRef": {"name": OWN_SECRET}}])
        self.assertNotIn("volumes", pod)

        env = {entry["name"]: entry for entry in container["env"]}
        refs = {name: entry["valueFrom"]["secretKeyRef"] for name, entry in env.items()
                if "secretKeyRef" in entry.get("valueFrom", {})}
        self.assertEqual({name: f"{ref['name'].removeprefix(PREFIX)}/{ref['key']}" for name, ref in refs.items()},
                         KEY_REFS)
        server = set(release["ExternalSecret", SERVER_SECRET]["spec"]["target"]["template"]["data"])
        self.assertEqual(server & set(env), set(), "a server secret is set as a plain value")

    def test_managed_processors_receive_only_the_allowed_secrets(self):
        for environment in ("staging", "canary", "production"):
            with self.subTest(environment=environment):
                self.check(environment)

    def test_the_legacy_encryption_key_can_be_restored(self):
        self.check("production", "server.config.encryptionKeys.legacyKey=true")


if __name__ == "__main__":
    unittest.main()
