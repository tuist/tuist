# Atlas personal data

Atlas's personal LLM connections are separate from Tuist Server customer data and from Atlas's operator-configured inference providers.

## Sales pipeline

Include `document_pages.content`, `metadata.signature_ocr` and `metadata.rendered_contract_id` by `document_id` in Atlas PostgreSQL exports and redactions. Locally recovered printed signer names, dates and the matched signing record ID follow normal document retention. Atlas does not retain the temporary page render as a separate document.

Export Atlas PostgreSQL `documents.imported_order_key` by `account_id` with the source document. This digest of the order number, envelope ID or file identity prevents repeat account imports. It follows document retention and must be included in document redaction.

For commercial imports, include Atlas PostgreSQL `audit_activities` with action `account.updated` and the account ID as `target_id`. Export `metadata.order_form_id` alongside `metadata.changed` under normal audit retention. Include the renewal source and any matching order form ID in `shadow_obligations.evidence` under shadow retention. Check both locations when redacting a document.

Include `account_events.metadata` for email events by account ID. New events retain `in_reply_to` and up to 16,000 characters of original `conversation_text` after removing recognized quoted history, under timeline retention. The conversation agent sends that text or linked `slack_messages` to Atlas's configured inference provider for extraction and again with the candidates for review. Session records and telemetry redact prompts, model payloads and results. Include the thread ID and revision fingerprint in `shadow_obligation_checks.conversation_revisions`, the anchor ID and phrase end offset (bytes after removing `#`) in `shadow_obligations.source_key`, and the deliverable, role, timing and anchor and source message IDs in shadow evidence when exporting or redacting a conversation. The ledger does not copy message bodies.

Explicit email replies with a shared external participant can link events across a buying group. Each participating account stores the thread fingerprint. The anchor account stores the check. For exports and redaction, locate references by thread and event IDs across accounts, including former group members, and limit disclosed content to the authorized scope. These links follow the same shadow retention below.

Include trial, open-sale, owed-item and master agreement checks in `shadow_obligations.evidence`: account plan, license expiry, review fingerprint, proposed terms, order status, document verification, blockers, items Tuist owes the buyer and references to POC timeline entries, messages, events and documents. Invoice evidence also records whether the amount is positive. These follow shadow retention. Redact by account and referenced source IDs. The ledger does not store the quoted excerpts.

Export `shadow_obligations` and `shadow_obligation_checks` by individual `account_id` in Atlas PostgreSQL. They hold the current action, source keys and evidence references, invoice status, dates, state, uncertainty reason and latest supervisor time and coverage gaps. Both cascade on account deletion with no separate expiry. Source deletion alone does not erase a remembered action. Redact corresponding records by source key and evidence IDs when removing source content. Include `audit_activities` for `shadow_obligation.changed` by obligation target ID or metadata account ID (state transitions and dates), and `account_invoice.stripe_reconciled` by account target (snapshot fingerprint and completeness), under existing audit retention. `shadow_obligations.nudged_on` holds the day a check was last raised in Amp. Account names, step labels and dates posted there follow the retention of that Amp conversation. The MCP report is not a historical export.

Include open commitments in `sales_reviews.result` and `sales_review_checkpoints.review`: action text, verified internal check text when available, source and anchor event IDs, account ID, source time, action number, milestone date and type, deadline or inferred check-in and its flag. Reviews also record the timeline event count, snapshot account and term check-ins, linked task IDs, titles, reminder dates and stale check-ins in `result.reminders`, reminder phases and overdue deal IDs in `result.scheduled`, and uncertainty codes in `attention`. These follow the review and checkpoint retention below. Include historical snapshots when exporting or redacting a linked task, even after task deletion.

Include `account_events` with source `account_context` in account exports. These contain the contributor ID, caller-scoped submission ID, shared summary, occurrence and insertion times. They follow existing account timeline retention. Capture audits omit the summary. As with other timeline events, account readers and configured account agents can read the summary.

Export `sales_reviews` by root `account_id` and `id`. Check related group reviews for child account IDs and their event IDs, including former group memberships. Each revision holds an input fingerprint, recording time, inferred buying decisions, source IDs, dated facts, forecast and booking amounts, follow-ups, exceptions and attention codes. Failed reviews include a fixed failure category, never raw provider errors or partial batches. Source quotations are checked and discarded. Reviews have no separate expiry and cascade on root deletion. Redaction or removal of a child or source event requires removing affected historical group projections as well; recomputation alone does not erase earlier revisions. The optional [alert destination](sales-alerts.md) receives a date and alert ID only. Monday's message in Amp names accounts with an open question or failed review, never the question text, and follows the retention of that conversation. See [sales reporting](sales-pipeline.md).

Failed reviews also record the failed batch number and batch count. Export `sales_review_checkpoints` by root `account_id`, including related child accounts via their source events. A checkpoint contains the input fingerprint, completed batch count, normalized inferred deals with source IDs, follow-ups, amounts, question and save time. It contains no source quotations or raw provider errors. Remove affected checkpoints on source or account redaction. Successful reconciliation clears the checkpoint, root deletion cascades, and hourly sweeps delete checkpoints older than 24 hours since the last advance.

## Unverified inbox mail

Inbox mail whose `From` address has no DKIM signature aligned with its domain, or matches neither staff nor an account, stays in `inbox_emails` (raw message, envelope, status `ignored`) with `outcome.sender_check` naming why (`no_single_from`, `no_aligned_signature`, `unknown_sender`). It creates no timeline event, document or contact. Staff with `accounts:read` see the sender, subject and recipients, parsed from the stored message at read time, at `/commercial/sales/unverified-mail`. Staff with `accounts:write` can accept one, which stores `sender_accepted_at` and `sender_accepted_by_id` (nilified when the user is deleted) and reprocesses it as verified mail. The `inbox_email.sender_accepted` audit event keeps the actor, the email ID and the reason, never addresses or content. Include both columns when exporting inbox emails; retention and deletion follow the existing `inbox_emails` rows.

## Completion relay diagnostics

Existing `audit_activities` rows for `inference.relayed` additionally retain a SHA-256 correlation ID derived from Plug's request ID (returned as `x-atlas-inference-id`), the ordinary versus `streaming_required` fallback path, choice count, an allowlisted finish-reason category, and text/refusal/error presence flags. Fallback records also indicate whether a terminal choice frame and `[DONE]` event were observed. These fields explain malformed responses without storing prompts, generated text, upstream headers, credentials, or arbitrary provider values. Existing upstream status, profile/token relationships and usage accounting are unchanged. Export the metadata with the related inference audit activities under the existing audit retention/export policy; no new table, object-storage data, user field or retention policy is introduced.

## Label printing

`label_sessions` belongs to an Atlas `users.id` through `owner_id` (cascade
deletion), storing session expiry, a SHA-256 relay capability hash and latest
relay report: browser client ID, heartbeat, connection claim, printer model/name,
cartridge, printable zones/dimensions, the SDK die-cut/continuous flag and bounded status/message. `label_jobs`
belongs to a session (cascade deletion), storing the exact preview PNG in
PostgreSQL, title/text, preview dimensions, action/state, batch ID/position/size,
cut choice, whether review was requested (required above 20 labels per batch),
queued printer/supply/zones plus supply width/height and die-cut flag, sizing mode,
actual bitmap pixel dimensions, nominal continuous page length and sizing warning, approval
expiry and start deadline, dispatch client/time, separate print and cut outcomes,
result time, bounded SDK result and a note explaining why a label returned to
preview unprinted. Unclaimed standalone cut rows are deleted when they lapse. These may
contain rack/asset identifiers and text supplied by the owner. No object storage
or Tuist Server account data is added. PNGs are not encrypted separately from
the existing database/backups. Sessions have no lifetime label-count cap; each
submission accepts up to 50 labels and total stored preview images remain bounded
to 16 MB per session. Existing jobs and consumed dispatch history are retained
when more labels are submitted; no pruning or replay is introduced.

Sessions and relay credentials expire after eight hours of inactivity. Successful
connected relay reports, personal owner API/MCP requests (including status/previews)
and explicit dashboard approval/credential-recovery actions reset `expires_at` to
eight hours from that activity. Automatic dashboard status/image refreshes, relay
status/image reads, disconnected reports and failed requests do not extend it.
An open relay reporting a connected printer counts as active even between prints;
after reports stop or disconnect, access ends within eight hours unless the owner
or agent continues using the session. Expired sessions cannot be renewed. Existing
unexpired rows use this rule without a backfill or credential rotation; already
expired rows remain inaccessible. No activity history or new fields are stored.
Approvals expire after ten minutes and unstarted
queued batches after their start deadline, but rows are
not swept on expiry: jobs, images and consumed dispatch history remain until
owner deletion and follow existing backup retention. An expired session cannot
read or dispatch. `label.created`, `.relay_token_issued`, `.submitted`, `.queued`, `.approval_requested`,
`.approved`, `.dispatched`, `.result` and `.halted` audit events keep
actor/interface, session/job or batch IDs, label counts and dashboard path, not
text/images/capabilities. They follow existing audit retention
and may outlive the owner/session. `mcp.tool_called` omits label tool arguments.

For a verified subject export, select all `label_sessions` by `owner_id`, all
`label_jobs` by those session IDs, and related `audit_activities` by actor/session
target (including `manage_label_session` calls). Export metadata as JSON and the
exact `png` binaries as files; exclude `relay_token_hash` and live credentials.
MCP session status is not a complete export (expired rows are excluded).

Browser localStorage holds the relay capability per session and Brady SDK
ownership ID; sessionStorage holds a browser client ID. They remain until browser
storage is cleared; expired capabilities grant no access. These are device-local
credentials, not server-exportable personal-data collections. There is no CLI or
new local credential file. Legacy prototype CLI files/dispatch markers are not
read, modified or replayed. Operators must handle authorized device-file export
separately, excluding active credentials.
SDK analytics are disabled; label images are delivered to the trusted Chrome
relay and printer over local BLE, not an Atlas-host Bluetooth connection.

## Managed outbound email delivery

