---
{
  "title": "Workflows",
  "titleTemplate": ":title · Features · Guides · Tuist",
  "description": "Test every pull request and deploy every push. Write it in Struo and run it on Tuist's runners."
}
---
# Workflows {#workflows}

Workflows test, build and deploy your code when it changes. You write them in [Struo](https://struo.run?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-workflows) and declare what runs with `trigger` in the `struo.star` at the root of your repository. When someone pushes or opens a pull request, Tuist runs the targets the matching triggers name, each on its own <.localized_link href="/guides/features/runners">Tuist Runner</.localized_link>, and reports the result as a GitHub check.

> [!NOTE]
> Workflows are in early access. Contact us to turn them on for your account.

## Requirements {#requirements}

- Tuist's GitHub App installed for your organization, with access to the repository.
- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> with a Linux runner profile, which every run is planned on, and a macOS profile if a target needs one.
- A GitHub App that receives `push` and `pull_request` events and can read the repository's contents. See <.localized_link href="/guides/integrations/gitforge/github#github-app-workflows">App permissions for Workflows</.localized_link>.

## Quick start {#quick-start}

Declare a target and the triggers that run it in the root `struo.star`:

```python
LINUX = {"os": "linux", "arch": "x86_64", "tokens": []}

genrule(
    name = "checks",
    srcs = ["checks.sh"] + glob(["lib/**", "test/**"]),
    outs = ["checks.log"],
    cmd_bash = "bash $(location checks.sh) && touch $@",
)

trigger(
    id = "pull-requests",
    on = {"event": "vcs.change_proposed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "checks", "verb": "build", "configuration": LINUX}],
)
```

Merge it into your default branch. The next pull request runs `checks`. There is nothing to turn on: `struo.star` decides what runs, and a commit without one runs nothing.

Workflows belong to your organization. Every repository the GitHub App can access can have them, with or without a Tuist project. All the runs are on the organization's **Workflows** page.

## Events {#events}

| Event | What starts it | What `refs` matches |
| --- | --- | --- |
| `vcs.change_proposed` | A pull request is opened, reopened, gets a new commit or gets another base branch | The branch it would merge into |
| `vcs.ref_changed` | A branch or tag is pushed | The branch or tag |
| `manual` | A call to the API or the MCP server | The ref to run, the default branch unless you name another |
| `schedule` | The same, with the `schedule` event | The same |

Tuist has no scheduler of its own yet, so a `schedule` trigger needs something to call the API at the right time.

## Machines {#machines}

An event starts one run. Tuist runs each entry of `invoke` on a fresh runner of its own, so a run can build on Linux and macOS at once. The entries start together and can't wait for each other. A run passes when all of them pass. An entry can take up to 60 minutes.

An entry with `"affected": True` and the verb `test` runs only the tests the change affects. When Tuist can't tell what changed, such as on a new branch, it runs all of them.

A runner is Linux `x86_64` or macOS `aarch64`, which the entry's `configuration` names.

## Follow a run live {#graph}

The page of a run draws everything the event started as one graph of targets, and fills it in as they start, hit the cache, pass or fail. The targets your triggers ask for are there from the start, also while they wait for a machine. What runs first is on the left and the targets you asked for are on the right. Point at a target to see what it waits for and what waits for it.

Entries that need the same dependency share it in the graph, and it shows the machine that built it. A target built on both Linux and macOS is drawn once for each, with the system under its name.

Most targets of a real build are dependencies your package manager brings in. Above 40 targets, the graph draws the ones each of your targets generated, such as all of Cargo's crates, as one group that shows its progress and whether anything in it failed. If your own targets are still too many, it groups the ones furthest from the target you asked for by folder.

Switch to **Timeline** to see when each target ran, what ran at the same time and what held the run up.

### Logs {#logs}

Choose a target in the graph, the timeline or the table to read what it printed, live while it runs. A failed run opens on the target that broke. When the graph only draws a target as part of a group, the path under its name leads from the target you asked for to it. A log of more than 20 lines has a search that shows the lines that match.

Tuist keeps logs for 90 days, and up to 16 MiB for each target. **Full log**, next to a target's name, has everything its machine printed, such as the output of your `prepare` script. Struo redacts the secrets a target declares, and Tuist masks its own token and the secrets it gave the job. Anything else a target prints is stored, so don't print credentials.

Only members of your organization can read logs. If your organization is public, anyone signed in to Tuist can see runs and targets for repositories that GitHub identified as public when each run started. Changing repository visibility affects future runs only. Runs without a visibility record stay private.

### All targets {#targets}

The table under the graph lists every target, with what failed and what runs first. Search it or filter it by status, and choose a target to open its log. A large graph draws some targets as a group: choose one to list only its targets. The address of the page keeps your choice, so you can share it.

The graph needs the repository to be [connected to a Tuist project](#cache), because Struo reports its progress there. Without one, the graph only has the targets your triggers ask for, and their output is in the full log.

## Prepare the runner {#prepare}

Struo is installed for you. Name a script that installs the other tools your targets need in the repository's `tuist.toml`:

```toml
[workflows.linux]
    prepare = "scripts/prepare"
    profile = "linux-large"

[workflows.macos]
    prepare = "scripts/prepare-macos"
```

`prepare` is an executable script, relative to the repository's root, that runs before the target. `profile` names the runner profile. Without it, Tuist takes the account's first profile by name that uses Tuist's image. Both are read from the default branch.

A Struo action's result is cached on its inputs, which don't include the tools `prepare` installs. Name the file that pins their versions as an input, so that a new version runs the action again.

A runner starts empty, and Struo restores a cached target's outputs without running it. A tool that the target installed elsewhere, such as in the home directory, is then missing, and a later target that needs it fails. Install tools in `prepare`, or make the tool an output of the target that installs it:

```python
genrule(
    name = "prettier",
    srcs = ["prettier-version.txt"],
    outs = ["prettier"],
    cmd_bash = "npm install --global --prefix $@ prettier@$$(cat $<)",
)

genrule(
    name = "format",
    srcs = glob(["src/**/*.js"]),
    tools = ["prettier"],
    outs = ["format.log"],
    cmd_bash = "$(location prettier)/bin/prettier --check $(SRCS) > $@",
)
```

A Struo action doesn't inherit the runner's environment. Set what a `genrule` needs with `env`, or have its script find its tools.

## Secrets {#secrets}

A workflow that publishes a package or deploys needs a credential. Keep it in a <.localized_link href="/guides/features/remote-builds#secrets">vault</.localized_link>, and connect the vault to the repository's workflows under **Settings > Vaults**, or with the CLI:

```bash
tuist secret vault create releases
tuist secret set NPM_TOKEN --vault releases
tuist secret vault connect releases --repository acme/app
```

Only the machines that **a push to the default branch** starts receive the secrets, as environment variables. Pull requests, other branches, tags, and runs started through the API or the MCP server never do, and their log says so. Rerunning such a push receives them too, as it runs the same commit.

Anyone who can push to the default branch can change what its workflows run, and so can read the secrets. Protect the branch and require reviews before you connect a vault.

A target doesn't see the runner's environment. Declare the secret in a target kind, which passes it to the one action that needs it. Save this as `release/publish.star`:

```python
npm_token = secret("npm", source = secret_from_env("NPM_TOKEN"))

def _publish_impl(ctx):
    run_action(
        argv = ["bash", ctx["attr"]["script"]],
        inputs = [ctx["attr"]["script"]],
        secrets = {"NPM_TOKEN": npm_token},
        cacheable = False,
    )
    return {"label_id": ctx["label"]["id"]}

publish_script = target_kind(
    docs = "Runs a script that publishes a release.",
    attrs = [attr("script", "string", required = True, docs = "Path of the script from the workspace root.")],
    verbs = [verb("run", ["default"])],
    impl = _publish_impl,
)
```

Then run it when the default branch changes:

```python
load("release/publish.star", "publish_script")

publish_script(name = "publish", script = "scripts/publish.sh")

trigger(
    id = "publish",
    on = {"event": "vcs.ref_changed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "publish", "verb": "run", "configuration": LINUX}],
)
```

Without the secret the action fails instead of running, so don't invoke such a target from a pull request's trigger.

Declaring a secret keeps it from reaching other targets by accident. It isn't a wall between them: every target of the same `invoke` entry, and its `prepare` script, runs on the same machine as the same user. Tuist and Struo mask the values in logs, but not in files a target writes.

Two vaults connected to the same repository can't hold secrets with the same name. Every delivery is in the vault's <.localized_link href="/guides/features/remote-builds#secrets-access">log</.localized_link>, with the runner job that received it. A connection follows the repository when GitHub renames it, and another repository that takes the old name receives nothing.

## Pull requests and security {#security}

- The triggers of a pull request are read from its base commit, so a pull request can't change its own workflows. A change to `struo.star`'s triggers takes effect once it is merged.
- Pull requests from forks don't start runs.
- Only a push to the default branch can write the cache of the projects connected to its repository. Every other run reads it.
- Only a push to the default branch receives <.localized_link href="/guides/features/workflows#secrets">secrets</.localized_link>.
- A newer commit of a pull request cancels the runs of its older commits.

To block merging until your workflows pass, require the `tuist/workflows/<branch>` check in that branch's protection rules, such as `tuist/workflows/main` for `main`. Each base branch has a check of its own, so a pull request into another branch with the same commit can't pass for it. A push has its own check too, such as `tuist/workflows (push to main)`. A pull request that starts no trigger reports it as skipped, which GitHub accepts.

## Use the cache {#cache}

Connect the repository to a Tuist project, then name the project in `struo.star` so that machines and runs reuse each other's results:

```python
infrastructure(name = "tuist", kind = "tuist", account = "acme", project = "app")
use_infrastructure(cache = {"provider": "tuist"})
```

A runner is signed in to the projects connected to its repository only, and to none when there isn't one.

## The API and MCP {#api}

The [API](https://tuist.dev/api/docs) starts, lists, reads, cancels and reruns runs. The <.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link> has a tool for each. A run's `jobs` are its `invoke` entries. Each has a `workflow_job_id`, which the runners API and `tuist runner job logs` take to return its log.

## Limitations {#limitations}

Workflows don't support dependencies between `invoke` entries, path filters, service containers, uploaded artifacts, merge queues or timetables for `schedule` yet.
