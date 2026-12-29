#!/usr/bin/env python3
"""Fails when the CAPI operator release can ship an image main did not build.

The production cascade builds the operator image before the release lock
(server-production-deployment.yml, build-capi-operator) and the release stage
(server-release-stage.yml, release-capi-scaleway) gives it its version and
`latest` tags. Every same-repository pull request job whose token has
`packages: write` can push any tag of that GHCR package, so:

- The release stage tags the digest build-capi-operator pushed
  (`imagetools create ... "$IMAGE@$DIGEST"`), never a `:sha-<commit>` tag,
  and the cascade passes that digest to it as an input.
- build-capi-operator's token gets only `contents: read` and
  `packages: write`. Its layer cache follows the main-only registry cache rule
  that main-only-secrets-check.py enforces.
- capi-provider-scaleway-applesilicon-image.yml's jobs that run on pull
  requests get no `packages: write` and do not persist checkout credentials.
- translations.yml runs tuist/l10n, with write permissions and an Atlas key,
  by commit SHA.

Usage: capi-image-provenance-check.py [repository root]
"""

import pathlib
import re
import sys

import yaml

SHA = re.compile(r"@[0-9a-f]{40}$")


def load(root, name):
    data = yaml.safe_load((root / ".github/workflows" / name).read_text())
    # PyYAML reads the `on:` key as True.
    if True in data:
        data["on"] = data.pop(True)
    return data


def steps(job):
    return job.get("steps") or []


def check_release_stage(root, errors):
    wf = load(root, "server-release-stage.yml")
    inputs = ((wf["on"].get("workflow_call") or {}).get("inputs")) or {}
    if "capi-operator-digest" not in inputs:
        errors.append("server-release-stage.yml: workflow_call has no capi-operator-digest input")
    job = wf["jobs"]["release-capi-scaleway"]
    tagging = [s for s in steps(job) if "imagetools create" in (s.get("run") or "")]
    if not tagging:
        errors.append("server-release-stage.yml: release-capi-scaleway has no imagetools create step")
    for step in tagging:
        run = step["run"]
        text = run + "\n" + "\n".join(str(v) for v in (step.get("env") or {}).values())
        if ":sha-" in text:
            errors.append(
                f"server-release-stage.yml: step '{step.get('name')}' re-tags a ':sha-' tag; "
                "tag the digest build-capi-operator pushed instead"
            )
        for line in run.splitlines():
            if "imagetools create" in line and not re.search(r'@\$\{?DIGEST\}?"?\s*$', line.strip()):
                errors.append(
                    f"server-release-stage.yml: '{line.strip()}' does not tag \"$IMAGE@$DIGEST\""
                )
        digest_env = (step.get("env") or {}).get("DIGEST", "")
        if "inputs.capi-operator-digest" not in str(digest_env):
            errors.append(
                f"server-release-stage.yml: step '{step.get('name')}' does not take DIGEST from inputs.capi-operator-digest"
            )


def check_cascade(root, errors):
    wf = load(root, "server-production-deployment.yml")
    jobs = wf["jobs"]
    build = jobs["build-capi-operator"]
    digest = str((build.get("outputs") or {}).get("digest", ""))
    if "outputs.digest" not in digest:
        errors.append("server-production-deployment.yml: build-capi-operator does not output the pushed digest")
    perms = build.get("permissions")
    if perms != {"contents": "read", "packages": "write"}:
        errors.append(
            "server-production-deployment.yml: build-capi-operator permissions must be exactly "
            f"contents: read, packages: write (got {perms!r})"
        )
    release_with = jobs["release"].get("with") or {}
    if "needs.build-capi-operator.outputs.digest" not in str(release_with.get("capi-operator-digest", "")):
        errors.append(
            "server-production-deployment.yml: release does not pass build-capi-operator's digest "
            "as capi-operator-digest"
        )


def runs_on_pull_requests(job):
    # Only a conjunct excludes pull requests; the test jobs' `draft == false ||
    # github.event_name != 'pull_request'` still runs them.
    condition = " ".join(str(job.get("if", "")).split())
    guard = "github.event_name != 'pull_request'"
    return not (condition == guard or f"&& {guard}" in condition) or "||" in condition.split(f"&& {guard}")[-1]


def check_image_workflow(root, errors):
    name = "capi-provider-scaleway-applesilicon-image.yml"
    wf = load(root, name)
    workflow_perms = wf.get("permissions") or {}
    for job_id, job in wf["jobs"].items():
        if not runs_on_pull_requests(job):
            continue
        perms = job.get("permissions", workflow_perms)
        if isinstance(perms, str) and "write" in perms or isinstance(perms, dict) and perms.get("packages") == "write":
            errors.append(f"{name}: job '{job_id}' runs on pull requests with packages: write")
        for step in steps(job):
            if str(step.get("uses", "")).startswith("actions/checkout@"):
                if (step.get("with") or {}).get("persist-credentials") is not False:
                    errors.append(
                        f"{name}: job '{job_id}' runs on pull requests and persists checkout credentials"
                    )


def check_translations(root, errors):
    wf = load(root, "translations.yml")
    for job_id, job in wf["jobs"].items():
        for step in steps(job):
            uses = str(step.get("uses", ""))
            if uses.startswith("tuist/l10n@") and not SHA.search(uses):
                errors.append(f"translations.yml: job '{job_id}' uses {uses} by tag, not commit SHA")


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
    errors = []
    for check in (check_release_stage, check_cascade, check_image_workflow, check_translations):
        check(root, errors)
    for error in errors:
        print(f"::error::{error}")
    if errors:
        return 1
    print("CAPI operator image provenance checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
