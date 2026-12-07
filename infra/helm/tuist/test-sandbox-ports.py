#!/usr/bin/env python3
"""Check the HTTPS gateway's rollout gates and rendered trust boundaries."""

import json
import subprocess
import unittest
from pathlib import Path

CHART = Path(__file__).resolve().parent
ROOT = CHART.parents[2]
PLATFORM = CHART.parent / "platform"


def documents(source):
    result = subprocess.run(
        ["yq", "-o=json", "-I=0", "."], input=source, text=True,
        capture_output=True, check=True,
    )
    return [json.loads(line) for line in result.stdout.splitlines() if line != "null"]


def resource(docs, kind, name):
    return next(doc for doc in docs if doc["kind"] == kind and doc["metadata"]["name"] == name)


class SandboxPortsTests(unittest.TestCase):
    def render(self, environment="staging", settings=(), platform=False, failure=None):
        chart = PLATFORM if platform else CHART
        release = "platform" if platform else "tuist"
        namespace = "platform" if platform else f"tuist-{environment}"
        if platform:
            overlay = "values-tuist.yaml" if environment == "production" else f"values-tuist-{environment}.yaml"
            values = ["values-hetzner.yaml", overlay]
        elif environment == "self-hosted":
            values = ["values-self-hosted-ci.yaml", "values-ci.yaml"]
        else:
            values = ["values-managed-common.yaml", f"values-managed-{environment}.yaml", "values-ci.yaml"]
        command = ["helm", "template", release, str(chart), "--namespace", namespace]
        for value in values:
            command.extend(["-f", str(chart / value)])
        for setting in settings:
            command.extend(["--set", setting])
        result = subprocess.run(command, text=True, capture_output=True)
        if failure:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(failure, result.stderr)
            return []
        self.assertEqual(result.returncode, 0, result.stderr)
        return documents(result.stdout)

    def test_only_staging_and_canary_run_and_advertise_the_gateway(self):
        with self.subTest(environment="self-hosted"):
            docs = self.render("self-hosted")
            self.assertFalse(any("sandbox-ports" in doc["metadata"]["name"] for doc in docs))
            self.assertNotIn("TUIST_SANDBOX_PORTS_", json.dumps(docs))
        with self.subTest(environment="production"):
            # Production serves HTTPS for verification but does not advertise the domain to users yet.
            docs = self.render("production")
            resource(docs, "Deployment", "tuist-tuist-sandbox-ports")
            ingress = resource(docs, "Ingress", "tuist-tuist-sandbox-ports")
            self.assertEqual(ingress["spec"]["rules"][0]["host"], "*.ports.tuist.run")
            resource(docs, "Certificate", "tuist-tuist-sandbox-ports")
            self.assertNotIn("TUIST_SANDBOX_PORTS_DOMAIN", json.dumps(docs))
        for environment, domain in (("staging", "ports.staging.tuist.run"), ("canary", "ports.canary.tuist.run")):
            with self.subTest(environment=environment):
                docs = self.render(environment)
                resource(docs, "Deployment", "tuist-tuist-sandbox-ports")
                resource(docs, "Ingress", "tuist-tuist-sandbox-ports")
                resource(docs, "Certificate", "tuist-tuist-sandbox-ports")
                server = resource(docs, "Deployment", "tuist-tuist-server")["spec"]["template"]["spec"]["containers"][0]
                env = {item["name"]: item.get("value") for item in server["env"]}
                self.assertEqual(env["TUIST_SANDBOX_PORTS_DOMAIN"], domain)
        for environment in ("staging", "canary", "production"):
            with self.subTest(dns=environment):
                docs = self.render(environment, platform=True)
                self.assertFalse(any("sandbox-ports" in doc["metadata"]["name"] for doc in docs))

    def test_private_gateway_identity_network_and_image(self):
        docs = self.render(settings=(
            "sandboxPorts.enabled=true", "sandboxPorts.ingress.enabled=false", "sandboxPorts.advertise=false",
            "server.image.tag=sha-test123",
            "global.nodeSelector.disk=ssd", "global.nodeSelector.node\\.cluster\\.x-k8s\\.io/pool=other",
        ))
        gateway = resource(docs, "Deployment", "tuist-tuist-sandbox-ports")["spec"]
        pod = gateway["template"]["spec"]
        self.assertEqual(gateway["replicas"], 2)
        self.assertEqual(gateway["strategy"]["rollingUpdate"]["maxUnavailable"], 0)
        self.assertEqual(pod["nodeSelector"], {"disk": "ssd", "node.cluster.x-k8s.io/pool": "general"})
        self.assertFalse(pod["automountServiceAccountToken"])
        self.assertEqual(pod["serviceAccountName"], "tuist-tuist-sandbox-ports")
        token = pod["volumes"][0]["projected"]["sources"][0]["serviceAccountToken"]
        self.assertEqual(token["audience"], "tuist-sandbox-ports")
        self.assertEqual(token["expirationSeconds"], 3600)
        container = pod["containers"][0]
        self.assertEqual(container["image"], "ghcr.io/tuist/sandbox-ports:sha-test123")
        self.assertTrue(container["securityContext"]["readOnlyRootFilesystem"])
        env = {item["name"]: item.get("value") for item in container["env"]}
        self.assertEqual(env["CONTROL_URL"], "http://tuist-tuist-server.tuist-staging.svc.cluster.local:80/_internal/sandboxes/ports")
        server = resource(docs, "Deployment", "tuist-tuist-server")["spec"]["template"]["spec"]
        env = {item["name"]: item.get("value") for item in server["containers"][0]["env"]}
        self.assertEqual(env["TUIST_SANDBOX_PORTS_SERVICE_ACCOUNT_USERNAME"],
                         "system:serviceaccount:tuist-staging:tuist-tuist-sandbox-ports")
        self.assertNotIn("TUIST_SANDBOX_PORTS_DOMAIN", env)
        self.assertFalse(any(doc["kind"] == "Ingress" and doc["metadata"]["name"] == "tuist-tuist-sandbox-ports" for doc in docs))
        policy = resource(docs, "NetworkPolicy", "tuist-tuist-sandbox-ports")["spec"]
        self.assertEqual(policy["policyTypes"], ["Ingress", "Egress"])
        self.assertEqual(len(policy["egress"]), 3)
        relay = policy["egress"][2]
        self.assertEqual(relay["to"][0]["namespaceSelector"]["matchLabels"],
                         {"kubernetes.io/metadata.name": "tailscale-operator"})
        self.assertEqual(relay["to"][0]["podSelector"]["matchLabels"],
                         {"tailscale.com/parent-resource": "macmini-egress", "tailscale.com/parent-resource-type": "proxygroup"})
        self.assertNotIn("ports", relay)  # ProxyGroup maps 5910 to a dynamic Pod port.
        self.assertNotIn("ipBlock", json.dumps(policy))
        paths = resource(docs, "Ingress", "tuist-tuist-server")["spec"]["rules"][0]["http"]["paths"]
        internal = next(path for path in paths if path["path"] == "/_internal/sandboxes/ports")
        self.assertEqual(internal["pathType"], "Prefix")
        self.assertEqual(internal["backend"]["service"]["name"], "tuist-tuist-sandbox-ports")

    def test_ingress_can_be_verified_before_advertising(self):
        for advertise in (False, True):
            with self.subTest(advertise=advertise):
                docs = self.render(settings=("sandboxPorts.enabled=true", "sandboxPorts.ingress.enabled=true",
                                             f"sandboxPorts.advertise={str(advertise).lower()}"))
                ingress = resource(docs, "Ingress", "tuist-tuist-sandbox-ports")
                annotations = ingress["metadata"]["annotations"]
                self.assertEqual(annotations["tuist.dev/sandbox-ports"], "true")
                for name, value in (("proxy-buffering", "off"), ("proxy-request-buffering", "off"),
                                    ("proxy-next-upstream", "off"), ("enable-access-log", "false")):
                    self.assertEqual(annotations[f"nginx.ingress.kubernetes.io/{name}"], value)
                self.assertEqual(annotations["external-dns.alpha.kubernetes.io/cloudflare-proxied"], "false")
                hostname = "*.ports.staging.tuist.run"
                self.assertEqual(ingress["spec"]["rules"][0]["host"], hostname)
                certificate = resource(docs, "Certificate", "tuist-tuist-sandbox-ports")["spec"]
                self.assertEqual(certificate["dnsNames"], [hostname])
                self.assertEqual(certificate["secretName"], ingress["spec"]["tls"][0]["secretName"])
                self.assertEqual(certificate["issuerRef"]["name"], "letsencrypt-cloudflare")
                self.assertEqual("TUIST_SANDBOX_PORTS_DOMAIN" in json.dumps(docs), advertise)

    def test_incomplete_activation_fails_closed(self):
        self.render(settings=("sandboxPorts.enabled=false", "sandboxPorts.ingress.enabled=false", "sandboxPorts.advertise=true"),
                    failure="requires the gateway and its HTTPS ingress")
        self.render(settings=("sandboxPorts.enabled=true", "sandboxPorts.ingress.enabled=false", "sandboxPorts.advertise=true"),
                    failure="requires the gateway and its HTTPS ingress")
        self.render(settings=("sandboxPorts.enabled=true", "sandboxPorts.domain="), failure="sandboxPorts.domain is required")
        self.render(settings=("sandboxPorts.enabled=true", "server.enabled=false"), failure="requires server.enabled")

    def test_each_issuer_follows_only_its_own_delegated_challenge(self):
        zones = {"staging": "ports.staging.tuist.run", "canary": "ports.canary.tuist.run", "production": "ports.tuist.run"}
        for environment, zone in zones.items():
            with self.subTest(environment=environment):
                issuer = resource(self.render(environment, platform=True), "ClusterIssuer", "letsencrypt-cloudflare")
                solvers = issuer["spec"]["acme"]["solvers"]
                delegated = [s for s in solvers if s["dns01"].get("cnameStrategy")]
                self.assertEqual([s["selector"]["dnsZones"] for s in delegated], [[zone]])
                self.assertEqual(delegated[0]["dns01"]["cloudflare"], solvers[-1]["dns01"]["cloudflare"])
                self.assertNotIn("cnameStrategy", solvers[-1]["dns01"])

    def test_each_environment_uses_its_own_domain_and_origin_name(self):
        # Each cluster's external-dns owns its origin name; a shared name would flap between clusters.
        for environment, domain, origin in (("staging", "ports.staging.tuist.run", "ports-origin-staging.tuist.dev"),
                                            ("canary", "ports.canary.tuist.run", "ports-origin-canary.tuist.dev"),
                                            ("production", "ports.tuist.run", "ports-origin.tuist.dev")):
            with self.subTest(environment=environment):
                docs = self.render(environment, settings=("sandboxPorts.enabled=true", "sandboxPorts.ingress.enabled=true",
                                                         "sandboxPorts.advertise=true"))
                ingress = resource(docs, "Ingress", "tuist-tuist-sandbox-ports")
                self.assertEqual(ingress["spec"]["rules"][0]["host"], f"*.{domain}")
                annotations = ingress["metadata"]["annotations"]
                self.assertEqual(annotations["external-dns.alpha.kubernetes.io/hostname"], origin)
                self.assertEqual(annotations["external-dns.alpha.kubernetes.io/cloudflare-proxied"], "false")
                server = resource(docs, "Deployment", "tuist-tuist-server")["spec"]["template"]["spec"]["containers"][0]
                env = {item["name"]: item.get("value") for item in server["env"]}
                self.assertEqual(env["TUIST_SANDBOX_PORTS_DOMAIN"], domain)

    def test_both_deployment_paths_build_the_gateway(self):
        for workflow in ("server-deployment.yml", "server-production-deployment.yml"):
            with self.subTest(workflow=workflow):
                doc = documents((ROOT / ".github/workflows" / workflow).read_text())[0]
                images = doc["jobs"]["build-images"]["strategy"]["matrix"]["include"]
                image = next(item for item in images if item["image"] == "tuist/sandbox-ports")
                self.assertEqual(image["context"], ".")
                self.assertEqual(image["file"], "./infra/sandbox-ports/Dockerfile")


if __name__ == "__main__":
    unittest.main()
