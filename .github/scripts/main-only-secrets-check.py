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
- A job that uses OP_SERVICE_ACCOUNT_TOKEN, or a prefixed one such as
  RELEASE_OP_SERVICE_ACCOUNT_TOKEN, names an environment, so it gets that
  environment's own token; jobs that also run on pull requests may enter
  it only on main and get no token elsewhere.
- A job that names an environment, can write contents or packages, or runs
  in a called workflow without its own permissions never restores
  mise-action's tool cache, directly or through a local composite. Any job of
  the same branch scope can save that cache, and a restored entry's mise and
  installs run inside the job before anything checks them. For the same
  reason such a job never mounts or restores mise's data directory,
  ~/.rustup or ~/.cargo/bin with tuist/cache-volume or actions/cache.
- A job that can write packages publishes images, and BuildKit copies a cached
  layer into the image without rebuilding or checking it. Such a job never uses
  `type=gha` layer caches, which any job of a main run can write whatever its
  permissions, nor a persistent builder. It never runs for a pull request,
  whose branch chooses the actions and code that would hold the token.
- A registry layer cache is written only by a build of main's own head.
- A job that holds a signing or store publishing credential runs on a
  GitHub-hosted runner. The hosts of our own runner fleet also run customer
  and fork jobs, and whoever controls a host can read its VMs' memory. The
  jobs in SHARED_POOL_SIGNING_JOBS predate the rule: never add one, and
  remove each once it moves.
- A job that builds or publishes an image on Tuist's Linux runners uses a
  tuist-linux-publish* or tuist-linux-xlarge label. Other profiles start with the repository's shared
  Docker data, which any main job can save and so change the builder or a base
  image under unchanged digests. The rule covers the jobs a publishing job needs
  that build an image or upload an artifact, and the jobs a release needs that
  build inside a `container:` image.
- Those jobs, and any job that can write packages, restore no volume or Actions
  cache: any job of the repository can save any volume by name, including from a
  pull request, and any job of a main run can save an Actions cache. setup-go,
  setup-qemu-action and setup-gradle restore one unless told not to. The check
  knows only the actions listed below: review any other action's caching, such
  as setup-node's or setup-python's `cache` input, by hand.
- A dispatched workflow that enters a main-only environment, itself or in a
  workflow it passes secrets to, never checks out or hands on a commit straight
  from its inputs. The run is main's whatever the input names, so the
  environment's branch policy passes and any branch's code would run next to the
  credentials. A job running main's code resolves the input first and hands on
  its output. The check cannot judge how well that job validates the input, and
  leaves server-k8s-* deploys to production-source-guard-check.py.
- No job takes an artifact from another workflow run. Any job of that run can
  upload or replace an artifact under any name, so one compromised job would
  reach every later release. The check sees download-artifact's `run-id`,
  dawidd6/action-download-artifact, and `gh run download` or an artifact's
  `/zip` endpoint in a `run:` script, not in a script file it calls.
