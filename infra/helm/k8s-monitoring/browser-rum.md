# Browser RUM quality and surface-specific LCP

This is the staged replacement for the mixed-population six-hour LCP alert.
The gateway is enabled in managed production. Nine corrected rules were installed
in Grafana, paused, on October 27 after the initial audit. See the
[seven-day validation and delivery plan](browser-rum-validation-2026-10-27.md)
before enabling them. Subsequent repository edits do not update live Grafana rules.

## Why this changes

The September 21, 2026 investigation found a six-hour global p75 of 2.896s,
but the existing marketing view was at 1.402s. Login screens were counted in
the dashboard view. A Linux Chrome 150 cohort with a 1919×992 viewport
contributed 61 LCP samples in 61 reported sessions, with p75 19.22s; 60
samples came from login pages referring to localized docs. Removing this
cohort diagnostically reduced global p75 to 1.8765s. That is evidence of
population sensitivity, not sufficient evidence to exclude Linux visitors.

Cloudflare reinforced the uncertainty. In adaptive HTTP analytics for the
same 04:00–10:00 UTC window, 139 of 177 returned Linux Chrome 150 requests
were `likely_human`, while 29 were `likely_automated`. Three collector POSTs
matched by time, user agent and referrer were classified `likely_human`.
A different Mac Chrome 145 cohort was predominantly `automated` (465 of
477 returned requests). These are sampled request cohorts, not an exact
join of each LCP observation to a security event. Numeric bot scores were
unavailable on the zone's plan. A browser fingerprint denylist or blanket
Linux/Chrome rule would hide uncertainty rather than resolve it.

One 14.952s LCP had 14.702s TTFB, but its correlated navigation event showed
only 374ms request time and 105ms response time. TTFB includes time before
the request; a large TTFB alone does not establish a slow origin.

## Data path and trust

With `server.faro.gateway.enabled: true`, the dedicated collector Ingress
keeps `/-/faro/collect` intact and routes it to Phoenix. The endpoint plug
runs before the general body parser. It accepts same-origin POSTs, reads at
most 256 KiB with a five-second read timeout, caps each Faro collection at
500 items, and rejects compressed bodies. The current Faro 2.11 fetch
transport defaults to uncompressed JSON and browser-default same-origin
credentials. Verify this contract when upgrading the SDK.

The gateway validates the existing signed session cookie and checks its
user token through the normal account lookup (including expiry, revocation
and inactive users). It forwards JSON to the configured internal Alloy
receiver with no browser headers, cookies or authorization, no redirects,
no gateway retries, a one-second connection timeout and a two-second response
timeout. It returns 202 only when Alloy returns 2xx and new replay receipts are
completed; failures or busy receipts return 503. No database transaction is
held across the receiver request.
The receiver URL is operator configuration, never a field in the payload.

Every measurement receives reserved context, overwriting browser-supplied
values for these keys:

| Field in Loki after `logfmt` | Meaning |
| --- | --- |
| `context_rum_schema` | `1` for the gateway's context contract |
| `context_rum_surface` | `marketing`, `docs`, `auth`, `challenge`, `api_docs`, `dashboard_authenticated`, `dashboard_anonymous`, `other`, or `unknown` |
| `context_rum_authentication` | `authenticated` or `anonymous`, verified at collector request time |
| `context_rum_ray_id` | Validated `CF-Ray` of the collector POST, or empty when the ingress trust chain is absent |
| `context_rum_automation` | `suspected` for an anonymous report with a declared automation user agent or matching browser profile, `unknown` otherwise. Diagnostic only. |
| `context_rum_deduplication` | `unique`, `duplicate`, or `untracked`; server-owned replay classification |
| `context_rum_quality` | `eligible`, `invalid_lcp`, `missing_session`, `missing_navigation`, `unknown_surface`, or `not_lcp` |

