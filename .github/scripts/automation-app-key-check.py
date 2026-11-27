#!/usr/bin/env python3
"""Fails when the Tuist Automation GitHub App key can reach a job outside a
main-only environment.

The key (TUIST_AUTOMATION_APP_PRIVATE_KEY) exists only as a secret of the
environments in ALLOWED_ENVIRONMENTS, whose branch policies admit only main.
A job that uses the key or the actions/github-app-token composite must name
one of them literally: an expression could resolve to no environment, and a
job without one gets an empty key. The key must also never be read from
1Password, where the repository-level OP_SERVICE_ACCOUNT_TOKEN reaches it from
any branch. See infra/credential-rotation.md, "GitHub tokens in CI".

Usage: automation-app-key-check.py [repository root]
"""

import pathlib
import re
import sys

import yaml

ALLOWED_ENVIRONMENTS = {"github-automation", "gradle-plugin-portal", "hex-publish"}
SECRET = "TUIST_AUTOMATION_APP_PRIVATE_KEY"
ACTION = "actions/github-app-token"
VAULT_ITEM = re.compile(r"op://[^/\s]+/Tuist Automation GitHub App")


def text(value):
    return yaml.safe_dump(value, width=10_000) if value is not None else ""


def check(root):
    errors = []
    github = root / ".github"
    files = sorted(github.glob("workflows/*.y*ml")) + sorted(github.glob("actions/**/*.y*ml"))
    for path in files:
        source = path.read_text()
        name = path.relative_to(root)
        if VAULT_ITEM.search(source):
            errors.append(f"{name}: reads the Tuist Automation GitHub App key from 1Password; use secrets.{SECRET} in a main-only environment")
        if path.parent.name != "workflows":
            if path.name.startswith("action.") and path.parent.name == "github-app-token" and "OP_SERVICE_ACCOUNT_TOKEN" in source:
                errors.append(f"{name}: the composite must take the key as an input, not read 1Password")
            continue
        workflow = yaml.safe_load(source) or {}
        if SECRET in text(workflow.get("env")):
            errors.append(f"{name}: {SECRET} in workflow-level env")
        for job_id, job in (workflow.get("jobs") or {}).items():
            if not isinstance(job, dict) or "uses" in job:
                # Reusable workflow calls: the called workflow's jobs are checked in their own file.
                if isinstance(job, dict) and SECRET in text(job.get("secrets")):
                    errors.append(f"{name}: job {job_id} passes {SECRET} to a reusable workflow")
                continue
            body = text(job)
            if SECRET not in body and ACTION not in body:
                continue
            environment = job.get("environment")
            if isinstance(environment, dict):
                environment = environment.get("name")
            if environment not in ALLOWED_ENVIRONMENTS:
                errors.append(
                    f"{name}: job {job_id} uses the Automation App key with environment {environment!r}; "
                    f"it must name one of {sorted(ALLOWED_ENVIRONMENTS)} literally"
                )
            if SECRET in text(job.get("env")):
                errors.append(f"{name}: job {job_id} puts {SECRET} in job-level env")
    return errors


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    errors = check(root)
    for error in errors:
        print(f"::error::{error}")
    if errors:
        return 1
    print("The Tuist Automation App key is only used in main-only environments.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
