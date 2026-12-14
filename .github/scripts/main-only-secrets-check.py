#!/usr/bin/env python3
"""Fails when a credential that must stay on main can reach other jobs.

Repository secrets, including the repository-level OP_SERVICE_ACCOUNT_TOKEN,
reach every workflow run in this repository except fork pull requests, so a
modified workflow on any branch can read them. Credentials that can write to
main or to production therefore live only as secrets of environments whose
branch policies admit only main (MAIN_ONLY_SECRETS), and nowhere a branch can
read them:

- A job that uses one of them names one of its environments, either literally
  or as `${{ github.ref == 'refs/heads/main' && '<environment>' || '' }}` for
  jobs that also run on pull requests.
- They never appear in workflow or job env, and are never passed to a reusable
  workflow; the called workflow's job names the environment itself.
- Their former 1Password items (FORBIDDEN_OP_ITEMS) are never read, and a
  vault in MAIN_ONLY_VAULTS is read only from its environment.
- A job that uses OP_SERVICE_ACCOUNT_TOKEN names an environment, so it gets
  that environment's own token; jobs that also run on pull requests may enter
  it only on main and get no token elsewhere.
- A job that names an environment, can write contents or packages, or runs
  in a called workflow without its own permissions never restores
  mise-action's tool cache, directly or through a local composite. Any job of
  the same branch scope can save that cache, and a restored entry's mise and
  installs run inside the job before anything checks them. For the same
  reason such a job never mounts or restores mise's data directory,
  ~/.rustup or ~/.cargo/bin with tuist/cache-volume or actions/cache.

See infra/credential-rotation.md, "GitHub tokens in CI".

Usage: main-only-secrets-check.py [repository root]
"""

import pathlib
import re
import sys

import yaml

AUTOMATION_ENVIRONMENTS = {"github-automation", "gradle-plugin-portal", "hex-publish"}
MAIN_ONLY_SECRETS = {
    "TUIST_AUTOMATION_APP_PRIVATE_KEY": AUTOMATION_ENVIRONMENTS,
}
# The github-app-token composite takes TUIST_AUTOMATION_APP_PRIVATE_KEY.
ACTION = ("actions/github-app-token", "TUIST_AUTOMATION_APP_PRIVATE_KEY")
# Items that a broader 1Password token could reach; each moved to a vault only
# its environment's own token reads (MAIN_ONLY_VAULTS).
FORBIDDEN_OP_ITEMS = re.compile(r"op://(?:[^/\s]+/Tuist Automation GitHub App|tuist/Cloudflare)/")
MAIN_ONLY_VAULTS = {"tuist-cloudflare": {"cloudflare"}}
MISE_ACTIONS = {"./.github/actions/mise": "cache", "./.github/actions/mise-install": "cache", "./.github/actions/setup-server-mix": "mise-cache"}
PUBLISHING_PERMISSIONS = {"contents", "packages"}
# Steps that restore a directory another job saved, and the tool directories
# they must not restore in privileged jobs: nothing verifies what is in them.
RESTORING_ACTIONS = ("tuist/cache-volume@", "actions/cache@", "actions/cache/restore@")
# A tool directory, anything below it, or a parent that includes it (~/.cargo, ~).
TOOL_DIRS = re.compile(
    r"(?:^|/)(?:\.local/share/mise|mise/installs|\.rustup|\.cargo/bin)(?:/|$)"
    r"|(?:^|/)(?:\.cargo|\.local/share|\.local)$"
    r"|^(?:~|\$HOME|\$\{\{\s*env\.HOME\s*\}\})$|MISE_DATA_DIR|XDG_DATA_HOME|/mise$"
)
MAIN_GATED = re.compile(r"^\$\{\{\s*github\.ref == 'refs/heads/main' && '([A-Za-z0-9_-]+)' \|\| ''\s*\}\}$")
OP_TOKEN = "secrets.OP_SERVICE_ACCOUNT_TOKEN"
# Build-output caches whose contents are copied into a published image. Any
# same-repo branch can save them, and `mix compile` reuses a restored BEAM
# whose Mix manifest still matches the checked-out source without recompiling
# it, so a branch could plant BEAMs a later main build ships unreviewed. A
# job may attach them (which also lets it save them) only when it builds main's
# own head. Any step that restores the deployment key, or anything into the
# directory the image build reads, is checked; only the benchmark's isolated
# key, which never feeds a deployment image, is exempt.
BUILD_OUTPUT_CACHE_KEY = re.compile(r"server-image-prod-hosted-", re.IGNORECASE)
BUILD_OUTPUT_CACHE_PATH = re.compile(r"tuist-server-docker-mix", re.IGNORECASE)
BUILD_OUTPUT_BENCHMARK_KEY = "server-image-prod-amd64-mix-benchmark-v1"
MAIN_REF = "github.ref == 'refs/heads/main'"
HASH_FILES_TERM = re.compile(r"hashFiles\('[^'()]*'\) != ''")
GIT_CHECKOUT = re.compile(r"\bgit\s+(?:checkout|switch|reset|restore|worktree)\b")
UNPINNED_CHECKOUT = "<git checkout in a run step>"
EXPRESSION = re.compile(r"\$\{\{.*?\}\}", re.DOTALL)
ENV_REFERENCE = re.compile(r"\$\{\{\s*env\.([A-Za-z_][A-Za-z0-9_]*)\s*\}\}")


