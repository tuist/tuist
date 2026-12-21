#!/usr/bin/env python3
"""Pulse client TLS fails closed: https only with the Pulse CA, and a client
switched on never renders as plaintext against a cluster.

Covers both charts that read the CA with the same lookup: this chart's
pulseTLS (server, processor, registry sync, registry, Kura's Sentry copy) and infra/helm/symptoms'
pulse.tls (the evaluator).

The render tests run anywhere. The lookup tests need a disposable K3s
(TUIST_HELM_TEST_UPGRADE=1): they install a minimal CertificateRequest CRD and
render with `--dry-run=server`, so the chart's `lookup` sees the requests.
"""

import base64
import json
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

CHART = Path(__file__).resolve().parent
SYMPTOMS = CHART.parent / "symptoms"
KUBECTL = os.environ.get("KUBECTL", "kubectl")
NAMESPACE = "pulse-tls-test"
CLIENTS = ["pulseTLS.server=true", "pulseTLS.registry=true", "pulseTLS.kura=true",
           f"pulseTLS.namespace={NAMESPACE}"]
# Explicit: the canary values switch every client on.
OFF = ["pulseTLS.server=false", "pulseTLS.registry=false", "pulseTLS.kura=false",
       f"pulseTLS.namespace={NAMESPACE}"]
# The containers that talk to Pulse: web, processor, registry sync, registry.
CONTAINERS = ["server", "processor", "swift-registry-sync", "registry"]


def run(*command, stdin=None):
    return subprocess.run(command, check=True, capture_output=True, text=True, input=stdin).stdout


def render(overrides=(), server=False):
    command = ["helm", "template", "tuist", str(CHART), "-n", "tuist"]
    for value in ("values-managed-common.yaml", "values-managed-canary.yaml", "values-ci.yaml"):
        command.extend(["-f", str(CHART / value)])
    for override in overrides:
        command.extend(["--set", override])
    if server:
        command.append("--dry-run=server")
    documents = json.loads(run("yq", "ea", "-o=json", "[.]", "-", stdin=run(*command)))
    return [document for document in documents if document]


def render_symptoms(tls, server=False, namespace=NAMESPACE):
    command = ["helm", "template", "symptoms", str(SYMPTOMS), "-n", "symptoms-canary",
               "-f", str(SYMPTOMS / "values-canary.yaml"), "-f", str(SYMPTOMS / "values-ci.yaml"),
               "--set", f"pulse.tls={str(tls).lower()}", "--set", f"pulse.namespace={namespace}"]
    if server:
        command.append("--dry-run=server")
    documents = json.loads(run("yq", "ea", "-o=json", "[.]", "-", stdin=run(*command)))
    documents = [document for document in documents if document]
    [deployment] = [d for d in documents if d["kind"] == "Deployment"]
    env = [e["name"] for e in deployment["spec"]["template"]["spec"]["containers"][0]["env"]]
    pulse_tls = (name for name in env if name.startswith("SYMPTOMS_PULSE_") and ("_TLS_" in name or "_CA_" in name))
    return pulse_ca(documents), sorted(pulse_tls)


def pulse_ca(documents):
    return [d for d in documents if d["kind"] == "ConfigMap" and d["metadata"]["name"].endswith("-pulse-ca")]


def kura_ca(documents):
    """The CA Kura's Sentry copy gets in kura-shared-secrets, or None."""
    [secret] = [d for d in documents if d["kind"] == "ExternalSecret"
                and d["metadata"]["name"] == "kura-sentry-pulse-secrets"]
    return secret["spec"]["target"]["template"]["data"].get("KURA_SENTRY_PULSE_CA_CERT_PEM")


def pulse_env(documents):
    """Container name -> its TUIST_PULSE_* env names, for the Pulse clients."""
    found = {}
    for document in documents:
        spec = document.get("spec", {}).get("template", {}).get("spec", {})
        for container in spec.get("containers", []):
            if container["name"] in CONTAINERS:
                names = [e["name"] for e in container.get("env", []) if e["name"].startswith("TUIST_PULSE_")]
                found.setdefault(container["name"], set()).update(names)
    return found


def certificate(name):
    key = subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout"],
                         check=True, capture_output=True).stdout
    with tempfile.NamedTemporaryFile() as file:
        file.write(key)
        file.flush()
        return run("openssl", "req", "-x509", "-new", "-key", file.name, "-subj", f"/CN={name}",
                   "-days", "1").strip()


def request(name, certificate_name, revision, ready=True, ca=None, cert=None):
    status = {"conditions": [{"type": "Ready", "status": "True" if ready else "False"}]}
    if ca is not None:
        status["ca"] = base64.b64encode(ca.encode()).decode()
    if cert is not None:
        status["certificate"] = base64.b64encode(cert.encode()).decode()
    return {"apiVersion": "cert-manager.io/v1", "kind": "CertificateRequest",
            "metadata": {"name": name, "namespace": NAMESPACE, "annotations": {
                "cert-manager.io/certificate-name": certificate_name,
                "cert-manager.io/certificate-revision": str(revision)}},
            "spec": {}, "status": status}


