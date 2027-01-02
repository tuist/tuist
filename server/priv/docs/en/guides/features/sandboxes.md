---
{
  "title": "Sandboxes",
  "titleTemplate": ":title · Features · Guides · Tuist",
  "description": "Linux and macOS virtual machines for coding agents. Tuist Sandboxes pause when idle and resume with their files, build products and tools intact."
}
---
# Sandboxes {#sandboxes}

A sandbox is a virtual machine where a coding agent runs its commands and edits its files. Each agent session gets its own sandbox, which keeps its checkout, build products and installed tools for the life of the session. When the agent goes idle, the sandbox pauses; the next message resumes it where it left off.

Sandboxes run on the same fleet as <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>, next to your team's <.localized_link href="/guides/features/cache">cache</.localized_link>, so an agent's builds can use the same cached artifacts as your CI and local machines.

Linux and macOS sandboxes are available to every Tuist account. You can use them from:

- **<.localized_link href="/guides/features/sandboxes/amp">Amp</.localized_link>**: run your Amp workspace's orbs on Tuist, or give any Amp thread a Mac for Xcode builds with the <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac plugin</.localized_link>.
- **<.localized_link href="/guides/features/sandboxes/claude">Claude</.localized_link>**: run Claude Managed Agents sessions and Claude Code cloud sessions (claude.ai, the desktop and mobile apps, and `claude --cloud`) on Tuist.
- **<.localized_link href="/guides/features/sandboxes/devin">Devin</.localized_link>**: connect Devin once and its sessions run on Tuist through Devin Outposts, so Devin builds and tests your apps on a Mac.
- **<.localized_link href="/guides/features/sandboxes/gemini">Gemini</.localized_link>**: run Google's Gemini Managed Agents self-hosted environments on Tuist, on Linux or macOS.
- **<.localized_link href="/guides/features/sandboxes/pi-roam">Pi Roam</.localized_link>**: add a Mac or Linux sandbox as a machine, and work in it from any session.
- **[The Tuist CLI](#cli)**: create sandboxes and run commands in them from your terminal, or from your own tools through the API.
- **[SSH](#ssh)**: `ssh tuist.run` reaches your sandboxes with the SSH keys on your Tuist profile, no CLI needed.

## Get started with the CLI {#cli}

Create a sandbox and run commands in it from your terminal with `tuist sandbox`.

### 1. Log in {#cli-log-in}

Any member of the account can create and manage its sandboxes:

```bash
tuist auth login
```

### 2. Create a sandbox {#cli-create}

```bash
tuist sandbox create --account <account-handle>
```

Replace `<account-handle>` with the handle of the account that will own the sandbox. You can omit `--account` when running from a Tuist project with a configured full handle; the CLI then uses the account from that handle.

This creates a Linux sandbox. Pass `--platform macos` for a Mac. Pass `--xcode` with a version, such as `--xcode 26.1.1`, for a Mac with that [Xcode](#xcode); it implies `--platform macos`. Pass `--vcpus` with `--memory-gb` for a larger [shape](#platforms), `--guaranteed-vcpus` to guarantee a Linux sandbox more [CPU](#guaranteed-cpu), and `--workspace-gb` for a larger disk. The sandbox runs for two hours from creation, and again from each resume; pass `--lifetime-minutes` for between 5 minutes and a day. When its lifetime ends, its running commands are cancelled and it's paused and archived, keeping its files, so a forgotten sandbox stops using your account's capacity. The command returns once the sandbox is running and prints its details, including its ID. When every host is busy, such as while CI jobs hold the shared Macs, the server waits 25 seconds for one before the create fails with `fleet_busy`; pass `--wait-timeout 5m` to keep trying for up to 5 minutes (at most an hour), with the reason repeated on stderr about once a minute.

### 3. Run commands {#cli-exec}

```bash
tuist sandbox exec --account <account-handle> <sandbox-id> -- uname -s
```

The command runs with `bash -l` in the sandbox, which resumes first if it's paused. `tuist` streams its output however long it runs and exits with the command's status; Ctrl-C cancels it in the sandbox. Pass `--cwd`, `--env NAME=VALUE` and `--timeout` (up to six hours) as needed. Without `--timeout`, a command stops after an hour; extending the sandbox with `tuist sandbox extend` moves that deadline to the sandbox's new expiry, so a server you started keeps running as long as the sandbox does. A command stopped by its timeout or by the end of the sandbox's lifetime says so at the end of its output.

The command runs detached from `tuist`, so it survives a dropped connection. To fit a long build into a tool call with a time limit, such as an agent's, pass `--wait <seconds>`: when they pass first, `tuist` leaves the command running, exits with 75 and prints the `tuist sandbox exec <sandbox-id> --attach <command-id> --stdout-offset … --stderr-offset …` command that continues its output where it stopped and exits with the command's status.

### Run a command against your checkout {#cli-run-checkout}

`tuist exec` runs one command against your local checkout in a sandbox it creates for the run, so a test suite or build runs elsewhere without you managing the sandbox:

```bash
tuist exec -- npm test
```

Arguments arrive as you typed them, quoting included. To run several commands or a pipeline, pass them as one quoted argument, such as `tuist exec -- 'npm ci && npm test'`.

It creates a Linux sandbox (`--platform macos` for a Mac, or `--snapshot` to boot from a [snapshot](#snapshots)), mirrors your Git worktree into it as `tuist sandbox sync` does, uncommitted and untracked files included, and runs the command in the directory matching the one you run it from. The output streams back and `tuist` exits with the command's status. The sandbox is then deleted, also when the command fails or you press Ctrl-C. `--copy-back <path>` brings back a file or directory the command wrote, such as a test report, to the same path in your checkout, also after a failure.

Repeated runs are faster in one sandbox: pass `--keep` to keep the sandbox the first run creates, then `--sandbox <id or name>` for the next runs. Each one sends only the files that changed, and build products from the earlier runs stay, so incremental builds and test runners pick up where they stopped. `tuist exec` never deletes a sandbox you pass with `--sandbox`.

### Common tasks {#cli-tasks}

These examples assume you're in a configured Tuist project. Otherwise, add `--account <account-handle>` to each command.

| Task | Command |
| --- | --- |
| List sandboxes | `tuist sandbox list` |
| Show one | `tuist sandbox show <id>` |
| Pause or resume | `tuist sandbox pause <id>`, `tuist sandbox resume <id>` |
| Keep it running past its expiry | `tuist sandbox extend <id> --lifetime-minutes 240` |
| Mirror the local Git worktree's files into it | `tuist sandbox sync <id>` |
| Run a command against your checkout in a sandbox created for the run | `tuist exec -- <command>` |
| Screenshot the booted iOS Simulator or the whole screen of a macOS sandbox | `tuist sandbox screenshot <id> --out shot.png`, `tuist sandbox screenshot <id> --screen --out screen.png` |
| Copy files out or in | `tuist sandbox cp <id>:<path> <local-path>`, `tuist sandbox cp <local-path> <id>:<path>` |
| Delete | `tuist sandbox delete <id> --yes` |
| See usage | `tuist sandbox analytics` |
| See this billing period's cost, credits and billed amount | `tuist sandbox usage`, or `GET /api/accounts/{handle}/sandboxes/usage` |

Add `--json` for machine-readable output. See the <.localized_link href="/cli/sandbox">CLI reference</.localized_link> for every option. To drive sandboxes from code instead, use the same operations through the [Tuist API](https://tuist.dev/api/docs) under `/api/accounts/{account_handle}/sandboxes`, or let an agent use them through <.localized_link href="/guides/features/agentic-coding/mcp">MCP</.localized_link>.

Tools that can't log in interactively, such as an agent plugin that builds in a macOS sandbox, can authenticate with an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope instead. It can do what a member of the account can: create sandboxes, run commands in them, and pause, resume, archive and delete them. Integration settings, and running commands in sandboxes that serve an integration, stay with account administrators.

### Open an HTTP application in your browser {#https-ports}

On servers with HTTPS sandbox URLs configured, expose an HTTP port in a macOS or Linux sandbox:

```bash
tuist sandbox expose <sandbox-id> 3200
```

The command prints a stable HTTPS URL and exits. Open it in your browser and sign in to Tuist. Each viewer needs permission to run commands in that sandbox; copying the URL does not grant access. HTTP streaming and WebSockets work through the same URL.

Start the application separately and keep it running. Exposing a port does not start it, resume a paused sandbox (except a [persistent sandbox](#persistent) port exposed with `wake=true`), or extend its lifetime: when the lifetime ends, the sandbox pauses, the application stops, and the URL shows when that happened and how to resume. `tuist sandbox expose` prints when the sandbox expires; run `tuist sandbox extend` to keep it running, or `tuist sandbox port-forward --keep-alive` to extend it for as long as a forward runs. For example, start your installed `serve-sim` in the foreground with `tuist sandbox exec`, using `--wait` if you want the CLI to return while the command stays running. Keep serve-sim's own remote-access authentication enabled: versions that use `--auth-token` require the matching `#token=…` fragment on the HTTPS URL. Tuist preserves that fragment through sign-in and passes the application's authentication headers and cookies through; it does not replace serve-sim's authentication. Do not put application secrets in the URL query string.

```bash
tuist sandbox ports <sandbox-id>
tuist sandbox unexpose <sandbox-id> 3200
```

Revoking a URL leaves the application running, refuses new requests, and closes existing streams within 45 seconds. Exposing that port again produces a different URL. URLs survive pause/resume, but only running, unexpired sandboxes are reachable. Browser authorization lasts at most an hour; reload to sign in again. Logging out of the Tuist session used to open the URL, losing sandbox access, or changes to your organization's SSO/MFA requirements invalidate its authorization too. Streams must reconnect after gateway restarts; this is separate from resumable CLI TCP forwarding.

Programs reach the URL with the exposure's access token instead of signing in. `tuist sandbox ports --json` and the API return it as `access_token`, along with `access_url`, the URL with the token as its `tuist_port_token` query parameter. Send the token as the `X-Tuist-Port-Token` header, or open `access_url`; a browser that opens it keeps the token in a cookie for an hour. Tuist removes the token before the request reaches your application. Each token belongs to whoever listed or exposed the port, and works only while they still have access to the sandbox: leaving the organization, creator-only access or a narrower guest grant stops it at once. A token received through an OAuth app, an agent registration, an Amp workspace connection, a Claude Code environment or a workload trust policy also stops once that is revoked or disconnected, within 30 seconds for an OAuth app. Anyone with the token or `access_url` can reach the port, so treat them as secrets. Expose the port again with `rotate_token=true` to revoke every token; unexposing revokes them too.

To share an application with anyone who has the URL, without signing in or a token, expose it with `visibility=public`. Expose it again with `visibility=members` to make it private again. Public URLs are reachable by anyone on the internet, so only make an application public when it has its own authentication or holds nothing private.

Tuist refuses requests to a sandbox URL from other origins, such as a script on another website or a desktop app's window. For a public URL whose clients are on another origin, expose it with `cross_origin=true` (`PUT .../ports/{port}?visibility=public&cross_origin=true`, or `cross_origin: true` in `expose_sandbox_port`). Those requests then reach your application without any Tuist sign-in or token, and your application's own CORS headers decide what the other origin can read. Members URLs never accept them.

Use `--json` for structured results. The API provides `PUT` (with the optional `visibility` and `rotate_token` query parameters) and `DELETE /api/accounts/{account_handle}/sandboxes/{sandbox_id}/ports/{port}` and `GET .../ports`. MCP provides `expose_sandbox_port`, `list_sandbox_ports`, and `unexpose_sandbox_port`. These URLs do not replace Amp's portals and cannot be embedded in an iframe. Service workers are not supported.

### Tuist inside the sandbox {#tuist-in-sandbox}

macOS sandboxes come with the Tuist CLI. When your project pins Tuist through mise (`mise.toml` or `.tool-versions`), `tuist` runs that version instead, installed the first time a command needs it. Every command you start with `tuist sandbox exec` has mise's shims (`$HOME/.local/share/mise/shims`) first on `PATH` and the image's Tuist last, so `tuist` and your other mise tools run in your commands and in Xcode build phases, such as a scheme's post-actions. Each Mac also carries a guide for coding agents at `/opt/tuist/agent-guide.md`, generated from its image: its Xcode and simulators, where the repository is, and what a ready snapshot holds. Claude Code, Codex and Amp running on the Mac find it from their instruction files.

Every command you start with `tuist sandbox exec` also gets what a Tuist runner gets, so builds in the sandbox use your account's <.localized_link href="/guides/features/cache">cache</.localized_link> without you passing credentials:

- `TUIST_URL` and, where the sandbox's host reaches it, such as on macOS, the `TUIST_CACHE_ENDPOINT` of the cache in the same rack.
- `TUIST_OIDC_TOKEN`, a short-lived identity token for that command. Tuist CLI 4.218.0 and later sign in with it on their own; with 4.215.0 to 4.217.x, run `tuist auth login` first in the same command.

The token is minted for each command and can only be exchanged for a Tuist token while that command runs, so a sandbox never holds a long-lived credential. It never grants more than the person or token that started the command can do with the cache: members of an account whose cache only tokens can write get read access, and an account token needs cache scopes, such as `ci`, alongside `account:sandboxes:write` for the sandbox to use the cache at all. Variables you pass with `--env` take precedence.

## Connect with SSH {#ssh}

Reach your sandboxes with plain `ssh` and the SSH keys on your Tuist profile. You don't need the Tuist CLI.

```bash
ssh tuist@tuist.run
```

The first time, check that ssh shows the host key fingerprint `SHA256:6VIg9iEeqjM+pdowZfik8EWTGog+OE4N5V8KL7m6DBQ` before you accept it. If your key isn't on your profile yet, the terminal prints a link and a code. Open the link, sign in to Tuist, check that the page shows the same code, and approve. The page then shows a confirmation code: type it into the terminal, and the same SSH session continues. Only open a link your own terminal printed, and never share the confirmation code. You can also add keys under **Personal settings > SSH keys**, and remove them there or with `ssh-key rm`. Security keys (`sk-` keys) aren't supported.

Use `ssh tuist@tuist.run` to open the sandbox management prompt. `ssh tuist.run` sends your local username, which can select a sandbox if you still have a linked personal account. At the prompt, run `ls` to find your organization handle and sandbox name:

| Command | What it does |
| --- | --- |
| `ls` | List your sandboxes in every account you belong to |
| `new --account my-org` | Create a Linux sandbox in `my-org` |
| `ssh my-org+my-app` | Open a shell in `my-app` in `my-org` |
| `whoami` | Show who your key signs you in as |
| `ssh-key ls`, `ssh-key rm <fingerprint or name>` | List or remove the SSH keys on your profile |
| `help` | List the commands |

You can also list or create sandboxes from your terminal, for example `ssh tuist@tuist.run ls --json` or `ssh tuist@tuist.run new --account my-org --macos`.

Use `--name my-app` to choose a name instead of a generated one such as `brisk-otter`. Add `--repository <owner/name>` for a repository connected to a project in that organization. Linux starts from the repository's `[sandbox.linux]` prebuild with the checkout in `/workspace/amp/repo`. With `--macos`, you get a [ready Mac](#ready-macs) with the checkout in `~/work/<name>`.

To connect directly, put the organization handle before `+` and the sandbox name, ID or unique ID prefix (at least four characters) after it. Without a linked personal account, bare names open the management prompt instead of selecting a sandbox. In scripts, a bare target with `ls` lists sandboxes instead of files.

```bash
# Open a shell, resuming the sandbox if paused
ssh my-org+my-app@tuist.run

# Run one command and return its exit status
ssh my-org+my-app@tuist.run make test
```

On Linux you sign in as `user` in `/workspace`; on macOS, as the user sandbox commands run as. A sandbox stays awake while you're connected. Access follows the same rules as the CLI: you need permission to run commands in the sandbox, and removing your key, leaving the organization or a change to your organization's SSO or two-factor requirements closes open sessions within two minutes. `scp` and `sftp` aren't supported yet.

To open a port of the sandbox on your computer, such as a dev server's, forward it with `-L`:

```bash
ssh -L 3000:localhost:3000 my-org+my-app@tuist.run
```

Then open `http://localhost:3000`. Only the sandbox's own ports can be forwarded. On Linux, a forwarded connection ends after an hour, and your client opens another.

To clone private repositories with your own SSH key on a Mac, connect with `ssh -A`. The sandbox then uses your laptop's SSH agent for as long as you're connected, without the key leaving your laptop, so `git clone git@github.com:owner/repo.git` works. Anyone who can run commands in that sandbox can also use your agent while you're connected, so forward it only to sandboxes you trust. Linux sandboxes don't support agent forwarding yet. To copy a file, pipe it through a command, such as `ssh my-org+my-app@tuist.run 'cat > notes.txt' < notes.txt`.

With OpenSSH 10 or later, you can also connect with `ssh <name>.tuist.run`. SSH doesn't tell the server which hostname you typed, so add a rule that sends it as the user name, once, above any `Host *` block that sets a `User`:

```bash
tuist sandbox ssh-config >> ~/.ssh/config
ssh my-app.tuist.run
```

The rule covers every sandbox, including ones you create later. Check your version with `ssh -V`.

If you have several SSH keys, ssh offers them in turn and Tuist signs you in with the first one on your profile. To pick one, add to `~/.ssh/config`:

```text
Host tuist.run *.tuist.run
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_ed25519
```

## Mac sidecar for coding agents {#coding-agents}

A coding agent that runs on Linux, such as a cloud agent session, can build, test and run Apple-platform code on a macOS sandbox while it keeps editing files where it runs. We call this a *Mac sidecar*: the agent reaches for a Mac only to check its own work. In Amp, install the <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac plugin</.localized_link>. For other agents, such as Claude Code or Cursor:

1. Connect the agent to the Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link>. Its `create_sandbox` tool tells the agent how to drive the Mac.
2. Install the Tuist CLI where the agent runs, for example in the environment's setup script: `mise use -g tuist@latest`, or `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist` (`tuist-linux-aarch64` on ARM).
3. Authenticate the CLI. The MCP server's sign-in doesn't carry over to it, so either run `tuist auth login` as an account member, or set `TUIST_TOKEN` to an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope.
4. If the environment restricts network access, allow `tuist.dev`. The CLI uploads files to the Mac through it, so it needs no other domain.
5. Optionally, let the agent create and delete Macs without asking each time. Agents ask before calling `create_sandbox` because a Mac counts toward your account's limits, and before `delete_sandbox` because it can't be undone. In Claude Code, allow both in `.claude/settings.json`, using the name you registered the MCP server under (`tuist` here):

   ```json
   {
     "permissions": {
       "allow": ["mcp__tuist__create_sandbox", "mcp__tuist__delete_sandbox"]
     }
   }
   ```

To have the agent do the setup, give it this prompt:

```text
Set up this environment so you can build and test this project on a Tuist macOS sandbox.

Read https://tuist.dev/en/docs/guides/features/sandboxes#coding-agents and follow its "Mac sidecar for coding agents" section. It's the current Tuist guide for this, so prefer it over anything you remember about Tuist.

You're done when you have created a Mac with create_sandbox, synced this repository to it with tuist sandbox sync, run the project's build there with tuist sandbox exec, and deleted the Mac.

Ask me before anything that needs my login or approval, such as tuist auth login. If a step fails or is blocked, stop and tell me which step you reached and the exact error, without secrets.
```

The agent creates one Mac per task, with the [Xcode](#xcode) the project pins: `create_sandbox` lists the Xcodes it can pick and tells the agent to read the project's pin, such as `.xcode-version`. Before each command, it runs `tuist sandbox sync`. It copies the files Git doesn't ignore, committed or not, and afterwards only the ones that changed. The Mac already has [Tuist](#tuist-in-sandbox), the project's pinned version when it pins one, signed in to your account's cache, and the agent reads the Mac's guide once. The agent then runs commands such as `xcodebuild` with `tuist sandbox exec`, launches the app in the Simulator and shows it to you with the MCP server's `get_sandbox_screenshot` or `tuist sandbox screenshot`, copies results such as a built app back with `tuist sandbox cp`, and deletes the Mac when the task is done. A Mac stays running for 10 minutes after its last command, so the next one starts at once; `tuist sandbox pause` gives it back sooner. A Mac left behind then pauses, is archived when its two-hour lifetime ends, and is deleted after 14 days; the agent extends the lifetime before a long build.

An agent with only the MCP server, and no Tuist CLI, can still run commands on the Mac with `start_sandbox_command` and follow them with `read_sandbox_command`. It builds only what the Mac already holds, since MCP tools cannot reach the agent's local files: the repository's default branch when your account prepares Macs for that repository and the Mac was created with `repository`, and nothing otherwise, so the agent clones what it needs.

## Ready Macs for a repository {#ready-macs}

A Mac created for a repository can boot ready to build: the default branch cloned to `~/work/<name>`, your prebuild script run there, and its build products in place. Any agent that asks for a Mac with the repository gets one, whether it uses the MCP server's `create_sandbox` with `repository`, the <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac plugin</.localized_link> for Amp, or `tuist sandbox create --repository owner/name`.

1. Give Tuist access to the repository:
   - **GitHub**: connect the repository to one of your Tuist projects (Project settings → Integrations). Tuist reads and clones it with your GitHub App installation.
   - **GitLab** (GitLab.com or self-managed): add an API access token to your account's <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci">GitLab CI connection</.localized_link> (Settings → Integrations). Create it in GitLab as a project or group access token with the **Reporter** role and the `read_api` and `read_repository` scopes. Tuist reads `tuist.toml`, and its builder Macs clone the default branch, with that token. See [GitLab repositories](#gitlab-repositories).
2. Commit the scripts and name them in the <.localized_link href="/references/tuist-toml#sandbox">`tuist.toml`</.localized_link> at the root of the repository's default branch:

   ```toml
   [sandbox.macos]
   prebuild = "scripts/sandbox-prebuild"
   boot = "scripts/sandbox-boot"
   ```

   Both paths are relative to the repository root and must be executable. Either can be left out.
3. Optionally, pin the [Xcode and macOS](#repository-toolchain) the repository's Macs boot.

**`prebuild`** prepares the Macs. Tuist runs it on an idle builder Mac in the clone of the default branch, with `TUIST_SANDBOX_SNAPSHOT=1` set, signed in to your account's <.localized_link href="/guides/features/cache">cache</.localized_link>, for at most an hour, then saves the Mac's disks. Install tools and dependencies, generate the project and build it here:

```bash
#!/usr/bin/env bash
set -euo pipefail
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App \
  -destination "platform=iOS Simulator,name=iPhone 18 Pro"
```

Build for the image's newest Pro iPhone (iPhone 18 Pro on Xcode 27.2): each prepared Mac starts booting it as soon as it runs. Don't put secrets in the prebuild: it holds what the script leaves on disk.

**`boot`** runs on every Mac created for the repository, from the clone, as the person or agent using the Mac, before its first command, and again only after a cold boot (a paused Mac keeps its memory). Start services and sign in to things that need the user's own credentials here. It runs for at most two minutes, and its output appears before the first command's.

The snapshot `prebuild` leaves behind is the repository's **prebuild**. The first Mac created for a repository, or for an Xcode without a prebuild yet, boots bare: it clones the default branch and runs `prebuild` itself while a builder Mac runs the prebuild for the Macs after it. Its commands, including `tuist sandbox sync`, wait for that and show the script's output.

The first `tuist sandbox sync` to a prepared Mac sends only the files that differ from the prebuild's commit, so Xcode rebuilds only what they change. Tuist runs a prebuild on its own when one is missing (a new `prebuild` path, a new Xcode or a new image) and, while Macs are being created for the repository, when a commit to the default branch changes the `prebuild` script. It doesn't run one because the default branch moved: <.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">run prebuilds from CI</.localized_link> or <.localized_link href="/guides/features/sandboxes#prebuild-schedule">set a schedule</.localized_link> to keep the Macs close to the default branch. **Sandboxes → Prebuilds** lists each repository's prebuild script, the commit of its latest prebuild, and every prebuild with its output, duration and how long Macs took to be ready.

Each prebuild runs on a builder Mac, typically for 5 to 10 minutes, and is billed as ordinary macOS sandbox minutes, like a Mac created for the repository.

### GitLab repositories {#gitlab-repositories}

Name a GitLab project by its host and path, such as `gitlab.com/group/subgroup/app` or `gitlab.example.com/ios/app`, or by its clone URL. The host must be the one of your account's GitLab CI connection. Tuist needs the connection's API access token to read the project; the GitLab runner itself isn't involved.

Some things differ from GitHub:

- **The token only reaches builder Macs.** It's a long-lived credential for every project it can read, so Tuist hands it to the builder Macs that run prebuilds, which only account administrators can reach into, and never to Macs created for people or agents. A project or group access token limited to the projects you prepare keeps that exposure small.
- **A Mac without a prebuild starts without a clone.** It still runs `boot` once `tuist sandbox sync` has sent the checkout, but it doesn't run `prebuild` itself. Run a prebuild first, for example from CI.
- **There's no prebuild schedule.** GitLab projects don't connect to Tuist projects, so run prebuilds [from CI](#prebuilds-from-ci), for example from a scheduled pipeline. Tuist still runs one when the `prebuild` script changes.

### Run prebuilds from CI {#prebuilds-from-ci}

Run a prebuild from your CI when it suits you: after merges to the default branch, nightly, or after changing the prebuild script. With `--wait`, the job prints the prebuild script's output and fails when the prebuild fails, so a broken script shows up as a failed CI job. For example, on GitHub Actions, with an account token that has the `account:sandboxes:write` scope:

```yaml
name: Sandbox prebuild
on:
  push:
    branches: [main]
  schedule:
    - cron: "0 3 * * *"
jobs:
  prebuild:
    runs-on: ubuntu-latest
    steps:
      - uses: jdx/mise-action@v2
        with:
          mise_toml: |
            [tools]
            tuist = "latest"
      - run: tuist sandbox prebuilds create ${{ github.repository }} --account my-account --xcode 27.2 --wait
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```

On GitLab CI, name the project with `$CI_SERVER_HOST/$CI_PROJECT_PATH` and run the job on the default branch, for example from a scheduled pipeline:

```yaml
# .gitlab-ci.yml
sandbox-prebuild:
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - tuist sandbox prebuilds create "$CI_SERVER_HOST/$CI_PROJECT_PATH" --account my-account --xcode 27.2 --wait
```

Set `TUIST_TOKEN` as a masked CI/CD variable. On Buildkite, pass the pipeline's repository URL, which works for repositories on GitHub and GitLab:

```yaml
# .buildkite/pipeline.yml
steps:
  - label: "Sandbox prebuild"
    if: build.branch == pipeline.default_branch
    command: tuist sandbox prebuilds create "$BUILDKITE_REPO" --account my-account --xcode 27.2 --wait
```

`tuist sandbox prebuilds` and `tuist sandbox create --repository` need Tuist 4.220 or later. Naming a GitLab project or a clone URL, as in these GitLab CI and Buildkite examples, needs Tuist 4.221 or later. Members of the account and account tokens with the `account:sandboxes:write` scope can start a prebuild anywhere:

| Where | How |
| --- | --- |
| CLI | `tuist sandbox prebuilds create owner/name` or `gitlab.com/group/app` (`--xcode 27.2`, `--os macos-26`, `--wait`) |
| API | `POST /api/accounts/<account>/sandboxes/prebuilds` with `{"repository": "owner/name", "platform": "darwin"}` (or a GitLab `<host>/<path>`), and optionally `"xcode_version"` and `"os_version"` |
| MCP | `create_prebuild` |

Without an Xcode or a macOS, a prebuild is of the pair the repository [pins](#repository-toolchain), or of the default Xcode when it pins none. An explicit prebuild runs even when the latest one is new or one failed in the last hour. It answers `409` with the code `prebuild_in_progress` while a prebuild for the same script and image runs. Follow prebuilds, with the script's output, under **Sandboxes → Prebuilds**, `tuist sandbox prebuilds list` and `show <id>`, or `GET /api/accounts/<account>/sandboxes/prebuilds/<id>`.

### Prebuild on a schedule {#prebuild-schedule}

To let Tuist keep the prebuild fresh instead, open the settings of a project connected to the repository and pick a **Sandbox prebuilds** schedule: every 6 hours, daily or weekly. While Macs are being used for the repository, Tuist then runs a new prebuild once the latest one is that old and the default branch has moved since. The prebuild of the Xcode and macOS the repository [pins](#repository-toolchain) stays fresh while the account uses any Mac; prebuilds of other Xcodes refresh only while Macs use that repository and image. The schedule is off by default, because every prebuild is billed; when several of the account's projects are connected to the repository, the most frequent schedule applies. **Sandboxes → Prebuilds** shows each repository's schedule and links to the project that sets it.

Users and agents with project update permission can also change the schedule through:

| Interface | Daily schedule |
| --- | --- |
| CLI | `tuist project update account/project --sandbox-prebuild-interval-hours 24` |
| API | `PUT /api/projects/account/project` with `{"sandbox_prebuild_interval_hours": 24}` |
| MCP | `update_project` with `account_handle`, `project_handle`, and `sandbox_prebuild_interval_hours: 24` |

Use `6` for every six hours, `24` for daily, `168` for weekly, or `0` to disable scheduled rebuilds. Omitting the field leaves the schedule unchanged. The schedule applies to the connected repository's Linux and macOS prebuilds. Read it with the API's project response or MCP's `get_project`; a disabled schedule is returned as `null`. Scheduled prebuilds incur ordinary sandbox usage charges.

Automatic macOS prebuilds pause after 24 hours without a Mac being created or active in the account, and become eligible again when Mac usage resumes. Linux sandbox usage does not keep macOS schedules active. Prebuild workers and remote execution do not count as sandbox usage, so prebuilds cannot keep their own schedule running. Linux prebuilds are demand-triggered as sandboxes are used, not by a background schedule. Explicit prebuild requests, including CI jobs, still run regardless of inactivity; disable those CI jobs separately to stop their charges.

### Pin the Xcode and macOS {#repository-toolchain}

Each Xcode and macOS a repository's Macs boot has its own prebuild. To make one pair the repository's, add it to the same table:

```toml
[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
xcode = "27.2"
os = "macos-26"
```

`xcode` is an exact [Xcode](#xcode) version and `os` a [macOS release](#macos-version), the values `xcode_version` and `os_version` take. Either can be left out: without `xcode` the Macs boot the default Xcode, and without `os` the macOS that Xcode's image runs.

- **A Mac created for the repository without an Xcode or a macOS boots the pinned pair**, and so does a prebuild started without one, such as `tuist sandbox prebuilds create owner/name`.
- **A Mac that names its own Xcode or macOS gets that one.** It boots from that pair's prebuild when one exists, and otherwise runs the prebuild script itself before its first command.
- **A pair Tuist doesn't offer is refused**, rather than booting another toolchain: creating a Mac or a prebuild for the repository then fails with the pairs you can choose until the pin changes.

A repository's `[sandbox.macos]` setup replaces a Claude Code environment's <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">macOS setup script</.localized_link> for that repository. Prebuilds use ordinary macOS sandbox minutes.

## Linux and macOS {#platforms}

**Linux** sandboxes run Ubuntu 24.04. Every Linux sandbox has 16 vCPUs and bursts into the idle cores of the machine it runs on, so its shape picks its memory:

- 2 GiB RAM (`--vcpus 1 --memory-gb 2`)
- 4 GiB RAM (`--vcpus 2 --memory-gb 4`, default)
- 8 GiB RAM (`--vcpus 4 --memory-gb 8`)
- 16 GiB RAM (`--vcpus 8 --memory-gb 16`)
- 32 GiB RAM (`--vcpus 16 --memory-gb 32`)
- 44 GiB RAM (`--vcpus 16 --memory-gb 44`)

**macOS** sandboxes run on Apple silicon with Xcode:

- 8 vCPU, 8 GiB RAM (default)
- 8 vCPU, 16 GiB RAM
- 8 vCPU, 24 GiB RAM

### Guaranteed CPU {#guaranteed-cpu}

A Linux sandbox is guaranteed a quarter of a vCPU per GiB of its memory, such as 2 vCPUs for 8 GiB, and uses as much more as its machine has idle, up to its 16 vCPUs. That suits an agent, which mostly waits and then builds in bursts. When a build needs more steady CPU even on a busy machine, guarantee it 1, 2, 4 or 8 vCPUs when the sandbox is created; it gets the larger of that and its memory's guarantee:

| Where | How |
| --- | --- |
| CLI | `tuist sandbox create --guaranteed-vcpus 4` |
| API and MCP `create_sandbox` | `"guaranteed_vcpus": 4` |

- **A guarantee is a floor, not a cap.** A sandbox with 4 guaranteed vCPUs still bursts to 16 when cores are idle. Under contention, each sandbox gets CPU in proportion to its guarantee.
- **It's billed as a minimum.** A running sandbox is billed for the CPU it uses, but never for less than its guarantee.
- **A sandbox keeps its guarantee for life.** To change it, create a new sandbox.
- **macOS sandboxes always have their whole shape**, so they don't take a guarantee.

### Memory bursting {#memory-bursting}

A Linux sandbox's shape is the memory it's guaranteed. When a process needs more, the sandbox grows up to 16 GiB while its machine has room, and returns the memory to the machine within about 25 seconds of the burst ending. You don't choose that ceiling.

- **It's billed for the larger of its shape's memory and what it used**, measured as the memory its VM actually holds. Idle file cache is dropped first, so it isn't billed.
- **A running command is never paused or killed to make room.** When a machine runs short of memory, idle sandboxes holding more than their shape are paused first.
<!-- TODO: confirm how shapes of 16 GiB and more burst. -->

### Choose an Xcode {#xcode}

Each macOS sandbox runs one Xcode on one macOS release, which you choose when it's created. Sandboxes offer the same images as <.localized_link href="/guides/features/runners/images#macos">Tuist Runners</.localized_link>, with the same defaults, and a sandbox boots the image a runner profile with that Xcode and release runs, so an agent builds with the same toolchain and simulators as your CI:

{{runner_macos_releases_table}}

Choose one with `xcode_version` (`--xcode` in the CLI), using the exact version, as runner profiles do:

| Where | How |
| --- | --- |
| CLI | `tuist sandbox create --xcode 26.1.1` |
| API and MCP `create_sandbox` | `"xcode_version": "26.1.1"` |
| Tuist Mac plugin for Amp | `tuist_mac_start` with `xcode` |
| Amp orbs | The orb type `macos-xcode-26-1-1` (see <.localized_link href="/guides/features/sandboxes/amp#xcode">Amp</.localized_link>) |
| Claude Code and Claude Managed Agents | `xcode_version` on the environment, or per Managed Agents session (see <.localized_link href="/guides/features/sandboxes/claude#xcode">Claude</.localized_link>) |
| Gemini Managed Agents | `xcode_version` on the environment (see <.localized_link href="/guides/features/sandboxes/gemini#connect">Gemini</.localized_link>) |

- **Without a version**, a Mac gets the default Xcode on the default release, as a runner profile does, or the Xcode its repository [pins](#repository-toolchain) when it's created for one.
- **A version Tuist doesn't offer is refused**, and the error lists the versions you can choose, so you know what is available right now.
- **Tuist doesn't read your repository's `.xcode-version`.** You, or the agent that asks for the Mac, choose the version, or the repository pins it in its [`tuist.toml`](#repository-toolchain). The MCP tool and the Tuist Mac plugin tell agents to match the version the project pins.
- **A sandbox keeps its Xcode for life.** To build with another Xcode, create a new sandbox. `xcodebuild -version` shows which Xcode a Mac runs.

### Choose a macOS version {#macos-version}

An Xcode can be offered on more than one macOS release, so the Xcode alone doesn't decide which macOS a Mac runs. Choose the release with `os_version` (`--os` in the CLI), named as runner profiles name it, such as `macos-26` for macOS 26 Tahoe or `macos-27` for macOS 27 Golden Gate:

| Where | How |
| --- | --- |
| CLI | `tuist sandbox create --xcode 27.2 --os macos-26` |
| API and MCP `create_sandbox` | `"xcode_version": "27.2", "os_version": "macos-26"` |
| A repository's Macs and prebuilds | `os` in its [`tuist.toml`](#repository-toolchain) |

- **Without a release**, a Mac runs the default release when it offers the Xcode, and otherwise the one release that does.
- **A pair Tuist doesn't offer is refused**, and the error lists each release with the Xcodes it runs, as the [table above](#xcode) does.
- **A sandbox keeps its macOS for life.** `sw_vers` shows which one a Mac runs.

## Restrict network access {#egress}

A Linux sandbox reaches the internet by default. To limit what it can reach, give it an egress allowlist: IPv4 addresses or CIDRs, and domains. An empty allowlist allows only Tuist. Everything else is refused, with a [few limits](#egress-limits) to know about.

| Task | CLI | API | MCP |
| --- | --- | --- | --- |
| Create a sandbox with an allowlist | `tuist sandbox create --egress-allow api.github.com --egress-allow '*.githubusercontent.com' --egress-allow 203.0.113.0/24`, or `--no-internet` | `POST .../sandboxes` with `"egress": {"domains": ["api.github.com", "*.githubusercontent.com"], "cidrs": ["203.0.113.0/24"]}`, or `"egress": {}` | `create_sandbox` with `egress` |
| Change a sandbox's allowlist | `tuist sandbox egress set <sandbox-id> --allow github.com` (or `--no-internet`) | `PUT .../sandboxes/{sandbox_id}/egress` with `{"egress": {...}}` | `update_sandbox_egress` |
| Open a sandbox to the internet | `tuist sandbox egress open <sandbox-id>` | `DELETE .../sandboxes/{sandbox_id}/egress` | `update_sandbox_egress` with `egress: null` |
| Read what it reached | `tuist sandbox egress log <sandbox-id>` (`--since-hours`, `--new`) | `GET .../sandboxes/{sandbox_id}/egress/log` (`since`) | `get_sandbox_egress_log` |

In the dashboard, **Sandboxes → Network** covers all of the account's sandboxes with an allowlist, in a date range of up to 30 days. Its **Overview** tab charts attempts over time by outcome (blocked, would block or allowed) above the account's [policies](#egress-policies). Its **Destinations** tab lists every destination, 25 a page, each with the attempts of every outcome it had (blocked, would block or allowed) and the sandboxes behind it, which you can search, filter by outcome and sort. A destination's page charts its own attempts by outcome and lists the sandboxes that reached it and, for a name, the addresses and ports they connected to. The **Network** tab on a sandbox's own page shows its allowlist and a log of its traffic, newest first, which you can search, filter by outcome and type, and sort. A row is one lookup or one connection. A sandbox that makes hundreds within 15 seconds gets its repeats summed into one row, marked with how many it counts, such as **×40**. To change the allowlist, use the CLI, the API or MCP.

- **A domain is an exact name or `*.` and a domain.** `api.github.com` allows that name only. `*.githubusercontent.com` allows `githubusercontent.com` and its subdomains, such as `raw.githubusercontent.com`. The sandbox's host checks which site each connection asks for and connects to that site itself, so an allowed domain doesn't open other sites that share its address. A domain opens HTTPS on port 443 and HTTP on port 80. HTTP/3 is refused, so clients use HTTPS over TCP instead.
- **An address or CIDR opens whatever is there.** Tuist doesn't check which site a connection to it asks for, so prefer a domain when the addresses serve several.
- **Other names and addresses are refused.** A connection to another address or site fails at once, and a lookup of another name answers that the name doesn't exist, so the name never leaves the host.
- **Tuist keeps working.** The sandbox always reaches the Tuist server and your account's cache, so `tuist` commands and the Tuist cache work whatever the allowlist says. [Port URLs](#https-ports) and [SSH](#ssh) reach the sandbox through its host, not its network, so they keep working too.
- **A change applies at once.** A running sandbox gets the new allowlist within seconds and loses its open connections to destinations it no longer allows. When it had no allowlist before, or only observed, all its web connections close and reconnect. A paused or archived one gets it when it resumes. The allowlist stays through pauses, resumes and archives.
- **[Snapshots](#snapshots) carry it.** A sandbox created from a snapshot takes the allowlist the sandbox had when the snapshot was taken, and a create from a snapshot can't pass its own.
- **IPv4 only.** Sandboxes have no IPv6 address. An allowlist takes up to 500 entries.
- **Changing a sandbox's allowlist, or reading its traffic log, takes the same access as running commands in it.** See [Access](#security-access). The Network page still shows every member the account's destinations and the sandboxes that reached them.
- **An account can make up to 60 changes a minute** to its sandboxes' allowlists and its [policies](#egress-policies) together, and 50 MB of them a day, which only very long allowlists reach. Past that, a change gets a `rate_limited` error with the time to wait.
- **macOS sandboxes don't take an allowlist yet.**

### What an allowlist doesn't stop {#egress-limits}

Tuist reads the name of the site a connection asks for, but it doesn't decrypt what follows. That leaves some ways for code to send data out:

- **Through an allowed site.** Code that reaches `github.com` can push to any repository it has credentials for.
- **Behind an allowed site.** Some content delivery networks take an encrypted request for one of their sites over a connection that asked for another. Many refuse it, but that's up to them.
- **To anything on an allowed address or CIDR.**

Keep secrets that code shouldn't have out of the sandbox, whatever its allowlist.

### Build the allowlist in observe mode {#egress-observe}

Package managers and build tools reach more hosts than you'd guess, such as a registry and its CDN. Observe mode finds them: the sandbox keeps its internet, and its log marks what the allowlist would have blocked.

1. Create the sandbox with `--egress-observe` (API and MCP: `"mode": "observe"` in `egress`), with an allowlist or `--no-internet`. Or switch a running one with `tuist sandbox egress set <sandbox-id> --observe`.
2. Run the work once.
3. Run `tuist sandbox egress log <sandbox-id>`. It lists each name the sandbox looked up and each address it connected to, as `allowed`, `would block` or `denied`, and prints the `tuist sandbox egress set` command that enforces everything it reached. The API and MCP answer it as `suggested_egress`.

- **The log records connections, not their content.** It keeps the name or address, port, protocol, verdict and a count, and never what was sent.
- **The log covers sandboxes with an allowlist**, enforced or observed, and is kept for 30 days. Lookups and connections show up about 15 seconds after they happen.

### Reuse allowlists as policies {#egress-policies}

A policy is a named allowlist that any Linux sandbox in your account can take, such as `ci-github` for the hosts your CI work needs. One policy can be the account's default, which a Linux sandbox gets unless its create names another policy or its own allowlist. The Linux sandboxes of Claude, Gemini and Devin sessions and Amp orbs get it too, unless you [pick another policy for that agent](#egress-agents).

| Task | CLI | API | MCP |
| --- | --- | --- | --- |
| List policies | `tuist sandbox egress policies list` | `GET .../sandboxes/egress-policies` | `list_sandbox_egress_policies` |
| Create a policy | `tuist sandbox egress policies create ci-github --allow api.github.com --allow '*.githubusercontent.com'` (`--no-internet`, `--observe`, `--default`) | `POST .../sandboxes/egress-policies` with `name`, `egress` and `default` | `create_sandbox_egress_policy` |
| Change a policy | `tuist sandbox egress policies update ci-github --allow github.com` (`--default`, `--no-default`, `--name`) | `PATCH .../sandboxes/egress-policies/{policy}` | `update_sandbox_egress_policy` |
| Delete a policy | `tuist sandbox egress policies delete ci-github` | `DELETE .../sandboxes/egress-policies/{policy}` | `delete_sandbox_egress_policy` |
| Create a sandbox with a policy | `tuist sandbox create --egress-policy ci-github` | `POST .../sandboxes` with `"egress_policy": "ci-github"` | `create_sandbox` with `egress_policy` |
| Switch a sandbox to a policy | `tuist sandbox egress set <sandbox-id> --policy ci-github` | `PUT .../sandboxes/{sandbox_id}/egress` with `{"egress_policy": "ci-github"}` | `update_sandbox_egress` with `egress_policy` |

In the dashboard, **Sandboxes → Network** lists the policies, and administrators create, edit and delete them there. The **Network** tab on a sandbox's page shows the policy it follows.

- **A sandbox copies the policy's rules when it gets them.** Editing a policy changes only sandboxes created or switched to it afterwards, so running work never changes under you. Deleting a policy leaves the sandboxes that used it with their rules.
- **Snapshots follow the policy.** A sandbox created from a snapshot of a sandbox that followed a policy gets that policy's rules as they are when you create it, or the snapshot's copy once the policy is deleted.
- **Rules of a sandbox's own end the link.** Changing a sandbox's allowlist directly means it no longer follows a policy.
- **Only administrators create, change and delete policies.** Members can list them and give them to their sandboxes. Names are lowercase letters, digits and dashes, and an account holds up to 100 policies.
- **`"egress": null` keeps the internet** on a create in the API, even when the account has a default policy. macOS sandboxes don't follow the default.

### Policies for agent sessions {#egress-agents}

Each agent you connect can have its own policy for the Linux sandboxes of its new sessions. Administrators pick it in **Settings → Integrations**, next to each Claude or Gemini environment, under Devin, or under Amp's orb provider. For a Claude Code environment, set `egress_policy_id` with `PATCH .../sandboxes/agent-environments/{agent_environment_id}`. An agent without its own policy gets the account's default, and so does one whose policy you delete.

A session always reaches Tuist and the hosts its own agent needs, whatever the policy says:

| Agent | Always allowed |
| --- | --- |
| Claude Code | `api.anthropic.com`, which also carries its Git traffic |
| Claude Managed Agents | `api.anthropic.com`, and `github.com` when the session names a GitHub repository |
| Gemini Managed Agents | `generativelanguage.googleapis.com` |
| Devin | `*.devin.ai` and the gateway Devin assigns the session |
| Amp orbs | `ampcode.com`, `tunnel.ampcode.com`, `static.ampcode.com` and `github.com` |

- **`github.com` means all of GitHub**, not only the session's repository, so an agent that reaches it could also push to a repository it has credentials for.
- **Everything else has to be in the policy**, such as package registries or another Git host. Use [observe mode](#egress-observe) to find what your sessions reach before you enforce a policy.
- **Devin can set its own.** A session's <.localized_link href="/guides/features/sandboxes/devin#network-policy">Devin network policy</.localized_link> replaces yours.
- **Existing sessions keep their rules.** A new choice applies to sessions that start afterwards. Setup scripts and prebuilds that prepare a repository's snapshot run without a policy.

## Persistent sandboxes {#persistent}

A persistent sandbox is a Linux machine you keep: it has no lifetime, sleeps when nothing uses it, and wakes when you use it again. Use one for a long-lived dev box or an agent that comes back to the same machine over days, such as <.localized_link href="/guides/features/sandboxes/t3-code">T3 Code</.localized_link>.

| Task | CLI | API | MCP |
| --- | --- | --- | --- |
| Create one | `tuist sandbox create --persistent` | `POST /api/accounts/{account_handle}/sandboxes` with `{"persistent": true}` | `create_sandbox` with `persistent: true` |
| Delete it after a month asleep | `tuist sandbox create --persistent --retention-days 30` | `{"persistent": true, "retention_days": 30}` | `create_sandbox` with `persistent: true, retention_days: 30` |
| Run a server that lets it sleep | `tuist sandbox exec <sandbox-id> --background -- <command>` | `POST .../sandboxes/{sandbox_id}/commands` with `{"background": true}` | `start_sandbox_command` with `background: true` |
| Wake it when its URL is opened | `tuist sandbox expose <sandbox-id> <port> --wake` | `PUT .../sandboxes/{sandbox_id}/ports/{port}?wake=true` | `expose_sandbox_port` with `wake: true` |

- **It sleeps when idle.** With no command, exec or SSH session running, it pauses like any sandbox. After a few hours paused, its files, and its memory when it can, move to object storage, so it holds no host's disk while it sleeps.
- **Any command wakes it.** A paused one resumes in under a second. One asleep in storage is restored on any host with room, in about 15 seconds at the median and 45 seconds at the 90th percentile; it keeps its running processes when its memory was stored, and otherwise boots with its files.
- **Background commands don't keep it awake.** Start a long-lived server, such as a dev server or an agent's server, with `background: true`: it has no timeout, isn't cancelled at the 24-hour limit, and doesn't stop the sandbox from sleeping. Its process sleeps with the sandbox and carries on when it wakes, as long as its memory was stored. It gets no Tuist credentials, so it can't use your account's cache. Background commands are for persistent sandboxes only and take no `timeout_ms`.
- **An exposed port can wake it.** Expose a port with `wake=true` and a request to its URL wakes the sandbox instead of answering that it's asleep; the request waits while the sandbox resumes or is restored. Pair it with a background command so the application is running when the sandbox wakes. Anyone who can reach the URL can wake the sandbox, including anyone on the internet when the port is public, and you pay for the time it runs.
- **It's never deleted for inactivity**, only when you delete it or your account, unless you set `retention_days` when you create it: then it's deleted once it has slept that many days without waking. One that errored is still deleted after 30 days.
- **It runs at most 24 hours at a time.** A persistent sandbox that has run for 24 hours without pausing has its commands cancelled and is paused with its files, like an Amp Orb; the next command wakes it.
- **One you haven't used for a week sleeps further away.** After seven days asleep, its archive moves to object storage with redundant copies, and waking it may take a little longer.
- **It has no lifetime**, so it takes no `lifetime_seconds` and there's nothing to extend. Commands keep their own timeouts.
- **Linux only.** A Mac's memory can only be restored on the host that saved it, so macOS sandboxes keep their lifetime.
- **You pay for its storage while it sleeps.** See [Pricing](#pricing).

## Snapshots {#snapshots}

A snapshot saves a sandbox's files, so you can create new sandboxes that start with them: set up a project once, then give each agent task a fresh copy of it. It holds the sandbox's disks, not its memory, so processes in a new sandbox start afresh.

| Task | CLI | API | MCP |
| --- | --- | --- | --- |
| Snapshot a sandbox | `tuist sandbox snapshots create <sandbox-id>` (`--name`, `--expires-in-hours`) | `POST /api/accounts/{account_handle}/sandboxes/{sandbox_id}/snapshots`, optionally with `name` and `expires_in_seconds` | `create_sandbox_snapshot` |
| Create a sandbox from a snapshot | `tuist sandbox create --snapshot <snapshot-id>` | `POST /api/accounts/{account_handle}/sandboxes` with `{"snapshot_id": "<id>"}` | `create_sandbox` with `snapshot_id` |
| List or show snapshots | `tuist sandbox snapshots list`, `show <snapshot-id>` | `GET .../sandboxes/snapshots`, `GET .../sandboxes/snapshots/{snapshot_id}` | `list_sandbox_snapshots`, `get_sandbox_snapshot` |
| Delete a snapshot | `tuist sandbox snapshots delete <snapshot-id> --yes` | `DELETE .../sandboxes/snapshots/{snapshot_id}` | `delete_sandbox_snapshot` |

- **The sandbox keeps going.** A running Linux sandbox is paused briefly while its disks are saved, and its processes carry on. A running Mac restarts, so its processes stop.
- **A snapshot is saved on the host the sandbox runs on.** When that host is short of disk, the server spends up to 25 seconds freeing room there. If the host still has no room, the request fails with `host_disk_full` and the sandbox is unchanged. Try again in a few minutes.
- **A new sandbox runs the snapshot's platform, image, disk size and [egress allowlist](#egress).** You can still choose its shape and lifetime.
- **A sandbox created from a snapshot always has its files.** A snapshot's status is `saving` until it's uploaded to storage, usually within a few minutes, and `ready` once any host can restore it. While it's `saving`, only the host that saved it can: if that host has no room, the create waits up to 25 seconds and then fails with `snapshot_host_busy`. Wait for `ready` before creating several sandboxes from a new snapshot. Any other failure answers `snapshot_restore_failed`. Neither creates an empty sandbox in its place.
- **A snapshot is kept for a week by default.** Set `expires_in_seconds` to keep it from an hour to 30 days. An account holds up to 20 snapshots.
- **Only sandboxes you create with the CLI, the API or MCP can be snapshotted**, by someone who can run commands in them. Creating a sandbox from a snapshot follows the same rule as reaching inside the sandbox it was taken of, including [creator-only access](#creator-only).

## Pricing {#pricing}

You pay for sandboxes while they run. Paused and archived sandboxes are free, and so is their disk, except a [persistent sandbox](#persistent) asleep in storage. Snapshots are free, for now.

- **macOS**: $0.05 per minute, like a macOS runner minute, whatever the sandbox's shape. A Mac hosts two sandboxes at most, so the smaller shapes cost the same.
- **Linux**: priced on the Linux runner rate card, $0.048 per vCPU-hour plus $0.006 per GiB-hour of memory. A Linux sandbox is billed for the CPU it uses, but never for less than its [guarantee](#guaranteed-cpu), and for its shape's memory, or more if its VM holds more. A 2 vCPU / 8 GiB hour costs the same as an hour on the 2 vCPU / 8 GB Linux runner, $0.144.
- **<.localized_link href="/guides/features/simulators">Cloud simulators and emulators</.localized_link>**: $0.02 per minute for each iOS simulator or Android emulator, from its boot until it's deleted. The Mac or Linux machine it runs on isn't billed. An iOS simulator minute spends 0.4 free macOS minutes, so 100 free macOS minutes cover 250 simulator minutes; an emulator minute spends the free Linux minutes by its value. The Usage page shows simulators on their own card.
- **Persistent sandbox storage**: the archives of your [persistent sandboxes](#persistent) asleep in storage are free up to 10 GiB in total, then $0.03 per GiB-month for the rest, by their stored size. Two sleeping sandboxes of 20 GiB each kept for a whole month cost (40 − 10) × $0.03 = $0.90.

Sandboxes share your account's free monthly <.localized_link href="/guides/features/runners">runner</.localized_link> minutes, 100 macOS minutes and 2,500 Linux minutes, with runners. A Mac minute spends one free macOS minute. Linux usage spends the free Linux minutes by its value, at $0.0024 a minute. Sandbox usage appears on your invoice as runner compute, and the Usage page in your account shows it month by month.

When a free account spends its allowance, Tuist cancels running commands and pauses its sandboxes at the next usage check. Paused sandboxes keep their files for the usual [retention](#security-retention). You can create and resume sandboxes again next month or after upgrading.

On tuist.dev, the free allowance is one per person: each verified Amp creator can run Orbs for free on one Tuist account per UTC calendar month, the first one they run an Orb on that month. Orbs they run on any other free account that month are paused and can't be created or resumed. Paid accounts and active runner trials are exempt. If you need to use another account, upgrade it or contact support for a billing review.

Each account can create up to 10 sandboxes a minute. [Reach out](mailto:contact@tuist.dev) when you need higher limits.

## Limit sandboxes per member {#member-limit}

Your organization's sandbox limits cap all of its members together. To keep one member from using all of it, an organization admin can also cap how many sandboxes each member runs at once:

- **Dashboard**: Settings → Sandboxes. Turn on **Limit running sandboxes per member**, enter the number and save.
- **CLI**: `tuist sandbox settings update --member-limit on --running-per-member 2`. `tuist sandbox settings` shows the current settings.
- **API and MCP**: `PATCH /api/accounts/{account_handle}/sandboxes/settings` with `member_limit_enabled` and `running_sandboxes_per_member`, or the `update_sandbox_settings` tool.

The limit counts Linux sandboxes and Macs together. Paused and archived sandboxes don't count, so a member at the limit can pause or delete one to start another. A sandbox counts against the member who created it, through the dashboard, the CLI, the API or MCP, an agent session Tuist started for them, or an Amp Orb whose verified email matches their account. Amp tells Tuist who started an Orb only about a minute after it starts, so until then Orbs whose creator isn't known yet share one member's limit; an Orb that can't start waits for room, as it does at the organization's limits. Sandboxes created with an account token, and Claude Code sessions, can't be tied to a member, so only the organization's limits apply to them. A member at the limit gets a `member_limit` error. Turning the limit off keeps the number for next time.

The limit caps how many sandboxes each member runs at once. It doesn't cap what they spend in a month, which your organization pays as one account.

## Limit sandbox access to their creator {#creator-only}

By default any member of the organization can run commands in any of its sandboxes. An organization admin can limit that to each sandbox's creator:

- **Dashboard**: Settings → Sandboxes. Turn on **Limit sandbox access to their creator**.
- **CLI**: `tuist sandbox settings update --creator-only on`.
- **API and MCP**: `PATCH /api/accounts/{account_handle}/sandboxes/settings` with `creator_only_access`, or the `update_sandbox_settings` tool.

While it's on, only whoever created a sandbox can run commands in it, read and write its files, forward or expose its ports, open a terminal in it, use its simulators, and change its [allowlist](#egress) or read its traffic log, through the CLI, the API and MCP alike. That includes admins: members and admins can still list, see, pause, resume, archive and delete every sandbox, but can't reach inside one someone else created. A sandbox created with an account token can be reached only with that same token. Sandboxes created before the token was recorded, and ones an Amp orb or a Claude Code session created with its own credentials, name no creator, so nobody can reach inside them while the setting is on. Sandboxes that serve an integration keep their own rule: only admins reach inside them. A refused request gets a `forbidden` error.

## Measure setup time and total cost {#measure-value}

Start with one repository and its normal build or test command. Compare the same commit, toolchain, machine shape and command before and after one change, such as enabling a compatible shared cache or preparing a [ready Mac](#ready-macs). Record these cases separately:

- **New sandbox without a repository snapshot:** request-to-first-successful-build time, including capacity waits, boot, checkout, setup and compilation.
- **New Mac with a matching repository snapshot:** the same end-to-end time, plus the snapshot commit and preparation cost. A missing snapshot takes the first-use path instead.
- **Resumed session:** resume-to-successful-build time with retained files and build products. This is not a cold-start result.
- **Source change in an existing session:** sync and build time after a representative edit, with observed cache hits, misses and transfers where available.

Repeat each case and report the sample count, median and slowest observed time, including failures and capacity refusals in the record. Keep the snapshot state and cache state explicit: retained build products, restored snapshot outputs and remote-cache downloads are different forms of reuse. A fast repeat build does not establish fast first use.

Compare total charges for the same workload, including running sandbox usage, prebuilds, cache traffic and any remaining CI charges. Use the [billing terms](#pricing) and your account's Usage page; Linux CPU guarantees are also billing floors. Paused sandboxes do not incur running compute charges, but this alone does not establish a lower total bill. Keep build-system-specific prerequisites from the <.localized_link href="/guides/features/cache">cache guide</.localized_link>; a Linux or macOS VM does not imply feature parity across toolchains.

## Security {#security}

### Isolation {#security-isolation}

- Each sandbox is its own virtual machine with its own kernel. Sandboxes don't share a file system, memory or processes with each other or with CI jobs.
- Sandboxes run on dedicated machines Tuist manages, the same fleet as <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>.
- A sandbox can reach the internet unless you or your account's [default policy](#egress-policies) give it an [egress allowlist](#egress), which limits a Linux sandbox to the addresses and domains you name, or to Tuist alone. An allowlist has [limits](#egress-limits), so treat what an agent can access from it the way you would treat a CI job.
- Sandboxes can't reach each other, the hosts they run on, or Tuist's internal services.

### Encryption {#security-encryption}

- **In transit:** everything you send to or receive from a sandbox, through the CLI, the API or MCP, travels over TLS.
- **Disks and memory:** on Linux and macOS, a sandbox's disks and a paused sandbox's memory sit on an encrypted volume on every machine. Each machine has its own key, which Tuist's servers release when the machine starts.
- **Linux archives and snapshots** are encrypted on the machine with a key for your account before they're uploaded, so they stay encrypted wherever they're stored.
- **macOS archives and snapshots** follow the storage's own encryption settings. A key for your account is coming, as on Linux.
- **Integration credentials**, such as an Amp provider token or a Claude or Gemini environment key, are stored encrypted and never shown again.

If your account stores its artifacts in its own S3 bucket, sandbox archives go there too, encrypted as above, and that bucket's own settings apply on top.

### Data retention {#security-retention}

- **A command's record** (the command, its working directory, status and exit code) is kept for 7 days after it finishes. Tuist doesn't store the environment variables you pass to a command.
- **A command's stdin, stdout and stderr** stay on the sandbox's own disk and are deleted with the sandbox.
- **A sandbox paused or errored for 30 days is deleted**, with its disks and archive. [Persistent sandboxes](#persistent) are kept while they sleep, however long, until you delete them; an errored one is deleted after 30 days. Amp orbs follow Amp: Linux orbs are kept until Amp deletes them, and macOS orbs are deleted after 7 days.
- **A snapshot is kept for a week by default.** See [Snapshots](#snapshots).
- **Deleting a sandbox deletes its disks, memory and archive.** Delete sandboxes when you're done with them to remove what they hold sooner.

### Access {#security-access}

- Sandboxes belong to an account, and any of its members can use and manage them, unless an admin [limits access to their creator](#creator-only). Account tokens need the `account:sandboxes:write` scope to run commands or read their output.
- Sandboxes that serve an integration, such as an Amp orb or a Claude Code session, hold that session's work and credentials: members can see, pause, resume, archive and delete them, but only administrators can run commands in them, upload files to them, change their [allowlist](#egress) or read their traffic log. Only administrators connect integrations. Sessions from an integration only reach the sandboxes of the account the integration is connected to.
- A small number of Tuist engineers with infrastructure access can reach sandbox data while operating the service or investigating a problem.

To report a vulnerability, email [incidents@tuist.dev](mailto:incidents@tuist.dev). For other security questions, email [contact@tuist.dev](mailto:contact@tuist.dev).