def text(value):
    return yaml.safe_dump(value, width=10_000) if value is not None else ""


def environment_name(job):
    environment = job.get("environment")
    if isinstance(environment, dict):
        environment = environment.get("name")
    return environment


def privileged(job, workflow):
    """Whether a job holds an environment's secrets or can publish."""
    if job.get("environment"):
        return True
    permissions = job.get("permissions", workflow.get("permissions"))
    on = workflow.get(True, workflow.get("on"))
    # A called workflow that sets no permissions inherits its caller's.
    events = on if isinstance(on, (dict, list)) else [on]
    if permissions is None and "workflow_call" in events:
        return True
    if permissions == "write-all":
        return True
    return isinstance(permissions, dict) and any(permissions.get(p) == "write" for p in PUBLISHING_PERMISSIONS)


def mise_cache_uses(steps, github, seen=()):
    """Yields (step, reason) for each step, also inside local composites, that
    restores mise-action's tool cache or mounts tool directories from a volume
    or cache. A restored entry replaces mise and its installs, and mise-action
    runs that mise before checking its hash."""
    for step in steps or []:
        uses = ((step or {}).get("uses") or "").rstrip("/")
        inputs = step.get("with") or {}
        if uses.startswith(RESTORING_ACTIONS):
            paths = [p.strip() for p in str(inputs.get("path") or "").splitlines()]
            restored = [p for p in paths if not p.startswith("!") and TOOL_DIRS.search(re.sub(r"(/\*+)+$", "", p.rstrip("/")))]
            if restored:
                yield uses, f"restores tool directories {restored} another job can save; install them fresh"
        elif uses.startswith("Swatinem/rust-cache@"):
            if str(inputs.get("cache-bin", "true")).lower() != "false":
                yield uses, 'restores ~/.cargo/bin another job can save; set cache-bin: "false"'
        elif uses.startswith("jdx/mise-action"):
            yield uses, "uses jdx/mise-action directly; use ./.github/actions/mise with cache: \"false\""
        elif uses in MISE_ACTIONS:
            if str(inputs.get(MISE_ACTIONS[uses], "true")).lower() != "false":
                yield uses, f'restores the mise tool cache; set {MISE_ACTIONS[uses]}: "false"'
        elif uses.startswith("./.github/actions/") and uses not in seen:
            path = github.parent / uses / "action.yml"
            if not path.exists():
                path = path.with_suffix(".yaml")
            if path.exists():
                action = yaml.safe_load(path.read_text()) or {}
                for inner, reason in mise_cache_uses(action.get("runs", {}).get("steps"), github, seen + (uses,)):
                    yield f"{uses} > {inner}", reason


def expression(value):
    """The bare expression of a `${{ ... }}` value, or the value itself."""
    value = str(value or "").strip()
    match = re.fullmatch(r"\$\{\{\s*(.*?)\s*\}\}", value, re.DOTALL)
    return match.group(1) if match else value


