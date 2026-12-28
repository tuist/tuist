#!/usr/bin/env python3
"""Tests main-only-secrets-check.py: layer caches of image builds, runners of signing jobs, and dispatched sources."""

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

    def test_a_published_image_is_built_on_a_runner_without_shared_docker_data(self):
        reason = "start with Docker data any main job can save"
        on = lambda runner, more="": f"build:\n  runs-on: {runner}\n{more}  steps:\n    - uses: docker/build-push-action@v6\n"
        for runner in ("tuist-linux", "tuist-linux-large", "tuist-linux-publisher", "[self-hosted, Tuist-Linux]"):
            self.rejects(reason, on(runner))
        self.rejects(reason, on("${{ matrix.runner }}", "  strategy: {matrix: {runner: [ubuntu-latest, tuist-linux-large]}}\n"))
        for command in ("docker push app", "docker --context x build .", "|\n        docker \\\n          build ."):
            self.rejects(reason, f"build:\n  runs-on: tuist-linux\n  steps:\n    - run: {command}\n")
        for runner in ("tuist-linux-publish", "tuist-linux-publish-large", "tuist-linux-xlarge", "ubuntu-latest"):
            self.accepts(on(runner))
        self.accepts("build:\n  runs-on: tuist-linux\n  steps:\n    - run: |\n        # docker build .\n        docker login ghcr.io\n")
        self.accepts(on("tuist-linux"), permissions="{contents: read}")

    def test_a_job_a_publisher_needs_is_built_there_too(self):
        def jobs(runner, step="run: docker save app -o image.tar"):
            return (
                f"image:\n  runs-on: {runner}\n  permissions: {{contents: read}}\n  steps:\n    - {step}\n"
                "check:\n  needs: image\n  permissions: {contents: read}\n  steps: []\n"
                "publish:\n  needs: [check]\n  runs-on: tuist-linux-publish\n  steps:\n    - run: docker load -i image.tar\n"
            )

        upload = "uses: actions/upload-artifact@v4"
        self.rejects("job image builds published images", jobs("tuist-linux"))
        self.rejects("job image builds published images", jobs("tuist-linux", upload))
        self.accepts(jobs("tuist-linux", "run: go test ./..."))
        cache = upload + "\n    - uses: actions/cache@v4\n      with: {path: _build}"
        self.rejects("job image publishes and restores", jobs("tuist-linux-publish", cache))
        self.accepts(jobs("tuist-linux-publish"))

    def test_a_release_is_built_in_a_container_there_too(self):
        def jobs(runner, container="  container: {image: swift}\n", token="contents: write"):
            return (
                f"build:\n  runs-on: ${{{{ matrix.runner }}}}\n{container}  permissions: {{contents: read}}\n"
                f"  strategy: {{matrix: {{include: [{{runner: ubuntu-latest}}, {{runner: {runner}}}]}}}}\n  steps: []\n"
                f"release:\n  needs: build\n  runs-on: tuist-linux\n  permissions: {{{token}}}\n  steps: []\n"
            )

        self.rejects("job build builds published images", jobs("tuist-linux-large"))
        self.accepts(jobs("tuist-linux-xlarge"))
        self.accepts(jobs("tuist-linux-large", container=""))
        self.accepts(jobs("tuist-linux-large", token="contents: read"))

    def test_a_publishing_job_restores_no_cache(self):
        volume = "build:\n  steps:\n    - uses: tuist/cache-volume@v1\n      with: {key: app, path: _build}\n"
        self.rejects("restores a cache any job can save", volume)
        self.rejects("restores a cache any job can save", volume.replace("tuist/cache-volume", "actions/cache/restore"))
        self.rejects("restores a cache any job can save", volume.replace("tuist/cache-volume", "tuist/module-cache"))
        self.rejects("restores a cache any job can save", volume.replace("tuist/cache-volume", "Swatinem/rust-cache"))
        for action, setting, off in (
            ("actions/setup-go", "cache", "false"),
            ("docker/setup-qemu-action", "cache-image", "false"),
            ("gradle/actions/setup-gradle", "cache-disabled", "true"),
        ):
            step = f"build:\n  steps:\n    - uses: {action}@v3\n"
            self.rejects(f"set {setting}: {off}", step)
            self.accepts(step + f"      with: {{{setting}: {off}}}\n")
            self.accepts(step, permissions="{contents: read}")
        self.accepts(volume, permissions="{contents: read}")
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            for path, body in {
                "actions/release/action.yml": "runs:\n  using: composite\n  steps:\n    - uses: tuist/cache-volume@v1\n",
                "workflows/deploy.yml": "on: push\npermissions: {packages: write}\njobs:\n  build:\n    steps:\n      - uses: ./.github/actions/release\n",
            }.items():
                file = root / ".github" / path
                file.parent.mkdir(parents=True)
                file.write_text(body)
            self.assertTrue(any("restores a cache any job can save" in error for error in module.check(root)))

    def test_a_signed_release_compiles_without_the_remote_cache(self):
        reason = "set TUIST_ENABLE_CACHING"

        def on(environment, value, step="{}"):
            return f"build:\n  runs-on: macos-latest\n  environment: {environment}\n  env: {{TUIST_ENABLE_CACHING: {value}}}\n  steps:\n    - run: tuist auth login\n      env: {step}\n"

        for value in ("'true'", "true", "\"${{ github.ref == 'refs/heads/main' }}\""):
            self.rejects(reason, on("apple-signing", value))
        self.rejects(reason, on("app-release", "'false'", "{TUIST_ENABLE_CACHING: 'true'}"))
        self.accepts(on("app-release", "'false'"))
        self.accepts(on("github-automation", "'true'"))
        self.accepts(on("apple-signing", "'true'"), permissions="{contents: read}")
        self.rejects(reason, on("apple-signing", "'true'"), permissions="{contents: write}")
        self.rejects(reason, on("apple-signing", "'false'").replace("  env: {TUIST_ENABLE_CACHING: 'false'}\n", "", 1))
        volume = on("apple-signing", "'false'") + "    - uses: tuist/xcode-cache@v1\n"
        self.rejects("restores a cache any job can save", volume, permissions="{contents: write}")


    def test_no_job_takes_an_artifact_from_another_run(self):
        reason = "takes an artifact from another run"

        def on(step):
            return f"build:\n  runs-on: windows-2022\n  steps:\n    - {step}\n"

        # A called workflow with a read-only token still builds what its caller signs.
        read_only = {"on": "workflow_call", "permissions": "{contents: read}"}
        download = "uses: actions/download-artifact@v4\n      with: {name: build"
        self.rejects(reason, on(download + ", run-id: '${{ steps.snapshot.outputs.run }}'}"), **read_only)
        self.rejects(reason, on("uses: dawidd6/action-download-artifact@v6"), **read_only)
        self.rejects(reason, on("run: gh run download 1 --name build"), **read_only)
        self.rejects(reason, on("run: gh api repos/tuist/tuist/actions/artifacts/$id/zip > build.zip"), **read_only)
        self.accepts(on(download + "}"), **read_only)
        self.accepts(on("run: cp app/build/artifacts/Tuist.zip ."), **read_only)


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


