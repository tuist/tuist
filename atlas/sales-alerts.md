# Atlas sales alerts in Amp

Delivery is off by default. Atlas posts only `account_id` and `alert_id` UUIDs when a sales review gains an attention item. The private listener plugin calls `get_sales_pipeline` directly, outside the transcript. It maps the current group's attention codes to fixed labels and asks Amp for a generic private push only for conflicting evidence, failed reconciliation or an overdue action or forecast. Review questions, next actions, evidence and error text stay out of the prompt. A failed lookup produces a generic message without a push request.

## Enable one thread

1. Choose a dedicated **private, unarchived Orb thread** in this repository and enable Amp notifications. For private alerts use a dedicated Atlas identity with only `accounts:read`. Disable **Use in Multiplayer Threads** for that MCP connection. The plugin cannot narrow the listener's existing permissions. Keep the listener private and start fresh if earlier alerts left review text in its history.
2. Generate a fresh random 32-byte value in a secret manager, encoded as 64 hex characters. Set `ATLAS_SALES_WEBHOOK_SECRET` to that same literal string in the owner's Amp secrets and the Atlas deployment secrets. Refresh the Orb processes after changing secrets. Never paste credentials into the thread, source control, logs or a ticket.
3. Ask the thread to run `atlas_sales_listen`. Use **Copy Atlas sales webhook URL** to put the HTTPS capability URL directly into the Atlas deployment secret `ATLAS_SALES_WEBHOOK_URL`. Treat it like a password. Only operators set this destination, never account users. Apply both variables to all Atlas replicas, including workers. A missing URL, non-HTTPS URL or secret shorter than 32 bytes disables delivery. Enabling delivery does not backfill earlier alerts.

## Weekday sales nudge

At 07:00 UTC from Monday to Friday, `NudgeSales` looks for trial, open sale, owed item, master agreement and renewal checks that are due and still open. If any are new, were rescheduled, or were last raised at least seven days ago, Atlas sends one message for all of them. Nobody has to create a task. A day with nothing to raise stays silent. Invoice settlement, sales-review proposals and checks taken from single messages are left out.

The webhook body holds only `date` and `alert_id`. The listener reads `get_sales_nudge` for that date and posts account names, fixed step labels, dates and links. Review text, quotes and evidence stay in Atlas. Checks that closed in the meantime are dropped, and nothing is posted when none remain. Monday's message also lists customers whose contract data is missing or contradictory. The account page lists the same checks under Open commitments.

Without a configured destination, Atlas does not mark checks as raised, so they go out once delivery is enabled. **Update the listener before deploying Atlas**: an older plugin ignores this body, and the checks would wait a week to be raised again. The listener thread must stay unarchived.

## Route alerts to a Space

For managed Atlas, pass `route` to `atlas_sales_listen` with the Space's parent thread ID in `space` and the workspace user IDs to mention in `members`. Confirm the Space audience first. This replaces the private lookup and push with one child conversation per signed alert. The conversation inherits the Space's visibility and asks Amp to mention the recipients with a link to the authenticated account page. It does not need Atlas MCP access. The receiver stays private. Running the tool again without a route keeps the existing destination.

New children use a custom agent with no tools, including no `tool_search` or `code_exec`. The plugin opts out of inherited multiplayer, but [Space sharing and mentions](https://ampcode.com/docs/collaborate/multiplayer#tagging-workspace-members) can still allow Contributors to prompt the thread and access its orb. Use a viewer-only Space if recipients only need notifications. Tool restrictions do not protect orb files or secrets from collaborators. Review existing threads separately: reloading the listener does not change their agents. A delivery interrupted during upgrade may create a second child rather than resume an unrestricted one.

For production, an operator must first create `atlas-sales-webhook` in the `atlas-k8s-production` vault with `url` from the copy button and `secret` matching Amp. Only then map `ATLAS_SALES_WEBHOOK_URL` and `ATLAS_SALES_WEBHOOK_SECRET` under `externalSecrets.items` in the managed overlay to `atlas-sales-webhook/url` and `atlas-sales-webhook/secret` respectively. Missing fields would block reconciliation of the entire `atlas-app` Secret. Verify the ExternalSecret has synced and is Ready, then roll out all replicas. Check the next alert produces one conversation in the intended Space with both mentions. Do not log the URL or signature.

## Lifecycle and failures

The thread can be idle or unfocused. Amp resumes its Orb for deliveries, and the plugin restores the opt-in from `~/.amp-atlas-sales/listening` on reload. Run the listen tool again in the same thread to show the copy button again. A different thread needs its own opt-in and URL. Archiving returns HTTP 404 for new requests and pauses already accepted deliveries until restoration. To stop delivery, remove the Atlas URL on all replicas and archive the thread. To move to another owner, rotate the signing secret and replace the URL. Pending Oban jobs use the configuration at execution time.

Oban inserts the job in the review transaction and retries failed requests up to 10 total attempts without following redirects. Check the `Atlas.Accounts.Workers.SalesAlert` jobs for HTTP status or `delivery_failed`. A successful POST means Amp accepted the request, not that the thread read Atlas or sent a push. Amp retries handler failures for up to an hour. Invalid signatures and malformed payloads are ignored. If accepted events produce no messages, check the signing secret on both sides, clock skew and thread status. If the thread cannot read the account, check the owner's Atlas permissions.

`Atlas-Signature` is `t=<Unix seconds>,v1=<lowercase hex HMAC-SHA256 of timestamp.rawBody>`. The plugin checks the signature against Amp's receipt time with a five-minute tolerance. The alert ID is the Oban uniqueness key and HTTP `Idempotency-Key`. The plugin records the last 2,000 alert IDs in the Orb and checks recent thread messages for an interrupted delivery. Delivery is at least once, not an exactly-once guarantee.
