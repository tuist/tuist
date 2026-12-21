#!/usr/bin/env python3
"""Check that macOS sandboxes boot the runners' images, with the runners' defaults."""

import hashlib
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

CHART = Path(__file__).resolve().parent
ENVIRONMENTS = ("staging", "canary", "production")


def documents(source):
    result = subprocess.run(
        ["yq", "-o=json", "-I=0", "."], input=source, text=True,
        capture_output=True, check=True,
    )
    return [json.loads(line) for line in result.stdout.splitlines() if line != "null"]


def digest(kind, key):
    return "sha256:" + hashlib.sha256(f"{kind}/{key}".encode()).hexdigest()


def resolved_digests():
    """Every runner image key resolved, as a deploy resolves them, so bundles render."""
    common = documents((CHART / "values-managed-common.yaml").read_text())[0]["runnersFleet"]
    keys = [xcode["xcodeVersion"] for xcode in common["xcodeVersions"]]
    for release in common.get("macosVersions", []):
        if release["osVersion"] != "macos-26":
            keys += [f"{xcode}-{release['osVersion']}" for xcode in release.get("xcodeVersions", [])]
    for bundle in common.get("bundles", []):
        os_version = bundle.get("osVersion", "macos-26")
        keys.append(bundle["name"] if os_version == "macos-26" else f"{bundle['name']}-{os_version}")
    return {"runnersFleet": {
        "runnerImageDigests": {key: digest("standalone", key) for key in keys},
        "runnerImageStackedDigests": {key: digest("stacked", key) for key in keys},
    }}


class MacosSandboxImagesTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.digests = tempfile.NamedTemporaryFile("w", suffix=".yaml", delete=False)
        json.dump(resolved_digests(), cls.digests)
        cls.digests.close()

    @classmethod
    def tearDownClass(cls):
        Path(cls.digests.name).unlink()

    def render(self, environment, resolved=True, settings=(), failure=None):
        values = ["values-managed-common.yaml", f"values-managed-{environment}.yaml", "values-ci.yaml"]
        arguments = ["--namespace", f"tuist-{environment}"]
        for value in values:
            arguments.extend(["-f", str(CHART / value)])
        if resolved:
            arguments.extend(["-f", self.digests.name])
        for setting in settings:
            arguments.extend(["--set", setting])
        result = subprocess.run(["helm", "template", "tuist", str(CHART), *arguments], text=True, capture_output=True)
        if failure:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(failure, result.stderr)
            return []
        self.assertEqual(result.returncode, 0, result.stderr)
        # The sandboxd DaemonSets render in the runner-nodes release, as the
        # deploy renders it (server-deployment.yml), with the same values.
        nodes = subprocess.run(
            ["helm", "template", "tuist-runner-nodes", str(CHART.parent / "runner-nodes"),
             "-f", str(CHART / "values.yaml"), *arguments,
             "--set", "tuistRelease=tuist", "--set", "runnerNodes.ownRelease=true"],
            text=True, capture_output=True)
        self.assertEqual(nodes.returncode, 0, nodes.stderr)
        return documents(result.stdout) + documents(nodes.stdout)

    def rack(self, docs):
        """The rack's macOS sandbox templates and its CI pools' images, keyed by image key.

        `linux-*` templates boot their own Linux image (sandboxes.macos.linuxImage),
        which no CI pool runs, so they are left out."""
        control = next(doc for doc in docs if doc["kind"] == "DaemonSet"
                       and doc["metadata"]["name"] == "tuist-macos-sandboxd-rack")
        config = json.loads(control["spec"]["template"]["metadata"]["annotations"]["tuist.dev/macos-sandbox-config"])
        templates = {template["template"]: template["image"] for template in config["templates"]
                     if not template["template"].startswith("linux-")}
        fleet = control["spec"]["template"]["spec"]["nodeSelector"]["tuist.dev/fleet"]
        pools = {}
        for doc in docs:
            labels = doc["metadata"].get("labels", {})
            if (doc["kind"] == "RunnerPool" and doc["spec"].get("fleetSelector") == fleet
                    and "tuist.dev/macos-sandbox-warm" not in labels
                    and not doc["metadata"]["name"].endswith("-candidate")):
                key = labels.get("tuist.dev/xcode-bundle") or labels.get("tuist.dev/xcode-version")
                if key:
                    pools[key] = doc["spec"]["image"]
        return templates, pools

    def server_env(self, docs):
        server = next(doc for doc in docs if doc["kind"] == "Deployment"
                      and doc["metadata"]["name"] == "tuist-tuist-server")
        return {item["name"]: item.get("value") for item in server["spec"]["template"]["spec"]["containers"][0]["env"]}

    def test_sandboxes_boot_every_runner_image_and_no_other(self):
        for environment in ENVIRONMENTS:
            with self.subTest(environment=environment):
                templates, pools = self.rack(self.render(environment))
                self.assertEqual(set(templates.values()), set(pools.values()))
            # Before a deploy resolves the digests, bundles render no pools: the
            # default then boots its release's image by tag, which runners have
            # no pool of either, and every other image is still the runners'.
            with self.subTest(environment=environment, resolved=False):
                templates, pools = self.rack(self.render(environment, resolved=False))
                self.assertEqual(set(templates.values()) - {templates["macos"]}, set(pools.values()) - {templates["macos"]})

    def test_sandboxes_default_to_the_runner_default(self):
        for environment in ENVIRONMENTS:
            with self.subTest(environment=environment):
                docs = self.render(environment)
                env = self.server_env(docs)
                xcode = next(x["xcodeVersion"] for x in json.loads(env["TUIST_RUNNER_MACOS_XCODE_VERSIONS"])
                             if x.get("default"))
                os_version = next((r["osVersion"] for r in json.loads(env["TUIST_RUNNER_MACOS_OS_VERSIONS"])
                                   if r.get("default")), "macos-26")
                bundles = json.loads(env["TUIST_RUNNER_MACOS_BUNDLES"])
                key = next((b["name"] for b in bundles if b["osVersion"] == os_version
                            and xcode in b["xcodeVersions"] and not b["flagged"]), xcode)
                templates, pools = self.rack(docs)
                self.assertEqual(templates["macos"], pools[key])
                self.assertEqual(env["TUIST_MACOS_SANDBOX_XCODE_VERSIONS"].split(",")[0], xcode)
                self.assertEqual(json.loads(env["TUIST_MACOS_SANDBOX_BUNDLES"]),
                                 [b for b in bundles if not b["flagged"]])

    def test_sandboxes_take_no_image_list_of_their_own(self):
        for setting in ("sandboxes.macos.xcodeVersion=26.6", "sandboxes.macos.bundles={bundle-26}"):
            with self.subTest(setting=setting):
                self.render("production", settings=(setting,), failure="was removed")


if __name__ == "__main__":
    unittest.main()