Surface classification uses the reported same-origin URL and server router
metadata, not `view_name`. Authentication and challenge routes are separated
before dashboard classification. The URL is still browser-reported; this
is not proof that a document was served. A signed-in collector request also
does not prove that the earlier buffered navigation was authenticated.
Authenticated automation remains possible.

`eligible` means a non-negative numeric LCP with a known surface and bounded,
nonempty session/navigation identifiers other than the `unknown` sentinel. It does **not** mean verified human.
The gateway preserves the measurement value, attribution, timestamps and
reported identifiers, including slow and incomplete samples. It fixes the
app name/environment to the server's configuration and removes optional
Faro user metadata; it adds no user/account identifier. Events and other
Faro collections continue through the same receiver.

The Ray ID is accepted only from the existing trusted Cloudflare/private
Ingress hop checks in `RemoteIp`, with the ingress-overwritten
`X-Tuist-Edge-Address`. A direct public caller cannot assert it. Store Ray IDs
and session/navigation identifiers in log fields, never as Loki stream labels.
All new rules still parse `kind` out of the line.

## Replay classification

PostgreSQL receipts coordinate all gateway replicas using a SHA-256 fingerprint
of session ID, navigation ID, Faro measurement ID and LCP value. Collector Ray
IDs, batch composition and timestamps do not change that identity. Changed LCP
values remain distinct. Missing/blank/`unknown` or overlong identifiers produce
`untracked`, never a shared placeholder key. A forged classification is overwritten.

New deliveries acquire a 30-second lease in a short transaction. Overlapping
in-flight batches return 503 and roll back new claims. Confirmed deliveries are
remembered for 48 hours; the five-minute pruning worker deletes expired rows in
batches of 5,000. Only the owning lease can complete/release a claim, and expired
leases permit recovery after a process dies. Reports, including duplicates, still
reach Loki; performance queries select `unique`, while coverage and quality
queries retain the raw population. An event-only batch has no receipt work.

This is bounded replay classification, not exactly-once ingestion. If Alloy
accepts a batch but its acknowledgment or the receipt completion is lost, a
retry can still be marked unique. Likewise, a retry after retention expiry is
new. Do not drop a potentially undelivered report to hide that ambiguity.

## Alert definitions

