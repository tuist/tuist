#!/usr/bin/env python3
"""Render checks; opt into upgrade tests only on a disposable K3s cluster."""

import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

CHART = Path(__file__).resolve().parent
SERVICE = "tailnet-validation-tuist-clickhouse-tailnet"
KUBECTL = os.environ.get("KUBECTL", "kubectl")


# A ClickHouse whose secure Keeper client verifies Keeper's name, not its address.
KEEPER_HOST_FIX = "clickhouse.managed.image.tag=26.3.77.6"


def run(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True).stdout


def render(environment="canary", overrides=(), chart=CHART):
    values = (["values-self-hosted-ci.yaml"] if environment is None else
              ["values-managed-common.yaml", f"values-managed-{environment}.yaml"])
    command = ["helm", "template", "tailnet-validation", str(chart)]
    for value in (*values, "values-ci.yaml"):
        command.extend(["-f", str(chart / value)])
    for override in overrides:
        command.extend(["--set", override])
    return run(*command)


def render_xcresult(environment, overrides=()):
    command = ["helm", "template", "tailnet-validation-tuist-xcresult-processor", str(CHART.parent / "xcresult-processor"),
               "--set", "tuistRelease=tailnet-validation"]
    for value in ("values-managed-common.yaml", f"values-managed-{environment}.yaml", "values-ci.yaml"):
        command.extend(["-f", str(CHART / value)])
    for override in overrides:
        command.extend(["--set", override])
    return run(*command)


def document(output, kind, name):
    return next((doc for doc in output.split("---\n")
                 if f"kind: {kind}\n" in doc and f"  name: {name}\n" in doc), "")


def secret_refs(output):
    return re.findall(r"secretKeyRef:\n\s+name: (\S+)\n\s+key: (\S+)", output)


def tailnet_service(output):
    return next((doc for doc in output.split("---\n")
                 if "kind: Service\n" in doc and f"  name: {SERVICE}\n" in doc), "")