- A job that holds the Translations App's key sets `cache-mode: none`: tuist/l10n
  always restores an Actions cache, and its archive could replace the tools that
  later receive the key.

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
    # A signed event starts Amp agents, and the CI one's push to main.
    "AMP_CI_WEBHOOK_URL": {"amp-listeners"},
    "AMP_CI_WEBHOOK_SECRET": {"amp-listeners"},
    "AMP_SUPPORT_WEBHOOK_URL": {"amp-listeners"},
    "AMP_SUPPORT_WEBHOOK_SECRET": {"amp-listeners"},
    # Posts CI failures and production deploys to the team's Slack.
    "CI_ALERTS_SLACK_WEBHOOK_URL": {"amp-listeners"},
    # The Tuist Translations App's key; the App may push to main.
    "L10N_APP_PRIVATE_KEY": {"l10n-publish"},
}
# Used with an action that restores an Actions cache unless the job's token cannot.
UNCACHED_SECRETS = {"L10N_APP_PRIVATE_KEY"}
SIGNING_ENVIRONMENTS = re.compile(r"(?<![\w-])(?:apple-signing(?:-renewal)?|app-release|desktop-release|google-play|gradle-plugin-portal)(?![\w-])")
SIGNING_SECRETS = re.compile(r"secrets\.RELEASE_OP_SERVICE_ACCOUNT_TOKEN\b")
# Exact labels, because our self-hosted image builders carry labels like `macos-27`.
GITHUB_HOSTED_RUNNERS = {"macos-latest", "ubuntu-24.04", "ubuntu-latest", "windows-2022"}
SHARED_POOL_SIGNING_JOBS = {
    ("app-release.yml", "release-android"),
    ("app-release.yml", "release-app"),
    ("app-release.yml", "release-ios"),
    ("app.yml", "app-device-build"),
    ("cli-build-publish.yml", "release-cli"),
    ("gradle-release.yml", "release"),
    ("luft.yml", "apple"),
}
# The github-app-token composite takes TUIST_AUTOMATION_APP_PRIVATE_KEY.
ACTION = ("actions/github-app-token", "TUIST_AUTOMATION_APP_PRIVATE_KEY")
# Items that a broader 1Password token could reach; each moved to a vault only
# its environment's own token reads (MAIN_ONLY_VAULTS). Vault cache belonged to
# the retired hosted cache fleet and held a server token signing key; no job reads it.
FORBIDDEN_OP_ITEMS = re.compile(r"op://(?:[^/\s]+/Tuist Automation GitHub App/|tuist/Cloudflare/|cache/)")
MAIN_ONLY_VAULTS = {
    "tuist-cloudflare": {"cloudflare"},
    # The Admin key: creates and revokes Apple certificates, and manages the whole App Store Connect team.
    "tuist-apple-signing-renewal": {"apple-signing-renewal"},
}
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
OP_TOKEN = re.compile(r"secrets\.(?:\w+_)?OP_SERVICE_ACCOUNT_TOKEN\b")
# Runner profiles whose image cache is off.
PUBLISHING_RUNNER = re.compile(r"tuist-linux-(?:publish(?:-large)?|xlarge)", re.IGNORECASE)
LINUX_RUNNER = re.compile(r"\btuist-linux\b[\w-]*", re.IGNORECASE)
DOCKER_ACTIONS = ("docker/build-push-action@", "docker/bake-action@", "docker/setup-buildx-action@")
# Commands that run on the daemon; login, manifest and imagetools only reach the registry.
DOCKER_COMMAND = re.compile(r"\bdocker(?:\s|\\\n)+(?!login\b|logout\b|manifest\b|buildx\s+imagetools\b)[a-z-]")
# Actions that restore a volume or an Actions cache, and those that do unless an
# input turns it off. An archive's paths are absolute when it says so, so
# restoring one can write anywhere, not only to the cache's own path.
VOLUME_ACTIONS = ("tuist/cache-volume@", "tuist/xcode-cache@", "tuist/module-cache@")
CACHE_ACTIONS = RESTORING_ACTIONS + VOLUME_ACTIONS + ("swatinem/rust-cache@",)
DEFAULT_CACHES = {
    "actions/setup-go@": ("cache", "false"),
    "docker/setup-qemu-action@": ("cache-image", "false"),
    "gradle/actions/setup-gradle@": ("cache-disabled", "true"),
}
CROSS_RUN_DOWNLOAD = re.compile(r"\bgh(?:\s|\\\n)+run(?:\s|\\\n)+download\b|/artifacts/[^\s/]+/zip\b|\barchive_download_url\b")
MAIN_REF = "github.ref == 'refs/heads/main'"
GIT_CHECKOUT = re.compile(r"\bgit\s+(?:checkout|switch|reset|restore|worktree)\b")
UNPINNED_CHECKOUT = "<git checkout in a run step>"
NOT_PULL_REQUEST = {
    "github.event_name != 'pull_request'",
    "github.event_name == 'workflow_dispatch'",
    "github.event_name == 'push'",
    MAIN_REF,
}
# Inputs of our reusable workflows that name the commit to build.
SOURCE_INPUTS = {"ref", "sha", "commit_sha", "source_sha", "source-sha"}
# Layer caches that never leave the job, or that no publishing job may read.
UNSHARED_CACHE_EXPORT = re.compile(r"type=(?:gha|local|inline)\b.*")


