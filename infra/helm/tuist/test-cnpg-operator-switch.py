#!/usr/bin/env python3
"""The CNPG operator switches in the `<release>-server-overrides` ConfigMap are
read with `lookup` and rendered into manifests the cluster-admin deploy applies,
but the ConfigMap is writable by anyone who can patch it (the tuist-write tier
has cluster-wide `configmaps: patch`, and the write-tier admission fence does
not gate ConfigMap writes). So both keys are validated and fail the render when
they are not exactly what they name:

  * TUIST_PG_ACTIVE_CLUSTER (tuist.cnpgActiveCluster) -> a DNS-1123 label. It
    becomes the pg-active Service selectors, the pooler selector and the
    migration Secret name.
  * TUIST_CNPG_IMAGE_TAG (tuist.cnpgImage) -> a container image tag. It becomes
    the CNPG Cluster's imageName, rendered by the `<release>-cnpg-cluster`
    release on managed environments.

Without the guard a newline in either value injects whole extra documents (e.g.
a cluster-admin ClusterRoleBinding) into the rendered release, attributed to
Helm; a non-matching value silently repoints every DB client; a malformed value
fails every future deploy.

The render tests run anywhere. The lookup tests need a disposable K3s
(TUIST_HELM_TEST_UPGRADE=1): they create the ConfigMap and render with
`--dry-run=server`, so the chart's `lookup` sees it.
"""

import json
import os
import re
import subprocess
import unittest
from pathlib import Path

CHART = Path(__file__).resolve().parent
HELM = CHART.parent
CNPG_CLUSTER = HELM / "cnpg-cluster"
KUBECTL = os.environ.get("KUBECTL", "kubectl")
# Its own namespace: K3s smoke installs the release into `tuist` afterwards.
NAMESPACE = "cnpg-switch-test"
OVERRIDES = "tuist-tuist-server-overrides"
PG = "tuist-tuist-pg"
# The self-hosted CI values with CNPG, the pg-active endpoints and the Cluster's
# own release switched on, as the managed overlays do. The managed overlays
# themselves also render node-level objects (Kura's local-path storage) that
# collide with a K3s's own under --dry-run=server.
SWITCHES = ["postgresql.mode=cnpg", "postgresql.cnpg.activeEndpoint.enabled=true",
            "postgresql.cnpg.ownRelease=true"]

# A newline-bearing value that, unquoted and unvalidated, injects a whole
# cluster-admin ClusterRoleBinding as its own document; the trailing decoy
# Cluster swallows the real spec lines after the injection point.
INJECTED_TAG = ("16.16-standard-trixie\n"
                "---\n"
                "apiVersion: rbac.authorization.k8s.io/v1\n"
                "kind: ClusterRoleBinding\n"
                "metadata:\n  name: injected-cluster-admin\n"
                "roleRef:\n  apiGroup: rbac.authorization.k8s.io\n"
                "  kind: ClusterRole\n  name: cluster-admin\n"
                "subjects:\n  - kind: User\n    name: attacker@evil.example\n"
                "    apiGroup: rbac.authorization.k8s.io\n"
                "---\napiVersion: postgresql.cnpg.io/v1\nkind: Cluster\n"
                "metadata:\n  name: injected-decoy\nspec:")
INJECTED_CLUSTER = ("tuist-tuist-pg\n"
                    "---\napiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: injected\n"
                    "data:\n  pwned: \"1\"")


def run(*command, check=True):
    return subprocess.run(command, check=check, capture_output=True, text=True)


def helm_command(release, chart, server=False, extra=()):
    command = ["helm", "template", release, str(chart), "-n", NAMESPACE]
    for value in ("values-self-hosted-ci.yaml", "values-ci.yaml"):
        command.extend(["-f", str(CHART / value)])
    for override in (*SWITCHES, *extra):
        command.extend(["--set", override])
    if server:
        command.append("--dry-run=server")
    return command


def render_tuist(server=False):
    # check=False: a refused render exits non-zero by design (the template `fail`s).
    return run(*helm_command("tuist", CHART, server), check=False)


def render_cnpg(server=False):
    return run(*helm_command("tuist-cnpg-cluster", CNPG_CLUSTER, server, extra=["tuistRelease=tuist"]),
               check=False)


def documents(stdout):
    command = ["yq", "ea", "-o=json", "[.]", "-"]
    out = subprocess.run(command, check=True, capture_output=True, text=True, input=stdout).stdout
    return [doc for doc in json.loads(out) if doc]


def service(docs, name):
    return next(d for d in docs if d["kind"] == "Service" and d["metadata"]["name"] == name)


def cluster(docs):
    return next(d for d in docs if d["kind"] == "Cluster")


class RenderTests(unittest.TestCase):
    """Without a cluster, `lookup` returns nothing: the switches are empty, so
    the chart renders its own cluster name and the overlay's operand tag."""

    def test_default_active_cluster_and_quoting(self):
        docs = documents(render_tuist().stdout)
        selector = service(docs, "tuist-tuist-pg-active-rw")["spec"]["selector"]
        self.assertEqual(selector["cnpg.io/cluster"], PG)
        # The selector value is a quoted string, not a parsed structure.
        self.assertRegex(render_tuist().stdout, r'cnpg\.io/cluster: "tuist-tuist-pg"')

    def test_default_image_tag_and_quoting(self):
        out = render_cnpg().stdout
        self.assertRegex(out, r'imageName: "ghcr\.io/cloudnative-pg/postgresql:[\w.-]+"')