Atlas's managed deployment sends email through SES in Ireland, including support
replies and newsletters previously owned by Hive. SES receives the message and
recipients for delivery. Its shared encrypted feedback queue retains delivery,
bounce and complaint metadata, recipient addresses and original headers/subjects
for 14 days; account suppression records normally remain until removed (AWS
deletes them after 90 days if account sending stays paused). These are separate
from Atlas's PostgreSQL support messages and newsletter consent/unsubscribe state.
Retrieve relevant provider records by the verified subject's email addresses
and SES message IDs, redacting other recipients and authentication material.
See [the shared provider inventory and retrieval procedure](../server/data-export.md#managed-outbound-email-delivery).

## Broadcast approvals

`gtm_broadcasts` keeps who submitted a broadcast (`sender_id`), who approved or rejected it (`decided_by_id`) and when (`decided_at`). Both references are set to null when that user is deleted. The recipients in `gtm_deliveries` are stored when the broadcast is submitted, so a rejected or undecided broadcast keeps its recipient list although nothing was sent. The `gtm_broadcast.approval_requested`, `.approved` and `.rejected` audit events keep the actor, the subject, the audience and the recipient count under existing audit retention.

## Native device-only read projections

The native clients have been removed from this repository. Previously distributed
apps may still retain the device-local data described below; removing their source
does not delete installed apps or their data.

iOS/macOS retain bounded, disposable copies of authorized Orbit inbox/history,
Tasks/Accounts/Finance lists and details, caller Profile, Time off, provider and
connection metadata, and payload-free Automation metadata. The app-private,
backup-excluded `Atlas/ReadCache/reads.sqlite3` stores these projections for up to
seven days (32 entries, 1 MiB per entry), keyed by canonical origin and a random
credential-lifetime namespace plus resource/query. This is file-protected storage,
not application-level encrypted SQLite. Android currently retains only its inbox.

The copies include existing record IDs/display fields, personal profile description,
holiday dates/status, provider account names and scopes, and up to 25 non-tool
messages from the latest history page with author/mention and attachment metadata.
Tool evidence/components, file bytes, OAuth/provider credentials, pending grants,
drafts, Automation schemas/reviewed revisions/approval payloads or digests/inputs/results,
and live presence are excluded. Saved data cannot authorize writes, invitations,
attachment downloads, inference or approval decisions. Protected refresh revalidates
access; transient failures retain display data. Access rejection and logout delete
projections, and mutation/logout generation fences reject late cache writes. An
offline device cannot discover remote revocation until reconnect or expiry.

These derivatives are never uploaded and cannot be retrieved through a server export.
Export their original user, business, booking, connection, Orbit and Automation records
using the source-table procedures below and in [the shared export inventory](../server/data-export.md#atlas-native-local-read-cache).
Uninstall/app-data removal deletes the local database; retiring a credential namespace
prevents its reuse. No new server table, S3 path or independent export collection is added.

## Social post performance

X accounts are held by Atlas, not by people. `social_accounts` holds one row per connected account (`platform`, `external_id`, unique together): its handle, kind (`brand` or `personal`), the encrypted access and rotating refresh token (scopes `tweet.read users.read offline.access`), the token expiry, a needs-reconnect flag, the last sync time and `connected_by_id` (the `users.id` of whoever connected it, set to null when that user is deleted, so the grant keeps working). Anyone with `gtm:write` connects or disconnects an account at `/commercial/gtm/social/performance`; disconnecting deletes the row and its tokens. Connections, disconnections and revoked grants are audited as `social_account.*` events with the handle and kind, never tokens. Migration `20261126100000` moved earlier X grants out of `user_connections` as brand accounts. The daily `SyncSocialPosts` job (and the `sync_social_posts` MCP tool, for `gtm:write` holders, never the shared Slack agent, at most three runs per hour in total through the hashed `rate_limit_buckets`) reads each account's own posts from the last 14 days with its token and stores them for everyone who can open GTM. LinkedIn Pages are connected the same way by a Page administrator (platform `linkedin`, kind `brand`, scopes `rw_organization_admin r_organization_social`, no member profile is stored): the sync reads the Page's own posts and their lifetime statistics (impressions, likes, comments, shares, clicks). LinkedIn's API terms limit storage, so the daily sync blanks the text of LinkedIn posts older than six months and deletes LinkedIn posts, with their snapshots, older than a year. A person can also connect their own LinkedIn profile (platform `linkedin`, kind `personal`, scope `r_member_postAnalytics` only). LinkedIn returns no profile ID or posts for that scope, so the row is keyed to the Atlas user who connected it (`external_id` `atlas-user:<users.id>`, handle `<name> (LinkedIn)`), and reconnecting replaces its grant. Its sync stores `social_account_daily_metrics`: one row per account and UTC day (`social_account_id`, `day`, unique together) with the impressions, reactions, comments and reposts across all of that person's posts that day, for the last 14 complete days. These rows are personal analytics of the connecting person: they are deleted with the account when it is disconnected, and rows older than a year are deleted by the daily sync. `list_social_post_performance` (MCP, as `personal_linkedin`) and `/commercial/gtm/social/performance` read them.

`social_posts` holds one row per published post (`platform`, `external_id`, unique together): the account's X ID and handle, the public post URL and text, a derived format (`text`, `image`, `video`, `link`, `quote`) and thread flag, the posting time, and the latest public counters (impressions, likes, reposts, quotes, replies, bookmarks) plus link and profile clicks. Posts older than 14 days keep the numbers from their last sync. Replies to other accounts and reposts are not stored. `social_post_snapshots` holds the same counters per post and UTC day (`social_post_id`, `captured_on`, unique together, cascade-deleted with the post), so posts can be compared at the same age. Both are business data about public posts on company and team accounts, not user records: they reference no `users.id`, are not removed when the account is disconnected, and are retained until deleted by an operator. Each sync records a `social_posts.synced` audit event with the actor, the account handle and the post count, never tokens. `list_social_post_performance` (MCP) and `/commercial/gtm/social/performance` read them.

`ad_spend_days` holds one row per platform, ad account, ad ID and day (unique together): campaign/ad IDs and names, impressions, clicks, gross spend and currency, explicit UTC reporting period bounds, observation timestamps and operator-mapped URL source/medium/campaign/content/site. A job every six hours re-reads the last seven days through OpenAI's read-only Advertiser API with account-scoped `OPENAI_ADS_API_KEY`. Successful reimports replace metrics, never add them; incomplete pagination or metrics preserve previous observations. Legacy rows without account provenance remain unmapped. These aggregate business records reference no person and remain until an operator deletes them. Promotional credits are not deducted. The dashboard and `get_tuist_acquisition_funnel.performance` expose currency-separated reports, coverage and supported costs. See [the acquisition collection runbook](docs/acquisition.md).

`acquisition_paid_histories` holds the exact Tuist `accounts.customer_id` (Stripe customer ID, unique), earliest positive paid Stripe invoice ID and `paid_at`, an out-of-band payment flag and `observed_at`. Atlas reads complete paginated invoice history every six hours for Tuist accounts with an attributed owner; it retains no invoice amount, line items or payment details in this table. Failed reads preserve the last snapshot; observations older than 24 hours are unknown. Enterprise and out-of-band histories remain unknown because contract payments may occur outside these invoices. Reports join through Tuist's read-only account/admin and `signup_attributions` records, deduplicate Stripe customers before filtering signup cohorts, and gate administrator eligibility at payment time. Current subscription status is separate from historical payment evidence. No conversion data goes to OpenAI. Snapshot sync/pruning is audited without invoice bodies. Each successful scheduler read deletes snapshots whose customer no longer appears among eligible attributed account owners; failed source reads never prune. For an account export, resolve its Tuist `accounts.customer_id` and run `SELECT customer_id, first_invoice_id, first_paid_at, offline_payment, observed_at FROM acquisition_paid_histories WHERE customer_id = $1`. For erasure, delete that row when no remaining account owner requires it, alongside the source account/user procedures. Source signup attribution still cascades on user deletion; no additional Tuist data table or object storage is added. Access requires `gtm:read` through the dashboard or MCP. These observations support first settlement, not reconciled revenue or payback.

## Social publishing

`social_publications` holds posts and threads drafted for an X account Atlas holds: the account, the posts' text and attached media ids in thread order (`items`), the scheduled time, status, a `revision` that grows with every edit, who created it and who approved which revision and when, the size and SHA-256 of each attached media file as approved (`approved_media`), the ids X gave the published posts and the last publishing error. `social_media` holds each attached image or video's filename, content type, size, SHA-256 of the finalized bytes and uploader; its bytes are stored under `social-media/` in the documents bucket and sent to X only when the post publishes, and only if they still match the size and digest the approval pinned. Anyone with `gtm:write`, including agents through MCP, drafts and cancels; only a person approves, on the dashboard at `/commercial/gtm/social/publishing`, and a personal account's posts only by whoever connected it. Creation, edits, approvals, cancellations, publishing and failures are audited as `social_publication.*` events with the first 80 characters of the first post. Nothing is deleted automatically; published posts stay on X when a publication is cancelled or removed.

## Outreach senders

Each sent outreach message in `outreach_message_attempts` records `sender_id`, the `users.id` of the teammate whose own LinkedIn or X account sent it (by default whoever logged it), and the `channel` (`linkedin` or `x`). The contact event stores the same two values in its metadata. Atlas never sends these messages; people send them themselves and log them. Drafts generated for a teammate keep `sender_id` and `channel` in the recommendation metadata. Migration `20261126103112` backfilled `sender_id` from the author of each existing sent event. `sender_id` is set to null when that user is deleted, and the attempt stays so reply and meeting rates remain correct. The `get_outreach_results` MCP tool reports sent messages, replies, positive replies and booked meetings per sender name and channel to `gtm:read` holders.

## Personal GitHub, Slack and Google connections

`user_connections` stores one personal OAuth grant per Atlas `user_id` and provider (`github`, `slack`, `google`, `qonto`, `x`). It references `users.id` with cascade deletion. Fields include provider user ID, display/account name, optional Slack workspace ID, granted scopes, token expiry, needs-authorization flag, and creation/update timestamps. Access and refresh tokens use Atlas's Cloak encrypted binary type and are redacted from struct inspection. These grants are separate from Google sign-in, workspace integrations and personal AI accounts. No real grants or tokens are seeded.

Credentials remain until reconnect/replacement, disconnect or user deletion. Reconnect to another external identity never inherits the old identity's refresh token. Disconnect deletes Atlas's stored grant, not the provider's authorization; users must revoke that separately at the provider. Definitive refresh rejection marks the grant as needing authorization; transient failure retains it without returning an expired access token. Existing database backup retention applies.

`user_connection_authorizations` stores only a SHA-256 provider nonce hash, user foreign key (cascade delete), provider and expiry for atomic, cross-replica callback replay prevention. Authorizations expire after ten minutes, are deleted on validated callback before token exchange (including denied consent), and expired rows are swept when another authorization begins. Abandoned expired rows can remain until that sweep or user deletion. Browser signed-cookie pending data contains user/provider, provider nonce/PKCE verifier and, for native handoff, the native user/provider/client ID/state context. It contains no provider credentials. Native prepare tickets are signed, expire after ten minutes, and cannot authenticate a browser; the existing browser user must match. The fixed `dev.tuist.atlas://connections-callback` returns only native state, provider and connected/error status. OAuth redirects exchange grant codes with the selected provider; that provider receives the requested scopes, callback and ordinary OAuth request metadata under its own retention policy.

`connection.connected`, `.disconnected`, `.refreshed` and `.needs_authorization` audit events retain actor/interface, connection target, provider and `/settings/connections` dashboard path, never tokens or raw provider bodies. They follow existing audit retention and may outlive a disconnected grant. MCP `manage_account_connections` permits metadata listing and caller-only disconnect; it accepts no credentials. MCP `search_my_gmail`, `get_my_gmail_message` and `search_my_slack` read the caller's own mailbox or Slack search results on demand without storing them; they record `connection.gmail_searched`, `.gmail_message_read` (message id only) and `.slack_searched` audit events with result counts, and their `mcp.tool_called` events omit arguments so queries are never retained. `read_my_slack_conversation` and `download_my_slack_file` read the caller's own Slack history, thread replies and files on demand without storing them; they record `connection.slack_history_read` (message count, whether it was a thread) and `connection.slack_file_read` (Slack file id, byte size and the file's SHA-256, recorded with the interface and OAuth client of the MCP call that minted the link), never channel ids, message text or file contents. `read_my_slack_conversation`'s `mcp.tool_called` event omits arguments; `download_my_slack_file`'s keeps only the file id. A file download link is a five-minute signed token naming the Atlas user, the Slack file id and the requesting call's interface and claim metadata (such as the OAuth client id); the file is fetched from Slack with that user's token when the link is opened and streamed through without being written to storage, and the route does not log the token. `post_my_slack_message` posts as the caller with their own token, only after they approve the exact call (see Upstream MCP tool approvals). Files given by URL are downloaded from that public HTTPS address, and base64 files decoded, in memory to compute their digest and upload them to Slack through `files.getUploadURLExternal`/`files.completeUploadExternal`; Atlas does not store the bytes, and the text and files go to Slack under its retention. It records `connection.slack_message_posted` (channel id, thread timestamp, whether the reply was broadcast, the posted message timestamp when Slack reports it and the Slack file ids), never message text, file names or contents, and its `mcp.tool_called` event keeps only the channel id, thread timestamp, broadcast flag and file count. When the post is requested, Atlas looks up the conversation (`conversations.info`, and for a DM `users.info` and `auth.test`) to show its approver the conversation's name, kind and whether people from another workspace are in it. `get_my_gmail_message` also lists attachment part ids, filenames, MIME types and sizes without storing them. `save_my_gmail_attachment` (which also needs `documents:write`) is the one Gmail tool that stores mailbox content: it copies one attachment into the shared document library as an ordinary `documents` row with `source = "email"`, the caller as `uploaded_by_id`, the attachment's filename and MIME type, and its bytes in the documents object-storage bucket, processed and retained like any other upload until the document is deleted. It records `connection.gmail_attachment_read` (message id, MIME part id, byte size) alongside the usual `document.uploaded` event, and its `mcp.tool_called` event omits arguments. Saving a file the library already stores (same bytes and extension) returns the existing document and stores nothing new. It and `get_document_download_url` return a 15-minute signed document download link naming the Atlas user and document id; the route streams the stored file without logging the token and rechecks that user's `documents:read` scope, and no link is stored. Draft attachments given as an Atlas `document_id` are read from the documents bucket and sent to Gmail like Base64 attachments; nothing new is stored. With the separate opt-in `gmail.compose` consent, `get_my_gmail_draft`, `create_my_gmail_draft`, `update_my_gmail_draft` and `send_my_gmail_draft` read and write drafts in the caller's own mailbox. Recipients, subjects, bodies and attachments go to Gmail and are not stored in Atlas (an update downloads the draft's existing attachments only to write them back with the new content); the tools record `connection.gmail_draft_read`, `.gmail_draft_created` (draft id, whether it is a reply, and the ids of Atlas documents attached by `document_id`), `.gmail_draft_updated` (draft id and attached Atlas document ids) and `.gmail_draft_sent` (draft id, Gmail message id, recipient count and the sorted, distinct recipient domains, never addresses) events. `get_my_gmail_draft`'s `mcp.tool_called` event omits arguments; the create, update and send events keep only the draft id and attached Atlas document ids, never recipients, subjects or bodies. A Gmail request that Google refuses records `connection.gmail_failed` with the operation, HTTP status and Google's machine-readable error reason (for example `SERVICE_DISABLED`), never Google's error message or mailbox content. HTTP, browser and MCP metadata expose only provider/name/configured/account_name/scopes/status. Provider tokens never appear in native returns, agent prompts or tool responses.

For a verified export, select **all** `user_connections` and `user_connection_authorizations` by `user_id`, with related `audit_activities` by actor/connection target and `mcp.tool_called` records for `manage_account_connections`. Export non-secret identity, scope, lifecycle metadata and authorization expiry, never live tokens, PKCE verifiers, tickets or native handoff secrets through dashboard/API/MCP/email. Offer disconnect/reconnect instead of copying credentials. No object-storage paths or Tuist Server customer tables are added; Atlas's separate database and encrypted backups retain these records under the existing backup policy. The three-row settings/API metadata listing is not a complete legal export.

Rich Gmail drafts accept plain text, Markdown or HTML. Atlas renders Markdown to HTML and sends rich drafts to Gmail as multipart alternatives; draft reads return bounded plain text and HTML source without storing either. Gmail sends execute immediately through the caller's personal MCP session, with confirmation handled by the calling client. Atlas creates no send-approval rows. Existing Gmail consent, audits, retention and export rules apply; no new tables or object-storage paths are added.

## Client → Atlas OAuth consent

Approving an MCP or native client on the `/oauth2/authorize` consent page records
an `oauth.client_authorized` audit event with the approving user (actor
ID/email/name, `dashboard` interface), the OAuth client ID and self-reported
name, the redirect destination host or scheme, and the granted scope. It never
contains codes, tokens, state, PKCE values or full redirect URLs. It follows
existing audit retention and is exported with the user's `audit_activities` by
actor. The issued codes and tokens remain in the existing `oauth_tokens` table.

Access tokens carry that client ID as their `client_id` claim. Audit events
recorded during a call made with one, such as `mcp.tool_called`, store it as
`oauth_client_id` metadata, so each action can be traced to the client that made
it. `finance_transfer_request.created` events store each transfer's beneficiary
name, IBAN, amount and reference, the same values `mcp.tool_called` already
keeps as arguments. `finance_wise_transfer.created` events store the Wise
transfer ID, source amount and currency, target amount and currency, the
destination Qonto IBAN and the reference. `finance_mercury_payment.requested`
events store the Mercury payment request ID, account ID, recipient ID and name,
the recipient's bank name with its IBAN and SWIFT code or its routing number and
the last four digits of its account number, a keyed fingerprint of its saved bank
details, amount, payment method, reference, Mercury's status and whether Mercury
already had the request. `finance_mercury_payment.outcome_unknown` events store
the bank details, amount, payment method and reference under the request's
idempotency key when Mercury fails or never answers. A request above 25,000 USD
first stores them, with its note and purpose, in `mcp_tool_approvals` and that
approval's audit events. `finance_mercury_transaction.updated` events store the
transaction ID with its new note and category. All of them follow existing audit retention and export by actor. A configured Wise source syncs into the existing
`finance_sources`, `finance_accounts` (one per Wise currency balance) and
`finance_transactions` tables with provider `wise`; each transaction keeps the
Wise activity it came from in `raw`, including its title, which names the payer
or recipient.

Audit events recorded during a Slack agent call also store the Atlas user ID of
the person who wrote the Slack message as `slack_requester_user_id` metadata
(absent when that person has no Atlas user), since the agent's MCP user is a
shared operator. For a person's export, also select `audit_activities` whose
metadata holds their user ID under that key. The `tuist-data` role grant made by
migration is recorded as a `user.role_granted` event targeting each grantee.

## OVH invoices

`ovh_list_invoices` reads invoice IDs on demand through the caller's own `ovh-orders` OAuth session and requires `finance:read`. `ovh_save_invoice` also requires `documents:write` and copies a selected PDF into the shared document library: an ordinary `documents` row with `source = "upload"`, the caller as `uploaded_by_id`, and `attributes.provider = "ovh"` plus `attributes.invoice_id`. The PDF uses the existing documents object-storage bucket, processing pipeline, deletion and backup retention. No signed download link, invoice password or OVH credential is stored in the document. Shared Slack, Orbit and Automation identities cannot use these personal tools.

`ovh.invoices_listed` audit events retain actor/interface and result count; `ovh.invoice_saved` retains the document target, invoice ID and dashboard path alongside the usual `document.uploaded` event. Ordinary MCP tool-call audits retain supplied invoice IDs or date bounds and outcome, not upstream responses, tokens or download URLs. For a verified export, select all matching `documents` rows by `uploaded_by_id` (or `attributes.provider` for an organizational export), include their existing object-storage files and derived document records, and include `audit_activities` by actor/document target and the two MCP tool names. Invoice listing is not an export of saved documents. No new tables or storage namespaces are added.

`ovh_list_support_tickets`, `ovh_get_support_ticket`, `ovh_create_support_ticket`, `ovh_reply_support_ticket` and `ovh_close_support_ticket` read and write OVH support tickets on demand through the caller's own `ovh-orders` OAuth session. Atlas stores no ticket or message content outside the audit trail: ordinary `mcp.tool_called` audits retain the supplied arguments (filters, ticket IDs, and a new ticket's or reply's subject and body), not OVH's responses, and the writes' approval rows are covered below. No new tables or storage namespaces are added.

## Upstream MCP tool approvals

`mcp_tool_approvals` stores one row per request to run an approval-gated MCP tool (including OVHcloud's `reinstall-dedicated-server`, Atlas's `ovh_set_server_display_name`, recorded as `ovh-services`/`set-server-display-name` for renames other than a prep request, `request_cluster_elevation`, recorded as `tuist-ops`/`request-cluster-elevation`, `request_host_ssh`, recorded as `tuist-ops`/`request-host-ssh`, `post_my_slack_message`, recorded as `slack`/`post-message`, and `mark_stripe_invoice_paid`, recorded as `stripe`/`mark-invoice-paid-out-of-band`, Atlas's OVH support ticket writes, recorded as `ovh-orders`/`create-support-ticket`, `reply-support-ticket` and `close-support-ticket`, and `cloudflare_grant_token_zone_dns_edit`, recorded as `cloudflare-tokens`/`grant-zone-dns-edit`, whose arguments hold the Cloudflare account, token id and name, its `modified_on`, the zone name and id and the token's policies before and after (never the token value); a change Cloudflare accepted also records a `cloudflare_token.dns_edit_granted` audit event with the token id and name, account, zone, the approval id and whether the read-back confirmed it; the `cloudflare-tokens` OAuth session keeps no refresh token and is revoked at Cloudflare and deleted as soon as a grant's change is accepted, recording an `mcp_oauth_session.ended` audit event with whether Cloudflare confirmed the revocation; otherwise it ends when its one-hour access token expires; a session that still holds a refresh token from before is never refreshed but revoked and marked as needing authorization, and `Atlas.Release.end_discarded_refresh_sessions/0` revokes and deletes all of them): the requesting `user_id` (cascade deletion), upstream server and tool names, the exact call arguments as JSON, a SHA-256 digest of those arguments, a `context` map of what Atlas looked up to help the person decide (not part of the digest), status (`pending`, `approved`, `rejected`), decision, consumption and expiry timestamps (one hour after the request). A Stripe out-of-band payment's arguments hold the Atlas account id and name, the Stripe invoice id and number, and the invoice amount and currency; its `account_invoice.stripe_paid_out_of_band` audit event also keeps that amount, currency and the approval id. Arguments can include a server name, displayName, hostname, OS template, disk layout, a public SSH key, a cluster environment, macOS host Machine name, Amp thread ID, intent and duration, or an OVH support ticket ID, subject, message body, type, category, product and service name; a Slack post's row holds the channel id, thread timestamp, broadcast flag, the full message text and each file's name, title, byte size and SHA-256 (never the file contents or source URL), so its owner can review the message. Its `context` holds the conversation's id, name, kind (`channel`, `private_channel`, `dm`, `group_dm`) and whether it includes people from another workspace (or that Slack could not tell), and per file the filename, the Slack file id and name when the requester downloaded those exact bytes through `download_my_slack_file` in the previous day, and up to 2,000 characters of a text file's content. They hold no upstream credentials. Historical Gmail send approvals (`gmail`/`send-draft`) retain only the draft ID and content digest, never draft content. They no longer authorize or gate sends and do not appear in the approval UI; existing rows and audit events remain under the same retention and export rules. An approved cluster elevation also sends the caller's email and the approval ID to tuist-ops, which keeps them with the elevation it grants. An approved host SSH request sends the caller's email, the approval ID, the macOS host's Machine name and the orb's public key to tuist-ops, which keeps the email, approval ID, machine and the key's fingerprint with the certificate grant it records. `mcp_tool_approval.requested`, `.approved`, `.rejected` and `.consumed` audit events keep the actor, target, server, tool and arguments under existing audit retention, and may outlive the row; for Slack posts they omit the message text and keep only the conversation part of `context` (id, name, kind, external), never file previews. Rows are not swept on expiry; they remain until user deletion and follow the existing backup policy. For a verified export, select `mcp_tool_approvals` and `audit_activities` with `target_type = "mcp_tool_approval"` by `user_id`/actor. No object-storage paths or Tuist Server customer tables are added.

## Engineering error alert rules

`errors_issues.legacy_ids` records the deterministic UUIDs of old fingerprints
observed during normalized grouping, including origins discovered in later
batches and origins without a stored legacy issue. It contains no event content;
it lets migration reconcile
conflicting statuses without repeatedly overwriting operator decisions for
known origins. Include it with issue records in project exports. It follows
the issue's existing retention and project-deletion lifecycle; legacy issues
remain separate records, not aliases that transfer ownership.

`alert_rules` belongs to `projects` through `project_id` and stores operator-authored names, trigger/tier, enabled state, event-count threshold, nullable `threshold_window_minutes` (1–60 for `event_spike`), exact environment, minimum severity, cooldown, and Slack or webhook destination settings. Receiver URLs can contain authentication credentials; signing secrets are also sensitive stored configuration. Rules remain until explicitly deleted or their project is deleted. Project deletion cascades rules and their notification records; existing backups retain their normal policy.

`alert_notifications` references `alert_rules` and stores the error-issue subject UUID, firing time, sent/failed/skipped status, failure diagnostic and metadata. Spike metadata adds environment, distinct event count, window minutes and evaluation time alongside the existing lifetime issue count. There is no automatic notification expiry. `oban_jobs` stores rule IDs for independent spike evaluations and rule/issue IDs, reason and environment for queued deliveries; existing Oban pruning applies. Historical previews read retained `errors_events` without copying events or sending notifications, and add no event collection or retention policy.

Webhook destinations receive issue ID/title/culprit/severity/status, lifetime count, first/last seen times and dashboard URL; project/rule IDs, rule name/tier/trigger/reason; environment, window counts, evaluation/send timestamps, random delivery UUID and stable rule/issue/environment grouping key. Slack receives the corresponding formatted issue and count information. These configured external services retain delivery data under their own policies. Atlas sends only `alert.fired`, not recovery events.

`alert_rule.created`, `.updated` and `.deleted` audits retain actor/interface, rule/project IDs, rule label, dashboard path and non-secret configuration changes. Notification rows retain delivery outcomes. The `save_error_alert_rule` tool audit omits all submitted arguments, including rejected inputs, to avoid retaining receiver credentials; list results and edit forms never expose saved webhook URLs or signing secrets. Audit history can outlive deleted rules.

For a verified organizational export, select all `alert_rules` by project ID and join all `alert_notifications` through rule ID. Include related queued jobs and audits by rule target or actor. Export non-secret destination metadata, never live receiver URLs or signing secrets through dashboard/MCP/email. Fetch retained source events separately from ClickHouse by project/issue ID. The management list and point-in-time preview are not complete legal exports. No object-storage paths are added.

## Tuist feature flag operation audits

Atlas stores no local feature flag rules or evaluation snapshots. Tuist Server owns the persisted gates and authoritative, atomic change audit. Atlas sends the authenticated operator's Atlas user UUID and email, the execution interface (`mcp`, `worker` or `api`), change UUID, reason, expected revision, operation/scope and any Tuist account/project ID or rollout percentage to the internal Tuist feature flag API. These are operator actions, not end-user analytics.

`audit_activities` stores `tuist_feature_flag.listed`, `.inspected`, `.evaluated` and `.updated` request outcomes: actor identity, interface, flag-name target (when applicable), status, and for updates the supplied operation/scope, account/project IDs or percentage, expected revision, reason, change UUID and resulting revision when successful. Resource evaluations retain the requested Tuist account or project ID and outcome, but not the returned flag decisions or an evaluation snapshot. Shared-identity Slack execution is denied locally; its rejected request-outcome audits may retain `interface=slack`, but no flag request is forwarded to Tuist. The ordinary `mcp.tool_called` audit also retains tool arguments and outcome under existing tool-audit rules. No workload tokens, raw transport errors or remote response bodies are stored in these domain events. An Atlas error outcome does not prove the remote rules were unchanged; reconcile with Tuist's audit using the change UUID.

These rows follow Atlas's existing audit retention and backup policies; clearing a flag or deleting an account does not remove operator audit history. For a verified export, select `audit_activities` by `actor_id` (or actor email for historical identities), by `tuist_feature_flag` target/name, or by the relevant Tuist account/project IDs and change UUIDs in metadata. Include matching `mcp.tool_called` entries for these tool names; organizational exports must match IDs inside their argument metadata too. Retrieve authoritative rules and change audits separately from Tuist Server. There are no new Atlas tables, S3 paths or local credential copies.

## Tuist account lookup and runner concurrency audits

Atlas stores no Tuist account records, runner limits or plans. `audit_activities` stores `tuist_account.looked_up` (the requested handle and, when found, the resolved Tuist account ID), `tuist_runner_concurrency.inspected`, `tuist_runner_concurrency.updated`, `tuist_account_plan.inspected` and `tuist_account_plan.updated` request outcomes with actor identity, interface, the Tuist account ID as `tuist_account` target, status and, for limit updates, platform, vCPUs, memory, expected revision, reason, change UUID and resulting revision when successful, and for plan updates the operation, expected revision, reason, change UUID and resulting effective plan and revision (not the optional billing details). Updates send the operator's Atlas user UUID and email and the execution interface to Tuist, which keeps the authoritative change audit. The ordinary `mcp.tool_called` audit retains tool arguments and outcome. Writes to feature flags, runner limits and plans are first held as `mcp_tool_approvals` rows (server `tuist-server`) with the call's full arguments, requester, decision and consumption times, under the existing approval retention. These follow the feature flag audits' retention and export rules above: select by actor, by `tuist_account` target ID, or by handle/change UUID in metadata.

Runner prepaid billing controls follow the same retention, export and trusted-actor rules. Atlas stores no local trial, credit grant or activation records. `tuist_runner_billing.inspected` records the Tuist account target, status and successful revision, not the returned billing state. `tuist_runner_billing.activated` additionally records paid cents, credit multiplier, the optional `covers_cache` choice, platforms, inclusive start/expiry dates, Stripe invoice ID, the instalment count when the order is paid in instalments, expected revision, reason and change UUID. `tuist_runner_billing.topped_up` records, for `top_up_tuist_runner_prepaid_pool`, the per-platform grants (platform, paid cents, credit multiplier), Stripe invoice ID, expected revision, reason, change UUID and successful revision; its arguments are held in exact-call approvals under `tuist-server`/`top-up-runner-prepaid-pool`. The `get_tuist_runner_billing` and `activate_tuist_runner_prepaid_pool` tool arguments and outcomes use the ordinary `mcp.tool_called` audit; activation arguments are also held in exact-call approvals under `tuist-server`/`activate-runner-prepaid-pool`. Include these events and approvals in actor/account/change-UUID exports above. `tuist_runner_trial.updated` records the Tuist account target, status, operation, the optional scheduled `ends_at` and `confirm_air_limits` acknowledgment, expected revision, reason, change UUID and successful revision for `update_tuist_runner_trial`; its arguments are held in exact-call approvals under `tuist-server`/`update-runner-trial` and follow the same rules. Failed activation may have partial external effects; retrieve authoritative activation and Stripe grant state from Tuist and reconcile with the same change UUID and identical payload. No new Atlas tables, object-storage paths or credential copies are introduced.

Kura rollout resumes store no rollout records in Atlas. `tuist_kura_rollout.resumed` records each `resume_tuist_kura_rollout` request outcome with actor identity, interface, the rollout UUID as `tuist_kura_rollout` target, status, `expected_paused_at` and reason. Its arguments are held in exact-call approvals under `tuist-server`/`resume-kura-rollout`, and Tuist's rollout events keep the authoritative record with the operator's email as actor. They follow the same retention and export rules: select by actor or by rollout target ID.

Runner image line rollbacks and hold lifts store no line or hold records in Atlas. `tuist_runner_image_line.rolled_back` and `tuist_runner_image_line.hold_lifted` record each `rollback_tuist_runner_image_line` and `lift_tuist_runner_image_line_hold` request outcome with actor identity, interface, the line as `tuist_runner_image_line` target, status, the reason and, for a rollback, the image and `now`. Their arguments are held in exact-call approvals under `tuist-server`/`rollback-runner-image-line` and `lift-runner-image-line-hold`, and the Tuist server's `runner_image_line_holds` row is the authoritative record.

## Moodboard resources

`moodboard_resources` stores shared references, articles, media links and original text: title, optional exact-unique resource URL, contributor's plain-text description/note (up to 2,000 characters), original text/excerpt (20,000), optional manual preview image URL, lowercase tags, creator (`created_by_id` referencing `users`), and creation/update timestamps. Server-owned discovery fields store the detected kind, source title/description, extracted plain text (20,000 characters), external image/video URLs, preview status, fetch timestamp, and a random revision used to fence stale jobs. Fetched source content remains separate from contributor notes and original text.

Native/MCP replay-safe captures additionally store a caller-generated `capture_id` UUID and SHA-256 `capture_hash` of the initially reviewed fields. These identify an actor's exact retry, not additional source content, and persist until resource deletion. Include them in resource exports. Suggested title/description/tags are only stored as ordinary reviewed fields when the person saves; suggestions alone create no resource. The suggestion endpoint fetches public link metadata under the same safe discovery policy and sends the submitted URL/text plus bounded fetched metadata/text to the server's configured global AI provider. This occurs when reviewing a share, before publication. Provider retention follows its configuration/terms. Audited `agent_sessions`/`agent_session_events` retain redacted prompts/results and operational metadata, not source or inferred text; include matching operational records in organizational exports. `moodboard_resource.suggested` audits retain actor/interface/generated status/path. MCP tool-call audits can retain the submitted source under the existing tool-audit policy even when the suggestion is never saved.

The iOS Share extension keeps up to 100 pending captures only on that device in a protected, backup-excluded App Group inbox: original URL/text, optional note, reviewed fields, capture UUID/time, a random recipient nonce and selected server origin, and whether a save is awaiting confirmation. OAuth credentials stay in the host's device-only Keychain, never the extension. Opening Atlas offers review; explicit Save uploads the reviewed capture. Confirmation/discard removes the local copy; sign-out/new sign-in purges the previous recipient's inbox. Pending local-only captures cannot be exported from the server and must be retrieved from the device before discard/sign-out. Local media files are not accepted.

`moodboard_comments` stores plain-text discussion bodies (4,000 characters), resource foreign key, author (`author_id` referencing `users`), and creation/update timestamps. All authenticated teammates can browse and comment. Only the contributor can edit/delete a resource or refresh its preview; only a comment's author can remove that comment. Resource deletion cascades its discussion and removes search projections. User deletion clears resource/comment attribution while preserving shared content. These rows have no automatic expiry; backups follow the deployment's existing retention.

Saving a public HTTPS link queues passive, credential-free metadata fetching from its host and validated redirects. Public X/Twitter posts use X's own syndication/embed endpoint, not a third-party proxy or authenticated API. These hosts receive the saved URL/query, Atlas server IP and fixed user agent, not the user's Atlas identity, cookies or auth. Do not put private credentials in shared links. Atlas stores bounded plain extracted content, not fetched HTML, downloaded image/video files or screenshots. Browsers request external images directly without a referrer; videos/posters use the browser's document referrer policy and videos request no preload and do not autoplay. External media hosts can see the viewer's IP and applicable request metadata. No analytics or visit-history tracking is added.

`search_records` contains rebuildable `moodboard_resource` and `moodboard_comment` projections: source IDs, resource title, notes/original/source text or comment body, resource path, and creator/author/resource identifiers in metadata. The existing asynchronous embedding pipeline may send bounded projected text to the configured embedding provider; derived vectors and source identifiers go to the configured vector service. Indexing is best-effort, not necessarily immediately visible. Resource/comment removal queues vector deletion; pending upserts reload committed search rows and cannot recreate deleted content. `oban_jobs` discovery arguments retain resource ID and preview revision; vector jobs retain operation and search-record ID, not source text or URLs. Existing job pruning/backup policies apply.

Domain `moodboard_resource.created`, `.updated`, `.deleted`, `.preview_requested` and `moodboard_comment.created`/`.deleted` audits retain actor identity, interface, target ID, resource title when applicable, and resource/dashboard path, not content snapshots. Ordinary `mcp.tool_called` events can retain submitted URLs, tags, notes, original text and comment bodies under the existing tool-audit policy. Audit history can outlive deleted resources.

For a verified export, select **all** `moodboard_resources` by `created_by_id` and `moodboard_comments` by `author_id` for a person, including their comments on other people's resources. For an organizational collection export, include both whole tables. Include matching `search_records` by source type/source ID (and retained creator/author metadata for cleared identities), derived vector identifiers, relevant `oban_jobs`, and `audit_activities` by actor and resource/comment target plus MCP tool-call events. The bounded dashboard/MCP list is not a complete legal export; cleared foreign keys alone cannot establish historical authorship. There are no new object-storage paths.

## Personal profile context

`users.description` stores optional self-authored information about the person's role, personality and communication preferences, up to 4,000 Unicode codepoints / 16,000 UTF-8 bytes. Only the authenticated person can update it through native Profile or the caller-only `update_my_profile` MCP tool; `get_my_profile` reads the same person's profile. Profile-update tool arguments are omitted from audit metadata.

The saved description remains until cleared or the user is deleted, and belongs in exports of that user's `users` row. Pip reloads it for the acting user's private thread only, as untrusted background, never as permission or system instructions. Shared Orbit threads never load this field. Private inference sends it to the acting person's connected ChatGPT account, then Claude, or the workspace's configured Orbit provider on fallback; encrypted active-run checkpoints can retain a prior version until the run finishes. Native editor drafts remain in memory. Database backups follow the deployment's existing retention.

## Agent feedback support conversations

A product's agent integration, such as an MCP server, publishes reports to `POST /api/support/agent-feedback`, authenticated with a projected Kubernetes ServiceAccount token from the product's cluster (`Atlas.WorkloadIdentity`). Each report creates a `support_threads` row with one `support_messages` row of kind `chat`. They store the reporter's email (`customer_email`, `sender_email`), the agent-written message (up to 10,000 characters), and thread metadata with `channel` set to `agent_feedback` plus the optional `source` (the product the report came through), tool name, category, reporter ID and handle, the handles of the organizations the reporter belongs to, and the account and project the report is about. The sending product is trusted to forward only accounts the reporter belongs to. The thread links to the account that owns the reported account handle in `account_handles`, otherwise to the account the email matches, otherwise to the single account the reporter's handles resolve to. The message body is agent-written and must be treated as untrusted input.

These conversations are retained, replied to and resolved like other support conversations, and belong in exports for the customer email. Their `support.agent_feedback_received` audit activity keeps only the reporting email and name, the thread and message IDs and the channel. `rate_limit_buckets` keeps only hashed per-email counters for the one-hour report limit.

## Portable signals and business routing profiles

`users.business_profile` is separate, explicitly shared routing metadata: an opt-in
boolean (default false), business role (100 characters), expertise tags (20 × 100)
and exact responsibility subject identifiers (20 × 200, such as `account:<UUID>`).
Only the caller can replace it through `/api/me/business-profile` or the matching
MCP tools; shared-identity Slack cannot use those tools. Private descriptions are
never searched for routing. Disabling prevents future automatic matching but does
not remove existing thread membership or previously recorded routing reasons.
The profile remains until replaced or user deletion. Include it in user exports.

`signal_sources` stores the owner's user UUID, pinned Automation revision, name,
disabled-by-default enabled flag, immutable reader UUID ceiling, required scopes,
fallback business-role tags and timestamps. `signals` stores source, execution and
optional Orbit thread references, provider external ID, correlation key, event
type/schema version, occurrence/observation times, status, priority, decision and
timestamps. The normalized envelope (12,000 JSON bytes maximum) is encrypted with
the Cloak vault and includes title, summary, subject/topic tags and provider data;
it must not contain credentials. Decisions retain priority/reason and up to three
routed user UUIDs with responsibility/expertise/role matches. Sources and signals
have no automatic expiry or public deletion operation. Owner deletion cascades
sources and signals; deleting runs/threads clears their signal references, not the
signal itself. Reader/routing UUID arrays are attribution, not cascading user FKs.

An optional immutable `signal_sources.event_receiver` stores the upstream MCP
event name, exact scalar data filters, correlation field, fixed title/summary and
subject/topic routing tags. These can contain organization/project references and
belong in authorized exports. `signing_secret` stores a generated 32-byte HMAC key
encrypted by Cloak, redacted from inspection and omitted from later API/MCP reads
and exports. Creation returns the `whsec_` credential once in a virtual `delivery`
field; a requesting MCP client may retain that response. The upstream event
publisher receives the key and Atlas callback URL during separate operator
enrollment. Atlas stores no upstream subscription ID, credential or renewal state.
Signed callbacks retain only normalized event data in the existing encrypted
envelope, not signature headers or the verification challenge. Pausing stops
admission; recreating a source replaces its immutable receiver/key. The same
source/owner deletion and backup retention apply; no automatic credential expiry
or provider enrollment/renewal worker is added.

Optional personal Gmail/Slack monitors store the immutable query, provider and
connection UUID/external identity/workspace binding in Cloak-encrypted, redacted
`signal_sources.poll_config`. The encrypted `poll_state` holds a UTC watermark,
fixed in-progress query window and pagination token/page. Public source metadata
includes interval seconds, next-poll timestamp and a bounded `poll_error` category;
API/MCP serializers omit both encrypted polling fields. Monitoring requires an
explicit source audience and activation. Gmail separately requires read-only email
consent; ordinary Google connections still request no Gmail scope, and monitors
never use the separate drafts consent. Slack uses the
owner's personal search grant, never the shared operator/bot identity.

The provider receives the query, date window, pagination parameters and personal
OAuth token. Gmail collection includes message/thread IDs, occurrence time,
subject/from headers and bounded snippets, not full mail bodies or attachments.
Slack collects message/channel/timestamp, optional parent timestamp and a bounded
text excerpt; a content digest distinguishes edits. These become ordinary encrypted
signal envelopes and may be copied into authorized Orbit history and model context
under the rules below. Polling is best-effort search, not a lossless event log.
Disconnect/account switching/current scope loss stops admission; an in-flight
provider request cannot be recalled. Existing evidence is not erased by disconnect.
Queries/checkpoints remain with the source until owner/source deletion under its
existing no-expiry/backup policy. A schema rollback removes polling configuration
and progress, not already-admitted signals/history.

Authorized operator exports must decrypt the applicable sources' query and binding
configuration, plus their watermark/window metadata. Exclude opaque upstream page
tokens and OAuth credentials. Poll jobs contain only source UUIDs; `.polled` audits
store actor/interface/source and admitted count, never queries or provider bodies.

Automation admissions and results carry opaque signal IDs/status only. Opening
copies bounded evidence, priority/reason and routed IDs/reason categories into an
ordinary shared Orbit system message; it also stores the source reader ceiling in
`orbit_threads.signal_reader_ids`. Those copies follow Orbit's existing history,
provider-sharing and deletion rules, including retention after owner deletion.
Pip receives the bounded transcript, not necessarily every byte of provider data.
No source, personal monitor, telemetry collection or provider grant is enabled
automatically; source owners explicitly configure and enable ingestion.

`signal_source.created`, `.updated`, `signal.received`, `.decided` and
`user.business_profile_updated` audits retain actor/interface and resource IDs,
not evidence/profile text. Corresponding MCP ingest/decision/profile-update
arguments are omitted from tool audits. Generic one-hour `orbit_signal` push jobs
contain the exact signal UUID and existing registration/user/thread IDs, never
evidence, title or routing text. Apple/Google receive only the generic attention
alert and native destination. Existing seven-day Oban pruning applies.

For verified exports, include the user's business profile and sources owned by or
whose `reader_ids` contain that user, then all signals by source. Also match users
inside `signals.decision.routing`; organizational/customer requests must inspect
the authorized decrypted envelopes for subject IDs or provider-specific references,
not just source ownership. Decrypt through Atlas's configured Cloak vault in the
authorized operator export, never a public query or log. Include linked Automation
revisions/runs/attempts, full Orbit history and `signal_reader_ids`, related jobs
and audits by actor or `signal_source`/`signal` targets. Apply third-party redaction.
Bounded API/MCP lists and current access are not complete legal exports. There are
no new object-storage paths; encrypted backups retain the existing backup policy.

## Live availability and viewing presence

`presence_connections` stores a user foreign key, random connection ID, current allowlisted resource (and optional record UUID), and database-clock expiry. These are short-lived availability hints, not edit locks or a navigation log. The directory reuses `users` names and emails and exposes online/offline only. A same-page viewer receives only matching users' `here` flags, never another person's location, raw path, record name, draft, or device details. Rust's native connection handles, latest snapshots and reconnect state remain in memory; no mobile presence database is created.

Active server connections renew a 20-second lease. Hidden browser tabs and background native apps leave; crashed connections expire and are removed by a five-second cleanup sweep. Old locations are overwritten rather than appended. Heartbeats and location changes are not audit events. User deletion cascades leases. Availability changes use payload-free PostgreSQL notifications, not retained events. Outages can delay physical cleanup, but reads ignore expired rows. Database backups may retain historical copies until the deployment's existing backup retention ends.

For a verified export, select all `presence_connections` by `user_id`, including any expired but not yet swept rows, alongside the user's name/email. There is no browsing-history export because Atlas does not maintain one. Neither the People directory nor its matching-page flags are a complete personal-data export.

## Storage and ownership

`user_llm_connections` contains one row per Atlas user and provider (`claude` or `chatgpt`). `user_id` references `users.id`; deleting the user cascades to these rows.

Stored fields:

- Provider identifier, connection creation/update timestamps, and ChatGPT access-token expiry.
- Access token and, for ChatGPT, refresh token, encrypted with Atlas's existing Cloak vault.
- During ChatGPT sign-in: an encrypted JSON device authorization record containing the opaque login ID, provider device ID, user code, OAuth client ID, verification URL, and polling interval. The row also stores the pending login expiry and next allowed poll time.

No passwords, ID tokens, model prompts, completions, agent-session content, or local files are collected by this feature.

## Retention and deletion

Saved credentials remain until replacement, disconnect, rejected refresh, or user deletion. Disconnect deletes the entire provider row, including pending sign-in data. Cancellation clears pending sign-in data while preserving existing saved credentials. Successful sign-in clears pending data. Device authorizations expire after 15 minutes and cannot be used thereafter; expired pending fields are cleared on the next poll or replaced on the next sign-in. Abandoned expired pending ciphertext can remain until one of those actions, disconnect, or user deletion. There is no automatic cleanup worker for it.

Provider disconnect deletes Atlas's credentials but does not revoke upstream authorization; users must revoke access separately at the provider. Transient refresh failures retain credentials for a later retry, without returning an expired token.

Connection lifecycle audit events in `audit_activities` store actor identity, interface, provider, and dashboard path. They never contain tokens or raw provider responses. Audit events follow Atlas's existing audit retention policy and are not deleted by disconnect.

MCP can accept a Claude setup token for create/update, but Atlas omits the complete argument payload from the tool-call audit on both success and failure. ChatGPT start/poll/cancel tool arguments are omitted too, so login handles are not retained in tool audits. Provider tokens are never included in tool responses. A user's MCP client or model may retain submitted Claude tokens independently of Atlas; prefer the browser credential form when that is a concern.

## Export

For a verified data request, select connection rows by the requesting user's `user_id`, and audit records by `actor_id` or the `user_llm_connection` target and user ID. Ordinary API/MCP exports include only explicit connection metadata (`provider`, `credential_configured`, `login_available`, `expires_at`, `updated_at`). Never export live bearer credentials, refresh tokens, or pending device secrets through dashboard, API, MCP, logs, or email. Offer disconnect/reconnection rather than copying authentication secrets. Database backups include encrypted credential columns and follow the deployment's existing backup retention.

## Employee time off

`users.time_off_location_id` references the employee's public-holiday calendar, currently defaulted to Berlin. It is a calendar assignment, not a verified physical address. `time_off_locations` stores shared calendar names, country/subdivision codes, imported years, and timestamps. `time_off_holidays` stores calendar references, holiday names/dates, manual/provider provenance, and timestamps.

`time_off_bookings` belongs to a user and snapshots their calendar. It stores inclusive first/last dates, pending/approved/rejected/cancelled status, cancellation time, reviewer identity/time, and creation/update timestamps. There are no medical reasons, free-text leave reasons, allowances, or external employee identifiers. Native apps use the same authenticated owner-scoped records without calendar synchronization. Request drafts remain in memory; iOS/macOS additionally retain the read-only projection described above, not write authority.

Requests remain in history after cancellation or rejection and have no automatic expiry. Deleting a user cascades their bookings; shared calendars/public holidays remain. Reviewers deleted later are cleared from the reference. Domain audit events retain actor, interface, dashboard path, target, and relevant transition metadata, including previous dates and reviewer metadata on edits. Audits follow Atlas's existing retention policy and can outlive the booking.

For an export, select the user's calendar assignment and **all** `time_off_bookings` by `user_id`, including rejected/cancelled entries. Join their current and snapshotted `time_off_locations`, export the corresponding `time_off_holidays`, and include relevant `audit_activities` by booking/assignment targets. Neither the bounded calendar, the paginated dashboard, nor `/api/me/time-off` is a complete legal export. See `lib/atlas/time_off/AGENTS.md` for date/count, access, and synchronization semantics.

## Manual finance bookkeeping

Manual invoices share `finance_invoices` with imported vendor invoices. They store vendor name, invoice number, invoice/due dates, total amount and original currency, review status, and timestamps. Atlas owns the provenance in `metadata`: `source = "manual"` and `created_by_id` (the Atlas user's ID). HTTP/MCP callers cannot set or replace these metadata keys or document/bank transaction references through manual bookkeeping actions. Manual creation needs no document upload and makes no payment or bank write. Imported entries, including entries whose document was removed, do not become manual or writable.

Entries remain until explicit deletion; there is no automatic manual-invoice expiry. The creator ID is provenance in JSON, not a foreign key, and remains after user deletion. Mutation events in `audit_activities` retain actor identity, interface, target, finance dashboard path, amount and currency under the existing audit retention policy, even after the invoice is deleted. Existing backups follow the deployment's backup retention. Native clients store no additional server-side copy.

For a verified data request, select **all** matching `finance_invoices`, including metadata and timestamps. Creator-owned entries can be selected with `metadata->>'created_by_id' = <user ID>` and `metadata->>'source' = 'manual'`; vendor invoices relevant to an organizational request may require additional vendor/business matching. Include associated audit events by `finance_invoice` target or `actor_id`. The native paginated list and monthly aggregate are not complete exports. These records reuse existing database storage; no new S3 paths or uploaded files are introduced.

## Orbit threads

Orbit threads store people's messages to each other and to Pip, Atlas's fixed-name assistant and mascot. Model turns prefer the acting person's connected ChatGPT account, then Claude, then the workspace's explicitly configured Orbit inference profile. Each turn reloads only that person's credentials; other participants' accounts are never used. Conversation context and authorized tool results can be sent to those providers, including fallback providers after an unsuccessful attempt. Disconnect stops future credential lookup but cannot retract content already sent upstream. Provider retention follows that provider's terms; ChatGPT requests explicitly disable response storage.

- `orbit_threads`: kind (`private`/`shared`), title, status, optional signal summary and source type/ID, owner (`owner_id`, cleared on user deletion), an optional owner-scoped private-creation replay UUID (`request_id`), the scopes its history requires (`required_scopes`), the latest sequence number, and timestamps. Each person may have multiple independent owner-only private conversations. Their default title is "New conversation" until the first nonempty human prompt supplies a whitespace-normalized title bounded to 200 Unicode codepoints. The multi-conversation migration derives titles for legacy default-titled private threads from their existing first prompt without rewriting messages or IDs. Creation UUIDs remain with the thread for its lifetime; native uncertain-creation IDs and per-thread drafts are memory-only and cleared at sign-out.
- `orbit_participants`: thread and user references, role (`owner`/`member`), and join time. User deletion cascades.
- `orbit_messages`: message kind (`human`, `agent`, `tool`, `system`), Markdown body, author reference and an author-name snapshot, the client's idempotency UUID, whether the assistant was addressed, run reference, ordering numbers, and timestamps. Tool messages store the tool name, status, and redacted, bounded renderings of the input (≤2,000 characters) and output (≤4,000 characters). Values under credential-like or signed-link keys are replaced before storage. While a run is active, a completed tool card also holds the bounded result given to the model (`tool_result`, encrypted with Atlas's Cloak vault) and a hash of the call (`tool_call_key`), so a run resumed after a deploy does not execute the call again. The encrypted result is cleared when the run finishes. User deletion clears the author reference but keeps the message, its author-name snapshot, and the thread history of other participants.
- `orbit_runs`: assistant run status, nullable transient `activity` (`compacting` while Condukt prunes context; cleared on completion/retry), acting and initiating users, inference profile, trigger position, attempt counter, error category, cancellation and timing fields, the attempt's Condukt session ID, and `checkpoint`. The checkpoint is the exact model protocol messages at the start of the run's latest turn, including the request transcript, tool results and provider reasoning items (including opaque encrypted Codex state), encrypted with Atlas's Cloak vault. Reasoning is continuation state, not user-visible reply content or audit data, and is omitted before workspace-provider fallback. It exists only while a run is queued or running and is cleared when the run finishes.
- `orbit_viewers`: short-lived viewing leases with a random connection ID, thread and user references, typing expiry, and database-clock expiry. They are not audited, are renewed every ten seconds, and are swept after expiry. User and thread deletion cascade. Drafts never reach the server.

Thread run audit rows in `agent_sessions` store only an `orbit_run:<id>` label, a redacted result marker and fixed error categories. `agent_session_events` keep tool names, statuses and timings. Tool calls produce `mcp.tool_called` audit events with the thread and run IDs but without arguments. Membership changes, creation and signals produce `thread.*` audit events. Inference usage rows follow the existing relay retention.

`orbit_messages.suggestions` stores up to three model-authored follow-up prompts (120 Unicode codepoints / 480 UTF-8 bytes each) with the final agent reply. They are generated in the same provider turn from the same authorized conversation context, not a separate inference request. Suggestions inherit their message's thread access, indefinite history retention, deletion and backup policies. Include this string array when exporting applicable thread messages, including archived history and third-party redaction review. Native suggestion selection changes only an in-memory draft; only explicit Send creates a human message. Suggestions are not copied into audit metadata, push payloads or the durable native inbox cache.

`orbit_threads.model` stores the owner's optional model preference: null means Automatic, `workspace` selects the configured Orbit profile, and `chatgpt:<model-id>` selects that exact model using the acting person's account. `orbit_runs.model` freezes that preference at admission, including resumed and child work. Explicit selection never falls back to a different provider. These identifiers contain no credentials; they follow the thread/run retention and deletion rules and belong in their legal exports. Changes record `thread.model_changed` with actor, interface, thread target and the new model identifier. The live account model catalog is fetched on request, projected to identifiers/names/provider, and not stored in the database; upstream instructions, account claims and provider bodies never enter native responses or audits. Native catalog/selection state remains session-local; the durable preference stays on the thread.

Fresh text-only root Orbit runs automatically summarize older model context through the same acting-person/provider and authorization fence. Summarization sends bounded chunks of the already-authorized transcript to that provider without tools. Condukt preserves the active request and its tool results and adopts summaries only between model requests. Image-bearing runs and restored snapshots retain the previous tool-result pruning behavior because Condukt 1.14 cannot safely account for image tokens or restore the original protected request boundary. Adopted summaries may replace older protocol messages in the existing encrypted active-run checkpoint; they are cleared on terminal completion and excluded from legal exports with that transient cache. Fresh runs rebuild context from durable messages, which are never rewritten or removed by compaction. Generic context-ready system notices follow ordinary message retention. Compact start/stop audit events retain no transcript or summary text, including attempts cancelled before a stop event; background work does not set a blocking `activity` phase. No new storage category, access permission or history retention rule is introduced.

Owner-only archive/restore changes the existing `orbit_threads.status` (`active`/`archived`) and records `thread.status_changed` with the new status, not message/file content. Archive is not deletion or a retention cutoff: messages, memberships and attached files remain protected and exportable as before. Active runs are cancelled/finalized, clearing encrypted checkpoints and tool-result caches under their existing terminal-run policy; delayed workers cannot revive them after restore. Restore does not start inference. Native lists default to active and offer an archived filter, but legal exports must include both statuses. No new customer-data columns or storage categories are introduced.

Native rich result cards are data-only projections of the existing redacted `orbit_messages.tool_output`, with no additional database rows, files, retention period or customer data collection. Their server-provided fallback is the same bounded evidence; export the source messages, not client renderer packages or caches.

Explicit native mentions store selected user UUIDs in `orbit_messages.mentioned_user_ids` (at most ten; empty for old messages). They are persistent attribution, not membership: removed/deleted users' UUIDs remain in the source message, and delivery always rechecks current access. Include these UUIDs in message exports and assess third-party redaction as for the other shared history. An owner mentioning a new eligible person promotes a private conversation to participant-scoped shared history, never public or company-wide visibility. All invitees must hold every ratcheted history scope. Earlier versions appended shared `notice_kind = "handoff"` excerpts; new invitations use the recipient-specific copies described below. Excerpts duplicate already-retained source text, not a generated summary or a new provider call. Promotion and invitations have `thread.promoted` / `thread.participant_added` audits. Name-only mention search stores no query or new directory records. A promoted thread retains its creation UUID: a private-creation replay conflicts safely rather than creating a second conversation.

New invitations (manual, explicit mentions, or automatic signal routing) append a shared `notice_kind = "joined"` naming the newcomer and a separate `private_handoff` addressed by `recipient_id`. The recipient's catch-up contains bounded initial-request/latest-Pip-reply excerpts, not generated prose. Its text is Cloak-encrypted in `private_body`; ordinary `body` is empty, including for older servers during rollout or image rollback. Only the recipient, while still authorized to read the thread, receives its decrypted presentation. Other participants, shared model transcripts, channels, audits and notification jobs receive no catch-up content. Historical `handoff` notices remain shared under their original retention policy. Private copies have no automatic expiry; thread deletion or recipient deletion cascades them, and schema rollback discards them rather than publishing their text. Shared join notices remain with history after a person leaves or is deleted.

`orbit_threads.priority` is nullable `now`/`today`/`later` signal queue metadata. Correlated signals can escalate priority, never silently lower it. Native inboxes order priorities before recency and filter active/archived before pagination; archive is recoverable queue resolution, not deletion.

`orbit_threads.domain` stores one optional classifier-derived primary domain (automation, commercial, outbound, engineering, people, operations, library, admin or general). The first nonempty human message or signal queues a tool-free classifier; unclassified existing threads are eligible on their next message. The classifier sends the thread title, signal summary and first 4,000 message characters to that message's acting person's selected Orbit provider under current access checks. It never loads attachments, profile descriptions or recipient-only catch-ups. Missing configuration or failed classification leaves the label unset; messages and replies are unaffected. Labels inherit thread access, retention, deletion and export rules and grant no permissions. Include the domain in exports. `thread.classified` audits retain actor/thread/domain only; classifier session rows retain an `orbit_classification:<thread-id>` label, redacted results and fixed errors, with payload-free telemetry. Oban stores thread/message/user IDs under existing job pruning. Inbox search matches literal title/summary text before authorized pagination; search/filter criteria remain memory-only on native clients, and filtered results are not written to the durable inbox cache.

An explicitly invoked `atlas.orbit.backfill_domains` Mix task queues the same classifier for unlabeled active and archived conversations, using their earliest nonempty human message or signal evidence and their current readable owner's provider. It excludes tool output, private catch-ups, empty histories, missing owners and owners without inference configuration or read access. Existing labels, archive status and recency remain unchanged; no conversation run is resumed. `--dry-run` performs no writes or inference. Applied backfills record `thread.classification_backfill_queued` with system interface and aggregate scanned/eligible/enqueued counts, never source text. Classification jobs, provider disclosures, audits and resulting labels follow the same retention/export boundaries above; no automatic deployment backfill is installed.

For a verified personal-data request, also locate messages with the requester's UUID in `mentioned_user_ids` (`user_id = ANY(mentioned_user_ids)`) and private catch-ups with `recipient_id = user_id`, including after membership removal. Exclude every other recipient's private copies from an ordinary participant export; decrypt only the requester's private bodies through authorized operator tooling. Review third-party content before disclosure; current native read permissions are not a complete operator-level legal export.

Research helpers use the same run and durable tool-message history in both private and shared threads. Optional `orbit_messages.parent_message_id` links nested lookups to their task card in the same thread/run. There is no separate child conversation store, final reply or notification. Export parent and child messages with the thread; encrypted tool results retain the existing active-run lifetime.

`orbit_attachments` records private uploaded files: thread/message/uploader references, sanitized filename, content type, byte size, private object key, staging/expiry/deletion state, upload replay UUID, immutable payload digest and timestamps. Objects live at `orbit/threads/<thread-id>/attachments/<attachment-id>` in the existing private object store, not Documents. Pending uploads are uploader-only and expire after 24 hours; claimed files inherit the thread's current access and remain with its history. Discarded, expired and orphaned objects are deleted by the 15-minute cleanup worker; failed object deletions retain their ledger for retry. Removing a user does not remove files already shared into retained history. Deleting a message/thread retains the deletion ledger until its object is reclaimed.

An export must include attachment rows and actual object bytes for exported messages, plus the requester's unclaimed uploads and outstanding deletion-ledger rows where identifiable. Download bytes using the stored private object key through the operator's authorized storage tooling; do not generate public links. Native attachment APIs are access-filtered and are not a complete legal export. Pip sends recognized images and bounded text/PDF excerpts to the acting person's connected provider or the configured Orbit fallback; unsupported formats remain downloadable but are explicitly not read by the agent. Provider inputs exist in memory and encrypted active-run checkpoints, not audit or delivery-job payloads. Native downloaded previews use protected temporary files and are removed on dismissal/navigation; native drafts and retry bytes remain in memory.

The terminology migration renames the original draft tables and foreign keys in place, preserving IDs, history, encrypted execution caches and membership. Historical message text and audit events are not rewritten.

There is no automatic expiry for threads or messages. Administrators cannot read private threads through Atlas interfaces, but database operators and backups can. For a verified data request, select all the user's private conversations and every thread where they participate, and export shared `orbit_messages` plus only that user's recipient-specific copies for those threads, including each thread's creation replay UUID and priority where present. Messages authored by others are part of shared history and may require redaction before disclosure. Also include `orbit_runs` where the user is the initiating or acting user (excluding encrypted checkpoints, which are transient caches), any current `orbit_viewers` rows, and related audit events by `actor_id` or thread target. The paginated native API returns only threads the user can currently read and is not a complete legal export; the optional `kind=private` list filter intentionally omits shared threads but does not change direct-read authorization.

## Personal execution environments

`users.coding_preferences` stores a personal GitHub App installation ID and optional
lowercase `owner/repo` default. `orbit_threads.repository` stores the private
conversation's override, initially copied from that default. Changing preferences
does not rewrite conversations or existing runs; promotion clears this private
metadata. Preferences remain until cleared or user deletion; conversation metadata
follows thread retention, including archived threads. Include these fields in
verified owner exports. Neither is a credential or a grant of execution authority.

Repository discovery uses the existing personal GitHub grant against GitHub's user
installation/repository APIs. GitHub receives ordinary authenticated API requests;
only installation IDs/account names and repository names reach Atlas's picker.
The live catalogue is not persisted. `coding_repositories.listed` and
`user.coding_preferences_updated` audits retain actor/interface, user target,
catalogue count and settings path, never repository names, raw responses or tokens.
Settings tool arguments are omitted from MCP audits. Include these audits by actor
or user target under existing audit/backup retention.

`personal_environments` stores the owner's UUID (deletion cascades), immutable
native OAuth client UUID, installation UUID, bounded device name, opt-in enabled /
terminal / display booleans, and up to 100 project UUID/name pairs with an optional
`coding` boolean advertising Git worktree support and optional canonical GitHub
`repository` name for matching an explicitly selected checkout. The Mac reads this
identity from local Git configuration without network access. Raw remote URLs,
credentials embedded in remotes, and absolute local
project paths and OS permissions stay on the device and are never registered.
Version, current connection UUID and 20-second online expiry fence stale leases;
there is no navigation/activity history. Disable keeps an offline row, and no
automatic expiry is currently applied. Include disabled rows in legal exports.

Hosted registrations additionally store `provider` (native by default), observed
`provider_state`, and `managed_thread_id` linking the private conversation. Their
OAuth client UUID is an inaccessible synthetic binding, never a native grant.
Selection opts into terminal access; hosted terminal deadlines are 600 seconds
instead of the native 1,800. The encrypted ledger/evidence and existing history
retention apply unchanged. Provider workers store only environment/command UUIDs
in Oban. Include provider metadata and the managed-thread relationship in the
owner export. No age-based deletion of registrations is introduced.

The selected Tuist provider receives the owner/environment UUIDs as signed
five-minute OIDC claims, the Tuist account handle, generation and authorized tool
arguments (including commands/relative paths). It receives no Atlas/model/repository
credentials. Its VM disks contain cloned repositories, edits and build outputs;
these require a separate authorized Tuist export and may expire 14 days after
pause/error. Atlas retains only the bounded encrypted command results. Signing
keys and temporary bearer JWTs are authentication material, excluded from exports.
See `docs/environment-providers.md` for the provider boundary.

`orbit_threads` additionally stores selected `environment_id`, its name snapshot,
`project_id`, and the permanent `personal_environment_dispatched` privacy marker.
`orbit_runs.environment_id` / `project_id` freeze selection when a run is created;
deployment/resume does not retarget existing commands. Shared threads cannot
dispatch personal commands. A thread that has dispatched cannot subsequently be
promoted/shared, even after clearing its selection. Selection alone may be cleared
on promotion without dispatching or collecting local content.

`environment_commands` is the at-most-once ledger for an Orbit tool card:
environment/version, thread/run/message UUIDs, fixed tool name, encrypted JSON
arguments (file-relative path or terminal command, plus the frozen opaque project UUID),
SHA-256 payload digest (binding command/environment/version/project/timeout),
single claim UUID, status, and timestamps. File commands retain their original
60-second expiry. Terminal additionally retains frozen environment/project display
labels and project UUID, fixed
600-second dispatch expiry, 1,800-second execution policy, execution and
result-delivery deadlines (five-minute grace), cancellation-request boolean,
monotonic progress sequence, encrypted UTF-8 tail output (48 KiB maximum), and the
continuation notice message UUID. The final UTF-8 output is bounded to 64 KiB and
stored as encrypted JSON `{success, output}`. Neither progress nor retries extend deadlines.
No claim is reassigned after disconnect/deployment/timeout. Known results are
retained; missing claimed outcomes are explicitly unknown, never presumed stopped
or silently retried. Owner cancellation cannot claim a disconnected process stopped.
Terminal dispatch requires the owner's explicit per-Mac terminal opt-in, without
per-command decisions. OAuth installation binding restricts claim/progress/result
to the original Mac.

Coding-capable Git projects additionally expose `read`, `bash`, `edit`, and `write`
under the same explicit terminal opt-in. Encrypted arguments also retain the
server-frozen thread UUID/title, read offset/limit, replacement text or file
content, and optional bash timeout. These can contain source code and secrets;
include them in the same authorized ledger export, never plaintext audits.
`bash` uses the terminal lifecycle above. The native Mac creates retained Git
worktrees in its local Application Support directory, scoped to server, owner,
installation, project and thread. The initial branch name contains a bounded
title slug and thread UUID. Local paths are not registered with Atlas. Worktrees
start from local HEAD without copying uncommitted changes and survive archive,
sign-out and server record deletion. They require a separate owner-authorized
local filesystem export/deletion; Atlas's database export does not include them.
No new object-storage category or automatic source-code retention expiry exists.

`orbit_messages.device_input` / `device_output` retain encrypted, redacted bounded
native tool-card renderings (same 2,000/4,000 character budgets as other cards),
instead of copying paths/commands/file contents into plaintext card columns.
Active-run model results/checkpoints retain their existing encrypted transient
lifetime. Accepted ledger results and encrypted renderings follow message/thread
history retention, with no automatic expiry. Thread/run/message deletion cascades
the ledger; owner deletion cascades registrations and their ledger. Backups follow
the existing database policy. Authorized local content may appear in private final
replies and be sent to the acting person's selected model provider under Orbit's
existing provider policy; device execution does not move orchestration or model
credentials off-server. File tools are contained in the selected project. Terminal
commands (at most 8,000 UTF-8 bytes) start
in that project, but run as the macOS user without a folder sandbox and can access
outside it. The display setting does not enable screen capture or control tools.

Confirmed terminal completion updates its original encrypted card and appends one
generic system notice carrying bounded encrypted/redacted `device_output` evidence
(4,000 characters). The command's continuation notice UUID deduplicates completion
under the thread lock. Output is not stored in the plaintext notice body, Oban
arguments, audits or telemetry. The existing addressed-message/follow-up run and
Oban job recovery continue the conversation using current selection, possibly
server-only or another Mac, while the command retains its original source. A
bounded outbox sweep recovers unconsumed completion notices if a replica dies
before follow-up creation. Archive permanently retires their addressed flag.
Cancellation/unknown do not trigger inference; automatic continuation
reauthorizes history and source configuration. Notices/evidence use ordinary Orbit
history retention and legal-export authorization. The owner activity API exposes
only terminal metadata and bounded output (32 entries, 48 KiB per tail, 256 KiB
aggregate, additionally bounded for JSON escaping), without claim tokens or local
project roots. This is not a complete legal export.

For a verified legal export, select every `personal_environments.owner_id` row,
the selected/frozen metadata on that person's Orbit threads/runs, and every
associated `environment_commands` row, including decisions/deadlines/progress and
continuation notice relationships. Decrypt arguments/results/progress and message
device renderings with the operator-authorized Atlas vault tooling, not public
URLs. Treat local files, terminal output and any third-party content as sensitive.
Include `environment.*` and `thread.environment_selected` audits by actor/target;
these contain IDs, permission booleans, project counts and fixed action/tool names,
never command/argument/output payloads. Native environment and thread endpoints
are currently access-filtered and are not a complete operator-level legal export.

## Native push notification registrations

`orbit_mentioned` jobs additionally carry the exact human `orbit_messages` ID, never source text. The generic alert is "Atlas" / "You were mentioned in an Orbit conversation" and includes only the existing native thread destination. Fan-out commits with the human message/promotion/invitation transaction, once per recipient's opted-in registrations; replays enqueue nothing. Send-time checks require the same active shared thread, current membership and all history scopes, and the recipient's explicit UUID in that exact human source message. Removed/revoked/missing sources cancel. Mentions have the same one-hour delivery lifetime and seven-day Oban pruning as completions; they add no per-kind preferences or new device data and do not disclose a conversation title, author name or message content to Apple/Google.

`push_installations` stores one row per native app installation that enabled notifications on this server: the client-generated installation UUID, the owning `user_id`, the OAuth client ID the app registered, platform (`ios`/`android`), APNs environment, the provider device token encrypted with Atlas's Cloak vault, a SHA-256 hash of that token for uniqueness, and token-update, last-registration and creation/update timestamps. There is no device name, model, OS version, location, phone number, or advertising identifier. Notification content is not copied into delivery jobs: `oban_jobs` holds only registration/user/notification IDs, a fixed kind, an allowlisted destination (screen and optional record UUID), an expiry and, for `orbit_completed`, the exact final `orbit_messages` ID. Activity/self-test alerts read "Atlas" / "You have a new notification". Orbit completion alerts use the cleaned conversation title (80 Unicode codepoints), a Pip subtitle and plain-text final-reply preview (160 codepoints), derived at delivery from the existing thread/message after rechecking access and its succeeded run. APNs groups them by thread and offers a fixed Open conversation action. This adds no content storage or retention beyond the source Orbit records. Completed and cancelled jobs follow Oban's seven-day pruning; Orbit deliveries expire after one hour.

Sign-out, opt-out, account switches on the same app, an ended app session (the app's OAuth refresh grant was revoked or expired), provider invalidation, eviction beyond ten devices, and 60 days without a refresh retire a row: its token, token hash and owner are cleared, keeping only the installation UUID, OAuth client ID, platform, environment, reason and timestamps as a tombstone that blocks reuse of that installation UUID. Tombstones are deleted after 180 days. Deleting a user cascades their live rows; tombstones no longer reference a user.

Every delivery shares data with the platform provider, Apple Push Notification service for iOS or Firebase Cloud Messaging (Google) for Android. They receive the device token, the title/body, the server registration UUID, the notification UUID (as the APNs collapse ID, or in the FCM data), and the destination link. That link carries the Atlas server origin, the native screen name and, for record destinations, the record UUID (task, account, invoice or Orbit thread). Activity/self-test alerts do not disclose names, email addresses, record titles or contents. Opted-in Orbit completion is an explicit exception: Apple/Google receive the bounded thread title and final-reply preview, which may contain business or personal information from that authorized reply. OS notification-preview settings govern lock-screen display. Raw tool results, checkpoints and diagnostics are never used as alert content. Apple and Google retain their own delivery records under their terms, outside Atlas's deletion and export controls.

For a verified data request, select live `push_installations` by `user_id` and export platform, environment and timestamps. Never export device tokens: they are delivery credentials, not user content, and users can remove them by disabling notifications or signing out. Tombstones are not attributable to a user and are not part of a personal export. Database backups include encrypted token columns and follow the deployment's existing backup retention.

## Pip Live Activity registrations

`orbit_live_activities` stores an app-generated registration UUID (not Apple's
`Activity.id`), owning `user_id`, native OAuth client ID, encrypted APNs
per-activity update token and redacted SHA-256 hash, sandbox/production environment,
eight-hour expiry, retirement, last-delivery and reconciliation timestamps, the
last APNs Unix timestamp and a hash of the last authorized projection. There
are no device descriptors or stored content snapshots. PUT cannot transfer a
binding between users/clients or extend its original eight-hour lifetime. A new
aggregate for the same user/client retires its predecessor. Ordinary notification
permissions and `push_installations` remain independent.

Apple receives the update token, registration UUID as collapse ID, and only a
freshly authorized aggregate: total current eligible run count, at most three
thread UUIDs with bounded stored conversation titles, generic
queued/running/compacting/using-tools statuses, real
start/queue Unix timestamps, counts of actually finished tool calls, and an update
timestamp. Titles are an explicit contextual exception to the previous
content-free contract: the existing `orbit_threads.title` is whitespace/control/
format-character cleaned, trimmed and bounded to 80 Unicode codepoints, with
`Conversation` for blank values. Apple receives these titles, which may contain
business or personal information and can appear on the Lock Screen. Raw prompts,
tool names/inputs/results, replies, author names, sound and alerts remain excluded.
No prompt/latest-message lookup, inferred summary or new model request supplies a
title. Generic phase labels are drawn on the device. Titles are recomputed under
the same authorization fences for each send, never logged or persisted as delivery
snapshots. Apple retains delivery records under its own terms. Data sent before
access removal cannot be recalled; the two-minute stale date limits freshness
claims if end delivery is lost.

Jobs hold only the registration UUID, not a token or snapshot, and have Oban's
existing seven-day retention. Every send rechecks the current refresh grant,
actor, active thread, membership and all history scopes. Last-work completion,
cancellation/archive, logout/grant expiry, access loss or lifetime expiry removes
ineligible work and ends an empty aggregate. DELETE tombstones even an unknown
UUID. Retirement forbids any further content update; the encrypted token is kept
only for best-effort empty end delivery, then token/hash/owner are cleared on end
success, provider invalidation/permanent rejection, five failed attempts or a
two-minute end retry window. A bounded sweep detects missed events. User deletion
clears the owner reference so the sweep sends an empty end and drops the token.
Tokenless tombstones retain registration/client IDs and timestamps for 180 days
to block delayed PUTs. Audit rows (`orbit_live_activity.registered`, `.retired`,
`.updated`, `.ended`, `.invalidated`) carry IDs and fixed outcomes only and follow
existing audit retention; backups contain encrypted tokens under existing backup
retention.

For a verified export, select `orbit_live_activities` by `user_id`, including
pending-end rows, and export registration/client IDs, environment, lifecycle and
delivery timestamps, excluding token, token hash and projection hash (delivery
credentials/internal caches, not content). Related audit rows can be located by
actor or `target_type = 'orbit_live_activity'` and registration UUID. Completed
tombstones have no user reference; use audit records for attributed historical
lifecycle events where required. Export run/message history from the Orbit
tables under their existing rules, not from this native status projection.

## Domain security monitoring

`domain_monitors` is the company's domain inventory: domain name, profile, DKIM selectors, redirect target, expiry date, auto-renewal, trademark reference, dispute note, enabled flag and latest check result. `domain_observations` keeps one row per check with the changes found and a snapshot of public facts: DNS and mail policy results with record digests (never the raw records), HTTPS statuses, registry dates and registrar name, and the newest public certificate for watched domains. For watched third-party websites the snapshot also holds the final host, page title, up to 1,024 bytes of visible text and a SHA-256 of the page. That text can contain personal data its publisher made public. Registrant contacts and page files are never stored, and neither table references Atlas users or Tuist customers.

Observations are evidence for disputes, so they have no automatic expiry and follow the existing backup policy. Atlas has no delete action for either table. When configured, the Amp webhook receives only the monitor ID, event ID and event kind. `domain_security.saved`, `.watch_added`, `.scan_requested` and `.checked` audit events keep the actor, domain name, changed field names or event kinds under existing audit retention.

For a verified export, search `domain_monitors.trademark`, `domain_monitors.dispute` and `domain_observations.snapshot` for the person's name or domain, and select `audit_activities` by actor or `target_type = 'domain_monitor'`. There are no object-storage paths.
