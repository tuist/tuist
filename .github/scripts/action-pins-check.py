#!/usr/bin/env python3
"""Fails when a deploy, release or publish path runs a third-party action by tag.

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

It also holds every workflow with a job that can write packages to it. A
registry token is not limited to one image: any such job can replace the images
and the BuildKit layer caches that every other workflow of the repository
publishes, deploys or imports.

Every 1password/install-cli-action step in .github must also install the
1password-cli version the root mise.toml pins, in `with: version:`. Without
one the action installs "latest", which it resolves from
app-updates.agilebits.com at run time, right before the job runs `op` with a
service-account token, and an empty answer from that service failed a
production deploy. Holding the workflows to mise.toml means a bump there fails this
check until every step moves with it.

All those steps must also use one commit of the action, the one every
1Password install verifies the CLI's signature with (v4.1.0 runs gpg on
Linux and pkgutil on macOS; v2.0.2 verified nothing), so an older pin
cannot slip back in. Bumping the action means changing OP_INSTALLER_COMMIT
in the same change.

Outside MISE_OP_PENDING, no step may name the 1Password CLI in a mise install.
mise runs that tool's plugin from the newest commit of a branch, even with
--locked, so whoever controls the plugin's repository would run code in the
job. A `mise run` or bare `mise install` that adds it from the root mise.toml,
or a name passed through a variable, is not visible here.

Usage: action-pins-check.py [repository root]
"""

import fnmatch
import json
import pathlib
import re
import sys
import tomllib

import yaml

USES = re.compile(r"^\s*(?:-\s*)?uses:\s*[\"']?([^\s\"'#]+)[\"']?\s*(#.*)?$")
LOCAL_WORKFLOW = re.compile(r"^\./(\.github/workflows/[^@]+)$")
PINNED = re.compile(r"^[^@]+@[0-9a-f]{40}$")
OP_INSTALLER = "1password/install-cli-action@"
OP_INSTALLER_COMMIT = "1a3160d5e9de1ae0803eaa08a88746f5ae3daa50"  # v4.1.0
# mise knows the CLI as 1password, 1password-cli and op, with or without a
# backend prefix and a version.
MISE_OP = re.compile(r"(?:^|[\s:/\"'])(?:op|(?:vfox-)?1password(?:-cli)?)(?:@[^\s)]*)?(?=[\s\"')>]|$)")
MISE_INSTALL = re.compile(
    r"\bmise\s+(?:(?:-C|--cd|-j|--jobs|-E|--env)\s+\S+\s+|-\S+\s+)*(?:install|i|use|u|exec|x|upgrade|up)\b(.*)"
)
MISE_ACTION = re.compile(r"/(?:mise|mise-install|mise-action|setup-server-mix)(?:@|$)")
MISE_INPUTS = ("install_args", "install", "mise-install-args")
# Editing these on main publishes a CLI or server canary, or a new version of an
# action to customers. Remove each entry with its install.
MISE_OP_PENDING = {
    ".github/workflows/cache-volume-action.yml",
    ".github/workflows/cli-build-publish.yml",
    ".github/workflows/cli-rc.yml",
    ".github/workflows/install-action.yml",
    ".github/workflows/runner-cache-actions.yml",
    ".github/workflows/server-build-publish.yml",
    ".github/workflows/server-rc.yml",
}


def steps(node):
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "steps" and isinstance(value, list):
                yield from (step for step in value if isinstance(step, dict))
            else:
                yield from steps(value)
    elif isinstance(node, list):
        for item in node:
            yield from steps(item)


def op_cli_version_errors(root):
    pinned = tomllib.loads((root / "mise.toml").read_text())["tools"]["1password-cli"]
    errors = []
    for path in sorted((root / ".github").rglob("*.y*ml")):
        name = path.relative_to(root).as_posix()
        for step in steps(yaml.safe_load(path.read_text())):
            if not str(step.get("uses", "")).lower().startswith(OP_INSTALLER):
                continue
            version = (step.get("with") or {}).get("version")
            commit = str(step["uses"]).split("@", 1)[1].split("#")[0].strip()
            if commit != OP_INSTALLER_COMMIT:
                errors.append(
                    f"{name}: {step['uses'].split('#')[0].strip()} must use 1password/install-cli-action@{OP_INSTALLER_COMMIT} (v4.1.0), which verifies the CLI's signature"
                )
            if version != pinned:
                errors.append(
                    f"{name}: {step['uses'].split('#')[0].strip()} must set `with: version: {pinned}`, the 1password-cli version in mise.toml, not {version!r}"
                )
    return errors


def installs_op_with_mise(step):
    inputs = step.get("with")
    if isinstance(inputs, dict) and MISE_ACTION.search(str(step.get("uses", ""))):
        if any(MISE_OP.search(str(inputs.get(key, ""))) for key in MISE_INPUTS):
            return True
    for line in str(step.get("run", "")).replace("\\\n", " ").splitlines():
        for command in re.split(r"[&|;]+", re.sub(r"(^|\s)#.*", "", line)):
            match = MISE_INSTALL.search(command)
            # After `--` comes the command to run, which may be op itself.
            if match and MISE_OP.search(re.split(r"\s--(?:\s|$)", match.group(1))[0]):
                return True
    return False


def op_from_mise_errors(root):
    errors = []
    for path in sorted((root / ".github").rglob("*.y*ml")):
        name = path.relative_to(root).as_posix()
        if name in MISE_OP_PENDING:
            continue
        if any(installs_op_with_mise(step) for step in steps(yaml.safe_load(path.read_text()))):
            errors.append(
                f"{name}: install the 1Password CLI with {OP_INSTALLER}{OP_INSTALLER_COMMIT} (v4.1.0), not mise, whose plugin for it is unpinned"
            )
    return errors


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


def writes_packages(path):
    workflow = yaml.safe_load(path.read_text()) or {}
    for job in (workflow.get("jobs") or {}).values():
        permissions = job.get("permissions", workflow.get("permissions"))
        if permissions == "write-all" or (isinstance(permissions, dict) and permissions.get("packages") == "write"):
            return True
    return False


def check(root):
    patterns = pin_patterns(root)
    files = [p.relative_to(root).as_posix() for p in sorted((root / ".github").rglob("*.y*ml"))]
    roots = [f for f in files if any(fnmatch.fnmatch(f, pattern) for pattern in patterns)]
    reason = {f: "matches renovate.json pinDigests" for f in roots}
    for name in files:
        if name not in reason and name.startswith(".github/workflows/") and writes_packages(root / name):
            reason[name] = "a job can write packages"
    queue = list(reason)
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
    return errors + op_cli_version_errors(root) + op_from_mise_errors(root)


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    errors = check(root)
    for error in errors:
        print(f"::error::{error}")
    if errors:
        return 1
    print("Deploy, release and publish paths run third-party actions by commit SHA, and every 1Password CLI install names its version and uses install-cli-action v4.1.0.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