def env_map(node):
    env = (node or {}).get("env")
    return {str(name): str(value) for name, value in env.items()} if isinstance(env, dict) else {}


def resolve_env(value, envs):
    """Substitutes `${{ env.NAME }}` references the step, job or workflow defines."""
    for _ in range(3):
        value = ENV_REFERENCE.sub(lambda match: envs.get(match.group(1), match.group(0)), value)
    return value


def job_steps(steps, github, seen=()):
    """Yields (label, step, source) for every step, descending into local
    composites; source is the composite's text ("" for the job's own steps)."""
    for step in steps or []:
        if not isinstance(step, dict):
            continue
        uses = (step.get("uses") or "").rstrip("/")
        label = seen[-1] + " > " if seen else ""
        yield f"{label}{uses or 'run'}", step, ""
        if uses.startswith("./.github/actions/") and uses not in seen:
            path = github.parent / uses / "action.yml"
            if not path.exists():
                path = path.with_suffix(".yaml")
            if path.exists():
                source = path.read_text()
                for inner, inner_step, inner_source in job_steps(
                    (yaml.safe_load(source) or {}).get("runs", {}).get("steps"), github, seen + (uses,)
                ):
                    yield inner, inner_step, inner_source or source


def checkout_refs(steps):
    """The commits the job checks out other than github.sha, as expressions.
    A `git checkout`-like run step builds something no condition can pin
    (UNPINNED_CHECKOUT)."""
    refs = set()
    for _, step, _ in steps:
        uses = (step.get("uses") or "").lower()
        if uses.startswith("actions/checkout@"):
            ref = expression((step.get("with") or {}).get("ref")) or "github.sha"
            if ref != "github.sha":
                refs.add(ref)
        elif GIT_CHECKOUT.search(str(step.get("run") or "")):
            refs.add(UNPINNED_CHECKOUT)
    return refs


def main_head_only(condition, refs):
    """Whether a step's `if:` runs it only on a commit of main that the job
    itself builds: an `&&` conjunction of only the main-ref test, one
    `<ref> == github.sha` for each other ref the job checks out, and
    hashFiles(...) != '' checks. Any other term, including a parenthesized,
    negated or function-wrapped one, could change the meaning, so it fails."""
    if UNPINNED_CHECKOUT in refs:
        return False
    condition = expression(condition)
    if "${{" in condition or "||" in condition:
        return False
    terms = {term.strip() for term in condition.split("&&")}
    required = {MAIN_REF} | {f"{ref} == github.sha" for ref in refs}
    allowed = all(term in required or HASH_FILES_TERM.fullmatch(term) for term in terms)
    return allowed and required <= terms


def build_output_cache_uses(job, workflow, github):
    """Yields (uses, reason) for each step, also inside local composites, that
    attaches a deployment build-output cache without the gate main_head_only
    accepts. Attaching lets the service save the volume after the job, so the
    gate keeps both the restore and the save to main's reviewed commits."""
    steps = list(job_steps(job.get("steps"), github))
    refs = checkout_refs(steps)
    context = text(job) + text(workflow.get("env"))
    for label, step, source in steps:
        if not (step.get("uses") or "").lower().startswith(RESTORING_ACTIONS):
            continue
        inputs = step.get("with") or {}
        envs = {**env_map(workflow), **env_map(job), **env_map(step)}
        key = resolve_env(str(inputs.get("key") or ""), envs)
        path = resolve_env(str(inputs.get("path") or ""), envs)
        # A key or path made only of expressions this check cannot evaluate
        # may still name this cache: treat it as one when the job, its
        # workflow env or the composite mentions the cache anywhere.
        indirect = any(EXPRESSION.search(value) and not re.search(r"[A-Za-z0-9]", EXPRESSION.sub("", value)) for value in (key, path)) and (
            BUILD_OUTPUT_CACHE_KEY.search(context + source) or BUILD_OUTPUT_CACHE_PATH.search(context + source)
        )
        feeds_image = BUILD_OUTPUT_CACHE_KEY.search(key) or indirect or (
            BUILD_OUTPUT_CACHE_PATH.search(path) and key != BUILD_OUTPUT_BENCHMARK_KEY
        )
        if feeds_image and not main_head_only(step.get("if"), refs):
            if UNPINNED_CHECKOUT in refs:
                needed = "no run step that checks out another commit"
            else:
                needed = "if: " + " && ".join([MAIN_REF] + [f"{ref} == github.sha" for ref in sorted(refs)])
            yield label, (
                f"attaches the deployment build-output cache ({key}) that feeds the published image; "
                f"it needs {needed} (plus hashFiles(...) != '' checks, nothing else) so only builds "
                "of main's own commit save and restore it"
            )