def text(value):
    return yaml.safe_dump(value, width=10_000) if value is not None else ""


def environment_name(job):
    environment = job.get("environment")
    if isinstance(environment, dict):
        environment = environment.get("name")
    return environment


def privileged(job, workflow):
    """Whether a job holds an environment's secrets or can publish."""
    return bool(job.get("environment")) or can_publish(job, workflow)


def can_publish(job, workflow):
    """Whether a job's token can write releases or packages."""
    permissions = job.get("permissions", workflow.get("permissions"))
    # A called workflow that sets no permissions inherits its caller's.
    if permissions is None and "workflow_call" in events(workflow):
        return True
    if permissions == "write-all":
        return True
    return isinstance(permissions, dict) and any(permissions.get(p) == "write" for p in PUBLISHING_PERMISSIONS)


def events(workflow):
    on = workflow.get(True, workflow.get("on"))
    return on if isinstance(on, (dict, list)) else [on]


def writes_packages(job, workflow):
    """Whether a job's token can push to the registry, and so replace any image
    or registry layer cache this repository publishes."""
    permissions = job.get("permissions", workflow.get("permissions"))
    # Without permissions, a called workflow inherits its caller's and any other
    # gets the repository's default, which this check cannot read.
    return permissions is None or permissions == "write-all" or (isinstance(permissions, dict) and permissions.get("packages") == "write")


def conjuncts(condition):
    """The top-level `&&` terms of an expression, or none if it has a top-level
    `||`, which would let it pass without any one of them."""
    terms, depth, quoted, start = [], 0, False, 0
    for index, character in enumerate(condition):
        if character == "'":
            quoted = not quoted
        elif quoted:
            continue
        elif character in "()":
            depth += 1 if character == "(" else -1
        elif depth == 0 and condition.startswith("||", index):
            return set()
        elif depth == 0 and condition.startswith("&&", index):
            terms.append(condition[start:index])
            start = index + 2
    return {" ".join(term.split()) for term in terms + [condition[start:]]}


def skips_pull_requests(job_id, jobs, seen=()):
    """Whether a pull request run always skips a job: its own `if:` says so, or
    it needs a job such a run skips and does not run regardless of that."""
    job = jobs.get(job_id) or {}
    condition = expression(job.get("if"))
    terms = conjuncts(condition)
    if NOT_PULL_REQUEST & terms:
        return True
    needs = job.get("needs") or []
    skipped = [
        need
        for need in ([needs] if isinstance(needs, str) else needs)
        if need not in seen and skips_pull_requests(need, jobs, seen + (job_id,))
    ]
    if skipped and terms and not re.search(r"\b(?:always|cancelled|failure)\(", condition):
        return True
    # A skipped job has no outputs.
    return any(re.fullmatch(rf"needs\.{re.escape(need)}\.outputs\.[\w-]+ == 'true'", term) for need in skipped for term in terms)


def pull_request_errors(job_id, workflow):
    """Yields why a job, or the workflow it calls, could hold a token that
    publishes in a pull request run."""
    if not writes_packages(workflow["jobs"][job_id], workflow):
        return
    if "pull_request_target" in events(workflow):
        yield "can write packages in a pull_request_target run; give that event a workflow without packages: write"
    if "pull_request" in events(workflow) and not skips_pull_requests(job_id, workflow["jobs"]):
        yield (
            "can write packages in a pull request run; give the pull request a job without packages: write, "
            "or add github.event_name != 'pull_request' to its if:"
        )


