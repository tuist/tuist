# Tuist sandboxes for Orca

An [Orca](https://orca.dev) environment recipe that runs each workspace on its own Tuist macOS sandbox. Orca connects over SSH, so its terminals, file tree, agents, and iOS simulator pane run in the sandbox, with Xcode. User guide: https://docs.tuist.dev/en/guides/features/sandboxes/orca

Requires Node.js 22.19 or later and Orca 1.4.305 or later with Cloud VM turned on in Settings → Experimental. Sign in with `tuist auth login`, or set `TUIST_TOKEN` to an account token with `account:sandboxes:write`. `TUIST_ACCOUNT_HANDLE` or `--account` picks the account when you belong to several, and `TUIST_URL` points to another Tuist server.

## Use it

Add the recipe to the repository's `orca.yaml`:

```yaml
environmentRecipes:
  - id: tuist-macos
    name: Tuist macOS sandbox
    create: npx --yes @tuist/orca-sandbox create
    suspend: npx --yes @tuist/orca-sandbox suspend
    resume: npx --yes @tuist/orca-sandbox resume
    destroy: npx --yes @tuist/orca-sandbox destroy
```

Then create a workspace and pick **Tuist macOS sandbox** under **Run on**. `orca vm recipe doctor tuist-macos --provision` creates and deletes a sandbox to check the setup.

## How it works

- `create` makes a macOS sandbox (from the repository's prebuild when Tuist has one), authorizes an SSH key kept in `$XDG_STATE_HOME/tuist-orca-sandbox/<instance>`, records the guest's host keys in `~/.ssh/known_hosts`, clones the repository over HTTPS to `~/work/<name>` and fetches the commit Orca pinned (`ORCA_REPO_REF_HEAD`), authenticates that clone with a GitHub token (`GH_TOKEN`, `GITHUB_TOKEN`, or `gh auth token`) through the command's environment only, stores the token in the guest's Git credential store for github.com, so agents can push, only when the account has creator-only access on (otherwise other members could read it), and installs serve-sim for Orca's simulator pane. It prints Orca's SSH connection.
- The connection's `ProxyCommand` is `tuist-orca-sandbox proxy`, which carries SSH over `GET .../sandboxes/:id/ports/22/connect`. It extends the sandbox to 24 hours when it connects and every 30 minutes after. It records its PID so suspend can close it, and exits when either side ends the tunnel.
- `suspend` closes this machine's proxies to the sandbox, since Tuist refuses to pause a Mac with an open port connection, then pauses it. `resume` resumes it and prints the connection with the root create recorded. Both succeed when the sandbox is already where they would put it. `destroy` deletes it and its local state.

## Limits

- Linux sandboxes forward no ports, and the `ssh tuist.run` gateway only opens shell sessions, without the SFTP and port forwarding Orca's SSH mode needs. Supporting Linux needs a Tuist change that exposes the guest's sshd.
- Tuist closes a port connection after an hour, which drops Orca's SSH connection.
- The local checkout is not copied: push the commits you want first. SSH remotes other than GitHub's are refused, since the guest has no key for them.

## Develop

```sh
mise install
aube install --frozen-lockfile
aube run typecheck
aube run test
aube run build
```

To try a checkout in Orca, point the recipe commands at `node <path>/orca-sandbox/dist/cli.js`.
