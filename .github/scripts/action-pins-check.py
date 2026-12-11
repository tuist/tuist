#!/usr/bin/env python3
"""Fails when a deploy or release path runs a third-party action by tag.

renovate.json lists, as the github-actions rule with pinDigests, the
workflows and composite actions whose third-party actions must be referenced
by commit SHA with the version in a trailing comment (`@<sha> # v4.4.0`).
Those workflows call reusable workflows (sandbox-image.yml,
sandboxd-image.yml, ...) whose names match none of the patterns but whose
jobs run with the caller's credentials, for example the registry login that
publishes the sandbox images every tenant runs. A moved tag on any action in
them would decide what those jobs do, so this check follows every
`uses: ./.github/workflows/...` call from the listed files and holds the
called workflows to the same rule. tuist/* actions stay on their major tags.

Usage: action-pins-check.py [repository root]
"""

import fnmatch
import json
import pathlib
import re
import sys

import yaml

USES = re.compile(r"^\s*(?:-\s*)?uses:\s*[\"']?([^\s\"'#]+)[\"']?\s*(#.*)?$")
LOCAL_WORKFLOW = re.compile(r"^\./(\.github/workflows/[^@]+)$")
PINNED = re.compile(r"^[^@]+@[0-9a-f]{40}$")


def pin_patterns(root):
    config = json.loads((root / "renovate.json").read_text())
    for rule in config.get("packageRules", []):
        if rule.get("pinDigests") and "github-actions" in rule.get("matchManagers", []):
            return rule["matchFileNames"]
    raise SystemExit("renovate.json has no github-actions rule with pinDigests")


def called_workflows(path):
    workflow = yaml.safe_load(path.read_text()) or {}
    for job in (workflow.get("jobs") or {}).values():
        match = LOCAL_WORKFLOW.match(job.get("uses", "")) if isinstance(job, dict) else None
        if match:
            yield match.group(1)


def check(root):
    patterns = pin_patterns(root)
    files = [p.relative_to(root).as_posix() for p in sorted((root / ".github").rglob("*.y*ml"))]
    roots = [f for f in files if any(fnmatch.fnmatch(f, pattern) for pattern in patterns)]
    reason = {f: "matches renovate.json pinDigests" for f in roots}
    queue = list(roots)
    while queue:
        caller = queue.pop()
        if not caller.startswith(".github/workflows/"):
            continue
        for called in called_workflows(root / caller):
            if called not in reason:
                reason[called] = f"called from {caller}"
                queue.append(called)

    errors = []
    for name in sorted(reason):
        for number, line in enumerate((root / name).read_text().splitlines(), 1):
            match = USES.match(line)
            if not match:
                continue
            ref, comment = match.groups()
            if ref.startswith(("./", "docker://", "tuist/")):
                continue
            if not PINNED.match(ref) or not comment:
                errors.append(
                    f"{name}:{number}: {ref} must be pinned as <action>@<commit sha> # <version> ({reason[name]})"
                )
    return errors


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    errors = check(root)
    for error in errors:
        print(f"::error::{error}")
    if errors:
        return 1
    print("Deploy and release paths run third-party actions by commit SHA.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