def layer_cache_errors(job_id, workflow, github):
    """Yields why a job could publish, or let others publish, layers that main
    did not build."""
    job = workflow["jobs"][job_id]
    steps = list(job_steps(job.get("steps"), github))
    publishes = writes_packages(job, workflow)
    refs = checkout_refs(steps)
    needed = {MAIN_REF} | {f"({ref}) == github.sha" if "||" in ref else f"{ref} == github.sha" for ref in refs}
    for label, step in steps:
        inputs = step.get("with") or {}
        if publishes and "type=gha" in text(step):
            yield f"publishes images and uses a type=gha layer cache any main job can write; use a registry cache or none ({label})"
        if publishes and (label.endswith("setup-docker-builder") or str(inputs.get("keep-state", "")).lower() == "true"):
            yield f"publishes images from a persistent builder other jobs can write ({label})"
        export = str(inputs.get("cache-to") or "").strip()
        if not export or all(UNSHARED_CACHE_EXPORT.fullmatch(line.strip()) for line in export.splitlines()):
            continue
        gate, separator, fallback = expression(export).rpartition("||")
        if not (export.startswith("${{") and separator and fallback.strip() == "''" and needed <= conjuncts(gate)):
            yield (
                "writes a registry layer cache that published images import; it needs "
                "cache-to: ${{ " + " && ".join(sorted(needed, key=lambda term: term != MAIN_REF)) + f" && '<cache>' || '' }}}} ({label})"
            )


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


def job_steps(steps, github, seen=()):
    """Yields (label, step) for every step, descending into local composites."""
    for step in steps or []:
        if not isinstance(step, dict):
            continue
        uses = (step.get("uses") or "").rstrip("/")
        label = seen[-1] + " > " if seen else ""
        yield f"{label}{uses or 'run'}", step
        if uses.startswith("./.github/actions/") and uses not in seen:
            path = github.parent / uses / "action.yml"
            if not path.exists():
                path = path.with_suffix(".yaml")
            if path.exists():
                action = yaml.safe_load(path.read_text()) or {}
                yield from job_steps(action.get("runs", {}).get("steps"), github, seen + (uses,))


def checkout_refs(steps):
    """The commits the job checks out other than github.sha, as expressions.
    A `git checkout`-like run step builds something no condition can pin
    (UNPINNED_CHECKOUT)."""
    refs = set()
    for _, step in steps:
        uses = (step.get("uses") or "").lower()
        if uses.startswith("actions/checkout@"):
            ref = expression((step.get("with") or {}).get("ref")) or "github.sha"
            if ref != "github.sha":
                refs.add(ref)
        elif GIT_CHECKOUT.search(str(step.get("run") or "")):
            refs.add(UNPINNED_CHECKOUT)
    return refs


def dispatched_source_errors(workflow, github):
    """Yields (job, reason) for jobs that take the commit to build straight from
    a dispatch input in a workflow that reaches a main-only environment."""
    if "workflow_dispatch" not in events(workflow):
        return
    jobs = {job_id: job for job_id, job in (workflow.get("jobs") or {}).items() if isinstance(job, dict)}
    if not any(job.get("secrets") or not str(environment_name(job) or "server-k8s-").startswith("server-k8s-") for job in jobs.values()):
        return
    for job_id, job in jobs.items():
        variables = {**(workflow.get("env") or {}), **(job.get("env") or {})}
        refs = checkout_refs(job_steps(job.get("steps"), github))
        refs |= {expression(value) for name, value in (job.get("with") or {}).items() if name in SOURCE_INPUTS}
        for ref in sorted(refs):
            source = re.sub(r"\benv\.(\w+)", lambda match: expression(variables.get(match.group(1))), ref)
            if re.search(r"\binputs\b", source):
                yield job_id, (
                    f"builds the commit a dispatch input names ({source}) in a workflow that reaches a main-only environment; "
                    "resolve the input with main's code first and use that job's output"
                )


