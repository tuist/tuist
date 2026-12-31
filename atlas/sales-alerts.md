# Atlas sales alerts in Amp

Delivery is off by default. A new attention item in a sales review can wake one designated private Amp thread. Atlas posts only `account_id` and `alert_id` UUIDs. The thread uses the owner's Atlas MCP access to check `get_sales_pipeline` for that account. It asks the owner to check the thread via a generic private push only for unresolved conflicting evidence, failed reconciliation or an overdue action or forecast on an open deal. The thread is instructed not to write to Atlas or contact customers. Use a read-only connection to enforce that boundary.

## Enable one thread

1. Choose a dedicated **private, unarchived Orb thread** in this repository. Connect Atlas MCP with `accounts:read` and enable Amp notifications. Keep the thread private: the authorized read may put account details in its history even though the webhook contains none.
2. Generate a fresh random 32-byte value in a secret manager, encoded as 64 hex characters. Set `ATLAS_SALES_WEBHOOK_SECRET` to that same literal string in the owner's Amp secrets and the Atlas deployment secrets. Refresh the Orb processes after changing secrets. Never paste credentials into the thread, source control, logs or a ticket.
3. Ask the thread to run `atlas_sales_listen`. Use **Copy Atlas sales webhook URL** to put the HTTPS capability URL directly into the Atlas deployment secret `ATLAS_SALES_WEBHOOK_URL`. Treat it like a password. Only operators set this destination, never account users. Apply both variables to all Atlas replicas, including workers. A missing URL, non-HTTPS URL or secret shorter than 32 bytes disables delivery. Enabling delivery does not backfill earlier alerts.

## Route alerts to a Space

For managed Atlas, pass `route` to `atlas_sales_listen` with the Space's parent thread ID in `space` and the workspace user IDs to mention in `members`. Confirm the Space audience first. This replaces the private lookup and push with one child conversation per signed alert. The conversation inherits the Space's visibility and asks Amp to mention the recipients with a link to the authenticated account page. It does not need Atlas MCP access. The receiver stays private. Running the tool again without a route keeps the existing destination.

For production, an operator must first create `atlas-sales-webhook` in the `atlas-k8s-production` vault with `url` from the copy button and `secret` matching Amp. Only then map `ATLAS_SALES_WEBHOOK_URL` and `ATLAS_SALES_WEBHOOK_SECRET` under `externalSecrets.items` in the managed overlay to `atlas-sales-webhook/url` and `atlas-sales-webhook/secret` respectively. Missing fields would block reconciliation of the entire `atlas-app` Secret. Verify the ExternalSecret has synced and is Ready, then roll out all replicas. Check the next alert produces one conversation in the intended Space with both mentions. Do not log the URL or signature.

## Lifecycle and failures

The thread can be idle or unfocused. Amp resumes its Orb for deliveries, and the plugin restores the opt-in from `~/.amp-atlas-sales/listening` on reload. Run the listen tool again in the same thread to show the copy button again. A different thread needs its own opt-in and URL. Archiving returns HTTP 404 for new requests and pauses already accepted deliveries until restoration. To stop delivery, remove the Atlas URL on all replicas and archive the thread. To move to another owner, rotate the signing secret and replace the URL. Pending Oban jobs use the configuration at execution time.

Oban inserts the job in the review transaction and retries failed requests up to 10 total attempts without following redirects. Check the `Atlas.Accounts.Workers.SalesAlert` jobs for HTTP status or `delivery_failed`. A successful POST means Amp accepted the request, not that the thread read Atlas or sent a push. Amp retries handler failures for up to an hour. Invalid signatures and malformed payloads are ignored. If accepted events produce no messages, check the signing secret on both sides, clock skew and thread status. If the thread cannot read the account, check the owner's Atlas permissions.

`Atlas-Signature` is `t=<Unix seconds>,v1=<lowercase hex HMAC-SHA256 of timestamp.rawBody>`. The plugin checks the signature against Amp's receipt time with a five-minute tolerance. The alert ID is the Oban uniqueness key and HTTP `Idempotency-Key`. The plugin records the last 2,000 alert IDs in the Orb and checks recent thread messages for an interrupted delivery. Delivery is at least once, not an exactly-once guarantee.
