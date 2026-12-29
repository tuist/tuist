#!/usr/bin/env python3
"""Offline checks of the registry's access boundary. No Kubernetes access or credentials."""

import subprocess
import unittest
from pathlib import Path

import yaml

CHART = Path(__file__).resolve().parent


def render(*overrides, env="staging"):
    command = ["helm", "template", "vm-image-registry", str(CHART),
               "--namespace", "vm-image-registry",
               "-f", str(CHART / f"values-{env}.yaml"), "-f", str(CHART / "values-ci.yaml")]
    for override in overrides:
        command += ["--set", override]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        raise AssertionError(result.stderr)
    return [d for d in yaml.safe_load_all(result.stdout) if d]


def find(docs, kind, name):
    return next(d for d in docs if d["kind"] == kind and d["metadata"]["name"] == name)


class ChartTests(unittest.TestCase):
    def test_only_the_read_instance_is_on_the_tailnet_and_it_cannot_write(self):
        docs = render()
        read = find(docs, "Service", "vm-image-registry-read")
        self.assertEqual(read["spec"]["loadBalancerClass"], "tailscale")
        self.assertEqual(find(docs, "Service", "vm-image-registry-write")["spec"]["type"], "ClusterIP")
        config = yaml.safe_load(find(docs, "ConfigMap", "vm-image-registry-read")["data"]["config.yml"])
        self.assertTrue(config["storage"]["maintenance"]["readonly"]["enabled"])
        self.assertFalse(config["storage"]["delete"]["enabled"])
        self.assertFalse(config["storage"]["redirect"]["disable"])
        # distribution panics at start when purging is on without these.
        write = yaml.safe_load(find(docs, "ConfigMap", "vm-image-registry-write")["data"]["config.yml"])
        purging = write["storage"]["maintenance"]["uploadpurging"]
        self.assertTrue(purging["enabled"])
        self.assertLessEqual({"age", "interval", "dryrun"}, purging.keys())

    def test_staging_is_a_service_on_the_proxy_group_and_production_a_device_of_its_own_tag(self):
        # Production's grant in acls.json targets the device's tag; a
        # ProxyGroup annotation there would turn it back into a Service.
        annotations = lambda env: find(render(env=env), "Service", "vm-image-registry-read")["metadata"]["annotations"]
        self.assertEqual(annotations("staging")["tailscale.com/proxy-group"], "tailnet-ingress")
        self.assertNotIn("tailscale.com/proxy-group", annotations("production"))
        # A LoadBalancer's tailnet address would be taken over by Cilium on
        # cluster nodes such as the rack storage nodes.
        production = find(render(env="production"), "Service", "vm-image-registry-read")
        self.assertEqual(production["spec"]["type"], "ClusterIP")
        self.assertEqual(production["metadata"]["annotations"]["tailscale.com/expose"], "true")

    def test_write_instance_has_room_for_parallel_uploads(self):
        docs = render()
        limits = lambda name: find(docs, "Deployment", name)["spec"]["template"]["spec"]["containers"][0]["resources"]["limits"]
        self.assertEqual(limits("vm-image-registry-write")["memory"], "2Gi")
        self.assertEqual(limits("vm-image-registry-read")["memory"], "512Mi")
        write = find(docs, "Deployment", "vm-image-registry-write")["spec"]["template"]["spec"]["containers"][0]
        self.assertIn("GOMEMLIMIT", [e["name"] for e in write.get("env", [])])
        config = yaml.safe_load(find(docs, "ConfigMap", "vm-image-registry-write")["data"]["config.yml"])
        self.assertLessEqual(config["storage"]["s3"]["chunksize"], 32 * 1024 * 1024)

    def test_write_instance_admits_only_labelled_writers(self):
        policy = find(render(), "NetworkPolicy", "vm-image-registry-write")
        self.assertEqual(policy["spec"]["ingress"][0]["from"], [
            {"podSelector": {"matchLabels": {"tuist.dev/vm-image-registry-writer": "true"}}}])

    def test_read_instance_admits_the_tailnet_proxy_and_listed_clients_only(self):
        policy = find(render(), "NetworkPolicy", "vm-image-registry-read")
        sources = policy["spec"]["ingress"][0]["from"]
        self.assertEqual(sources, [{"namespaceSelector": {"matchLabels": {
            "kubernetes.io/metadata.name": "tailscale-operator"}}}])

    def test_renders_no_secret_and_names_only_its_own_item(self):
        # The CI deployer may create but not read Secrets, and the admission
        # policy allows only VM_IMAGE_REGISTRY_S3 in this namespace.
        docs = render()
        self.assertFalse([d for d in docs if d["kind"] == "Secret"])
        external = find(docs, "ExternalSecret", "vm-image-registry-s3")
        self.assertEqual(external["spec"]["dataFrom"], [{"extract": {"key": "VM_IMAGE_REGISTRY_S3"}}])
        self.assertNotIn("data", external["spec"])


if __name__ == "__main__":
    unittest.main()
