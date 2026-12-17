---
{
  "title": "Amp",
  "titleTemplate": ":title | Integrations | Guides | Tuist",
  "description": "Send Tuist automation events, such as a test becoming flaky, to a long-running Amp thread that investigates and acts on them."
}
---
# Amp {#amp}

[Amp](https://ampcode.com) threads can receive webhooks. Point a Tuist automation at one, and a long-running thread wakes up each time the automation fires, for example when a test becomes flaky, with the test, project, and dashboard link in hand. You tell the thread what to do with each event: look into the test's history, open a fix in a new thread, post to your team's [Space](https://ampcode.com/docs/spaces) or Slack, or just keep a running list.

It uses the same signed <.localized_link href="/guides/integrations/webhooks">webhooks</.localized_link> as any other receiver, plus a small Amp plugin that checks the signature and turns each event into a message in the thread.

## Set it up {#setup}

You need an Amp workspace with [orbs](https://ampcode.com/docs/orbs) and permission to manage webhooks and <.localized_link href="/guides/features/automations">Automations</.localized_link> in your Tuist account.

1. **Install the plugin.** It's one file, [`tuist-webhooks.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-webhooks.ts). Ask Amp in a thread:

   > Add https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-webhooks.ts to our workspace plugins.

   Ask for "my personal plugins" instead to install it only for yourself, or save the file as `.amp/plugins/tuist-webhooks.ts` in a repository to use it only there. The plugin does nothing until a thread asks it to listen.

2. **Connect the Tuist MCP server to the thread.** Add the [Tuist MCP server](/guides/features/agentic-coding/mcp) to Amp and sign in as someone who administers your Tuist account and the project. The thread uses it to set up Tuist for you, and later to look into each test.

3. **Ask the thread to listen.** Start an orb thread, in your Space if you use one, and tell it which account and project to watch and what to do with each event, for example:

   > Listen for flaky tests in acme/app. For each test that becomes flaky, look at its recent runs with the Tuist MCP server, and if the cause is in our code, start a thread to fix it. Post a one-line summary in the Space either way.

   The thread calls the plugin's `tuist_webhooks_listen` tool with your account. The plugin registers a webhook URL for that thread, generates a signing secret, and creates a Tuist webhook endpoint with both through the Tuist MCP server, subscribed to **automation.triggered** and **automation.recovered**. Neither the URL nor the secret appears in the thread. The thread then creates an automation with a **Send webhook** action for that endpoint (`create_automation_alert`), or adds the action to an existing one, after confirming with you. It asks before adding actions that mute or skip tests.

To set Tuist up by hand instead, ask the thread to listen without naming an account. It shows a **Copy Tuist webhook URL** button above the message box; treat the URL as a password. In your account, open **Webhooks**, click **Add endpoint**, paste the URL, and subscribe to **automation.triggered** and **automation.recovered**. Store the signing secret Tuist shows once as an Amp secret named `TUIST_WEBHOOK_SECRET`, in the project's or your personal [settings](https://ampcode.com/docs/orbs/handling-secrets), never in the thread. Then, in the Tuist account, open **Automations**, check the projects under **Where**, click **Add action → Send webhook** on an automation, and pick the endpoint; add it under **Recovery** too to hear when a test recovers. The plugin drops every request whose signature doesn't verify.

From then on, every time the automation triggers or recovers for a test, the thread gets a message such as:

```text
Tuist automation "Flaky test detection" triggered for AppTests/LoginTests/testRetry in acme/app.
```

followed by the event's details as JSON: its type and `id`, the automation, the test case ID, and the test case's dashboard `url`.

To react to every test marked flaky in the account instead, whatever marked it, subscribe the endpoint to **test_case.updated**. The plugin forwards only the updates that mark a test flaky. Subscribe to one or the other: with both, a test flagged by an automation with a Send webhook action arrives twice.

## Good to know {#good-to-know}

- **Keep the thread around.** Archiving the listening thread pauses delivery and makes its URL stop accepting events until you restore it. Threads in a Space can't be snoozed, so the thread stays visible there.
- **Each thread has its own URL.** Asking another thread to listen gives it a new URL; update the Tuist endpoint to move events there. Delete an old thread's webhook from its trigger settings in Amp.
- **Volume.** An Amp webhook accepts a burst of 10 events, then 10 per minute. When it's busy it answers `429` with `Retry-After`, and Tuist waits that long before retrying, without using up the delivery's retries. Enabling **Apply to existing matches** on a busy project can queue many events at once; they arrive over the following minutes.
- **Delivery is at least once.** Tuist reuses the event `id` when it retries, and the plugin skips IDs it has already handled.
- **Event details.** The thread gets identifiers and a link, not test logs. Connect the <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP server</.localized_link> to the thread so it can read runs, failures, and history.
