---
{
  "title": "Grok Build",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run Grok Build Cloud Agents on Tuist macOS and Linux sandboxes, so agents can build and test Apple apps with Xcode."
}
---
# Grok Build {#grok-build}

Run [Grok Build](https://x.ai/cli) Cloud Agents on Tuist <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link>. Grok Build keeps running the agent loop: planning, context and inference stay in Grok Build's cloud. Each agent's terminal commands, file edits, repository access, builds and test runs happen in its own Tuist sandbox, on macOS or Linux. On macOS, the agent builds and tests your Apple apps with Xcode and the iOS Simulator.

The integration uses Grok Build's [Self-Hosted Machines pools](https://docs.grok.com/build/agents-window/cloud-agent/self-hosted/pool). You connect Grok Build to your Tuist account once, and Tuist does the rest: when someone starts an agent on one of your pools, Tuist creates a sandbox for it and runs Grok Build's own pool worker inside. When the agent goes idle, the sandbox pauses with its files, and the next follow-up wakes it; when the agent is archived, the sandbox is deleted. There's nothing for you to host.

## Requirements {#requirements}

- A Grok Build Enterprise plan.
- A Tuist account with sandboxes, and an administrator of that account to connect Grok Build.

## 1. Configure Cloud Agents {#configure}

Open the [Cloud Agents dashboard](https://grok.com/dashboard/cloud-agents/machines) in Grok Build and turn on:

- **Enable self-hosted machines**
- **SCM token minting**, so the worker can clone the agent's repositories

These are team admin controls. If you aren't an admin of your Grok Build team, ask one to turn them on.

## 2. Create a service account {#service-account}

In Grok Build, open **Settings → API Keys → Service Accounts** and create a service account. Set its **Repository Access** to **All repositories from team's connected Git providers**, and copy its API key. Personal, team and organization API keys can't serve pools.

## 3. Connect Grok Build to Tuist {#connect}

In Tuist, open your account's **Settings → Integrations**, click **Connect** on the Grok Build card, and paste the key.

Tuist checks the key with Grok Build before it saves anything, so a wrong key fails here. It stores the key encrypted and never shows it again. Then it registers two any-repo pools in your Grok Build team, or updates them when they exist:

| Pool | Runs agents on |
| --- | --- |
| `tuist-macos` | macOS with Xcode, 8 vCPU, 8 GiB RAM, 30 GB workspace |
| `tuist-linux` | Linux, 4 GiB RAM, 10 GB workspace |

One Tuist account serves one Grok Build team, and one Grok Build team one Tuist account. Anyone who can use the pools in Grok Build runs agents on, and charged to, the connected Tuist account. To limit who can use them, restrict the pools in Grok Build's [pool access](https://docs.grok.com/build/agents-window/cloud-agent/self-hosted/pool#pool-access) settings. To stop, click **Disconnect** on the card: Tuist deletes the sandboxes of running and paused agents and ends their turns, so nobody waits on a worker that won't come back. The pools stay registered in Grok Build, empty. To switch to another Grok Build team, disconnect first.

You can also connect through the API. Authenticate with `tuist auth login` as an administrator of the Tuist account, then send the key:

```bash
export TUIST_TOKEN=$(tuist auth token)
curl -X PUT "https://tuist.dev/api/accounts/my-org/sandboxes/grok-build-integration" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "api_key": "<service account API key>" }'
```

## 4. Run an agent {#run}

In the [Grok Build web app](https://cursor.com/agents) or the desktop app, start a new agent, open the machine menu and pick **tuist-macos** or **tuist-linux** under **Any repo**. Select the repositories to work on and give the agent a task, such as:

```text
Build the app for the iOS Simulator and run its unit tests.
```

From Slack, GitHub or Linear, name the pool with `pool=`:

```text
@Build pool=tuist-macos run the snapshot tests and fix the ones that fail
```

To run agents on Tuist by default, a Grok Build team admin sets **Default pool** in the Self-hosted machines section of the Cloud Agents dashboard, or sets a Slack default with `@Build pool set tuist-macos`.

## Options {#options}

Send these with the key when you connect through the API:

| Field | Description |
| --- | --- |
| `xcode_version` | The <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> of `tuist-macos` agents. |
| `max_sessions` | Agents that run at once, 1 to 100; 10 by default. |

`GET /api/accounts/my-org/sandboxes/grok-build-integration` shows the connection. It shows `last_error` when Tuist can't reach Grok Build or Grok Build refuses the key, for example after the service account was deleted. `DELETE /api/accounts/my-org/sandboxes/grok-build-integration` disconnects Grok Build and deletes its agents' sandboxes.

## How it works {#how-it-works}

Grok Build runs orchestration: the agent loop, planning, context management and inference. Tuist runs execution: terminal commands, file edits, repository access, builds and test runs happen in the sandbox. Tuist acts as the pools' [controller](https://docs.grok.com/build/agents-window/cloud-agent/self-hosted/pool#build-your-own-controller):

1. Tuist watches the pools' queues and claims every new agent within a few seconds.
2. For each claim, Tuist creates a sandbox on the pool's platform and starts `cursor-agent worker` in it under the claim's worker ID. Tuist installs the latest `cursor-agent` and checks it against the checksum Grok Build publishes. The worker clones the agent's repositories into `~/grok` with a short-lived token Grok Build mints, and opens an outbound connection to Grok Build, so the sandbox needs no public address. The sandbox only gets a session token that serves its own claim, never the service account's key.
3. While the agent works, Tuist keeps the sandbox alive. If the worker stops in the middle of a turn, Tuist starts it again in the same sandbox. Ten minutes after the agent's last turn, the worker exits and Tuist pauses the sandbox, keeping the claim.
4. When a follow-up arrives, Grok Build waits up to ten minutes for the claimed worker. Tuist resumes the paused sandbox with a fresh session token, and the agent continues with its files where it left off. When the agent is archived, Tuist deletes the sandbox within the hour.
5. If Tuist can't start a sandbox, for example because no Mac is free, the agent's turn ends with the reason, and **Try Again** sends it back to the queue. A paused sandbox keeps the agent's files through this, so the retry picks up where the agent left off.

Only administrators of the Tuist account can reach inside these sandboxes, because the sandboxes hold the claim's session token.

## Limits {#limits}

- Up to `max_sessions` agents run at once. Later ones wait in Grok Build's queue until one goes idle.
- Grok Build's computer-use tools aren't set up in the sandbox. The agent works through its terminal and editor, and can drive the iOS Simulator with `xcrun simctl`.
- A paused sandbox that no follow-up wakes is deleted after 14 days. The agent's next follow-up then starts from a fresh sandbox.
- Each agent's sandbox counts toward your Tuist account like any other sandbox. See <.localized_link href="/guides/features/sandboxes#pricing">Pricing</.localized_link>.