def check(root):
    errors = []
    github = root / ".github"
    files = sorted(github.glob("workflows/*.y*ml")) + sorted(github.glob("actions/**/*.y*ml"))
    for path in files:
        source = path.read_text()
        name = path.relative_to(root)
        match = FORBIDDEN_OP_ITEMS.search(source)
        if match:
            errors.append(f"{name}: reads {match.group(0)} from 1Password; use the secret of its main-only environment")
        if path.parent.name != "workflows":
            if path.parent.name == "github-app-token" and "OP_SERVICE_ACCOUNT_TOKEN" in source:
                errors.append(f"{name}: the composite must take the key as an input, not read 1Password")
            continue
        workflow = yaml.safe_load(source) or {}
        workflow_env = text(workflow.get("env"))
        for secret in MAIN_ONLY_SECRETS:
            if f"secrets.{secret}" in workflow_env:
                errors.append(f"{name}: {secret} in workflow-level env")
        for job_id, job in (workflow.get("jobs") or {}).items():
            if not isinstance(job, dict):
                continue
            if "uses" in job:
                # Reusable workflow calls: the called workflow's jobs are checked in their own file.
                passed = text(job.get("secrets"))
                for secret in MAIN_ONLY_SECRETS:
                    if f"secrets.{secret}" in passed:
                        errors.append(f"{name}: job {job_id} passes {secret} to a reusable workflow")
                continue
            if privileged(job, workflow):
                for uses, reason in mise_cache_uses(job.get("steps"), github):
                    errors.append(f"{name}: job {job_id} {reason} ({uses})")
            # Every job, privileged or not: any job that attaches the volume can save it.
            for uses, reason in build_output_cache_uses(job, workflow, github):
                errors.append(f"{name}: job {job_id} {reason} ({uses})")
            body = text(job)
            environment = environment_name(job)
            used = {secret for secret in MAIN_ONLY_SECRETS if f"secrets.{secret}" in body}
            if ACTION[0] in body:
                used.add(ACTION[1])
            gated = MAIN_GATED.match(environment) if isinstance(environment, str) else None
            effective = gated.group(1) if gated else environment
            for vault, allowed in MAIN_ONLY_VAULTS.items():
                if f"op://{vault}/" in body and effective not in allowed:
                    errors.append(f"{name}: job {job_id} reads vault {vault} with environment {environment!r}; it must name one of {sorted(allowed)}")
            for secret in sorted(used):
                allowed = MAIN_ONLY_SECRETS[secret]
                if effective not in allowed:
                    errors.append(
                        f"{name}: job {job_id} uses {secret} with environment {environment!r}; it must name one of "
                        f"{sorted(allowed)} literally or as ${{{{ github.ref == 'refs/heads/main' && '<name>' || '' }}}}"
                    )
                if f"secrets.{secret}" in text(job.get("env")):
                    errors.append(f"{name}: job {job_id} puts {secret} in job-level env")
            if OP_TOKEN in body and not environment:
                errors.append(
                    f"{name}: job {job_id} uses OP_SERVICE_ACCOUNT_TOKEN with environment {environment!r}; "
                    "it must run in an environment that holds its own token, never the repository-level one"
                )
    return errors


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    errors = check(root)
    for error in errors:
        print(f"::error::{error}")
    if errors:
        return 1
    print("Main-only secrets are only used in their main-only environments.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
