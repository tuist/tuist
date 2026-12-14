# Server Configuration

## Responsibilities
- The test ingestion connection permits ordinary views inside the ClickHouse sandbox with `throw_on_unsupported_query_inside_transaction: 0`. Their MergeTree sources still participate in the transaction and roll back; do not treat ordinary views as transaction-owning storage engines or change production consistency settings to accommodate tests.
- Boruta uses `Tuist.OAuth.AuthoritativeCache` with upstream Ecto adapters: authoritative database reads, ignored fills and no-op invalidations. Every OAuth consumer must first run the authoritative-reading compatibility release (#14040); ordinary overlap and rollback are supported only with authoritative-reading binaries. Follow the [upgrade and rollback sequence](../lib/tuist/oauth/AGENTS.md) and deploy/observe this removal before changing membership.
- `TUIST_SSO_REQUIRE_LOGIN_DOMAIN_VERIFICATION` is a default-off internal deployment policy, parsed strictly through `SSOLoginDomainTrust.parse_config/1`. Managed Helm environments explicitly enable it in every server runtime; hosted mode alone does not imply verification. Without it, saved custom-provider domains receive instance trust. Tests explicitly opt into verification in `test.exs` and stub `Environment.sso_require_login_domain_verification?/0` for no-DNS cases. No administrator allowlist or persisted DNS assertions are introduced; changes require converged replica restarts.
- `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` enables reporting-only network trust for every supported project/account on a self-hosted instance. The legacy `TUIST_NETWORK_TRUSTED_REPORT_PUBLISHING` variable is a fallback only when the new variable is unset; an explicit new value, including `false` or blank, takes precedence. Parse only exact `true` into the startup application configuration; default false, keep hosted denial, and require replica restarts for changes. There is no dashboard/project policy or allowlist.
- `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES` (default 8 MB, never above the endpoint parser's 50 MB) and `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` (default 1, scaling `ReportPublishingPlug`'s item and structure limits) let self-hosted instances accept larger credential-free reports. Only positive integers are accepted; anything else fails startup.
- Origin app identity uses `TUIST_ORIGIN_APP_ID` and `TUIST_ORIGIN_APP_PRIVATE_KEY` (Ed25519 PEM) through `Tuist.Environment`. Managed production, canary, and staging sync independent signing keys from their respective 1Password vaults; development loads its own `Development/ORIGIN_APP/private_key` through `server/fnox.toml`. Configuring the key alone does not enable PR reporting or authenticate without the App ID.
- Request logging filters Google One Tap credentials alongside passwords, secrets and tokens.
- Marketing's esbuild `noora/hooks` alias resolves individual Noora hook sources
  so unused charting and form runtimes stay out of the marketing bundle.

## Observability and worker configuration

- Automation planning uses `alert_evaluations`, test batches use `alert_evaluation_batches`, and Slack HTTP uses `automation_notifications`. Separate new queues keep old replicas from claiming unknown workers during rolling deploys. Slack 429 responses defer individual jobs using `Retry-After`.

- Keep console and Loki structured-metadata allowlists aligned for auth/selected IDs, legacy handles and bounded feature decisions. These high-cardinality fields are structured metadata, never Loki stream labels. Customer billing IDs remain Sentry extras only, not log/trace attributes.

- GitLab coordinator polling uses the dedicated `runner_gitlab` queue on web nodes; network waits must not occupy the general `default` queue.

- `TUIST_RUNNER_LINUX_CACHE_VOLUMES=true` gates new Linux cache allocations;
  Helm sets it from the cacheVolumes gate. `TUIST_RUNNER_CACHE_VOLUMES_SA_NAME` selects
  the trusted agent account, and `TUIST_RUNNER_CACHE_VOLUMES_NAMESPACE` its namespace. Reports remain available while allocations are off
  so existing resources can be reclaimed.

## Replica-safety rollout

Distributed release startup requires an explicit private cookie and a numeric fixed listener in 1–65535; remote commands keep ephemeral listeners. The Helm chart rejects multi-replica web configurations without clustering; runtime cannot infer a replica count outside the chart. Configuring discovery is not limited to Tuist-hosted mode. DNS discovers peers but must not explicitly disconnect established connections on failed or partial DNS answers; the BEAM failure detector and node shutdown own connection loss, with OTP partition prevention unchanged. The shared Secret spans image versions, so upgrades form mixed-version clusters; the first migration from image-baked cookies temporarily forms separate old/new islands. Complete and observe OAuth invalidation removal before enabling that overlap.

- Every xcresult queue starts paused, including an Oban-only supervisor restart;
  the local monitor resumes it only without a durable VM drain request. This prevents a launchd restart from fetching new work after an old
  process acknowledged termination. Other roles keep their queue configuration.