@unittest.skipUnless(os.environ.get("TUIST_HELM_TEST_UPGRADE") == "1",
                     "Set TUIST_HELM_TEST_UPGRADE=1 only on disposable K3s")
class LookupTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        servers = json.loads(run(KUBECTL, "version", "-o", "json").stdout)["serverVersion"]["gitVersion"]
        nodes = json.loads(run(KUBECTL, "get", "nodes", "-o", "json").stdout)["items"]
        if nodes:
            assert all("k3s" in n["status"]["nodeInfo"]["kubeletVersion"] for n in nodes)
        else:
            assert "k3s" in servers, "Lookup tests require disposable K3s"
        run(KUBECTL, "create", "namespace", NAMESPACE, check=False)
        run(KUBECTL, "apply", "-f", str(CHART / "crds"), check=False)
        # --dry-run=server maps every rendered kind; stub the CRDs the cluster
        # does not serve (including the CNPG Cluster the cnpg-cluster release
        # renders), so `lookup` and the render both work.
        for render in (render_tuist, render_cnpg):
            for _ in range(20):
                result = render(server=True)
                missing = set(re.findall(r'no matches for kind "(\w+)" in version "([^"/]+)/(\w+)"',
                                         result.stderr))
                if not missing:
                    break
                for kind, group, version in missing:
                    cls.stub(kind, group, version)

    @classmethod
    def tearDownClass(cls):
        run(KUBECTL, "delete", "namespace", NAMESPACE, "--wait=false", check=False)

    @staticmethod
    def stub(kind, group, version):
        plural = kind.lower() + ("ies" if kind.lower().endswith("y") else "s")
        crd = {"apiVersion": "apiextensions.k8s.io/v1", "kind": "CustomResourceDefinition",
               "metadata": {"name": f"{plural}.{group}"},
               "spec": {"group": group, "scope": "Namespaced",
                        "names": {"plural": plural, "kind": kind},
                        "versions": [{"name": version, "served": True, "storage": True,
                                      "schema": {"openAPIV3Schema": {"type": "object",
                                                 "x-kubernetes-preserve-unknown-fields": True}}}]}}
        subprocess.run([KUBECTL, "apply", "-f", "-"], input=json.dumps(crd),
                       capture_output=True, text=True)
        run(KUBECTL, "wait", "--for=condition=Established", f"crd/{plural}.{group}", check=False)

    def switch(self, **data):
        run(KUBECTL, "-n", NAMESPACE, "delete", "configmap", OVERRIDES, check=False)
        if data:
            command = [KUBECTL, "-n", NAMESPACE, "create", "configmap", OVERRIDES]
            for key, value in data.items():
                command.append(f"--from-literal={key}={value}")
            run(*command)

    def assert_refused(self, render, key):
        result = render(server=True)
        self.assertNotEqual(result.returncode, 0, "render should fail")
        self.assertIn(f"{key} in the {OVERRIDES} ConfigMap must be", result.stderr)
        self.assertNotIn("injected-cluster-admin", result.stdout)

    def test_injected_image_tag_is_refused(self):
        self.switch(TUIST_CNPG_IMAGE_TAG=INJECTED_TAG)
        self.assert_refused(render_cnpg, "TUIST_CNPG_IMAGE_TAG")

    def test_non_tag_image_value_is_refused(self):
        self.switch(TUIST_CNPG_IMAGE_TAG="not a tag!")
        self.assert_refused(render_cnpg, "TUIST_CNPG_IMAGE_TAG")

    def test_injected_active_cluster_is_refused(self):
        self.switch(TUIST_PG_ACTIVE_CLUSTER=INJECTED_CLUSTER)
        self.assert_refused(render_tuist, "TUIST_PG_ACTIVE_CLUSTER")

    def test_non_label_active_cluster_is_refused(self):
        self.switch(TUIST_PG_ACTIVE_CLUSTER="Not_A_Label")
        self.assert_refused(render_tuist, "TUIST_PG_ACTIVE_CLUSTER")

    def test_overlong_active_cluster_is_refused(self):
        self.switch(TUIST_PG_ACTIVE_CLUSTER="a" * 64)
        self.assert_refused(render_tuist, "TUIST_PG_ACTIVE_CLUSTER")

    def test_malformed_active_cluster_is_refused(self):
        self.switch(TUIST_PG_ACTIVE_CLUSTER="x\n    bad: : :")
        self.assert_refused(render_tuist, "TUIST_PG_ACTIVE_CLUSTER")

    def test_legit_active_cluster_renders_and_repoints(self):
        self.switch(TUIST_PG_ACTIVE_CLUSTER="tuist-tuist-pg-new")
        result = render_tuist(server=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        docs = documents(result.stdout)
        self.assertEqual(service(docs, "tuist-tuist-pg-active-rw")["spec"]["selector"]["cnpg.io/cluster"],
                         "tuist-tuist-pg-new")

    def test_legit_image_tag_renders(self):
        self.switch(TUIST_CNPG_IMAGE_TAG="16.16-standard-trixie")
        result = render_cnpg(server=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(cluster(documents(result.stdout))["spec"]["imageName"].endswith(":16.16-standard-trixie"))

    def test_no_switch_uses_chart_defaults(self):
        self.switch()
        docs = documents(render_tuist(server=True).stdout)
        self.assertEqual(service(docs, "tuist-tuist-pg-active-rw")["spec"]["selector"]["cnpg.io/cluster"], PG)


if __name__ == "__main__":
    unittest.main()