CRD = {
    "apiVersion": "apiextensions.k8s.io/v1", "kind": "CustomResourceDefinition",
    "metadata": {"name": "certificaterequests.cert-manager.io"},
    "spec": {"group": "cert-manager.io", "scope": "Namespaced",
             "names": {"plural": "certificaterequests", "singular": "certificaterequest",
                       "kind": "CertificateRequest", "listKind": "CertificateRequestList"},
             # No status subresource, so a test can create a request with its status.
             "versions": [{"name": "v1", "served": True, "storage": True, "schema": {
                 "openAPIV3Schema": {"type": "object", "x-kubernetes-preserve-unknown-fields": True}}}]},
}


class RenderTests(unittest.TestCase):
    def test_no_cluster_means_no_ca_and_plaintext(self):
        # helm template and CI: without a cluster lookup returns nothing at
        # all, so a client switched on renders as plaintext instead of failing.
        for overrides in (OFF, CLIENTS):
            with self.subTest(overrides=overrides):
                documents = render(overrides)
                self.assertEqual(pulse_ca(documents), [])
                self.assertIsNone(kura_ca(documents))
                self.assertEqual(set(pulse_env(documents)), set(CONTAINERS))
                for container, names in pulse_env(documents).items():
                    self.assertEqual(names, set(), container)

    def test_symptoms_without_a_cluster_stays_on_plaintext(self):
        for tls in (False, True):
            with self.subTest(tls=tls):
                self.assertEqual(render_symptoms(tls), ([], []))


@unittest.skipUnless(os.environ.get("TUIST_HELM_TEST_UPGRADE") == "1",
                     "Set TUIST_HELM_TEST_UPGRADE=1 only on disposable K3s")
class LookupTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        nodes = json.loads(run(KUBECTL, "get", "nodes", "-o", "json"))["items"]
        servers = json.loads(run(KUBECTL, "version", "-o", "json"))["serverVersion"]["gitVersion"]
        if nodes:
            assert all("k3s" in node["status"]["nodeInfo"]["kubeletVersion"] for node in nodes)
        else:
            assert "k3s" in servers, "Lookup tests require disposable K3s"
        run(KUBECTL, "apply", "-f", "-", stdin=json.dumps(CRD))
        run(KUBECTL, "wait", "--for=condition=Established", "crd/certificaterequests.cert-manager.io")
        run(KUBECTL, "create", "namespace", NAMESPACE)
        # --dry-run=server maps every rendered kind; stub the chart's CRDs.
        for _ in range(10):
            result = subprocess.run(["helm", "template", "tuist", str(CHART), "-n", "tuist", "--dry-run=server",
                                     *[a for v in ("values-managed-common.yaml", "values-managed-canary.yaml",
                                                   "values-ci.yaml") for a in ("-f", str(CHART / v))]],
                                    capture_output=True, text=True)
            missing = set(re.findall(r'no matches for kind "(\w+)" in version "([^"/]+)/(\w+)"', result.stderr))
            if not missing:
                break
            for kind, group, version in missing:
                stub = json.loads(json.dumps(CRD))
                plural = kind.lower() + "s"
                stub["metadata"]["name"] = f"{plural}.{group}"
                stub["spec"].update(group=group, names={"plural": plural, "kind": kind})
                stub["spec"]["versions"][0]["name"] = version
                run(KUBECTL, "apply", "-f", "-", stdin=json.dumps(stub))
                run(KUBECTL, "wait", "--for=condition=Established", f"crd/{plural}.{group}")
        cls.old, cls.new = certificate("pulse-old-ca"), certificate("pulse-new-ca")

    @classmethod
    def tearDownClass(cls):
        run(KUBECTL, "delete", "namespace", NAMESPACE, "--wait=false")

    def given(self, *requests):
        run(KUBECTL, "-n", NAMESPACE, "delete", "certificaterequests", "--all")
        for item in requests:
            run(KUBECTL, "create", "-f", "-", stdin=json.dumps(item))

    def assert_switched_off_plaintext(self):
        documents = render(OFF, server=True)
        self.assertEqual(pulse_ca(documents), [])
        self.assertIsNone(kura_ca(documents))
        for container, names in pulse_env(documents).items():
            self.assertEqual(names, set(), container)
        self.assertEqual(render_symptoms(False, server=True), ([], []))

    def assert_refused(self, namespace=NAMESPACE):
        """Each client switched on alone fails the render, never plaintext."""
        for client in ("server", "registry", "kura"):
            with self.subTest(client=client):
                with self.assertRaises(subprocess.CalledProcessError) as error:
                    render([*OFF, f"pulseTLS.{client}=true", f"pulseTLS.namespace={namespace}"], server=True)
                self.assertIn(f"pulseTLS.{client} is on, but no Ready CertificateRequest", error.exception.stderr)
        with self.assertRaises(subprocess.CalledProcessError) as error:
            render_symptoms(True, server=True, namespace=namespace)
        self.assertIn("pulse.tls is on, but no Ready CertificateRequest", error.exception.stderr)
        # Switched off, the same cluster still renders plaintext.
        self.assertEqual(render_symptoms(False, server=True, namespace=namespace), ([], []))

    def assert_tls(self, bundle):
        documents = render(CLIENTS, server=True)
        [configmap] = pulse_ca(documents)
        self.assertEqual(configmap["data"]["ca.crt"].strip(), "\n".join(bundle))
        self.assertEqual(kura_ca(documents), "\n".join(bundle))
        env = pulse_env(documents)
        self.assertEqual(set(env), set(CONTAINERS))
        for container, names in env.items():
            self.assertEqual(names, {"TUIST_PULSE_CA_CERT_PEM", "TUIST_PULSE_CA_SHA256",
                                     "TUIST_PULSE_TLS_OVERRIDE"}, container)
        [configmap], env = render_symptoms(True, server=True)
        self.assertEqual(configmap["data"]["ca.crt"].strip(), "\n".join(bundle))
        self.assertEqual(env, ["SYMPTOMS_PULSE_CA_CERT_PEM", "SYMPTOMS_PULSE_CA_SHA256", "SYMPTOMS_PULSE_TLS_OVERRIDE"])
        self.assertEqual(render_symptoms(False, server=True), ([], []))

    def test_refuses_to_render_without_a_usable_serving_ca(self):
        cases = {
            "no requests": [],
            "serving request not ready": [request("pulse-tls-1", "pulse-tls", 1, ready=False, ca=self.old)],
            # A renewal in flight after the Ready request was garbage collected
            # (revisionHistoryLimit 1, cert-manager's default from 1.18).
            "only a newer request, not ready": [request("pulse-tls-2", "pulse-tls", 2, ready=False)],
            "serving request without a CA": [request("pulse-tls-1", "pulse-tls", 1, ca="")],
            "serving request with a non-PEM CA": [request("pulse-tls-1", "pulse-tls", 1, ca="not a certificate")],
            # The CA alone is not what Pulse serves with.
            "only the CA's request": [request("pulse-tls-ca-1", "pulse-tls-ca", 1, cert=self.old)],
            "another certificate's request": [request("other-1", "other", 1, ca=self.old)],
        }
        for name, requests in cases.items():
            with self.subTest(name):
                self.given(*requests)
                self.assert_refused()

    def test_refuses_to_render_when_the_pulse_namespace_is_missing(self):
        self.assert_refused(namespace="pulse-tls-test-absent")

    def test_switch_off_renders_nothing_even_with_a_ca(self):
        self.given(request("pulse-tls-1", "pulse-tls", 1, ca=self.old))
        self.assert_switched_off_plaintext()

    def test_kura_needs_its_sentry_copy_and_its_own_switch(self):
        self.given(request("pulse-tls-1", "pulse-tls", 1, ca=self.old))
        documents = render([*OFF, "pulseTLS.server=true"], server=True)
        self.assertIsNone(kura_ca(documents))
        documents = render([*CLIENTS, "sentryPulse.services.kura=false"], server=True)
        self.assertEqual([d for d in documents if d["metadata"]["name"] == "kura-sentry-pulse-secrets"], [])

    def test_serving_ca_reaches_every_client(self):
        self.given(request("pulse-tls-ca-1", "pulse-tls-ca", 1, cert=self.old),
                   request("pulse-tls-1", "pulse-tls", 1, ca=self.old))
        self.assert_tls([self.old])

    def test_renewed_ca_is_trusted_beside_the_serving_one(self):
        # The CA renewed; Pulse still serves a certificate from the old one.
        self.given(request("pulse-tls-ca-1", "pulse-tls-ca", 1, cert=self.old),
                   request("pulse-tls-ca-2", "pulse-tls-ca", 2, cert=self.new),
                   request("pulse-tls-1", "pulse-tls", 1, ca=self.old))
        self.assert_tls([self.old, self.new])

    def test_newest_serving_request_wins(self):
        # pulse-tls renewed from the new CA, and the old request is still kept.
        self.given(request("pulse-tls-ca-2", "pulse-tls-ca", 2, cert=self.new),
                   request("pulse-tls-1", "pulse-tls", 1, ca=self.old),
                   request("pulse-tls-2", "pulse-tls", 2, ca=self.new))
        self.assert_tls([self.new])


if __name__ == "__main__":
    unittest.main()