class DispatchedSources(unittest.TestCase):
    BUILD = "build:\n  needs: prepare\n  uses: ./.github/workflows/build.yml\n  with: {{ref: \"{ref}\"}}\n  secrets: inherit\n"

    def rejected(self, body, on="{workflow_dispatch: {inputs: {branch: {}}}}"):
        return [e for e in errors(body, on=on, permissions="{contents: read}") if "dispatch input" in e]

    def prepare(self, ref, extra=""):
        return f"prepare:\n{extra}  steps:\n    - uses: actions/checkout@v4\n      with: {{ref: \"{ref}\"}}\n"

    def test_a_dispatch_input_never_chooses_the_commit_next_to_main_only_credentials(self):
        resolved = self.BUILD.format(ref="${{ needs.prepare.outputs.sha }}")
        for ref in (
            "${{ inputs.branch }}",
            "${{ github.event.inputs.branch }}",
            "${{ inputs.branch == '' && 'main' || inputs.branch }}",
            "refs/heads/${{ inputs.branch }}",
        ):
            self.assertTrue(self.rejected(self.prepare(ref) + resolved), ref)
            self.assertTrue(self.rejected(self.BUILD.format(ref=ref)), ref)
        self.assertTrue(self.rejected(self.prepare("${{ env.SOURCE }}", "  env: {SOURCE: \"${{ inputs.branch }}\"}\n") + resolved))
        self.assertTrue(self.rejected(self.prepare("${{ inputs.branch }}", "  environment: github-automation\n")))
        self.assertEqual(self.rejected(self.prepare("${{ github.event.repository.default_branch }}") + resolved), [])

    def test_other_workflows_may_check_out_an_input(self):
        checkout = self.prepare("${{ inputs.branch }}")
        self.assertEqual(self.rejected(checkout), [])
        self.assertEqual(self.rejected(self.prepare("${{ inputs.branch }}", "  environment: server-k8s-staging\n")), [])
        self.assertEqual(self.rejected(self.prepare("${{ inputs.ref }}", "  environment: apple-signing\n"), on="{workflow_call: {inputs: {ref: {}}}}"), [])


class TranslationsKey(unittest.TestCase):
    def found(self, mode):
        body = "translate:\n  environment: l10n-publish\n" + (f"  cache-mode: {mode}\n" if mode else "")
        body += "  steps:\n    - uses: tuist/l10n@0.4.0\n      with: {key: '${{ secrets.L10N_APP_PRIVATE_KEY }}'}\n"
        return errors(body, permissions="{contents: write}")

    def test_its_job_has_no_access_to_the_actions_cache(self):
        self.assertEqual(self.found("none"), [])
        for mode in (None, "read", "write", "write-only"):
            self.assertTrue(any("cache-mode: none" in error for error in self.found(mode)), mode)


if __name__ == "__main__":
    unittest.main()
