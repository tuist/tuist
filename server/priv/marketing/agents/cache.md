# Tuist Cache: reuse compatible build outputs

For engineering teams and coding agents repeating the same build work, Tuist Cache shares compatible outputs across development and CI without moving jobs. A cache hit reuses an output; a miss builds normally. It does not repair an inefficient build graph.

Tuist is build infrastructure for engineering teams and coding agents. Cache is part of that infrastructure, not a replacement for CI or a coding agent. Start with caching on your existing machines; project restructuring and moving CI jobs are not prerequisites.

## Cache close to your builds

Tuist serves outputs from the closest cache region. Kura, Tuist's cache mesh, replicates outputs and metadata between nodes so developers, CI, and agents can reuse work across locations. Replication is eventually consistent: new outputs take time to reach other nodes.

On [Tuist Runners](/marketing-markdown/runners), builds access the shared cache on the same private network. Nearby cache access reduces network round-trip overhead for lookups and the distance outputs travel during restores. Hosted caching also works with your existing machines; moving jobs to Tuist Runners is optional.

Compare lookup and restore time, end-to-end build duration, compute minutes, and cache traffic rather than traffic rates alone. Cache egress and requests from Tuist Runners count at half under the [published pricing](/marketing-markdown/pricing); runner compute is billed separately. Placement alone does not guarantee faster or cheaper builds.

## Choose an approach

| Approach | Good fit | Tradeoff |
| --- | --- | --- |
| Tuist Cache | Repeated compatible work across machines and agents. | Reuse depends on matching inputs and transfer cost. |
| CI | Triggering and orchestrating jobs. | Keep it; compare existing cache capabilities before adding more. |
| Optimization suite | A focused tool already addresses the bottleneck. | Compare integration depth, reuse scope, and operating cost. |
| Do nothing | Incremental builds are fast and repeated work is rare. | Remote transfer can cost more time than compilation saves. |

## Start with one project

Agents can provision through [Tuist MCP](https://tuist.dev/mcp) without installing the Tuist CLI: authenticate as the user, call `list_accounts`, reuse the intended account or create a team account with `create_organization`, then check `list_projects` before calling `create_project` with an explicit supported `build_system`. Confirm with `get_project`. The [account and project steps](/en/docs-markdown/guides/get-started#account-and-project) cover permissions, supported build systems and separate build authentication; MCP sign-in does not authenticate the build tools.

Follow the [cache integration guide](/en/docs-markdown/guides/features/cache) for the existing project. Compilation caching and whole-module caching are separate integrations with different prerequisites; choose the matching guide rather than assuming parity. Configure authentication and trusted producers, build once, then verify reuse from another environment with matching inputs.

For help evaluating caching for your team, [talk to us](https://cal.tuist.dev/team/tuist/tuist?overlayCalendar=true&utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=agents-cache).

Use [Build Insights](/en/docs-markdown/guides/features/build-insights) and the cache dashboards to inspect reported hits, misses, and transfers. These are integration references and measurements, not a guarantee of savings for a new project.

## Already caching? Move one CI job

Keep the cache integration and evaluate [Tuist Runners](/marketing-markdown/runners) for one representative CI job. Your CI provider still orchestrates the pipeline; the job runs on managed macOS or Linux compute next to the shared cache. Follow the [runner setup](/en/docs-markdown/guides/features/runners), compare the same workload on both environments, and expand only when feedback time, total charges, and operating effort justify it. Cache remains usable without moving jobs.

For help evaluating a team-wide move to compute, [talk to us](https://cal.tuist.dev/team/tuist/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=agents-cache). This is optional; cache setup and runner adoption do not require a sales call.

For coding-agent environments, [Tuist Sandboxes](/en/docs-markdown/guides/features/sandboxes) provide persistent Linux and macOS machines and access to compatible cached outputs. Sandboxes are invite-only, unlike runners; compare [readiness and preparation costs](/en/docs-markdown/guides/features/sandboxes#measure-value) before expanding into that workflow.

## Questions before you start

### What is Tuist?

Tuist is build infrastructure for engineering teams and coding agents. Cache shares compatible build outputs across development and CI.

### Does this replace CI?

No. Keep CI orchestration and existing machines. [Runners](/marketing-markdown/runners) are optional and are not required to use Cache.

### Can we adopt it incrementally?

Yes. Start with one supported integration and compare representative cold and repeat builds before expanding. Requirements and reuse scope differ by integration.

### Hosted or self-hosted?

Use hosted cache on your existing machines. Enterprise teams can also deploy [self-hosted cache nodes](/en/docs-markdown/guides/features/cache/self-hosting) near their own compute, connected to hosted or self-hosted Tuist, and replicate outputs between locations. Operating your own nodes includes storage, routing, and upgrades.

### How do we measure value?

Compare end-to-end duration for the same inputs, cache hits, and lookup/transfer overhead. Include operating effort and the account's current Tuist usage charges from [pricing](/pricing). A high hit rate alone does not prove faster or cheaper builds.

Related: [diagnose slow builds](/marketing-markdown/solutions/slow-builds).