def builds_images(job, github):
    """Whether a job uses its runner's Docker daemon to build or push images."""
    for label, step in job_steps(job.get("steps"), github):
        if label.rpartition("> ")[2].lower().startswith(DOCKER_ACTIONS):
            return True
        script = re.sub(r"^\s*#.*$", "", str(step.get("run") or ""), flags=re.MULTILINE)
        if DOCKER_COMMAND.search(script):
            return True
    return False


def uploads_artifact(job, github):
    return any(label.rpartition("> ")[2].lower().startswith("actions/upload-artifact@") for label, _ in job_steps(job.get("steps"), github))


def cross_run_downloads(job, github):
    """Yields the label of each step that takes an artifact from another run."""
    for label, step in job_steps(job.get("steps"), github):
        uses = label.rpartition("> ")[2].lower()
        if uses.startswith("actions/download-artifact@") and "run-id" in (step.get("with") or {}):
            yield label
        elif uses.startswith("dawidd6/action-download-artifact@") or CROSS_RUN_DOWNLOAD.search(str(step.get("run") or "")):
            yield label


def needed_jobs(job_id, jobs):
    """A job and every job it needs, directly or not."""
    found, queue = set(), [job_id]
    while queue:
        current = queue.pop()
        if current in found or current not in jobs:
            continue
        found.add(current)
        needs = (jobs[current] or {}).get("needs") or []
        queue += [needs] if isinstance(needs, str) else needs
    return found


def shared_state_errors(workflow, github):
    """Yields (job, reason) for jobs that publish from state other jobs save."""
    jobs = workflow.get("jobs") or {}
    publishers = {job_id for job_id, job in jobs.items() if isinstance(job, dict) and "uses" not in job and writes_packages(job, workflow)}
    image_publishers = {job_id for job_id in publishers if builds_images(jobs[job_id], github)}
    needed = set().union(*(needed_jobs(publisher, jobs) for publisher in image_publishers))
    shipping = {job_id for job_id in needed if "uses" not in jobs[job_id] and (builds_images(jobs[job_id], github) or uploads_artifact(jobs[job_id], github))}
    releasing = {job_id for job_id, job in jobs.items() if isinstance(job, dict) and "uses" not in job and can_publish(job, workflow)}
    needed = set().union(*(needed_jobs(releaser, jobs) for releaser in releasing))
    containers = {job_id for job_id in needed if jobs[job_id].get("container")}
    for job_id in sorted(shipping | containers):
        job = jobs[job_id]
        runner = text(job.get("runs-on"))
        if re.search(r"\bmatrix\b", runner):
            runner += text((job.get("strategy") or {}).get("matrix"))
        shared = {label for label in LINUX_RUNNER.findall(runner) if not PUBLISHING_RUNNER.fullmatch(label)}
        if shared:
            yield job_id, (
                f"builds published images, or an artifact of a release, on {sorted(shared)}, which start with Docker data "
                "any main job can save; use tuist-linux-publish, tuist-linux-publish-large or tuist-linux-xlarge"
            )
    releasers = {job_id for job_id, job in jobs.items() if isinstance(job, dict) and "uses" not in job and signs(job) and can_publish(job, workflow)}
    for job_id in sorted(publishers | shipping | releasers):
        if job_id in releasers and "tuist auth login" in text(jobs[job_id]):
            scopes = [workflow, jobs[job_id], *(step for _, step in job_steps(jobs[job_id].get("steps"), github))]
            workflow_env, job_env, *step_envs = (scope["env"] if isinstance(scope.get("env"), dict) else {} for scope in scopes)
            # The CLI's build tasks turn it on when nothing sets it.
            values = [{**workflow_env, **job_env}.get("TUIST_ENABLE_CACHING")]
            values += [env["TUIST_ENABLE_CACHING"] for env in step_envs if "TUIST_ENABLE_CACHING" in env]
            if any(str(value).lower() != "false" for value in values):
                yield job_id, 'signs a release and compiles with Tuist\'s remote cache any job can save; set TUIST_ENABLE_CACHING: "false"'
        for label, step in job_steps(jobs[job_id].get("steps"), github):
            uses, inputs = label.rpartition("> ")[2].lower(), step.get("with") or {}
            if uses.startswith(CACHE_ACTIONS):
                yield job_id, f"publishes and restores a cache any job can save; build without it ({label})"
            for action, (setting, off) in DEFAULT_CACHES.items():
                if uses.startswith(action) and str(inputs.get(setting, "")).lower() != off:
                    yield job_id, f"publishes and restores a cache any job can save; set {setting}: {off} ({label})"