class ClickHouseTailnetTests(unittest.TestCase):
    def test_managed_proxygroups_expose_only_http_without_nodeports(self):
        for environment in ("staging", "canary", "production"):
            with self.subTest(environment=environment):
                service = tailnet_service(render(environment))
                self.assertIn("  type: LoadBalancer\n", service)
                self.assertIn("  loadBalancerClass: tailscale\n", service)
                self.assertIn("  allocateLoadBalancerNodePorts: false\n", service)
                ports = re.findall(r"^    - name: (.+)$", service, re.M)
                # https appears once the environment serves ClickHouse TLS.
                self.assertIn(ports, (["http"], ["http", "https"]))
                self.assertEqual(service.count("      nodePort: null\n"), len(ports))
                self.assertIn("      port: 8123\n      targetPort: 8123\n", service)
                self.assertIn('tailscale.com/proxy-group: "tailnet-ingress"', service)

    def test_standalone_proxy_remains_clusterip(self):
        service = tailnet_service(render(overrides=["clickhouse.managed.tailscale.proxyGroup="]))
        self.assertIn('tailscale.com/expose: "true"', service)
        self.assertNotIn("type: LoadBalancer", service)
        self.assertNotIn("allocateLoadBalancerNodePorts:", service)
        self.assertNotIn("nodePort:", service)

    def test_use_refuses_a_clickhouse_that_verifies_keepers_address(self):
        # Staging 2026-12-05: on 26.3.29.7 every Keeper session failed the name
        # check against the Service's IP and the replica exited at startup.
        for tag in ("26.3", "26.3.29.7", "26.3.33.24", "26.10.1.1"):
            for mode in ("use", "only"):
                with self.subTest(tag=tag, mode=mode), self.assertRaises(subprocess.CalledProcessError) as refused:
                    render(overrides=[f"clickhouse.managed.tls.mode={mode}", "clickhouse.managed.tls.allowModeJump=true",
                                      f"clickhouse.managed.image.tag={tag}"])
                self.assertIn("verifies Keeper's host name", refused.exception.stderr)
        render(overrides=["clickhouse.managed.tls.mode=serve", "clickhouse.managed.tls.allowModeJump=true",
                          "clickhouse.managed.image.tag=26.3"])
        render(overrides=["clickhouse.managed.tls.mode=use", "clickhouse.managed.tls.allowModeJump=true",
                          "clickhouse.managed.image.tag=26.3.34.136"])

    def test_tls_serves_https_on_the_tailnet_and_moves_part_fetches_at_use(self):
        serve = render(overrides=["clickhouse.managed.tls.mode=serve", "clickhouse.managed.tls.allowModeJump=true"])
        use = render(overrides=["clickhouse.managed.tls.mode=use", "clickhouse.managed.tls.allowModeJump=true", KEEPER_HOST_FIX])
        service = tailnet_service(serve)
        self.assertEqual(re.findall(r"^    - name: (.+)$", service, re.M), ["http", "https"])
        self.assertIn("      port: 8443\n      targetPort: 8443\n      nodePort: null\n", service)
        # ClickHouse refuses to start with both interserver ports (the image's
        # config.xml sets 9009), and registers interserver_https_host, not
        # interserver_http_host, for its HTTPS listener.
        self.assertIn("<interserver_http_port>9009</interserver_http_port>", serve)
        self.assertNotIn("<interserver_https_port>", serve)
        replication = re.search(r"  replication.xml: \|\n(.*?)\n  [\w.-]+: \|", use, re.S).group(1)
        self.assertIn('<interserver_http_port remove="1"/>', replication)
        self.assertNotIn("<interserver_http_port>9009", replication)
        self.assertIn("<interserver_https_port>9010</interserver_https_port>", use)
        self.assertIn('<interserver_https_host from_env="INTERSERVER_HTTP_HOST">', use)
        # Clients read the CA beside their URL: a macOS host is granted every
        # Secret its Pod's env names, and the TLS Secret holds the CA's key.
        refs = re.findall(r"- name: TUIST_CLICKHOUSE_CA_CERT_PEM\n.*\n.*\n\s+name: (\S+)\n\s+key: (\S+)", use)
        self.assertTrue(refs)
        self.assertEqual(set(refs), {("tailnet-validation-tuist-clickhouse-credentials", "ca.crt")})
        # Reverting is a deploy of the previous mode: clients get only the
        # chart's URL, and the replicas and Keeper merge no operator file.
        only = render(overrides=["clickhouse.managed.tls.mode=only", "clickhouse.managed.tls.allowModeJump=true", KEEPER_HOST_FIX])
        for output in (serve, use, only):
            for leftover in ("TUIST_CLICKHOUSE_TLS_OVERRIDE", "TUIST_CLICKHOUSE_PLAINTEXT_URL", "tls-revert", "plaintext-revert"):
                self.assertNotIn(leftover, output)

    def test_keeper_image_tag_rolls_only_the_keepers(self):
        # The replicas' config checksum hashes the managed values. A Keeper-only
        # pin that reached it restarted the replicas in the same deploy as the
        # Keepers, which a pin exists to avoid. Generated passwords are fixed
        # so two renders differ only where the values do.
        with tempfile.TemporaryDirectory() as directory:
            chart = Path(directory) / "tuist"
            shutil.copytree(CHART, chart)
            for template in (chart / "templates").glob("*"):
                if template.is_file():
                    template.write_text(re.sub(r"randAlphaNum \d+", '"fixed"', template.read_text()))
            for environment in ("staging", "production"):
                with self.subTest(environment=environment):
                    # What restarts a pod: its checksums and its images.
                    def rollout(overrides=()):
                        output = render(environment, overrides, chart)
                        return re.findall(r"^ *(?:checksum/[\w-]+|image):.*$", output, re.M)

                    before = rollout()
                    after = rollout(["clickhouse.managed.keeper.imageTag=99.9.9.9"])
                    changed = [(a, b) for a, b in zip(before, after) if a != b]
                    self.assertEqual(len(before), len(after))
                    self.assertEqual(len(changed), 1, changed)
                    self.assertIn("clickhouse/clickhouse-server:99.9.9.9", changed[0][1])

    def test_xcresult_processor_never_names_the_default_credential(self):
        # A macOS host is granted every Secret its Pod's env names, and the
        # processor parses customer-uploaded bundles, so with its own user on
        # it must not name the Secret holding `default`'s password.
        default_secret = "tailnet-validation-tuist-clickhouse-credentials"
        own_secret = "tailnet-validation-tuist-clickhouse-xcresult-credentials"
        enable = "clickhouse.managed.xcresultProcessorUser.enabled=true"
        cases = [(environment, ()) for environment in ("staging", "canary", "production")]
        cases.append(("production", (enable,)))
        cases.append(("production", (enable, "clickhouse.managed.tls.mode=use",
                                     "clickhouse.managed.tls.allowModeJump=true", KEEPER_HOST_FIX)))
        for environment, overrides in cases:
            with self.subTest(environment=environment, overrides=overrides):
                tuist, xcresult = render(environment, overrides), render_xcresult(environment, overrides)
                clickhouse_refs = {ref for ref in secret_refs(xcresult) if "clickhouse" in ref[0]}
                secret = document(tuist, "Secret", own_secret)
                if environment == "production" and not overrides:
                    # Off: unchanged, and no user or Secret of its own.
                    self.assertTrue(clickhouse_refs)
                    self.assertEqual({name for name, _ in clickhouse_refs}, {default_secret})
                    self.assertFalse(secret)
                    self.assertNotIn("TUIST_XCRESULT_CLICKHOUSE", tuist)
                    continue
                self.assertTrue(clickhouse_refs)
                self.assertEqual({name for name, _ in clickhouse_refs}, {own_secret})
                self.assertNotIn(default_secret, xcresult)
                # Every URL signs in as the restricted user.
                urls = re.findall(r"^  (url[\w-]*): \"(\w+)://(\w+):", secret, re.M)
                self.assertIn("url-tailnet", [key for key, _, _ in urls])
                self.assertEqual({user for _, _, user in urls}, {"tuist_xcresult"})
                self.assertLessEqual({key for _, key in clickhouse_refs} - {"ca.crt"}, {key for key, _, _ in urls})
                # Created before the migration Job (-1), which creates the user
                # with its password, and only that Job reads the password.
                self.assertIn('helm.sh/hook: pre-install,pre-upgrade\n    helm.sh/hook-weight: "-5"', secret)
                password_readers = [doc for doc in tuist.split("---\n")
                                    if f"name: {own_secret}\n                  key: password" in doc]
                self.assertEqual(len(password_readers), 1)
                self.assertIn("kind: Job\n", password_readers[0])
                for name in ("USERNAME", "ROLE", "PASSWORD"):
                    self.assertIn(f"- name: TUIST_XCRESULT_CLICKHOUSE_{name}\n", password_readers[0])

    def test_disabled_tailnet_and_self_hosted_defaults_have_no_tailnet_service(self):
        self.assertFalse(tailnet_service(render(overrides=["clickhouse.managed.tailscale.enabled=false"])))
        self.assertFalse(tailnet_service(render(environment=None)))

    @unittest.skipUnless(os.environ.get("TUIST_HELM_TEST_UPGRADE") == "1",
                         "Set TUIST_HELM_TEST_UPGRADE=1 only on disposable K3s")
    def test_existing_allocation_is_removed_without_recreating_service(self):
        nodes = json.loads(run(KUBECTL, "get", "nodes", "-o", "json"))["items"]
        self.assertTrue(nodes and all("k3s" in node["status"]["nodeInfo"]["kubeletVersion"]
                                     for node in nodes), "Upgrade tests require disposable K3s")
        hardened = tailnet_service(render())
        legacy = re.sub(r"^.*(?:allocateLoadBalancerNodePorts:|nodePort:).*$\n?", "", hardened, flags=re.M)
        # Test auto-upgrade inheritance for both Helm 3-style client updates
        # and Helm 4 server-side apply, not just fresh installs.
        for server_side in ("false", "true"):
            with self.subTest(server_side=server_side), tempfile.TemporaryDirectory() as directory:
                namespace = f"tailnet-upgrade-{server_side}"
                chart = Path(directory)
                (chart / "templates").mkdir()
                (chart / "Chart.yaml").write_text("apiVersion: v2\nname: tailnet-test\nversion: 0.1.0\n")
                manifest = chart / "templates/service.yaml"
                manifest.write_text(legacy)
                run(KUBECTL, "create", "namespace", namespace)
                try:
                    run("helm", "install", "tailnet-validation", directory, "-n", namespace,
                        f"--server-side={server_side}")

                    def live():
                        return json.loads(run(KUBECTL, "-n", namespace, "get", "service", SERVICE, "-o", "json"))

                    before = live()
                    self.assertGreater(before["spec"]["ports"][0]["nodePort"], 0)
                    manifest.write_text(hardened)
                    run("helm", "upgrade", "tailnet-validation", directory, "-n", namespace)
                    after = live()
                    self.assertIs(after["spec"]["allocateLoadBalancerNodePorts"], False)
                    self.assertFalse(any(port.get("nodePort") for port in after["spec"]["ports"]))
                    self.assertEqual(after["metadata"]["uid"], before["metadata"]["uid"])
                    self.assertEqual(after["metadata"]["annotations"], before["metadata"]["annotations"])
                    for field in ("clusterIP", "clusterIPs", "selector", "loadBalancerClass"):
                        self.assertEqual(after["spec"][field], before["spec"][field])
                    expected = [{"name": "http", "port": 8123, "protocol": "TCP", "targetPort": 8123}]
                    # https appears once the rendered environment serves ClickHouse TLS.
                    if "    - name: https\n" in hardened:
                        expected.append({"name": "https", "port": 8443, "protocol": "TCP", "targetPort": 8443})
                    self.assertEqual(after["spec"]["ports"], expected)
                    # Another ordinary upgrade must not restore an allocation.
                    run("helm", "upgrade", "tailnet-validation", directory, "-n", namespace)
                    self.assertFalse(any(port.get("nodePort") for port in live()["spec"]["ports"]))
                finally:
                    run(KUBECTL, "delete", "namespace", namespace, "--wait=false")


if __name__ == "__main__":
    unittest.main()
