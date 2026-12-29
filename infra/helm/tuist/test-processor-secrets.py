#!/usr/bin/env python3
"""The processors parse customer uploads, so each gets only the secrets it reads."""

import json
import subprocess
import unittest
from pathlib import Path

CHART = Path(__file__).resolve().parent
PREFIX = "tuist-tuist-"
SERVER_SECRET = PREFIX + "server-config-external-secrets"

# Adding a name to any of these puts that secret within reach of a bug in the
# parsing of untrusted archives.
REQUIRED = {"TUIST_SENTRY_DSN", "TUIST_SECRET_KEY_ENCRYPTION_KEYS"}
OPTIONAL = {
    "xcresult-processor": {"TUIST_SECRET_KEY_ENCRYPTION", "TUIST_SENTRY_PULSE_PUBLIC_DSN"},
    "processor": {"TUIST_SECRET_KEY_ENCRYPTION", "TUIST_SENTRY_PULSE_DSN"},
}
# The 1Password items and fields those are made of.
SOURCES = {
    "TUIST_SENTRY_DSN": {"SENTRY/dsn", "SENTRY/dsn_atlas"},
    "TUIST_SECRET_KEY_ENCRYPTION_KEYS": {"SECRET_KEYS/encryption_keys"},
    "TUIST_SECRET_KEY_ENCRYPTION": {"SECRET_KEYS/encryption"},
    "sentry_pulse_public_token": {"PULSE_SENTRY_XCRESULT/token"},
    "sentry_pulse_password": {"PULSE_SENTRY_WRITER/password"},
}
SHARED_KEY_REFS = {
    "TUIST_LICENSE": "server-external-secrets/server-license-certificate-base64",
    "TUIST_LICENSE_CERTIFICATE_BASE64": "server-external-secrets/server-license-certificate-base64",
    "TUIST_S3_ACCESS_KEY_ID": "object-storage-external-secrets/object-storage-access-key",
    "TUIST_S3_SECRET_ACCESS_KEY": "object-storage-external-secrets/object-storage-secret-key",
}
KEY_REFS = {
    "xcresult-processor": {
        "DATABASE_URL": "processor-external-secrets/xcresult-processor-database-url",
        "TAILSCALE_AUTH_KEY": "capi-scaleway-applesilicon-tailscale/auth-key",
    },
    "processor": {
        "DATABASE_URL": "processor-external-secrets/processor-database-url",
        "TUIST_CLICKHOUSE_CA_CERT_PEM": "clickhouse-credentials/ca.crt",
        "TUIST_CLICKHOUSE_URL": "clickhouse-credentials/url-tls",
    },
}
# The Secret of the ClickHouse user the xcresult processors connect as. The
# cluster's `default` user can drop every tenant's data, so only environments
# that have not enabled `clickhouse.managed.xcresultProcessorUser` yet use it.
XCRESULT_USER = "clickhouse.managed.xcresultProcessorUser.enabled=true"
XCRESULT_CLICKHOUSE_SECRET = {
    "staging": "clickhouse-xcresult-credentials",
    "canary": "clickhouse-xcresult-credentials",
    "production": "clickhouse-credentials",
}
SHARD_KEY_REFS = {
    "staging": {},
    "canary": {"TUIST_SHARD_STORAGE_TARGETS": "shard-storage-targets/targets.json"},
    "production": {
        "TUIST_SHARD_STORAGE_TARGETS": "rustfs-larch-targets/targets.json",
        "TUIST_PUBLIC_SHARD_STORAGE_TARGETS": "rustfs-targets/targets.json",
    },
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


class ProcessorSecretsTests(unittest.TestCase):
    def check(self, release, deployment, component, own_secret, key_refs):
        external_secret = release["ExternalSecret", PREFIX + own_secret]
        # Synced before the upgrade, so pods never start without it.
        annotations = external_secret["metadata"]["annotations"]
        self.assertTrue("tuist.dev/presync" in annotations or "helm.sh/hook" in annotations)
        spec = external_secret["spec"]
        self.assertNotIn("dataFrom", spec)
        self.assertEqual(set(spec["target"]["template"]), {"engineVersion", "data"})
        for entry in spec["data"]:
            self.assertIn(entry["remoteRef"]["key"], SOURCES.get(entry["secretKey"], set()), entry["secretKey"])
        synced = set(spec["target"]["template"]["data"])
        self.assertLessEqual(REQUIRED, synced)
        self.assertLessEqual(synced, REQUIRED | OPTIONAL[component])

        pod = deployment["spec"]["template"]["spec"]
        [container] = pod["containers"]
        self.assertNotIn("initContainers", pod)
        self.assertEqual(container["envFrom"], [{"secretRef": {"name": PREFIX + own_secret}}])

        env = {entry["name"]: entry for entry in container["env"]}
        refs = {name: entry["valueFrom"]["secretKeyRef"] for name, entry in env.items()
                if "secretKeyRef" in entry.get("valueFrom", {})}
        self.assertEqual({name: f"{ref['name'].removeprefix(PREFIX)}/{ref['key']}" for name, ref in refs.items()},
                         SHARED_KEY_REFS | KEY_REFS[component] | key_refs)
        [web] = release["Deployment", PREFIX + "server"]["spec"]["template"]["spec"]["containers"]
        # Without it, links in the webhooks the processors send point to localhost.
        self.assertIn(env.get("TUIST_APP_URL"), web["env"])
        server = set(release["ExternalSecret", SERVER_SECRET]["spec"]["target"]["template"]["data"])
        self.assertEqual(server & set(env), set(), "a server secret is set as a plain value")
        # Settings whose credentials are only in the server config Secret, so
        # the release would not boot with them.
        self.assertEqual([name for name in env if name.startswith(("TUIST_MAILING_", "TUIST_SES_"))], [])
        return pod

    def check_environment(self, environment, *settings):
        release = render(CHART, environment, *settings)
        with self.subTest(environment=environment, component="xcresult-processor"):
            own = render(CHART.parent / "xcresult-processor", environment, "tuistRelease=tuist", *settings)
            clickhouse = (XCRESULT_CLICKHOUSE_SECRET["staging"] if XCRESULT_USER in settings
                          else XCRESULT_CLICKHOUSE_SECRET[environment])
            pod = self.check(release, own["Deployment", PREFIX + "xcresult-processor"], "xcresult-processor",
                             "xcresult-processor-external-secrets",
                             {"TUIST_CLICKHOUSE_CA_CERT_PEM": f"{clickhouse}/ca.crt",
                              "TUIST_CLICKHOUSE_URL": f"{clickhouse}/url-tailnet-tls"})
            self.assertNotIn("volumes", pod)
        with self.subTest(environment=environment, component="processor"):
            pod = self.check(release, release["Deployment", PREFIX + "processor"], "processor",
                             "processor-config-external-secrets", SHARD_KEY_REFS[environment])
            [tmp, ca] = pod["volumes"]
            self.assertEqual(set(tmp), {"name", "emptyDir"})
            self.assertEqual([item["key"] for item in ca["secret"]["items"]], ["ca.crt"])
            self.assert_no_cluster_access(release, pod)

    def assert_no_cluster_access(self, release, pod):
        account = pod["serviceAccountName"]
        self.assertIs(pod["automountServiceAccountToken"], False)
        self.assertIn(("ServiceAccount", account), release)
        for (kind, name), document in release.items():
            if kind in ("RoleBinding", "ClusterRoleBinding"):
                self.assertNotIn(account, [subject["name"] for subject in document["subjects"]], name)

    def test_managed_processors_receive_only_the_allowed_secrets(self):
        for environment in ("staging", "canary", "production"):
            self.check_environment(environment)

    def test_production_xcresult_processors_can_get_their_own_clickhouse_user(self):
        self.check_environment("production", XCRESULT_USER)

    def test_the_legacy_encryption_key_can_be_restored(self):
        self.check_environment("production", "server.config.encryptionKeys.legacyKey=true")


if __name__ == "__main__":
    unittest.main()
