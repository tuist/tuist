---
{
  "title": "Devin",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run Devin sessions on Tuist macOS and Linux sandboxes, so Devin can build and test Apple apps with Xcode."
}
---
# Devin {#devin}

Run [Devin](https://devin.ai) sessions on Tuist <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link>. Devin keeps running the agent loop: planning, context and inference stay in Devin's cloud. Each session's shell commands, file edits, repository access, builds and test runs happen in its own Tuist sandbox, on macOS or Linux. On macOS, Devin builds and tests your Apple apps with Xcode and the iOS Simulator.

The integration uses [Devin Outposts](https://docs.devin.ai/cloud/outposts/overview). You connect Devin to your Tuist account once, and Tuist does the rest: when someone starts a session on one of your outposts, Tuist creates a sandbox for it and runs Devin's own worker inside, so Devin's tools, its editor included, work on the sandbox's files. When the session goes to sleep, the sandbox pauses with its files; when it ends, the sandbox is deleted, so every session starts from a clean environment and nothing keeps running afterwards. There's nothing for you to host.

## Requirements {#requirements}

- A Devin account with Outposts: Pro, Max and Teams accounts have it. On a Dedicated Tenant deployment, your Devin account team turns it on.
- A Tuist account with sandboxes, and an administrator of that account to connect Devin.

## 1. Create a service user {#service-user}

In Devin, open **Settings → Devin API → Service users** and create a service user whose role has the **Outposts write** permission. Copy its token, which starts with `cog_`. Personal API keys don't work.

## 2. Connect Devin to Tuist {#connect}

In Tuist, open your account's **Settings → Integrations**, click **Connect** on the Devin card, and paste the token.

Tuist checks the token with Devin before it saves anything, so a wrong token fails here. It stores the token encrypted and never shows it again. Then it creates two outposts in your Devin account, or reuses them when they exist:

| Outpost | Runs sessions on |
| --- | --- |
| `tuist-macos` | macOS with Xcode, 8 vCPU, 8 GiB RAM, 30 GB workspace |
| `tuist-linux` | Linux, 4 GiB RAM, 10 GB workspace |

The card lists both outposts once Tuist serves them. One Tuist account serves one Devin account, and one Devin account one Tuist account. Anyone who can start sessions in that Devin account runs them on, and charged to, the connected Tuist account. To stop, click **Disconnect** on the card: Tuist deletes the sandboxes of running and sleeping sessions. To switch to another Devin account, disconnect first.

You can also connect through the API. Authenticate with `tuist auth login` as an administrator of the Tuist account, then send the token:

```bash
export TUIST_TOKEN=$(tuist auth token)
curl -X PUT "https://tuist.dev/api/accounts/my-org/sandboxes/devin-integration" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "api_token": "<service user token>" }'
```

## 3. Run a session {#run}

In Devin, open a new session, click **Settings**, expand **Virtual environments** and choose **tuist-macos** or **tuist-linux**. Pick it before you send the task: a session can't move to another environment afterwards. Give Devin a task, such as:

```text
Build the app for the iOS Simulator and run its unit tests.
```

From Slack, name the outpost with `!outpost`:

```text
@Devin !outpost tuist-macos run the snapshot tests and fix the ones that fail
```

To run new sessions on Tuist by default, a Devin admin picks the outpost under **Settings → Devin → Default platform**.

## Agents can connect it {#agents}

An agent connected to the <.localized_link href="/guides/features/agentic-coding/mcp#devin">Tuist MCP server</.localized_link> can connect Devin for you with `connect_devin`, check the connection with `get_devin_integration`, and disconnect it with `disconnect_devin`. It still asks you for the service user token, because only a Devin administrator can create one.

## Tuist login {#tuist-login}

Sessions sign in to the connected Tuist account on their own, so they use your account's <.localized_link href="/guides/features/cache">cache</.localized_link> and report builds and test runs like CI. When the Tuist CLI or the Gradle plugin isn't signed in, it exchanges the session's Devin identity for a Tuist session. The session gets CI access to the account's projects, but can't create sandboxes or start remote builds. See <.localized_link href="/guides/server/authentication#devin-sessions">Devin sessions</.localized_link>.

## Network policy {#network-policy}

When a Devin [security profile](https://docs.devin.ai/product-guides/security-profiles) restricts a session's network, Tuist enforces its allowlist on the session's Linux sandbox. The allowlist replaces the <.localized_link href="/guides/features/sandboxes#egress-agents">egress policy</.localized_link> your Tuist account picked for Devin; a session without one gets that policy, or the account's default. The sandbox also always reaches `*.devin.ai`, which Devin's worker needs, and Tuist.

- **It's applied when the session starts and each time it wakes.** A destination you approve while the session runs opens the next time it wakes. A session that wakes with no restriction keeps the allowlist it had.
- **Names match exactly or start with `*.`.** `*.example.com` also allows `example.com`. Entries with a `*` elsewhere, such as `api-*.example.com`, stay blocked, and the session shows which ones.
- **macOS sessions aren't restricted yet.** They start with open internet access, and the session says so.

## Options {#options}

Send these with the token when you connect through the API:

| Field | Description |
| --- | --- |
| `xcode_version` | The <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> of `tuist-macos` sessions. |
| `max_sessions` | Sessions that run at once, 1 to 100; 10 by default. |

`GET /api/accounts/my-org/sandboxes/devin-integration` shows the connection. It shows `last_error` when Tuist can't reach Devin or Devin refuses the token, for example after the service user was deleted. `DELETE /api/accounts/my-org/sandboxes/devin-integration` disconnects Devin and deletes its sessions' sandboxes.

## How it works {#how-it-works}

Devin runs orchestration: the agent loop, planning, context management and inference. Tuist runs execution: shell commands, file edits, repository access, builds and test runs happen in the sandbox. Tuist follows Devin's [orchestration contract](https://docs.devin.ai/cloud/outposts/orchestration):

1. Tuist watches your outposts and claims every new session within a few seconds.
2. For each claim, Tuist creates a sandbox on the outpost's platform, or gives a resumed session its own sandbox back, with its files.
3. Tuist downloads Devin's worker, `devin-remote`, in the sandbox, checks its checksum and starts it from `~/devin`, where Devin clones the session's repositories. The worker opens an outbound connection to Devin, so the sandbox needs no public address. The sandbox only gets a token that serves its own session, never the service user's token.
4. While the session works, Tuist keeps the sandbox alive. When Devin puts the session to sleep, Tuist pauses the sandbox; when the session ends, Tuist deletes it.
5. If Tuist can't create a sandbox, for example because no Mac is free, it hands the session back to Devin's queue, shows the reason as a banner in the session, and tries again about a minute later.

Only administrators of the Tuist account can reach inside these sandboxes, because the sandboxes hold the session's token.

## Limits {#limits}

- Up to `max_sessions` sessions run at once. Later ones wait in Devin's queue until one ends.
- Devin's browser and computer-use tools aren't set up in the sandbox. Devin works through its shell and editor, and can drive the iOS Simulator with `xcrun simctl`.
- Each session's sandbox counts toward your Tuist account like any other sandbox. See <.localized_link href="/guides/features/sandboxes#pricing">Pricing</.localized_link>.
