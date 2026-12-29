# Marketing HTML cache

The `marketing-cache` job in `.github/workflows/server-production-stage.yml` pins `STAGE` to `canary`, `full` or `bypass`. Change it in source so a repository variable cannot expand traffic. Skipping the job does **not** disable an existing Worker.

The Worker uses a named, per-datacenter Cache API store. It does not change the zone's shared cache rules. `infra/flux/cloudflare-config/marketing-worker.mjs` renders the Wrangler triggers; narrower path checks in `routes.mjs` leave unrelated requests on their existing path. The production cascade publishes a new Worker version after a successful server rollout. Each version starts with an empty namespace. A manual server rollback or failed Worker deploy needs a fresh Worker deploy too.

Only cookie-free, unauthenticated GET/HEAD requests for canonical HTML qualify. The Worker negotiates `/` before lookup. Phoenix still negotiates cookie preferences, query strings and direct requests. The template request header is public, not an authentication mechanism: Phoenix also checks the language, user, cookies, representation and request method. The Worker only stores a marked 200 HTML response without session state, rotates the CSP nonce per response, and sends `private, no-store` downstream. Never add a zone-wide cache-everything rule.

Home snapshots refresh on the first visit after 60 seconds, other pages after 15 minutes. Refresh runs in the background. Entries expire after one hour even if refresh fails. Simultaneous requests share a fill only within one isolate. Cold fills must stay independent of SQL across all replicas. Interactive posts and LiveView indexes stay dynamic. Bazel project/SSO checks run on every read, with two concurrent checks per replica, at most 16 admitted jobs including running jobs and a 250 ms queue timeout. The separate analytics limiter still coalesces fills.

Published newsletter issues qualify, but the signup page stays private. Concurrent signup page renders on a replica share one in-flight Turnstile flag lookup because a cold lookup can query PostgreSQL. The limiter does not retain the result, and submissions verify the challenge independently.

## Validate before enabling traffic

From the repository root, run `node --test infra/marketing-cache/worker.test.mjs infra/flux/cloudflare-config/test_skip_sbfm.mjs`. Render each stage with `node infra/flux/cloudflare-config/marketing-worker.mjs canary > infra/marketing-cache/wrangler.json` (substitute `full` or `bypass` as needed). Run `wrangler deploy --dry-run --config infra/marketing-cache/wrangler.json` with the version pinned in `status/mise.toml`. Remove the generated config afterwards.

1. Compare generated patterns against live Worker routes, including overlapping locale prefixes. Stop on conflicts. Check the deployment token can publish scripts and routes. Verify Cloudflare's bot metadata reaches the Worker using a verified crawler; a spoofed user agent does not suffice.
2. Deploy Phoenix first. Verify a clean `/about` returns `x-tuist-marketing-cache: v1` without `Set-Cookie`. Direct `/` must stay private. Confirm the new marketing bundle loads before enabling any route.
3. After approval, set `canary` for the next successful production stage. Only `/about` should return `MISS` then `HIT` from the same datacenter. Compare the CSP header against script and style nonces and check they differ between visits. Verify HEAD has no body. Test cookies, authorization, Markdown, campaigns and language preferences separately. None may return a cache hit.
4. After approval and a healthy canary, set `full` for the next production stage. Check localized home redirects, newsletter submission, One Tap, plain and interactive articles, search and pricing. Test a new version starts cold. Watch error rates and the server database queue dashboard during cold starts. Stop on any incorrect identity, language, CSP violation, pool timeout or sustained rise in queue time or 5xx responses.
5. Compare a full day of Worker `marketingCache` counts with eligible RUM and origin traffic. Count `HIT` and `STALE` over `HIT`, `STALE`, `MISS` and `COALESCED`; report coalescing separately. Check bypass volume against total traffic. `CF-Cache-Status` does not measure named Cache API hits. Targets: at least 95% eligible hits, p75 LCP below 1 s and p95 below 2 s. Split network and render time if LCP stays high.

## Roll back without purging the zone

For an immediate stop, disable the affected Worker triggers with production approval. For a full rollout, use `bypass` on the next deploy to pass marketing requests to origin without cache reads or writes. For a canary, remove only the `/about` trigger and disable the deployment job. Do not expand a canary to the full trigger list to roll it back. Restore traffic only with a new version after rechecking the origin.
