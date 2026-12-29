---
{
  "title": "Orca",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run Orca workspaces on Tuist macOS sandboxes, with Xcode and an iOS simulator streamed to Orca."
}
---
# Orca {#orca}

Run an [Orca](https://orca.dev) workspace on a Tuist macOS <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>. Orca connects to the sandbox over SSH and runs its terminals, file tree, and agents there, so agents can build with Xcode and use an iOS simulator from any computer. Orca's simulator pane shows the sandbox's simulator on your desktop, and you and your agents can control it.

Each workspace gets its own sandbox. When you suspend the workspace, Orca pauses the sandbox and keeps its files. Resuming the workspace starts the sandbox again, and deleting the workspace deletes the sandbox.

## Requirements {#requirements}

- Orca 1.4.305 or later, with **Cloud VM** turned on in Settings → Experimental.
- Node.js 22.19 or later on the computer that runs Orca.
- The repository pushed to a Git host with an HTTPS or GitHub remote. The sandbox clones it and checks out the commit the workspace starts from; your local checkout and its uncommitted changes are not copied.
- A Tuist account with sandboxes. Sign in with `tuist auth login`, or set `TUIST_TOKEN` to an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope.

## Add the recipe {#setup}

Add this to `orca.yaml` at the root of the repository and commit it, so everyone working on the repository gets the option:

```yaml
environmentRecipes:
  - id: tuist-macos
    name: Tuist macOS sandbox
    create: npx --yes @tuist/orca-sandbox create
    suspend: npx --yes @tuist/orca-sandbox suspend
    resume: npx --yes @tuist/orca-sandbox resume
    destroy: npx --yes @tuist/orca-sandbox destroy
```

If you belong to more than one Tuist account, add `--account <handle>` to the `create` command or set `TUIST_ACCOUNT_HANDLE`. To pick an Xcode version or macOS release, add `--xcode <version>` or `--os <macos-NN>` to `create`. Orca's `orca vm recipe doctor` warns that these commands are not repository scripts. You can ignore that warning.

## Create a workspace {#workspace}

Create a workspace and choose **Tuist macOS sandbox** under **Run on**. The first time, Orca asks whether to trust the repository's recipe. Creating the sandbox, cloning the repository, and connecting takes about a minute.

The recipe does the following:

- Creates a macOS sandbox and clones the repository to `~/work/<name>` in it.
- Authorizes an SSH key that it keeps on your computer, under `~/.local/state/tuist-orca-sandbox`. Orca connects through Tuist's API with your Tuist credentials, so the sandbox needs no public address.
- For a GitHub repository, clones with a GitHub token passed only to that clone. It uses `GH_TOKEN`, `GITHUB_TOKEN`, or the GitHub CLI's token, in that order, and never sends it to another host. Only when the account turns on **creator-only access** (organization Settings → Sandboxes) does it also store the token in the sandbox's Git credential store for github.com, so agents can push: otherwise any member whose cache access covers the sandbox could run commands in it, or snapshot it, and read the token. Without it, sign in to GitHub inside the sandbox yourself before agents push, ideally with a token limited to the repository.
- Installs [serve-sim](https://www.npmjs.com/package/serve-sim) for Orca's simulator pane.

## Run agents in the sandbox {#agents}

Agents run in the sandbox, not on your computer, so each one needs to be installed and signed in there. Open a new tab in the workspace and choose **Install** next to Claude or Codex, then sign in from the agent's terminal. The sandbox stores the agent's credentials, and the GitHub token if it stored one, until you delete the workspace.

## Use the iOS simulator {#simulator}

Open a new tab and choose the phone icon to open Orca's simulator pane. Pick a device, and Orca boots it in the sandbox and streams it to your desktop. Agents control the same simulator with `orca emulator` commands such as `orca emulator tap` and `orca emulator ax`, so you can watch what they do.

## Limits {#limits}

- Only macOS sandboxes are supported. Linux sandboxes don't accept the SSH connection Orca needs.
- Tuist ends each SSH connection after an hour, and Orca then has to reconnect to the workspace.
- A sandbox's lifetime is 24 hours, renewed while the workspace is connected. When it runs out, Tuist pauses and archives the sandbox, keeping its files.
