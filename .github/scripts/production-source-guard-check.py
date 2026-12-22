#!/usr/bin/env python3
"""Fails when a production deploy can run a commit or image not on main.

A workflow_dispatch from main passes every main-only rule (the environment's
branch policy, the cluster's OIDC trust) and can still name any commit in the
repository's network, forks included, in its commit_sha input. The deploy job
then runs that commit's composite actions and chart with production access.

So every job that can enter server-k8s-production, in a workflow whose inputs
choose a commit (SOURCE_INPUTS) or a pre-built image (*image_tag), must run
only after a job that runs production-source-guard.sh, and the guard must get
each image tag input. A job runs only after the guard when it needs the guard
(directly or through jobs that do) and either has no status function in its
`if:` or requires that need's result to be 'success'. Accepting 'skipped' does
not count: a job behind a failed guard is skipped.

Usage: production-source-guard-check.py [repository root]
"""

import pathlib
import re
import sys

import yaml

GUARD = "production-source-guard.sh"
SOURCE_INPUTS = {"commit_sha", "ref"}
PRODUCTION = re.compile(r"^server-k8s-(production$|\$\{\{)")
STATUS_FUNCTION = re.compile(r"\b(always|failure|cancelled)\(\)")
EXEMPT = {
    # Deploys branches to production by design, bounded to its own namespace
    # (infra/k8s/ci-deployers.md, "Residual risks").
    "mdm-deployment.yml",
}
# Overrides that are release semvers, which the guard cannot trace to a commit.
UNTRACEABLE_TAGS = {
    "server-deployment.yml": {
        "kura_runtime_image_tag",
        "macos_runner_image_tag",
        "capi_image_tag",
        "xcresult_processor_image_tag",
    },
}


def inputs(workflow):
    on = workflow.get(True, workflow.get("on"))
    names = set()
    for event in ("workflow_dispatch", "workflow_call"):
        if isinstance(on, dict):
            names |= set(((on.get(event) or {}).get("inputs") or {}))
    return names


def environment(job):
    value = job.get("environment")
    return str(value.get("name") if isinstance(value, dict) else value or "")


def guard_script(job):
    runs = [str(step.get("run") or "") for step in job.get("steps") or []]
    return "\n".join(run for run in runs if GUARD in run)


def guarded(name, jobs):
    job = jobs[name]
    needs = job.get("needs") or []
    condition = str(job.get("if") or "")
    for need in [needs] if isinstance(needs, str) else needs:
        if not (guard_script(jobs[need]) or guarded(need, jobs)):
            continue
        result = rf"needs\.{re.escape(need)}\.result == "
        if not STATUS_FUNCTION.search(condition) or (
            re.search(result + "'success'", condition) and not re.search(result + "'skipped'", condition)
        ):
            return True
    return False


def check(root):
    errors = []
    for path in sorted((root / ".github/workflows").glob("*.y*ml")):
        if path.name in EXEMPT:
            continue
        workflow = yaml.safe_load(path.read_text()) or {}
        jobs = workflow.get("jobs") or {}
        names = inputs(workflow)
        tags = {name for name in names if name.endswith("image_tag")} - UNTRACEABLE_TAGS.get(path.name, set())
        deploys = [name for name, job in jobs.items() if PRODUCTION.match(environment(job))]
        if not deploys or not (tags or names & SOURCE_INPUTS):
            continue
        scripts = "\n".join(guard_script(job) for job in jobs.values())
        for name in deploys:
            if not guarded(name, jobs):
                errors.append(f"{path.name}: job {name} can deploy to production without {GUARD} passing first")
        if scripts:
            for tag in sorted(tags):
                if not re.search(rf'"{tag}=', scripts):
                    errors.append(f"{path.name}: input {tag} is not passed to {GUARD}")
    return errors


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    errors = check(root)
    for error in errors:
        print(f"::error::{error}")
    if errors:
        return 1
    print("Every production deploy that takes a commit or image runs the source guard first.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
