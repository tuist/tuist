---
{
  "title": "Remote builds",
  "titleTemplate": ":title · Features · Guides · Tuist",
  "description": "Build and test your app on Tuist's runners from any machine, including Linux and cloud agents, without pushing first."
}
---
# Remote builds {#remote-builds}

Remote builds run your build or tests on one of your account's <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> while you stay on your own machine. The CLI sends your checkout as it is, uncommitted changes included, so nothing needs to be pushed first. It then streams the log to your terminal and gives you back what the build produced, such as an app to try on a cloud simulator.

Use them for:

- **Agents.** A coding agent in a Linux container changes the code, builds the app and tries it, without owning a Mac or the toolchain.
- **Builds your machine can't run.** Build an iOS app from Linux, or with an Xcode version you don't have installed.
- **A free machine.** Keep your own computer available while the build runs elsewhere.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Build and test an Apple project on macOS runners with tuist xcodebuild --remote, and install the app on a cloud simulator."
    link="/guides/features/remote-builds/xcode"
/>
  <.home_card
    title="Gradle"
    details="Run Gradle tasks of an Android project on Linux runners with tuist gradle --remote, and get the APK back as a Preview."
    link="/guides/features/remote-builds/gradle"
/>
</.home_cards>

To run any other command against your checkout, such as `tuist exec -- npm test`, use a <.localized_link href="/guides/features/sandboxes#cli-run-checkout">sandbox</.localized_link> instead.

## How a remote build runs {#how-it-runs}

Each remote build is a job on a fresh runner of your account:

- **Your source, not a clone.** The CLI uploads the commit you're on and a patch of your uncommitted changes, untracked files included. The runner never clones the repository, so builds work for private repositories and for commits that exist only on your machine. The uploaded source is deleted about a day after the build.
- **CI's caches, read-only.** The job attaches the caches your CI keeps on Tuist Runners, so it starts warm. It reads them and never saves them, because your changes haven't been reviewed.
- **Previews for members only.** The Preview a build makes holds uncommitted work, so only members with access to the project can open it, even when the project is public.
- **Your setup.** A script in the repository prepares the runner, and the account's [build secrets](#secrets) give it access to private dependencies.

A job can run for up to 60 minutes, and appears with your CI jobs in the account's Runners dashboard.

## Follow, detach and cancel {#jobs}

The build command follows its job until it ends, and Ctrl-C cancels it. Pass `--detach` to queue the job and return at once with its dashboard link and job ID. Then follow or stop it from any machine:

| Command | What it does |
| --- | --- |
| `tuist runner job show <job>` | Shows the job's status and conclusion |
| `tuist runner job logs <job> --follow` | Prints the job's log, and keeps printing until it ends |
| `tuist runner job cancel <job>` | Cancels the job |

## Agents, the API and MCP {#agents}

Agents start remote builds the way you do, with `tuist xcodebuild --remote` or `tuist gradle --remote`. Starting a build takes an account administrator or the `account:remote_builds:write` scope. That scope starts, follows and cancels the account's remote builds, without managing runner profiles, secrets or volumes, and a token limited to some projects only follows and cancels their builds. Builds it starts don't receive the account's [secrets](#secrets). <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> and <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link> of environments connected to the account get it when they sign in, so they need no token of yours.

Other tools can use the same endpoints the CLI does: `createRemoteBuild` queues a build and `getRemoteBuild` returns its job and Preview. See the [API reference](https://tuist.dev/api/docs).

The <.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link>'s `start_remote_build` tool builds or tests a commit that is already pushed to the project's connected repository; it can't send uncommitted changes. Agents in connected Amp orbs and Claude Code sessions can call it with their own identity token. Follow the build with `get_runner_job` and `list_runner_job_logs`. A Gradle build started this way shares its APK with the newest Tuist release.

## Build secrets {#secrets}

Private dependencies need credentials, such as a token for a private package repository. Store them as secrets in a vault, and connect the vault to the projects whose remote builds receive them as environment variables. You can do both under **Settings > Vaults** or with the CLI:

```bash
tuist secret vault create ios
tuist secret set GITHUB_TOKEN --vault ios            # prompts for the value without echoing it
printf %s "$TOKEN" | tuist secret set GITHUB_TOKEN --vault ios
tuist secret vault connect ios --project app
tuist secret list                                    # the vaults, their secrets and what receives them
tuist secret delete GITHUB_TOKEN --vault ios --yes
```

Every stored secret is one that can leak, so store as few as you can. Prefer a credential that can only read what the build needs and that expires, and delete it once nothing uses it. **Last used** on the vault's page shows which ones those are.

A vault reaches nothing until you connect it. Connect it to more projects by running the command again, or to all of them, including later ones, with `--all-projects`. Two vaults that reach the same project can't hold secrets with the same name.

A build runs the source its caller uploads, so whoever starts one can read the secrets it receives. That's why only builds started by someone signed in who can manage the account's secrets receive any. Builds that other members, agents and account tokens start run without them, and their log says so.

Secret values are masked in the job's log. A name starts with a letter or underscore, contains only letters, digits and underscores, and can't start with `TUIST_`, which Tuist sets itself. Names that can change what a build runs, such as `PATH`, `BASH_ENV` and those that start with `LD_`, are refused too. A value holds up to 32 KB, and an account holds up to 100 secrets.

GitHub Actions jobs don't receive account secrets; they use GitHub's own. <.localized_link href="/guides/features/workflows#secrets">Workflows</.localized_link> can, from vaults connected to their repository.

### Keep secrets out of reach {#secrets-reach}

Three things outside a vault also decide who can reach its secrets:

- A remote build loads the <.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">cache volumes</.localized_link> that your repository's CI jobs save. If any branch can save them, code from a branch can end up in a build that holds secrets. Let only the default branch save.
- An agent that uses the CLI on your machine with your login looks like you, and its builds receive the secrets yours do. Give agents an identity of their own, such as a connected Amp or Claude Code environment or an account token.
- A Linux build whose `[remote.linux] profile` uses an account image runs what is in that image. Whoever can change the image or the profile, including an agent connected to the MCP server as an administrator, can reach the secrets of the builds that run in it.

### Access and activity {#secrets-access}

Only account administrators, roles with the **View secrets** or **Manage secrets** permission and account tokens for all projects with the `account:secrets:read` or `account:secrets:write` scope can see or change the account's vaults. Values are never shown again, and Tuist encrypts them with a key of your account's own.

Only someone signed in can add a secret or connect a vault, on the dashboard or with the CLI. An environment variable can change what a build runs, so an agent or a leaked token that could add one could also read the build's other secrets. Account tokens and MCP clients can still change the values of existing secrets, for example to rotate them, and disconnect or delete them.

If a vault is connected to all projects, disconnecting it from one project is refused, or leaves that project's builds receiving its secrets. Disconnect it with `--all-projects`, then connect the projects that need it.

**Settings > Vaults** also keeps a log of who changed each vault, which jobs received its secrets and which were refused. Tuist records a delivery before the job receives the secret. The log stays when a vault or secret is deleted, and is also available with `tuist secret events` (add `--json` for scripts), from `GET /api/accounts/{account_handle}/vault-events` and from the MCP server.

Opening a terminal or the screen of a job that received secrets takes permission to change secrets, because whoever is in the job can read them.
