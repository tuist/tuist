# Cloudflare Configuration

These resources are reconciled by Flux through the Cloudflare operator. Editing git does not update the live zone in a local session, but merging into the reconciled source rolls changes out automatically.

## Crawlable public project roots

- `skip-sbfm-api-paths.yaml` skips only the Super Bot Fight Mode phase, not custom firewall rules or rate limits.
- The guarded GET/HEAD root clause identifies two non-empty path segments without plan-dependent regex. Wildcards match slashes, so the negative deeper-path guard is mandatory. Exclude sockets, authentication, operator routes, empty segments, encoded paths and scanner-shaped paths.
- Native Threads has exact GET exemptions for `/threads/socket/websocket` and the legacy `/jams/socket/websocket`; Phoenix still authenticates the bearer subprotocol and authorizes subscriptions. Browser sockets and other paths under either socket prefix remain protected.
- The edge cannot know project visibility. Private-project authorization and anonymous filtered-root/deep-dashboard challenges stay at the origin. Public default overviews must use bounded read-through caching and meaningful initial HTML; deploy that server behavior before expanding the edge exemption.
- Signed `/open-graph-images/` URLs must be fetchable without JavaScript. Preserve signature validation and current visibility rechecks in the application. Deploy its origin rate limit (60 requests/minute per requester/route) before activating the image SBFM exemption; the public-page response-header limiter does not cover images.
- Re-enabling the legacy `public-dashboard-bot-protection` custom rule challenges unverified crawlers again even on cached roots. Its phase is not skipped by this exemption.
- Canonical project roots have no trailing slash. The guarded root clause deliberately excludes trailing slashes rather than accidentally exempting public-account paths.

## Crawlable documentation and Markdown

- GET/HEAD requests to legacy docs redirects, localized HTML/Markdown docs, `/marketing-markdown[/...]`, and crawler discovery/export endpoints skip SBFM. Locale docs roots already match the guarded two-segment clause; explicit trailing-slash prefixes cover their descendants. Keep those prefixes aligned with `Tuist.Locale`.
- Do not use a wildcard locale for docs: it would also match dashboards of a project named `docs`. Public content exemptions must not broaden the anonymous deep-dashboard bypass or skip custom firewall/rate-limit phases.
- Deeper public project dashboards retain the origin Turnstile gate after the scraper-driven ClickHouse overload. Removing SBFM alone does not make them machine-readable; opening them requires bounded data loading like the cached overview.

## Readable marketing pages

- `skip-sbfm-marketing-pages.yaml` is a separate rule so `skip-sbfm-api-paths.yaml` stays under Cloudflare's 4096-character expression limit. It permits GET and HEAD for published marketing routes; two-segment localized pages already match the project-root clause.
- Both public-page limiters match GET and HEAD and count `x-tuist-public: 1` or explicit marketing/docs/discovery paths, including header-free redirects and errors. Keep their common content predicates aligned with the marketing exemption. Custom counting expressions are independent: repeat each rule's method and verified/unverified predicate in its counter; retain existing thresholds/actions.
- Match complete case-sensitive router shapes using the zone's Business-plan regex support, not broad blog/changelog/newsletter prefixes. Explicit supported locales, dated blog paths and numeric newsletter issues dispatch before account/project scopes. Case variants, encoded separators and dashboard suffixes must not gain a bypass. The pre-existing `/docs/` prefix is outside this marketing expansion.
- Keep `/globe`, newsletter verification and database-backed project sitemaps outside this exemption. Project sitemap caching requires a separate visibility/SSO-safe design; no-store responses alone do not protect their SQL reads. Deploy BazelShowcase's bounded shared read-through cache before opening dated articles: cached values must not bypass current project/account privacy checks.
- The rule was created in `read_only`. Activate it in a separate change only after the operator reports the expected proposed create, both updated rate limits reconcile, and the required server behavior is deployed. A local expression evaluator does not establish Cloudflare API validation or live reconciliation.

## Attack-tool fingerprints

- `artex-fingerprints.yaml` challenges only exact ARTEX labels (self-labelled pentest user agents, `/_i<n>_probe_*` and `/nope-<n>` canary paths). Never widen it to bare `probe` user agents: MCP census bots send those to `/mcp` hourly. `norma/0.4` stays origin-alerted, not challenged, because other agents share it and docs are open to agents.
- The zone's plan has no `log` action, so the rule is `read_only` until an approved change sets `mode: active`. The SBFM skip rules must keep skipping only `http_request_sbfm`, or they would bypass it.

## Bot classification headers

- `bot-classification-headers.yaml` sets `X-Tuist-Known-Bot` and `X-Tuist-Bot-Category` on every tuist.dev request in the `http_request_late_transform` phase. Keep both as `set`, so a client cannot supply its own values, and keep the names in step with `TuistWeb.RemoteIp.cloudflare_bot_category/1`, which trusts them only from a Cloudflare hop.
- The Business plan exposes `cf.client.bot` and `cf.verified_bot_category`, not the bot score. A scraper that presents as a browser arrives as `false`; Atlas's hourly spike rule handles those.

## Sandbox command bodies

- `skip-managed-waf-sandbox-commands.yaml` skips only `http_request_firewall_managed`, and only for authenticated POSTs to a sandbox's `exec`, `commands` and `commands/:id/stdin`, and POSTs to exactly `/mcp` that carry an `Authorization` header (the MCP sandbox command tools send the same scripts). Those bodies carry arbitrary shell, which the managed command-injection signatures block (`curl` plus URLs answered 403). Keep custom rules, rate limits and SBFM in force there, keep anonymous `/mcp` traffic under the managed rules, and never widen the path to `/api/*`.
- Security Events confirmed the block came from managed rule "Command Injection - Common Attack Commands" (`64fa151963064ea09fc8a7df851d2f71`). Look up a Ray ID through Atlas's `cloudflare` upstream (see `infra/AGENTS.md`).

## Validation

- Run `node --test infra/flux/cloudflare-config/test_skip_sbfm.mjs` from the repository root for complete-rule scope regression coverage of both SBFM skip rules (public docs/Markdown, marketing routes, project roots, protected dashboards, methods and existing machine paths). `.github/workflows/cloudflare-config-tests.yml` runs this credential-free check on pull requests and main changes.
- Render with `kubectl kustomize infra/flux/cloudflare-config` and validate the expression with Cloudflare during rollout. The local regression test checks wildcard/guard semantics, not Cloudflare's API parser or live zone state.
- Verify cookie-free docs/Markdown GET/HEAD requests, cookie-free marketing GET requests from an unverified client (for example `curl` with an agent user agent), a real search crawler and social unfurler after deployment, plus filtered/deeper challenges and edge rate limits. A spoofed Googlebot user agent does not demonstrate verified-bot behavior.