Production uses [Pulse SQL](pulse-log-alert-queries.json) for the five active
LCP percentiles and the paused surface rules. The [page-kind split](alerts.md#browser-lcp-percentiles)
relies on joining Faro navigation events to measurements. The nine legacy
Loki templates in [`browser-rum-alert-rules.json`](browser-rum-alert-rules.json)
cannot do this join. Do not use them to overwrite managed rules.
For a separate Loki installation only:
Replace `REPLACE_WITH_LOKI_DATASOURCE_UID` and
`REPLACE_WITH_ALERTS_FOLDER_UID` with the existing stack's identifiers.
Review each resolved object before POSTing it to
`/api/v1/provisioning/alert-rules`. This array is not the Grafana file
provisioning format, which Grafana Cloud does not support. Set the new
`Browser RUM quality` group's evaluation interval to one minute in Grafana
and verify notification routing before unpausing. See the
[Grafana provisioning API](https://grafana.com/docs/grafana/latest/developer-resources/api-reference/http-api/alerting_provisioning/).

The managed stack already has these UIDs in `Browser RUM quality` with a one-minute
interval. For subsequent changes, read each existing rule and update its complete
definition rather than creating a duplicate. Keep `isPaused: true` until the
post-deployment gates below pass.

| Rule | Condition over six hours unless stated otherwise |
| --- | --- |
| LCP p75 above target for auth/authenticated dashboards | p75 >2.5s, >100 eligible unique samples, at least 50 distinct reported sessions |
| LCP p75 above target for marketing | Same floors, over **24h** |
| LCP p75 above target for docs | Same floors, over **24h** |
| Gateway coverage low | >5% of all raw LCP samples lack schema 1, >100 samples |
| Metadata incomplete by surface | >5% of enriched LCP samples are ineligible, >100 samples |
| Cloudflare correlation coverage low | >10% of enriched LCP samples lack a trusted Ray ID, >100 samples |
| Sample concentration by surface | >100 eligible unique samples from fewer than 50 reported sessions |
| Enriched LCP missing | No enriched LCP in two hours, pending for 15 minutes |
| Deduplication coverage low | >5% raw LCP reports lack usable replay classification, >100 samples |

All rules except ingestion liveness have a 30-minute pending period. Query errors use
Grafana's Error state. Zero-filled ratios prevent an empty numerator from
becoming No Data when the denominator exists. Ingestion liveness is checked
independently of quality; retain the existing raw-ingestion missing-data rule.
Low-volume individual surfaces may have no percentile alert at all.

The managed p75 surface rules group by surface, environment and page kind.
Error pages cannot contribute to a regular page's sample or session floor.
The 2.5s value is an operational target. The 100-sample/50-session floors and
quality thresholds remain interruption policies, not proof of statistical
confidence. The October 20–27 backtest supports 24h for marketing/docs and retains
6h for auth/authenticated dashboards. Some windows remain below the floors;
api_docs, challenge and dashboard_anonymous lack enough volume for these
performance rules. They remain visible in raw/quality queries. Browser-created
session IDs are not independent humans. Repeat the baseline after deploying
replay classification, since historical raw measurements include duplicates and
the previously accepted `unknown` navigation sentinel.

Keep the raw and eligible distributions side by side. For example, raw
per-surface p75 (milliseconds) is:

```logql
quantile_over_time(0.75,
  {service_name="tuist-web"} | logfmt | kind="measurement"
  | type="web-vitals" | app_environment="prod" | lcp!=""
  | context_rum_schema="1" | unwrap lcp | __error__="" [6h]
) by (app_environment, context_rum_surface)
```

Add `| context_rum_quality="eligible" | context_rum_deduplication="unique"`
before `unwrap` for the performance
rule's population. Count by `context_rum_quality` to explain every exclusion.
Retain the unversioned/global query while measuring gateway coverage.
Do not exclude `rum_automation="unknown"` from either distribution.

## Rollout and rollback

For an existing gateway, first migrate `browser_telemetry_receipts`, then deploy
all gateway replicas. The following steps also describe a first-time gateway
rollout. Leave performance/deduplication-coverage rules paused until a full 24h
of classified reports is available. Verify repeated same-navigation/value
reports become duplicates across replicas and failed forwarding remains
retryable; check raw/unique ratios, placeholder IDs and database/503 rates.

1. Deploy the application and receiver environment variable while keeping
   `server.faro.gateway.enabled: false` (the default). Wait until **all**
   server pods run the gateway-capable image. This avoids forwarding to old
   pods while the Deployment is rolling.
2. In a subsequent Helm rollout, enable the gateway in managed production
   values. The existing dedicated Ingress changes backend and removes its
   `/collect` rewrite. Preserve its name and path; do not add a duplicate
   collector route to the main Ingress. The chart only permits the gateway
   on `/-/faro/collect`.
3. Verify from a signed-out and signed-in browser that measurements reach
   Loki with schema 1, expected auth/surface labels and unchanged values.
   Check that no session cookie is rewritten, no identity is forwarded, and
   a collector Ray ID joins a Cloudflare event when available. Inspect 400,
   403, 413, 415 and 503 rates, receiver acceptance, volume and server DB
   load. Enrichment adds an account lookup for requests carrying a session
   token. Missing security events do not establish that a request is human.
4. Import the paused rule objects, validate their instant queries and label
   joins against actual Loki data, and backtest at least a full traffic cycle
   per surface. Collect enough history to select windows/sample floors and
   compare raw/eligible p75, sample count, distinct sessions, repeated
   session/navigation/measurement/value tuples, replay classification coverage,
   metadata coverage and Ray-ID coverage. Use instant queries or bounded
   per-surface/day batches for distinct-session backtests; a seven-day range
   union can exceed Loki's 500-series limit even when each evaluation is valid.
5. Enable quality and liveness rules, then performance rules. Keep existing
   percentile alerts until coverage and baselines are verified, then retire
   the mixed-population alerts. Rename any retained six-hour p75 alert to
   describe an operational measurement. A six-hour Faro result does not
   establish an official Core Web Vitals pass/fail: use the separate 28-day
   Chrome UX Report assessment for that statement.

Rollback by setting `server.faro.gateway.enabled: false`. This restores the
ExternalName backend and `/collect` rewrite without a receiver restart.
Pause the schema-dependent rules, keep the old raw rules, and wait for the
six-hour coverage window to clear before evaluating a subsequent rollout.
On application rollback, keep the receipt table until all new gateway replicas
are gone; only then roll back its migration. Old applications can ignore the
table. Pause unique-only rules before rollback and retain raw legacy alerts.
The receipt table adds no new storage service.

## Suspected automation

The gateway labels measurements, never blocks them. Both populations stay in
the raw and eligible queries, including the paused rules. Older gateways always
write `unknown`. Neither value establishes humanity or a Cloudflare verdict.
The request-header transform was not active on December 25, 2026. Do not trust
client headers or query Cloudflare synchronously on the collector path.

For anonymous reports the gateway checks nonempty Faro `userAgent` values with
the marketing pageview heuristic (`Attribution.human_user_agent?/1`). This
catches declared crawlers such as ExaSearchBot even when the browser name is
`unknown`. A missing user agent alone is not a signal.

The following anonymous, non-mobile Faro Chrome profiles showed recurring
patterns in the week ending December 25 at 09:55 UTC. Match the full version
(major followed by `.0.0.0`), OS and viewport together, regardless of latency.

| Chrome | Faro OS | Viewport | Evidence |
| --- | --- | --- | --- |
| 145 | Mac OS 10.15.7 | 1366×1366 | Cloudflare classified all five slow collector Ray IDs in the last day as automated. |
| 148 | Windows 10, Linux unknown or Mac OS 10.15.7 | 1800×1125 | No recorded interactions across the viewport's 196 sessions. Most sampled collector requests were classified likely human. |
| 159 | Linux unknown | 1919×992 | All 71 recorded interactions were keyboard events targeting the document body. Cloudflare classifications were mixed. |
| 111 | Windows 10 | 1280×720 | Added December 28. In the week ending 12:00 UTC, 111 sessions reported no INP, no signed-in request and about one page view each. Of 51 collector Ray IDs found, 40 came from Tencent Cloud (AS132203) or AWS (AS14618) and the rest from Chinese carrier or IDC networks. Cloudflare classified all of them as likely human. |
| 138 | Linux unknown | 1280×720 | Added December 28. The same week had 32 sessions with no INP and no signed-in request. All 10 Ray IDs found came from CHINANET Nanjing Jishan IDC (AS134756) or China Unicom (AS4837). |

Browser metadata is self-reported. Real users can match, and automation can
change profiles. Recheck session behavior and sampled collector Ray IDs before
changing a profile. Do not carry a match forward to newer versions by default.
Do not rely on Cloudflare's classification alone: it called the data-centre
traffic behind the two December 28 profiles likely human. Chrome 159 on Linux
at 1366×1366 matched the same session pattern, but its 28 sampled Ray IDs came
from residential networks in about 25 countries, so it stays unlabelled.
Chrome 159 on macOS at 1280×720 shares the viewport but had INP and signed-in
sessions, so the viewport alone is not a signal.
The collector Ray ID does not identify the document request.

### Coordinated marketing bursts (read-only)

Run [marketing_bursts.sql](../../../server/lib/tuist_web/browser_telemetry/marketing_bursts.sql)
in Grafana Explore on `pulse-sql`. Use a table and allow at least 24h20m of
history. For replay, replace each `now()` with the same UTC timestamp, e.g.
`timestamp '2026-12-25 09:55:00'`. The query reports the previous 24 hours of
window endpoints, leaving 15 minutes for late reports and five minutes of
leading history. `started` is the last session start in an inclusive rolling
five-minute window. Overlapping rows describe the same traffic; inspect the
largest window rather than summing them. Increase the result limit if needed.

The query counts one first `session_start` per reported session ID in the scan.
It requires a gateway-marked anonymous marketing measurement, no authenticated
measurement, a reported page, and one known browser family and language. It
pools all marketing paths, grouping by family and language without fixing
either. A candidate needs **40 starts**, at least half reporting an HTTP 200
navigation, **no INP** and **no session reporting multiple paths** (ignoring
query strings and fragments). Evidence comes from starts, navigation events
and measurements throughout the scan, including later reports. `slow_loads`
counts sessions reporting marketing LCP above 4s; latency never gates detection.

This is a review threshold, not a bot verdict. A popular link, passive readers
or lost interaction reports can look identical. Check campaigns, telemetry
health and sampled collector evidence before drawing conclusions. Slow or
mixed-client crawls, missing measurements, repeat visits and interactive
automation can escape detection; even one unrelated INP vetoes its window.
The query neither rewrites `rum_automation` nor filters alerts. It needs no
gateway state, external request, new identifiers or persistent session table.

**Production replay.** Fourteen daily scans ending December 12–25, 2026 at
09:55 UTC found these peak windows in the last seven days (UTC, all Chrome
en-US). The 40-start floor is deliberately well above the next busiest
five-minute homepage baseline of five, not a baseline for all marketing paths.

| Window end (minute) | Starts | HTTP 200 navigation | LCP >4s |
| --- | ---: | ---: | ---: |
| Dec 18 11:39 | 137 | 137 | 0 |
| Dec 20 15:53 | 129 | 128 | 0 |
| Dec 23 10:55 | 45 | 45 | 5 |
| Dec 24 15:07 | 87 | 86 | 0 |
| Dec 25 06:22 | 114 | 79 | 13 |

Restricting starts to the homepage and `[06:17, 06:22)` on Dec 25 gives
111 sessions, 77 successful navigations, 13 slow loads and zero INP. None
matched the profiles above. The rolling window includes additional starts.
On Dec 22 at 19:30 a 139-start window with 138 successful navigations failed
the zero-INP check. The earlier week also returned Firefox and Edge cohorts
on Dec 13. These are unlabeled observations, not a false-positive estimate.

### Profile backtest, December 2026

Using `pulse-sql`, replay the global p95 rule's production LCP population in
non-overlapping 24-hour windows starting at 09:55 UTC. Match the table above
on `browser_name`, `browser_version`, `browser_os`, `browser_viewportWidth`
and `browser_viewportHeight`, with `browser_mobile=false` and
`context_rum_authentication=anonymous`. Compare `percentile_cont(0.95)` on all
LCP values and on unmatched values. Keep duplicates and incomplete reports.

| Interval (end exclusive) | Matches / all | Matches / loads >5s | Days p95 >5s, all → unmatched |
| --- | ---: | ---: | ---: |
| Dec 11–18, independent check | 783 / 14,521 | 397 / 1,358 | 6 → 5 |
| Dec 18–25, profile selection | 464 / 11,031 | 275 / 641 | 5 → 1 |

In the independent week, 12 of 762 matching session/profile pairs reported
multiple page URLs and none reported pointer INP. This tests recurrence, not
classification accuracy. In the last 24 hours, 53 of 963 reports matched,
including 38 of 86 above five seconds. Unmatched p95 was 5.04s versus 7.88s
overall. These snapshots do not simulate Grafana's rolling pending period.

Do not add fingerprint, browser-version or ASN exclusions based solely on
the September cohorts. Preserve raw measurements and expose excluded/unknown
fractions for any future classification policy. Server-backed navigation provenance, automatic Cloudflare reconciliation and
a CrUX integration remain separate follow-ups. Replay classification does not
authenticate a reported navigation or resolve ambiguous receiver delivery.
