#!/usr/bin/env python3
"""Tests main-only-secrets-check.py: layer caches of image builds, and runners of signing jobs."""

import importlib.util
import pathlib
import tempfile
import textwrap
import unittest

spec = importlib.util.spec_from_file_location("check", pathlib.Path(__file__).with_name("main-only-secrets-check.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

MAIN = "github.ref == 'refs/heads/main'"
CACHE = "'type=registry,ref=ghcr.io/tuist/app:buildcache,mode=max'"


def errors(job, on="push", permissions="{contents: read, packages: write}", file="image.yml"):
    with tempfile.TemporaryDirectory() as directory:
        workflows = pathlib.Path(directory, ".github/workflows")
        workflows.mkdir(parents=True)
        head = f"on: {on}\n" + (f"permissions: {permissions}\n" if permissions else "") + "jobs:\n"
        (workflows / file).write_text(head + textwrap.indent(textwrap.dedent(job), "  "))
        return module.check(pathlib.Path(directory))


def build(inputs, condition="", ref=""):
    checkout = f"\n      with: {{ref: \"{ref}\"}}" if ref else ""
    return f"""\
build:{condition and f'''
  if: {condition}'''}
  steps:
    - uses: actions/checkout@v4{checkout}
    - uses: docker/build-push-action@v6
      with:
{textwrap.indent(textwrap.dedent(inputs), '        ')}
"""


class LayerCaches(unittest.TestCase):
    def accepts(self, *args, **kwargs):
        self.assertEqual(errors(*args, **kwargs), [])

    def rejects(self, reason, *args, **kwargs):
        found = errors(*args, **kwargs)
        self.assertTrue(any(reason in error for error in found), found)

    def test_a_publishing_job_never_uses_a_cache_any_main_job_can_write(self):
        self.rejects("type=gha", build("cache-from: type=gha,scope=app"))
        self.rejects("type=gha", build("cache-from: |\n  type=registry,ref=ghcr.io/tuist/app:buildcache\n  type=gha,scope=app"))
        self.rejects("type=gha", build("cache-from: type=gha"), on="workflow_call", permissions=None)
        self.rejects("persistent builder", "build:\n  steps:\n    - uses: ./.github/actions/setup-docker-builder\n")
        self.accepts(build("cache-from: type=registry,ref=ghcr.io/tuist/app:buildcache"))
        self.accepts(build("cache-from: type=gha\ncache-to: type=gha,mode=max"), permissions="{contents: read}")

    def test_only_a_build_of_main_writes_a_registry_cache(self):
        self.accepts(build(f"cache-to: ${{{{ {MAIN} && {CACHE} || '' }}}}"))
        self.accepts(build("cache-to: type=local,dest=${{ runner.temp }}/cache"))
        for value in (
            CACHE.strip("'"),
            f"${{{{ {CACHE} }}}}",
            f"${{{{ ({MAIN} || inputs.force) && {CACHE} || '' }}}}",
            f"${{{{ {MAIN} || inputs.force && {CACHE} || '' }}}}",
            f"${{{{ {MAIN} && {CACHE} || {CACHE} }}}}",
            f"${{{{ github.ref != 'refs/heads/main' && {CACHE} || '' }}}}",
            "${{ env.CACHE_TO }}",
        ):
            self.rejects("writes a registry layer cache", build(f'cache-to: "{value}"'))

    def test_a_build_of_another_commit_does_not_write_the_cache(self):
        ref = "${{ inputs.commit_sha || github.sha }}"
        same = "(inputs.commit_sha || github.sha) == github.sha"
        self.rejects("writes a registry layer cache", build(f"cache-to: ${{{{ {MAIN} && {CACHE} || '' }}}}", ref=ref))
        self.accepts(build(f"cache-to: ${{{{ {MAIN} && {same} && {CACHE} || '' }}}}", ref=ref))

    def test_a_pull_request_never_gets_a_token_that_writes_packages(self):
        on = "[push, pull_request]"
        reason = "in a pull request run"
        self.rejects(reason, build("push: true"), on=on)
        self.rejects(reason, build("push: true", "always() && (github.event_name != 'pull_request' || inputs.force)"), on=on)
        self.accepts(build("push: true", "always() && github.event_name != 'pull_request'"), on=on)
        self.accepts(build("push: true"), on=on, permissions="{contents: read}")
        self.rejects(reason, build("push: true"), on=on, permissions=None)
        call = "build:\n  uses: ./.github/workflows/publish.yml\n"
        self.rejects(reason, call, on=on)
        self.accepts(call + "  if: github.event_name != 'pull_request'\n", on=on)
        self.rejects("pull_request_target", build("push: true", "github.event_name != 'pull_request'"), on="pull_request_target")

    def test_a_job_needing_one_a_pull_request_skips_is_skipped_too(self):
        plan = "plan:\n  if: github.event_name != 'pull_request'\n  steps: []\n"
        on = "[push, pull_request]"
        self.accepts(plan + "build:\n  needs: plan\n  steps: []\n", on=on)
        self.accepts(plan + "build:\n  needs: [plan]\n  if: always() && needs.plan.outputs.release == 'true'\n  steps: []\n", on=on)
        for condition in ("always()", "success() || github.actor == 'x'"):
            self.rejects("job build can write packages", plan + f"build:\n  needs: plan\n  if: {condition}\n  steps: []\n", on=on)

    def test_a_composite_attaches_a_build_output_volume_only_on_mains_own_commit(self):
        def release(condition, ref, revision):
            with tempfile.TemporaryDirectory() as directory:
                root = pathlib.Path(directory)
                action = root / ".github/actions/release/action.yml"
                action.parent.mkdir(parents=True)
                action.write_text(
                    "runs:\n  using: composite\n  steps:\n    - uses: tuist/cache-volume@v1\n"
                    + (f"      if: {condition}\n" if condition else "")
                    + "      with: {key: xcresult-processor-release-mix-v2, path: ~/x}\n"
                )
                workflow = root / ".github/workflows/deploy.yml"
                workflow.parent.mkdir(parents=True)
                workflow.write_text(
                    "on: push\npermissions: {contents: read}\njobs:\n  build:\n    steps:\n"
                    f"      - uses: actions/checkout@v4\n        with: {{ref: \"{ref}\"}}\n"
                    f"      - uses: ./.github/actions/release\n        with: {{revision: \"{revision}\"}}\n"
                )
                return any("attaches the deployment build-output cache" in error for error in module.check(root))

        gate = f"{MAIN} && inputs.revision == github.sha"
        sha, other = "${{ github.sha }}", "${{ env.DEPLOY_SHA }}"
        self.assertFalse(release(gate, sha, sha))
        self.assertFalse(release(gate, other, other))
        self.assertTrue(release("", sha, sha))
        self.assertTrue(release(MAIN, other, other))
        self.assertTrue(release("inputs.revision == github.sha", sha, sha))
        # Builds another commit than the one it compares.
        self.assertTrue(release(gate, other, sha))
        # A false condition passed through an input is the truthy string 'false'.
        self.assertTrue(release(f"{MAIN} && inputs.revision", other, "${{ env.DEPLOY_SHA == github.sha }}"))
        self.assertTrue(release("inputs.revision", sha, f"${{{{ {MAIN} }}}}"))
        self.assertTrue(release(gate, other, "env.DEPLOY_SHA"))


class SigningRunners(unittest.TestCase):
    def rejected(self, runner, environment="apple-signing", secret="", job="sign", file="image.yml"):
        body = f"{job}:\n  runs-on: {runner}\n  environment: {environment}\n  steps:\n    - run: sign\n"
        if secret:
            body += f"      env: {{TOKEN: '${{{{ secrets.{secret} }}}}'}}\n"
        return [e for e in errors(body, permissions="{contents: read}", file=file) if "signing credential" in e or "no longer signs" in e]

    def test_a_signing_job_runs_only_on_github_hosted_runners(self):
        self.assertEqual(self.rejected("macos-latest"), [])
        for runner in ("tuist-macos", "tuist-linux", "macos-27", "[self-hosted, macos]", "{group: default}", "'${{ inputs.runner }}'"):
            self.assertTrue(self.rejected(runner), runner)

    def test_a_job_signs_when_its_environment_or_a_secret_says_so(self):
        gated = "\"${{ github.ref == 'refs/heads/main' && 'apple-signing' || '' }}\""
        for environment in ("apple-signing-renewal", "{name: app-release}", gated):
            self.assertTrue(self.rejected("tuist-macos", environment), environment)
        self.assertTrue(self.rejected("tuist-macos", "\"${{ inputs.environment }}\"", "RELEASE_OP_SERVICE_ACCOUNT_TOKEN"))
        self.assertEqual(self.rejected("tuist-linux", "github-automation"), [])

    def test_the_exceptions_are_exact_and_go_away_with_the_move(self):
        self.assertEqual(self.rejected("tuist-macos", job="app-device-build", file="app.yml"), [])
        self.assertTrue(any("job other " in e for e in self.rejected("tuist-macos", job="other", file="app.yml")))
        self.assertIn("no longer signs", self.rejected("macos-latest", job="app-device-build", file="app.yml")[0])


if __name__ == "__main__":
    unittest.main()
