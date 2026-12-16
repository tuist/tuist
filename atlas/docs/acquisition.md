# Acquisition collection

Atlas extends `/commercial/gtm/acquisition` and its campaign pages. The same
report is returned as `performance` by `get_tuist_acquisition_funnel`.

## Dashboard pages

- **Overview** (`/commercial/gtm/acquisition`): funnel, first-paid summary and paginated campaigns.
- **Channels** (`/commercial/gtm/acquisition/channels`): paginated source/campaign/ad attribution breakdown, separate from the overview.
- **Campaign detail** (`/commercial/gtm/acquisition/campaigns/<campaign>`): funnel, delivery and costs, expandable collection provenance, first-payment evidence, sources/ads, effectiveness and current subscriptions.

Overview and Channels share Noora tabs and retain source/date selections and
independent table query state. Campaign navigation and the Acquisition breadcrumb
retain the selected source and dates. Campaigns and channels show ten rows per
page; current subscriptions show twenty. Search, filtering and sorting apply
before pagination. These pages use the same report as MCP, not separate metrics.

## MCP interfaces

- `get_tuist_acquisition_funnel`: all delivery, cost, attribution and payment evidence shown in the UI, with date/source/campaign/site filters.
- `get_acquisition_collection_status`: authenticated, read-only inspection of source configuration, explicit UTM mappings, stored account/currency date ranges and freshness, and fresh versus total payment-history observations. This does not verify live provider access or expose credentials.
- `sync_acquisition_data`: requires `admin:write`; queues `ad_delivery` with inclusive `start_date`/`end_date` (1–366 UTC days), or `paid_history` without dates. The returned job is queued, not proof of completed ingestion. Refresh requests are audited with the caller and interface; reimports remain idempotent. No campaign or billing writes. Mappings remain operator-owned configuration, not an agent-editable join.

## ChatGPT delivery

Collection is **automated, read-only API ingestion**, not a browser scrape or
manual Ads Manager snapshot import. OpenAI documents account-scoped keys and
`GET /v1/ad_account` and `GET /v1/ad_account/insights` at
[Ads API reference](https://developers.openai.com/ads/api-reference/insights)
and in its [OpenAPI schema](https://developers.openai.com/ads/openapi.json).
Atlas requests ad-level daily metrics, all pages, with an explicit `Etc/UTC`
timezone. Currency comes from the authenticated ad account. The response's
campaign/ad IDs remain distinct from names and URL parameters.

Issue an account-scoped Ads API key in [Ads Manager → Settings](https://ads.openai.com),
as documented in [OpenAI's quickstart](https://developers.openai.com/ads/api-quickstart).
This is not an OpenAI developer-platform key or a Conversions API key. Atlas
uses it only for read requests; that does not imply OpenAI restricts the key to reads.
Supply it through `OPENAI_ADS_API_KEY`. In Tuist's deployment, create the
`atlas-openai-ads-api-key` item in the `atlas-k8s-production` vault with its
`password` field. The managed overlay maps that field through the shared
`atlas-app` ExternalSecret; standalone and demo deployments do not inherit it.
The operator confirmed creating the item before this mapping was added.
ESO refreshes hourly, and running Atlas processes pick up the value on rollout.
Do not reference a missing 1Password item: that can break the shared ExternalSecret.
The request contract was checked against OpenAI's documentation, and tests use
controlled responses rather than reading the production credential. Verify the first
authorized read and actual campaign/ad IDs before treating ingestion as live.

`SyncAdSpend` runs every six hours and re-reads seven inclusive UTC days.
`Atlas.GTM.AdSpend.sync_range({first_date, last_date})` supports an operator
backfill of up to 366 days through the same reader. Reimporting overwrites
platform/account/ad/day metrics; it never increments them. Missing metrics,
invalid dates, incomplete pagination and provider failures leave stored data
unchanged. Previously observed rows absent from a later report are retained;
their observation timestamp exposes staleness. Missing dates never imply zero
delivery. No daily history is manufactured from the December 3 Ads Manager
snapshot. Gross spend does not subtract promotional credits or imply cash paid.

`Atlas.GTM.AdSpend.Config.mappings/0` explicitly maps the supplied advertiser
account and exact `runners-2026-12` / `runners-image` names to
`chatgpt / cpc / runners-2026-12 / runners-image` on `tuist.dev`. Pin verified
`campaign_id` and `ad_id` in configuration when available. There is no fuzzy or
global name join. Unknown campaigns remain unmapped. Account/currency reports
remain separate, and costs are unavailable if different accounts/currencies
share a URL channel. Other sources retain existing attribution breakdowns;
Atlas does not claim delivery integration for them.

## First paid

Tuist's subscription webhooks persist subscription state, not a successful
payment event. Subscription `inserted_at` and current `active`/`past_due` status
are not payment evidence. Enterprise contract charges may happen outside that
subscription (see `Tuist.Billing.upgrade_to_enterprise/2`).

`SyncPaidAcquisition` runs every six hours using existing read-only Tuist access
and `STRIPE_API_KEY` invoice-read access. It reads *all* invoice pages for each
exact Tuist `accounts.customer_id` with an attributed owner, then records the
earliest positive `amount_paid` invoice's Stripe `status_transitions.paid_at`.
Free invoices do not count. An incomplete read never replaces a snapshot.
Stripe customer IDs, not company names, define the economic unit. The earliest
eligible independent signup/admin owns attribution before report dates are
filtered, including unattributed owners on other accounts sharing that customer;
an administrator added after payment cannot claim that acquisition.

Reports distinguish signup-cohort upgrades from upgrade dates in the selected
period. Current subscription status does not undo a historical first payment.
Payments preceding the eligible signup are existing-customer activity, excluded
from acquisition, not assumed expansions. Atlas does not measure expansion
revenue. Missing, stale (>24 hours), out-of-band and Enterprise histories remain
unknown. Verified counts are lower bounds when any relevant history is unknown.
An unresolved shared Stripe customer retains all possible owner channels until
payment history resolves eligibility. Source/campaign filters cannot hide that
uncertainty: affected channel conversion and acquisition cost remain unavailable,
while aggregate customer counts still count that economic customer only once.
No refund, tax, credit, margin or offline-contract reconciliation exists, so
there are no net-revenue or payback metrics.

Costs require explicit mapping and reported UTC days covering the selection for
every constituent ad, not just the union of different ads' reported days;
zero denominators return unavailable values. Signup-to-first-paid conversion
uses deduplicated new paying accounts divided by exact-channel independent
signups. Landing events are neither unique visitors nor matched platform clicks.
URL-only attribution cannot recover another visit/device or missing campaign
parameters. No conversion or customer records are uploaded to OpenAI.

The [data inventory](../data-export.md#social-post-performance) documents export,
retention and erasure. The English privacy policy discloses account-linked
campaign/billing measurement separately from anonymous website analytics; the
policy owner should review that disclosure and legitimate-interest assessment
before publishing the feature.
