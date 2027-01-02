#!/usr/bin/env python3
"""The account image registry never runs on the server's object-storage keys
in a hosted environment.

The registry is internet-facing, and the server's keys cover its whole bucket,
every account's build artifacts included. The managed overlays keep it off;
turning it on there renders only with a key of its own in s3.existingSecret.
Self-hosted installs keep the fallback to the server's keys.
"""

import json
import subprocess
import unittest
from pathlib import Path

CHART = Path(__file__).resolve().parent
ENVIRONMENTS = ["production", "canary", "staging"]
NAME = "tuist-tuist-account-image-registry"
OWN_KEY = "tuist-account-image-registry-s3"
SELF_HOSTED = [
    "server.license.key=p",
    "accountImages.enabled=true",
    "accountImages.registry.host=images.example.com",
    "accountImages.builderImage=ghcr.io/tuist/tuist-sandbox-template@sha256:" + "0" * 64,
]


def helm(environment, overrides=()):
    """Renders a managed environment's overlays, or the chart defaults for None."""
    command = ["helm", "template", "tuist", str(CHART), "-n", "tuist"]
    values = ["values-managed-common.yaml", f"values-managed-{environment}.yaml"] if environment else []
    for value in values + ["values-ci.yaml"]:
        command.extend(["-f", str(CHART / value)])
    for override in overrides:
        command.extend(["--set", override])
    return subprocess.run(command, capture_output=True, text=True)


def render(environment, overrides=()):
    result = helm(environment, overrides)
    if result.returncode != 0:
        raise AssertionError(result.stderr)
    documents = json.loads(subprocess.run(["yq", "ea", "-o=json", "[.]", "-"], input=result.stdout,
                                          capture_output=True, text=True, check=True).stdout)
    return [document for document in documents if document]


def registry_env(documents):
    """The registry container's env, or None when it does not render."""
    deployments = [d for d in documents if d["kind"] == "Deployment" and d["metadata"]["name"] == NAME]
    if not deployments:
        return None
    [container] = [c for c in deployments[0]["spec"]["template"]["spec"]["containers"] if c["name"] == "registry"]
    return {e["name"]: e for e in container["env"]}


def key_secret(env, name):
    return env[name].get("valueFrom", {}).get("secretKeyRef", {}).get("name")


class HostedRegistryStorage(unittest.TestCase):
    def test_managed_environments_keep_the_registry_off(self):
        for environment in ENVIRONMENTS:
            with self.subTest(environment=environment):
                self.assertIsNone(registry_env(render(environment)))

    def test_turning_it_on_without_its_own_key_fails(self):
        for environment in ENVIRONMENTS:
            with self.subTest(environment=environment):
                result = helm(environment, ["accountImages.registry.enabled=true",
                                            "accountImages.registry.s3.bucket=tuist-account-images"])
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("accountImages.registry.s3.existingSecret is required in hosted environments",
                              result.stderr)

    def test_turning_it_on_with_its_own_key_uses_only_that_key(self):
        for environment in ENVIRONMENTS:
            with self.subTest(environment=environment):
                env = registry_env(render(environment, [
                    "accountImages.registry.enabled=true",
                    "accountImages.registry.s3.bucket=tuist-account-images",
                    f"accountImages.registry.s3.existingSecret={OWN_KEY}",
                ]))
                self.assertIsNotNone(env)
                self.assertEqual(key_secret(env, "REGISTRY_STORAGE_S3_ACCESSKEY"), OWN_KEY)
                self.assertEqual(key_secret(env, "REGISTRY_STORAGE_S3_SECRETKEY"), OWN_KEY)
                self.assertEqual(env["REGISTRY_STORAGE_S3_BUCKET"]["value"], "tuist-account-images")


class SelfHostedRegistryStorage(unittest.TestCase):
    def test_self_hosted_falls_back_to_the_server_keys(self):
        env = registry_env(render(None, SELF_HOSTED + [
            "accountImages.registry.enabled=true",
            "accountImages.registry.s3.bucket=tuist",
        ]))
        self.assertIsNotNone(env)
        self.assertEqual(key_secret(env, "REGISTRY_STORAGE_S3_ACCESSKEY"), "tuist-tuist-app-secrets")


if __name__ == "__main__":
    unittest.main()