def signs(job):
    """Whether a job holds a credential that signs a release."""
    return bool(SIGNING_ENVIRONMENTS.search(str(environment_name(job))) or SIGNING_SECRETS.search(text(job)))


def signs_on_shared_pool(job):
    """Whether a job holds a signing credential on a runner that is not known to
    be GitHub's. An expression or a runner group counts as unknown."""
    if not signs(job):
        return False
    runner = job.get("runs-on")
    return not isinstance(runner, str) or runner not in GITHUB_HOSTED_RUNNERS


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
        op_token = OP_TOKEN.search(workflow_env)
        if op_token:
            errors.append(f"{name}: {op_token.group(0)} in workflow-level env")
        exempt = {job_id for workflow_name, job_id in SHARED_POOL_SIGNING_JOBS if workflow_name == path.name}
        for job_id, reason in shared_state_errors(workflow, github):
            errors.append(f"{name}: job {job_id} {reason}")
        for job_id, reason in dispatched_source_errors(workflow, github):
            errors.append(f"{name}: job {job_id} {reason}")
        for job_id, job in (workflow.get("jobs") or {}).items():
            if not isinstance(job, dict):
                continue
            if "uses" not in job and signs_on_shared_pool(job):
                if job_id not in exempt:
                    errors.append(
                        f"{name}: job {job_id} holds a signing credential on {job.get('runs-on')!r}, whose hosts may run other "
                        f"accounts' jobs; use one of {sorted(GITHUB_HOSTED_RUNNERS)}"
                    )
                exempt.discard(job_id)
            for reason in pull_request_errors(job_id, workflow):
                errors.append(f"{name}: job {job_id} {reason}")
            if "uses" in job:
                # Reusable workflow calls: the called workflow's jobs are checked in their own file.
                passed = text(job.get("secrets"))
                for secret in MAIN_ONLY_SECRETS:
                    if f"secrets.{secret}" in passed:
                        errors.append(f"{name}: job {job_id} passes {secret} to a reusable workflow")
                op_token = OP_TOKEN.search(passed)
                if op_token:
                    errors.append(f"{name}: job {job_id} passes {op_token.group(0)} to a reusable workflow")
                continue
            for label in cross_run_downloads(job, github):
                errors.append(f"{name}: job {job_id} takes an artifact from another run, where any job could have uploaded it; build it in this run ({label})")
            if privileged(job, workflow):
                for uses, reason in mise_cache_uses(job.get("steps"), github):
                    errors.append(f"{name}: job {job_id} {reason} ({uses})")
            for reason in layer_cache_errors(job_id, workflow, github):
                errors.append(f"{name}: job {job_id} {reason}")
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
                if secret in UNCACHED_SECRETS and job.get("cache-mode") != "none":
                    errors.append(f"{name}: job {job_id} uses {secret} and could restore a cache any main job can save; set cache-mode: none")
                if f"secrets.{secret}" in text(job.get("env")):
                    errors.append(f"{name}: job {job_id} puts {secret} in job-level env")
            op_token = OP_TOKEN.search(body)
            if op_token and not environment:
                errors.append(
                    f"{name}: job {job_id} uses {op_token.group(0)} with environment {environment!r}; "
                    "it must run in an environment that holds its own token, never a repository-level one"
                )
        for job_id in sorted(exempt):
            errors.append(f"{name}: job {job_id} no longer signs on a shared pool; remove it from SHARED_POOL_SIGNING_JOBS")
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
