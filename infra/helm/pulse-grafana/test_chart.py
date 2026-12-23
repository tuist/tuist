"""Credential-free checks for the private staging Grafana chart."""

import json
import os
import pathlib
import subprocess
import tempfile
import unittest

import yaml


CHART = pathlib.Path(__file__).resolve().parent


class ChartTest(unittest.TestCase):
    def test_private_readonly_staging_contract(self):
        rendered = subprocess.check_output(
            ["helm", "template", "pulse-grafana-staging", str(CHART), "-n", "observability"],
            text=True,
        )
        objects = {obj["kind"]: obj for obj in yaml.safe_load_all(rendered)}
        self.assertEqual(set(objects), {"ExternalSecret", "ConfigMap", "Service", "Ingress", "NetworkPolicy", "Deployment"})
        secret = objects["ExternalSecret"]["spec"]
        self.assertEqual(secret["data"], [{"secretKey": "dashboardPassword", "remoteRef": {"key": "PULSE_TOKEN/password"}}])
        sources = yaml.safe_load(objects["ConfigMap"]["data"]["datasources.yaml"])["datasources"]
        self.assertEqual(len(sources), 2)
        for source in sources:
            self.assertEqual(source["basicAuthUser"], "dashboard")
            self.assertTrue(source["basicAuth"])
            self.assertFalse(source["editable"])
            self.assertEqual(source["secureJsonData"]["basicAuthPassword"], "$PULSE_DASHBOARD_PASSWORD")
            self.assertEqual(source["secureJsonData"]["httpHeaderValue1"], "public")
        self.assertEqual(sources[0]["url"], "http://pulse.observability.svc.cluster.local:4000/v1/prometheus")
        self.assertEqual(sources[1]["jsonData"]["defaultDatabase"], "public")
        self.assertEqual(objects["Service"]["spec"]["type"], "ClusterIP")
        ingress = objects["Ingress"]
        self.assertEqual(ingress["spec"]["ingressClassName"], "tailscale")
        # Exactly the tag the operator may mint, and no Funnel.
        self.assertEqual(ingress["metadata"]["annotations"], {"tailscale.com/tags": "tag:tuist-k8s-staging"})
        peers = objects["NetworkPolicy"]["spec"]["ingress"][0]["from"]
        self.assertEqual(len(peers), 1)
        self.assertEqual(peers[0]["namespaceSelector"]["matchLabels"], {"kubernetes.io/metadata.name": "tailscale-operator"})
        self.assertEqual(peers[0]["podSelector"]["matchLabels"], {
            "tailscale.com/managed": "true",
            "tailscale.com/parent-resource-type": "ingress",
            "tailscale.com/parent-resource": "pulse-grafana-staging",
            "tailscale.com/parent-resource-ns": "observability",
        })
        pod = objects["Deployment"]["spec"]["template"]["spec"]
        self.assertFalse(pod["automountServiceAccountToken"])
        self.assertEqual(pod["containers"][0]["image"], "grafana/grafana:13.3.4")
        env = {entry["name"]: entry for entry in pod["containers"][0]["env"]}
        for key, value in {
            "GF_AUTH_PROXY_ENABLED": "true",
            "GF_AUTH_PROXY_HEADER_NAME": "Tailscale-User-Login",
            "GF_USERS_AUTO_ASSIGN_ORG_ROLE": "Viewer",
            "GF_AUTH_ANONYMOUS_ENABLED": "false",
            "GF_AUTH_BASIC_ENABLED": "false",
            "GF_SECURITY_DISABLE_INITIAL_ADMIN_CREATION": "true",
            # CVE-2026-142621: a Viewer reaches RCE through server-side (SQL)
            # expressions. This Grafana uses none, so the subsystem stays off.
            "GF_EXPRESSIONS_ENABLED": "false",
        }.items():
            self.assertEqual(env[key]["value"], value)
        self.assertIn("valueFrom", env["PULSE_DASHBOARD_PASSWORD"])
        dashboard = json.loads(objects["ConfigMap"]["data"]["staging.json"])
        self.assertEqual([panel["type"] for panel in dashboard["panels"]], ["timeseries", "logs", "table", "traces"])
        self.assertFalse(dashboard["editable"])

    def test_other_environments_and_namespaces_rejected(self):
        for args in [["-n", "observability", "--set", "environment=production"], ["-n", "tuist-staging"]]:
            result = subprocess.run(["helm", "template", "test", str(CHART), *args], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("staging-only", result.stderr)


KUBECTL = os.environ.get("KUBECTL", "kubectl")


def crd(group, kind, version="v1"):
    plural = kind.lower() + "s"
    return {"apiVersion": "apiextensions.k8s.io/v1", "kind": "CustomResourceDefinition",
            "metadata": {"name": f"{plural}.{group}"},
            "spec": {"group": group, "scope": "Namespaced",
                     "names": {"plural": plural, "kind": kind},
                     # No status subresource, so a test can create an object with its status.
                     "versions": [{"name": version, "served": True, "storage": True, "schema": {
                         "openAPIV3Schema": {"type": "object", "x-kubernetes-preserve-unknown-fields": True}}}]}}


def kubectl(*args, stdin=None):
    return subprocess.run([KUBECTL, *args], check=True, capture_output=True, text=True, input=stdin).stdout


def render(*args, server=True):
    command = ["helm", "template", "pulse-grafana-staging", str(CHART), "-n", "observability", *args]
    if server:
        command.append("--dry-run=server")
    rendered = subprocess.run(command, check=True, capture_output=True, text=True).stdout
    return rendered, {obj["kind"]: obj for obj in yaml.safe_load_all(rendered) if obj}


@unittest.skipUnless(os.environ.get("TUIST_HELM_TEST_UPGRADE") == "1",
                     "Set TUIST_HELM_TEST_UPGRADE=1 only on disposable K3s")
class PulseTLSTest(unittest.TestCase):
    """pulseTLS fails closed: https only once Pulse's serving Certificate is Ready."""

    @classmethod
    def setUpClass(cls):
        version = json.loads(kubectl("version", "-o", "json"))["serverVersion"]["gitVersion"]
        assert "k3s" in version, "PulseTLSTest requires disposable K3s"
        for group, kind in [("cert-manager.io", "Certificate"), ("external-secrets.io", "ExternalSecret")]:
            item = crd(group, kind)
            kubectl("apply", "-f", "-", stdin=json.dumps(item))
            kubectl("wait", "--for=condition=Established", f"crd/{item['metadata']['name']}")
        kubectl("apply", "-f", "-", stdin=json.dumps(
            {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "observability"}}))
        cls.plaintext, _ = render(server=False)

    @classmethod
    def tearDownClass(cls):
        kubectl("-n", "observability", "delete", "certificates", "--all")

    def given(self, ready=None, secret="pulse-frontend-cert"):
        kubectl("-n", "observability", "delete", "certificates", "--all")
        if ready is None:
            return
        certificate = {"apiVersion": "cert-manager.io/v1", "kind": "Certificate",
                       "metadata": {"name": "pulse-tls", "namespace": "observability"},
                       "spec": {"secretName": secret} if secret else {},
                       "status": {"revision": 3, "conditions": [
                           {"type": "Ready", "status": "True" if ready else "False"}]}}
        kubectl("create", "-f", "-", stdin=json.dumps(certificate))

    def test_switched_on_without_a_ready_certificate_refuses_to_render(self):
        # Plaintext here would send the dashboard password in the clear.
        for name, ready, secret in [("no certificate", None, "pulse-frontend-cert"),
                                    ("not ready", False, "pulse-frontend-cert"),
                                    ("no Secret named", True, None)]:
            with self.subTest(name):
                self.given(ready, secret)
                with self.assertRaises(subprocess.CalledProcessError) as error:
                    render("--set", "pulseTLS=true")
                self.assertIn("pulseTLS is on, but Certificate pulse-tls in observability is not Ready",
                              error.exception.stderr)

    def test_plaintext_with_the_switch_off(self):
        for name, ready in [("no certificate", None), ("ready certificate", True)]:
            with self.subTest(name):
                self.given(ready)
                rendered, _ = render("--set", "pulseTLS=false")
                self.assertEqual(rendered, self.plaintext)

    def test_ready_certificate_moves_both_sources_to_verified_tls(self):
        self.given(True)
        _, objects = render("--set", "pulseTLS=true")
        data = objects["ConfigMap"]["data"]
        plain = yaml.safe_load(data["datasources.yaml"])["datasources"]
        tls = yaml.safe_load(data["datasources-tls.yaml"])["datasources"]
        self.assertEqual(plain[0]["url"], "http://pulse.observability.svc.cluster.local:4000/v1/prometheus")
        self.assertEqual(tls[0]["url"], "https://pulse.observability.svc.cluster.local:4000/v1/prometheus")
        self.assertTrue(tls[0]["jsonData"]["tlsAuthWithCACert"])
        # The plugin verifies against `host` as given, so it must be a bare name.
        self.assertEqual(tls[1]["jsonData"]["host"], "pulse.observability.svc.cluster.local")
        self.assertEqual(tls[1]["jsonData"]["port"], 4000)
        self.assertTrue(tls[1]["jsonData"]["secure"])
        self.assertTrue(tls[1]["jsonData"]["tlsAuthWithCACert"])
        for source in tls:
            self.assertEqual(source["secureJsonData"]["tlsCACert"], "$PULSE_CA_CERT")
            self.assertNotIn("tlsSkipVerify", source["jsonData"])
        pod = objects["Deployment"]["spec"]["template"]
        self.assertEqual(pod["metadata"]["annotations"]["pulse-grafana/pulse-tls-revision"], "3")
        [init] = [c for c in pod["spec"]["initContainers"] if c["name"] == "datasource-config"]
        self.assertEqual(init["env"][0]["valueFrom"]["configMapKeyRef"],
                         {"name": "pulse-grafana-staging-overrides", "key": "PULSE_TLS_OVERRIDE", "optional": True})
        grafana = pod["spec"]["containers"][0]
        env = {entry["name"]: entry for entry in grafana["env"]}
        self.assertEqual(env["PULSE_CA_CERT"]["valueFrom"]["secretKeyRef"],
                         {"name": "pulse-frontend-cert", "key": "ca.crt"})
        mounts = {m["mountPath"]: m for m in grafana["volumeMounts"]}
        self.assertEqual(mounts["/etc/grafana/provisioning/datasources"]["name"], "datasources")
        self.assertNotIn("/etc/grafana/provisioning/datasources/datasources.yaml", mounts)

    def test_override_picks_the_plaintext_sources(self):
        self.given(True)
        _, objects = render("--set", "pulseTLS=true")
        [init] = [c for c in objects["Deployment"]["spec"]["template"]["spec"]["initContainers"]
                  if c["name"] == "datasource-config"]
        script = init["args"][0]
        for override, expected in [(None, "datasources-tls.yaml"), ("off", "datasources.yaml"),
                                   (" off\n", "datasources.yaml"), ("on", "datasources-tls.yaml")]:
            with self.subTest(override=override), tempfile.TemporaryDirectory() as root:
                root = pathlib.Path(root)
                (root / "config").mkdir()
                (root / "datasources").mkdir()
                for name in ("datasources.yaml", "datasources-tls.yaml"):
                    (root / "config" / name).write_text(name)
                env = {"PATH": os.environ["PATH"]}
                if override is not None:
                    env["PULSE_TLS_OVERRIDE"] = override
                local = script.replace("/config/", f"{root}/config/").replace("/datasources/", f"{root}/datasources/")
                subprocess.run(["sh", "-ec", local], check=True, env=env, capture_output=True)
                self.assertEqual((root / "datasources" / "datasources.yaml").read_text(), expected)


if __name__ == "__main__":
    unittest.main()
